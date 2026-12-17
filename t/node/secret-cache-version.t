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
no_long_string();
no_root_location();
no_shuffle();
log_level("info");

add_block_preprocessor(sub {
    my ($block) = @_;

    # a secret manager that counts its calls, so the tests can check when
    # APISIX calls the secret manager and when it uses the cache
    my $init = <<'_EOC_';
    local mock = {calls = 0}
    mock.schema = {
        type = "object",
        properties = {
            prefix = {type = "string"},
            delay = {type = "number"},
            fail = {type = "boolean"},
        },
        required = {"prefix"},
    }

    function mock.get(conf, key)
        mock.calls = mock.calls + 1
        if conf.delay then
            ngx.sleep(conf.delay)
        end
        if conf.fail then
            return nil, "mock secret manager failure"
        end
        return conf.prefix .. key
    end

    local function get_item(id)
        local secrets = require("apisix.core").config.fetch_created_obj("/secrets")
        return secrets and secrets.values and secrets:get(id)
    end

    -- wait until `done(item)` holds for the secret object `id` in this worker
    local function wait_sync(id, done)
        for _ = 1, 100 do
            if done(get_item(id)) then
                return
            end
            ngx.sleep(0.05)
        end
        error("secret object " .. id .. " was not synced")
    end

    -- PUT a secret object and wait until this worker sees this write
    function mock.put(id, body)
        local t = require("lib.test_admin").test
        local before = get_item(id)
        local before_idx = before and before.modifiedIndex
        local want = require("toolkit.json").decode(body)

        local code, res = t("/apisix/admin/secrets/" .. id, ngx.HTTP_PUT, body)
        if code >= 300 then
            error("failed to put secret " .. id .. ": " .. res)
        end

        wait_sync(id, function (item)
            if not item or item.modifiedIndex == before_idx then
                return false
            end
            for k, v in pairs(want) do
                if item.value[k] ~= v then
                    return false
                end
            end
            for k in pairs(mock.schema.properties) do
                if want[k] == nil and item.value[k] ~= nil then
                    return false
                end
            end
            return true
        end)
    end

    -- DELETE a secret object and wait until this worker sees it deleted
    function mock.delete(id)
        local t = require("lib.test_admin").test
        local code, res = t("/apisix/admin/secrets/" .. id, ngx.HTTP_DELETE)
        if code >= 300 and code ~= 404 then
            error("failed to delete secret " .. id .. ": " .. res)
        end
        wait_sync(id, function (item)
            return item == nil
        end)
    end

    package.loaded["apisix.secret.mock"] = mock
_EOC_

    if (!defined $block->extra_init_by_lua_start) {
        $block->set_value("extra_init_by_lua_start", $init);
    }

    if (!defined $block->request) {
        $block->set_value("request", "GET /t");
    }
});

run_tests;

__DATA__

=== TEST 1: a reference is fetched once, then served from the cache
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            local mock = require("apisix.secret.mock")

            mock.put("mock/1", [[{"prefix": "v1-"}]])

            local ref = {key = "$secret://mock/1/jack"}
            for _ = 1, 3 do
                ngx.say(secret.fetch_secrets(ref, true).key, " calls=", mock.calls)
            end
        }
    }
--- response_body
v1-jack calls=1
v1-jack calls=1
v1-jack calls=1



=== TEST 2: writing a secret object again with the same content keeps the cache
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            local mock = require("apisix.secret.mock")

            mock.put("mock/1", [[{"prefix": "v1-"}]])

            local ref = {key = "$secret://mock/1/jack"}
            ngx.say(secret.fetch_secrets(ref, true).key, " calls=", mock.calls)

            -- e.g. a deployment that re-applies every resource
            mock.put("mock/1", [[{"prefix": "v1-"}]])

            ngx.say(secret.fetch_secrets(ref, true).key, " calls=", mock.calls)
        }
    }
--- response_body
v1-jack calls=1
v1-jack calls=1



=== TEST 3: a changed secret object is re-resolved in the background
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            local mock = require("apisix.secret.mock")

            mock.put("mock/1", [[{"prefix": "v1-"}]])

            local ref = {key = "$secret://mock/1/jack"}
            ngx.say(secret.fetch_secrets(ref, true).key, " calls=", mock.calls)

            mock.put("mock/1", [[{"prefix": "v2-"}]])

            -- the request is not blocked on the secret manager
            ngx.say(secret.fetch_secrets(ref, true).key, " calls=", mock.calls)

            -- the stale refresh timer runs every second
            ngx.sleep(1.5)
            ngx.say(secret.fetch_secrets(ref, true).key, " calls=", mock.calls)
        }
    }
--- response_body
v1-jack calls=1
v1-jack calls=1
v2-jack calls=2
--- timeout: 10



=== TEST 4: changing a secret object does not re-resolve references to other objects
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            local mock = require("apisix.secret.mock")

            mock.put("mock/1", [[{"prefix": "a1-"}]])
            mock.put("mock/2", [[{"prefix": "b1-"}]])

            local ref = {
                a = "$secret://mock/1/jack",
                b = "$secret://mock/2/jack",
            }
            local res = secret.fetch_secrets(ref, true)
            ngx.say(res.a, " ", res.b, " calls=", mock.calls)

            mock.put("mock/1", [[{"prefix": "a2-"}]])

            res = secret.fetch_secrets({b = ref.b}, true)
            ngx.say(res.b, " calls=", mock.calls)
        }
    }
--- response_body
a1-jack b1-jack calls=2
b1-jack calls=2



=== TEST 5: a deleted secret object stops resolving, a re-created one is fetched again
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            local mock = require("apisix.secret.mock")

            mock.put("mock/1", [[{"prefix": "v1-"}]])

            local ref = {key = "$secret://mock/1/jack"}
            ngx.say(secret.fetch_secrets(ref, true).key)

            mock.delete("mock/1")
            ngx.say(secret.fetch_secrets(ref, true).key)

            -- the value cached before the deletion must not come back
            mock.put("mock/1", [[{"prefix": "v2-"}]])
            ngx.say(secret.fetch_secrets(ref, true).key, " calls=", mock.calls)
        }
    }
--- response_body
v1-jack
$secret://mock/1/jack
v2-jack calls=2
--- error_log
failed to resolve secret reference: $secret://mock/1/jack, field: key, err: no secret conf



=== TEST 6: a failed background refresh stops serving the old value
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            local mock = require("apisix.secret.mock")

            mock.put("mock/1", [[{"prefix": "v1-"}]])

            local ref = {key = "$secret://mock/1/jack"}
            ngx.say(secret.fetch_secrets(ref, true).key)

            mock.put("mock/1", [[{"prefix": "v1-", "fail": true}]])
            ngx.say(secret.fetch_secrets(ref, true).key)

            ngx.sleep(1.5)
            ngx.say(secret.fetch_secrets(ref, true).key)
        }
    }
--- response_body
v1-jack
v1-jack
$secret://mock/1/jack
--- error_log
failed to refresh stale obj for key $secret://mock/1/jack: mock secret manager failure
failed to resolve secret reference: $secret://mock/1/jack, field: key, err: mock secret manager failure
--- timeout: 10



=== TEST 7: concurrent requests that miss the cache share one call to the secret manager
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            local mock = require("apisix.secret.mock")

            mock.put("mock/1", [[{"prefix": "v1-", "delay": 0.3}]])

            local threads = {}
            for i = 1, 5 do
                threads[i] = ngx.thread.spawn(function ()
                    return secret.fetch_secrets({key = "$secret://mock/1/jack"}, true).key
                end)
            end
            for i = 1, 5 do
                local _, val = ngx.thread.wait(threads[i])
                ngx.say(val)
            end
            ngx.say("calls=", mock.calls)
        }
    }
--- response_body
v1-jack
v1-jack
v1-jack
v1-jack
v1-jack
calls=1



=== TEST 8: serve_stale_on_change: false re-resolves a changed object in the request
--- yaml_config
apisix:
  lru:
    secret:
      serve_stale_on_change: false
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            local mock = require("apisix.secret.mock")

            mock.put("mock/1", [[{"prefix": "v1-"}]])

            local ref = {key = "$secret://mock/1/jack"}
            ngx.say(secret.fetch_secrets(ref, true).key, " calls=", mock.calls)

            mock.put("mock/1", [[{"prefix": "v1-"}]])
            ngx.say(secret.fetch_secrets(ref, true).key, " calls=", mock.calls)

            mock.put("mock/1", [[{"prefix": "v2-"}]])
            ngx.say(secret.fetch_secrets(ref, true).key, " calls=", mock.calls)
        }
    }
--- response_body
v1-jack calls=1
v1-jack calls=1
v2-jack calls=2



=== TEST 9: the version ignores id, timestamps and key order
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            local c = secret._canonical

            ngx.say(c({id = "mock/1", prefix = "a", update_time = 1, n = {x = 1, y = 2}})
                    == c({n = {y = 2, x = 1}, prefix = "a", create_time = 2}))
            ngx.say(c({prefix = "a"}) == c({prefix = "b"}))
            ngx.say(c({prefix = "a", n = {id = 1}}) == c({prefix = "a", n = {id = 2}}))
            ngx.say(c({prefix = "1"}) == c({prefix = 1}))
        }
    }
--- response_body
true
false
false
false



=== TEST 10: set up a consumer that uses a secret reference
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local mock = require("apisix.secret.mock")

            mock.put("mock/1", [[{"prefix": "key-"}]])

            local code, body = t('/apisix/admin/consumers', ngx.HTTP_PUT, [[{
                "username": "jack",
                "plugins": {"key-auth": {"key": "$secret://mock/1/jack"}}
            }]])
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end

            code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
                "uri": "/hello",
                "plugins": {"key-auth": {}},
                "upstream": {"nodes": {"127.0.0.1:1980": 1}, "type": "roundrobin"}
            }]])
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end
            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 11: rebuilding a consumer uses the secret cache
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local http = require("resty.http")
            local mock = require("apisix.secret.mock")

            local function hit()
                local httpc = http.new()
                local res, err = httpc:request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                                   .. "/hello", {headers = {apikey = "key-jack"}})
                if not res then
                    return err
                end
                return res.status
            end

            ngx.say(hit(), " calls=", mock.calls)

            -- re-apply the consumer as it is: the consumer is rebuilt
            local code, body = t('/apisix/admin/consumers', ngx.HTTP_PUT, [[{
                "username": "jack",
                "plugins": {"key-auth": {"key": "$secret://mock/1/jack"}}
            }]])
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end
            ngx.sleep(0.5)

            ngx.say(hit(), " calls=", mock.calls)
        }
    }
--- response_body
200 calls=1
200 calls=1



=== TEST 12: ssl material is kept when its secret object is written again unchanged
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            local mock = require("apisix.secret.mock")

            local ssl = {
                cert = "$secret://mock/ssl1/cert",
                key = "$secret://mock/ssl1/key",
            }
            local function show(step)
                local start = mock.calls
                local conf, err = secret.fetch_ssl_secrets(ssl)
                if not conf then
                    ngx.say(step, " err: ", err)
                    return
                end
                ngx.say(step, ": ", conf.cert, " ", conf.key, " calls=", mock.calls - start)
            end

            mock.put("mock/ssl1", [[{"prefix": "v1-"}]])
            show("first")
            show("cached")

            -- the same content again, as a reload of apisix.yaml does
            mock.put("mock/ssl1", [[{"prefix": "v1-"}]])
            show("same content")

            -- a changed object is fetched again in the next handshake
            mock.put("mock/ssl1", [[{"prefix": "v2-"}]])
            show("changed")
            show("cached again")

            mock.delete("mock/ssl1")
        }
    }
--- response_body
first: v1-cert v1-key calls=2
cached: v1-cert v1-key calls=0
same content: v1-cert v1-key calls=0
changed: v2-cert v2-key calls=2
cached again: v2-cert v2-key calls=0



=== TEST 13: clean up
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local mock = require("apisix.secret.mock")

            t('/apisix/admin/routes/1', ngx.HTTP_DELETE)
            t('/apisix/admin/consumers/jack', ngx.HTTP_DELETE)
            mock.delete("mock/1")
            mock.delete("mock/2")
            ngx.say("passed")
        }
    }
--- response_body
passed
