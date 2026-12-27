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

    # a secret manager that counts its calls, and a helper that rewrites
    # apisix.yaml and waits until this worker has loaded it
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

    function mock.write_yaml(content)
        local core = require("apisix.core")
        local secrets = core.config.fetch_created_obj("/secrets")
        local ver = secrets.conf_version

        -- a reload is triggered by a new mtime, which has a 1s resolution
        ngx.sleep(1.1)
        local path = ngx.config.prefix() .. "conf/apisix.yaml"
        local f = assert(io.open(path, "w"))
        f:write(content, "\n#END\n")
        f:close()

        for _ = 1, 50 do
            if secrets.conf_version ~= ver then
                return
            end
            ngx.sleep(0.1)
        end
        error("apisix.yaml was not reloaded")
    end

    -- resolve one reference and an ssl object whose cert and key both point
    -- to mock/1
    function mock.show(step)
        local secret = require("apisix.secret")
        local start = mock.calls
        local one = secret.fetch_secrets({key = "$secret://mock/1/x"}, true).key
        local ssl, err = secret.fetch_ssl_secrets({
            cert = "$secret://mock/1/cert",
            key = "$secret://mock/1/key",
        })
        local pair = ssl and (ssl.cert .. " " .. ssl.key) or ("err: " .. tostring(err))
        ngx.say(step, ": ", one, " | ", pair, " | calls=", mock.calls - start)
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

=== TEST 1: a provider recreated with the same explicit modifiedIndex is fetched again
--- apisix_yaml
secrets:
  - id: mock/1
    prefix: a-
    modifiedIndex: 1
#END
--- config
    location /t {
        content_by_lua_block {
            local mock = require("apisix.secret.mock")

            mock.show("warm")
            mock.show("cached")

            -- remove mock/1, with no lookup until it is added again
            mock.write_yaml("secrets: []")

            -- recreate it with other content and the same modifiedIndex
            mock.write_yaml([[
secrets:
  - id: mock/1
    prefix: b-
    modifiedIndex: 1]])
            mock.show("recreated")
            mock.show("cached again")
        }
    }
--- response_body
warm: a-x | a-cert a-key | calls=3
cached: a-x | a-cert a-key | calls=0
recreated: b-x | b-cert b-key | calls=3
cached again: b-x | b-cert b-key | calls=0



=== TEST 2: the same, with a lookup while the provider is absent
--- apisix_yaml
secrets:
  - id: mock/1
    prefix: a-
    modifiedIndex: 1
#END
--- config
    location /t {
        content_by_lua_block {
            local mock = require("apisix.secret.mock")

            mock.show("warm")

            mock.write_yaml("secrets: []")
            mock.show("absent")

            mock.write_yaml([[
secrets:
  - id: mock/1
    prefix: b-
    modifiedIndex: 1]])
            mock.show("recreated")
        }
    }
--- response_body_like
warm: a-x \| a-cert a-key \| calls=3
absent: \$secret://mock/1/x \| err: failed to resolve secret reference: \$secret://mock/1/cert.* \| calls=0
recreated: b-x \| b-cert b-key \| calls=3
--- error_log
failed to resolve secret reference
