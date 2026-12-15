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
BEGIN {
    $ENV{VAULT_TOKEN} = "root";
}

use t::APISIX 'no_plan';

repeat_each(1);
no_long_string();
no_root_location();
no_shuffle();
log_level("info");

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }

    if (!$block->no_error_log && !$block->error_log) {
        $block->set_value("no_error_log", "[error]\n[alert]");
    }

    my $extra_init_by_lua = <<_EOC_;
    require("apisix.consumer").SECRET_REFRESH_INTERVAL = 1

    local http = require("resty.http")
    local function put_vault(path, data)
        local httpc = http.new()
        local res, err = httpc:request_uri("http://127.0.0.1:8200/v1/kv/refresh/" .. path, {
            method = "POST",
            headers = {["X-Vault-Token"] = "root", ["Content-Type"] = "application/json"},
            body = require("cjson").encode(data),
        })
        assert(res and res.status < 300, err or (res and res.body))
    end

    local function basic(user, pass)
        local httpc = http.new()
        local res, err = httpc:request_uri("http://127.0.0.1:" .. ngx.var.server_port .. "/hello",
            {headers = {Authorization = "Basic " .. ngx.encode_base64(user .. ":" .. pass)}})
        return res and res.status or err
    end

    package.loaded["lib.secret_refresh"] = {put_vault = put_vault, basic = basic}
_EOC_

    $block->set_value("extra_init_by_lua", $extra_init_by_lua);
});

run_tests;

__DATA__

=== TEST 1: store the secrets into vault
--- exec
VAULT_TOKEN='root' VAULT_ADDR='http://0.0.0.0:8200' vault kv put kv/refresh/jack key=old-key
VAULT_TOKEN='root' VAULT_ADDR='http://0.0.0.0:8200' vault kv put kv/refresh/rose password=old-pass
--- response_body
Success! Data written to: kv/refresh/jack
Success! Data written to: kv/refresh/rose



=== TEST 2: a secret manager, a key-auth and a basic-auth consumer, and their routes
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local function check(code, body)
                if code >= 300 then
                    ngx.say(body)
                    ngx.exit(code)
                end
            end
            check(t("/apisix/admin/secrets/vault/refresh", ngx.HTTP_PUT, [[{
                "uri": "http://127.0.0.1:8200",
                "prefix": "kv/refresh",
                "token": "$ENV://VAULT_TOKEN"
            }]]))
            check(t("/apisix/admin/consumers", ngx.HTTP_PUT, [[{
                "username": "jack",
                "plugins": {"key-auth": {"key": "$secret://vault/refresh/jack/key"}}
            }]]))
            check(t("/apisix/admin/consumers", ngx.HTTP_PUT, [[{
                "username": "rose",
                "plugins": {"basic-auth": {"username": "rose",
                                           "password": "$secret://vault/refresh/rose/password"}}
            }]]))
            check(t("/apisix/admin/routes/1", ngx.HTTP_PUT, [[{
                "uri": "/uri",
                "plugins": {"key-auth": {}},
                "upstream": {"type": "roundrobin", "nodes": {"127.0.0.1:1980": 1}}
            }]]))
            check(t("/apisix/admin/routes/2", ngx.HTTP_PUT, [[{
                "uri": "/hello",
                "plugins": {"basic-auth": {}},
                "upstream": {"type": "roundrobin", "nodes": {"127.0.0.1:1980": 1}}
            }]]))
            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 3: a value rotated in vault is served once the resolved one is due, the old one stops
--- config
    location /t {
        content_by_lua_block {
            local ci = require("lib.consumer_index")
            local sr = require("lib.secret_refresh")
            ngx.say("old-key: ", ci.who("old-key"), ", old-pass: ", sr.basic("rose", "old-pass"))

            sr.put_vault("jack", {key = "new-key"})
            sr.put_vault("rose", {password = "new-pass"})
            ngx.say("not due yet: old-key: ", ci.who("old-key"),
                    ", old-pass: ", sr.basic("rose", "old-pass"))

            ngx.sleep(1.1)
            -- this lookup is served by the old value and starts the refresh
            ngx.say("due: old-key: ", ci.who("old-key"))
            ngx.sleep(0.5)
            ngx.say("refreshed: new-key: ", ci.who("new-key"), ", old-key: ", ci.who("old-key"),
                    ", new-pass: ", sr.basic("rose", "new-pass"),
                    ", old-pass: ", sr.basic("rose", "old-pass"))
        }
    }
--- response_body
old-key: jack/, old-pass: 200
not due yet: old-key: jack/, old-pass: 200
due: old-key: jack/
refreshed: new-key: jack/, old-key: 401, new-pass: 200, old-pass: 401
--- timeout: 10



=== TEST 4: vault unreachable during a refresh keeps the old value, a later one picks the new
--- config
    location /t {
        content_by_lua_block {
            local ci = require("lib.consumer_index")
            local sr = require("lib.secret_refresh")
            local vault = require("apisix.secret.vault")
            local get = vault.get
            local down = false
            vault.get = function(...)
                if down then
                    return nil, "connection refused"
                end
                return get(...)
            end

            ngx.say("new-key: ", ci.who("new-key"))
            down = true
            sr.put_vault("jack", {key = "newer-key"})
            ngx.sleep(1.1)
            ci.who("new-key")
            ngx.sleep(0.5)
            ngx.say("vault down: new-key: ", ci.who("new-key"), ", newer-key: ", ci.who("newer-key"))

            down = false
            ngx.sleep(1.1)
            ci.who("new-key")
            ngx.sleep(0.5)
            ngx.say("vault up: newer-key: ", ci.who("newer-key"), ", new-key: ", ci.who("new-key"))
        }
    }
--- response_body
new-key: jack/
vault down: new-key: jack/, newer-key: 401
vault up: newer-key: jack/, new-key: 401
--- error_log
failed to refresh secret reference in consumer auth credential, keeping the previous value: jack
--- timeout: 10



=== TEST 5: a refresh whose entry changed while it was fetched is discarded
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local ci = require("lib.consumer_index")
            local vault = require("apisix.secret.vault")
            local get = vault.get
            vault.get = function(...)
                if ngx.get_phase() == "timer" then
                    ngx.sleep(0.5)
                    return "stale-key"
                end
                return get(...)
            end

            ngx.say("newer-key: ", ci.who("newer-key"))
            ngx.sleep(1.1)
            -- starts the refresh, which fetches while jack changes
            ci.who("newer-key")
            ngx.sleep(0.1)
            local code, body = t("/apisix/admin/consumers", ngx.HTTP_PUT, [[{
                "username": "jack", "desc": "changed",
                "plugins": {"key-auth": {"key": "$secret://vault/refresh/jack/key"}}
            }]])
            if code >= 300 then
                ngx.say(body)
                return
            end
            ngx.sleep(0.6)
            ngx.say("stale-key: ", ci.who("stale-key"), ", newer-key: ", ci.who("newer-key"))
        }
    }
--- response_body
newer-key: jack/
stale-key: 401, newer-key: jack/
--- timeout: 10



=== TEST 6: a first resolution that failed is retried by the refresh, not by a miss
--- config
    location /t {
        content_by_lua_block {
            local ci = require("lib.consumer_index")
            local vault = require("apisix.secret.vault")
            local get = vault.get
            local down = true
            vault.get = function(...)
                if down then
                    return nil, "connection refused"
                end
                return get(...)
            end

            ngx.say("vault down: newer-key: ", ci.who("newer-key"))
            down = false
            ngx.say("vault up: newer-key: ", ci.who("newer-key"))
            ngx.sleep(1.1)
            -- this lookup starts the refresh
            ngx.say("due: newer-key: ", ci.who("newer-key"))
            ngx.sleep(0.5)
            ngx.say("refreshed: newer-key: ", ci.who("newer-key"))
        }
    }
--- response_body
vault down: newer-key: 401
vault up: newer-key: 401
due: newer-key: 401
refreshed: newer-key: jack/
--- error_log
failed to resolve secret reference in consumer auth credential, skipping consumer: jack
--- timeout: 10



=== TEST 7: clean up
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
            t("/apisix/admin/consumers/jack", ngx.HTTP_DELETE)
            t("/apisix/admin/consumers/rose", ngx.HTTP_DELETE)
            t("/apisix/admin/secrets/vault/refresh", ngx.HTTP_DELETE)
            ngx.say("done")
        }
    }
--- response_body
done
