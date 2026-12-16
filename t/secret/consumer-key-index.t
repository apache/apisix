# Licensed to the Apache Software Foundation (ASF) under one
# or more contributor license agreements.  See the NOTICE file
# distributed with this work for additional information
# regarding copyright ownership.  The ASF licenses this file
# to you under the Apache License, Version 2.0 (the
# "License"); you may not use this file except in compliance
# with the License.  You may obtain a copy of the License at
#
#   http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing,
# software distributed under the License is distributed on an
# "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
# KIND, either express or implied.  See the License for the
# specific language governing permissions and limitations
# under the License.

use t::APISIX 'no_plan';

repeat_each(1);
no_long_string();
no_root_location();
run_tests;

__DATA__

=== TEST 1: refresh shared lookup keys on rotation, failed reads and manager changes
--- yaml_config
apisix:
  lru:
    secret:
      ttl: 1
      neg_ttl: 1
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local consumer = require("apisix.consumer")
            local vault = require("apisix.secret.vault")
            local http = require("resty.http")
            local url = "http://127.0.0.1:8200"
            local prefix = "kv/apisix/consumer-key-index"
            local ref = "$secret://vault/index/user/key"
            local function put(data)
                local res = assert(http.new():request_uri(url .. "/v1/" .. prefix .. "/user", {
                    method = "POST",
                    headers = {["X-Vault-Token"] = "root"},
                    body = core.json.encode(data)
                }))
                assert(res.status == 204)
            end
            local function update(resource, id, conf)
                local source = core.config.fetch_created_obj(resource)
                local version = source.conf_version
                local path = resource .. "/" .. id
                if conf then
                    assert(core.etcd.set(path, conf))
                else
                    assert(core.etcd.delete(path))
                end
                for _ = 1, 100 do
                    if source.conf_version ~= version then
                        return
                    end
                    ngx.sleep(0.02)
                end
                error("watch timed out for " .. resource)
            end
            local function find(key)
                return consumer.find_consumer("key-auth", "key", key)
            end

            put({key = "first"})
            local manager = {id = "vault/index", uri = url, prefix = prefix, token = "root"}
            update("/secrets", "vault/index", manager)
            update("/consumers", "alice", {username = "alice", plugins = {
                ["key-auth"] = {key = ref}
            }})
            update("/consumers", "bob", {username = "bob", plugins = {
                ["key-auth"] = {key = "literal"}
            }})

            -- Count real provider calls, including concurrent cold lookups.
            local get, calls = vault.get, 0
            vault.get = function (...)
                calls = calls + 1
                ngx.sleep(0.01)
                return get(...)
            end
            local thread = ngx.thread.spawn(find, "first")
            assert(find("literal").consumer_name == "bob")
            local ok, first = ngx.thread.wait(thread)
            assert(ok and first.auth_conf.key == "first")
            assert(not find(ref) and not find("unknown") and calls == 1)

            -- No Consumer or Secret configuration event accompanies a Vault write.
            put({key = "second"})
            assert(find("first") and not find("second") and calls == 1)
            ngx.sleep(1.1)
            assert(not find("first"))
            assert(find("second").consumer_name == "alice" and calls == 2)

            put({other = "missing"})
            ngx.sleep(1.1)
            assert(not find("second") and not find(ref))
            assert(find("literal").consumer_name == "bob" and calls == 3)
            put({key = "third"})
            assert(not find("third") and calls == 3)
            ngx.sleep(1.1)
            assert(find("third").auth_conf.key == "third" and calls == 4)

            update("/secrets", "vault/index", nil)
            assert(not find("third") and not find(ref))
            update("/secrets", "vault/index", manager)
            assert(find("third") and calls == 5)
            vault.get = get
            update("/consumers", "alice", nil)
            update("/consumers", "bob", nil)
            update("/secrets", "vault/index", nil)
            ngx.say("passed")
        }
    }
--- request
GET /t
--- timeout: 20
--- response_body
passed
--- error_log
failed to resolve secret reference: $secret://vault/index/user/key, field: key
--- no_error_log
[crit]
