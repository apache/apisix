#
# Licensed to the Apache Software Foundation (ASF) under one or more
# contributor license agreements.  See the NOTICE file distributed with
# this work for additional information regarding copyright ownership.
# The ASF licenses this file to You under the Apache License, Version 2.0
# (the "License"); you may not use this file except in compliance with
# the License.  You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
use t::APISIX 'no_plan';

repeat_each(1);
log_level('info');
no_root_location();
no_shuffle();

add_block_preprocessor(sub {
    my ($block) = @_;

    my $yaml_config = $block->yaml_config // <<_EOC_;
apisix:
    node_listen: 1984
deployment:
    role: data_plane
    role_data_plane:
        config_provider: yaml
_EOC_

    $block->set_value("yaml_config", $yaml_config);

    # a secret manager that counts its calls
    my $init = <<'_EOC_';
    local mock = {calls = 0}
    mock.schema = {
        type = "object",
        properties = {
            prefix = {type = "string"},
        },
        required = {"prefix"},
    }

    function mock.get(conf, key)
        mock.calls = mock.calls + 1
        return conf.prefix .. key
    end

    -- rewrite apisix.yaml, replacing `from` with `to`, and wait for the reload
    function mock.reload(from, to)
        local core = require("apisix.core")
        local path = ngx.config.prefix() .. "conf/apisix.yaml"
        local f = assert(io.open(path))
        local content = f:read("*a")
        f:close()

        local new_content = content:gsub(from, to, 1)
        assert(new_content ~= content, "nothing to replace")

        local routes = core.config.fetch_created_obj("/routes")
        local ver = routes.conf_version

        -- the reload is triggered by a new mtime, which has a 1s resolution
        ngx.sleep(1.1)
        f = assert(io.open(path, "w"))
        f:write(new_content)
        f:close()

        for _ = 1, 50 do
            if routes.conf_version ~= ver then
                return
            end
            ngx.sleep(0.1)
        end
        error("apisix.yaml was not reloaded")
    end

    package.loaded["apisix.secret.mock"] = mock
_EOC_

    $block->set_value("extra_init_by_lua_start", $init);

    if (!defined $block->request) {
        $block->set_value("request", "GET /t");
    }
});

run_tests();

__DATA__

=== TEST 1: a reload that does not change the secret objects keeps the secret cache
--- apisix_yaml
secrets:
  - id: mock/1
    prefix: key-
consumers:
  - username: jack
    plugins:
      key-auth:
        key: $secret://mock/1/jack
routes:
  - id: 1
    uri: /hello
    plugins:
      key-auth: {}
      proxy-rewrite:
        headers:
          set:
            X-Route-Key: $secret://mock/1/route
    upstream:
      nodes:
        "127.0.0.1:1980": 1
      type: roundrobin
#END
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local mock = require("apisix.secret.mock")

            local function hit()
                local httpc = http.new()
                local res, err = httpc:request_uri("http://127.0.0.1:1984/hello",
                                                   {headers = {apikey = "key-jack"}})
                if not res then
                    return err
                end
                return res.status
            end

            ngx.say(hit(), " calls=", mock.calls)

            -- every item gets a new modifiedIndex: the consumers and the
            -- plugin configurations are rebuilt
            mock.reload("#END", [[
  - id: 2
    uri: /hello2
    upstream:
      nodes:
        "127.0.0.1:1980": 1
      type: roundrobin
#END]])
            ngx.say(hit(), " calls=", mock.calls)

            mock.reload("id: 2", "id: 3")
            ngx.say(hit(), " calls=", mock.calls)
        }
    }
--- response_body
200 calls=2
200 calls=2
200 calls=2
--- timeout: 15



=== TEST 2: a reload that changes a secret object re-resolves it in the background
--- apisix_yaml
secrets:
  - id: mock/1
    prefix: v1-
routes:
  - id: 1
    uri: /hello
    upstream:
      nodes:
        "127.0.0.1:1980": 1
      type: roundrobin
#END
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            local mock = require("apisix.secret.mock")

            local ref = {key = "$secret://mock/1/jack"}
            ngx.say(secret.fetch_secrets(ref, true).key, " calls=", mock.calls)

            mock.reload("prefix: v1%-", "prefix: v2-")
            ngx.say(secret.fetch_secrets(ref, true).key, " calls=", mock.calls)

            ngx.sleep(1.5)
            ngx.say(secret.fetch_secrets(ref, true).key, " calls=", mock.calls)
        }
    }
--- response_body
v1-jack calls=1
v1-jack calls=1
v2-jack calls=2
--- timeout: 15
