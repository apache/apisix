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
        },
        required = {"prefix"},
    }

    function mock.get(conf, key)
        mock.calls = mock.calls + 1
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



=== TEST 2: changing a secret object re-resolves only the references to it
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            local mock = require("apisix.secret.mock")

            mock.put("mock/1", [[{"prefix": "a-"}]])
            mock.put("mock/2", [[{"prefix": "b-"}]])

            local function show(step)
                local start = mock.calls
                local one = secret.fetch_secrets({key = "$secret://mock/1/jack"}, true).key
                local two = secret.fetch_secrets({key = "$secret://mock/2/rose"}, true).key
                ngx.say(step, ": ", one, " ", two, " calls=", mock.calls - start)
            end

            show("first")
            show("cached")

            -- adding a third secret object does not touch the other references
            mock.put("mock/3", [[{"prefix": "c-"}]])
            show("other object added")

            -- changing mock/2 only re-resolves the reference to mock/2
            mock.put("mock/2", [[{"prefix": "b2-"}]])
            show("mock/2 changed")
            show("cached again")
        }
    }
--- response_body
first: a-jack b-rose calls=2
cached: a-jack b-rose calls=0
other object added: a-jack b-rose calls=0
mock/2 changed: a-jack b2-rose calls=1
cached again: a-jack b2-rose calls=0



=== TEST 3: a deleted secret object stops resolving, a re-created one is fetched again
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            local mock = require("apisix.secret.mock")

            local ref = "$secret://mock/2/rose"
            ngx.say("before: ", secret.fetch_secrets({key = ref}, true).key)

            mock.delete("mock/2")
            ngx.say("deleted: ", secret.fetch_secrets({key = ref}, true).key)

            mock.put("mock/2", [[{"prefix": "b3-"}]])
            ngx.say("re-created: ", secret.fetch_secrets({key = ref}, true).key)
        }
    }
--- response_body
before: b2-rose
deleted: $secret://mock/2/rose
re-created: b3-rose
--- error_log
failed to resolve secret reference



=== TEST 4: the version of several references covers every secret object involved
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            local core = require("apisix.core")

            local secrets = core.config.fetch_created_obj("/secrets")
            local idx1 = secrets:get("mock/1").modifiedIndex
            local idx2 = secrets:get("mock/2").modifiedIndex

            ngx.say(secret._ref_version("$secret://mock/1/jack") == "mock/1#" .. idx1)

            -- sorted and joined whatever the order of the references, each object once
            local ver = secret._refs_version({
                "$secret://mock/2/cert", "$secret://mock/1/key", "$secret://mock/2/key",
            })
            ngx.say(ver == "mock/1#" .. idx1 .. ",mock/2#" .. idx2)

            -- a reference to a missing object falls back to the collection version
            ngx.say(secret._refs_version({"$secret://mock/1/key", "$secret://mock/9/key"})
                    == secrets.conf_version)
        }
    }
--- response_body
true
true
true



=== TEST 5: ssl material is fetched again only when one of its secret objects changes
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            local mock = require("apisix.secret.mock")

            mock.put("mock/ssl1", [[{"prefix": "c1-"}]])
            mock.put("mock/ssl2", [[{"prefix": "k1-"}]])

            local ssl = {
                cert = "$secret://mock/ssl1/cert",
                key = "$secret://mock/ssl2/key",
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

            show("first")
            show("cached")

            -- an unrelated secret object does not touch the ssl material
            mock.put("mock/1", [[{"prefix": "a2-"}]])
            show("unrelated object changed")

            -- a change to either object fetches the cert and key again, together
            mock.put("mock/ssl2", [[{"prefix": "k2-"}]])
            show("key object changed")
            show("cached again")
        }
    }
--- response_body
first: c1-cert k1-key calls=2
cached: c1-cert k1-key calls=0
unrelated object changed: c1-cert k1-key calls=0
key object changed: c1-cert k2-key calls=2
cached again: c1-cert k2-key calls=0



=== TEST 6: clean up
--- config
    location /t {
        content_by_lua_block {
            local mock = require("apisix.secret.mock")
            for _, id in ipairs({"mock/1", "mock/2", "mock/3", "mock/ssl1", "mock/ssl2"}) do
                mock.delete(id)
            end
            ngx.say("passed")
        }
    }
--- response_body
passed
