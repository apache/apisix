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

=== TEST 1: coalesce changes by ID, rebuild on overflow or a replacement snapshot
--- config
    location /t {
        content_by_lua_block {
            local function item(id, key, revision)
                return {
                    value = {id = id, plugins = {["key-auth"] = {key = key}}},
                    modifiedIndex = revision,
                }
            end
            local source = {
                values = {item("b", "same", "10"), item("a", "same", "9")},
                conf_version = 1,
            }
            local slots = {b = 1, a = 2}
            local reads = 0
            function source:get(id)
                reads = reads + 1
                return self.values[slots[id]]
            end

            local consumer_index = require("apisix.consumer_index")
            local index = consumer_index.new(source, 1)
            local function change(id, key, revision)
                source.values[slots[id]] = item(id, key, revision)
                source.conf_version = source.conf_version + 1
                consumer_index.changed(index, id)
            end
            local function lookup(key)
                return consumer_index.lookup(index, "key-auth", key)
            end

            -- The newest revision wins even when it appears first in the snapshot.
            assert(table.concat(lookup("same"), ",") == "b,a")
            change("a", "same", 11)
            assert(table.concat(lookup("same"), ",") == "a,b")
            change("a", "other")
            assert(lookup("same")[1] == "b")

            -- Read only the final value for a repeated ID.
            local before = reads
            change("a", "transient")
            change("a", "new")
            assert(not lookup("other"))
            assert(not lookup("transient"))
            assert(lookup("new")[1] == "a" and reads == before + 1)

            -- Two distinct changes exceed the limit and rebuild from the snapshot.
            change("a", "first", 14)
            change("b", "again", 14)
            assert(lookup("first")[1] == "a" and reads == before + 1)

            -- A tie keeps both IDs without prescribing their order.
            change("a", "again", 14)
            local tied = table.concat(lookup("again"), ",")
            assert(tied == "a,b" or tied == "b,a")
            change("a", "again")
            assert(table.concat(lookup("again"), ",") == "b,a")
            change("b", "again")
            tied = table.concat(lookup("again"), ",")
            assert(tied == "a,b" or tied == "b,a")
            local env = require("apisix.core").env
            local fetch = env.fetch_by_uri
            env.fetch_by_uri = function () return "resolved" end
            change("a", "$ENV://INDEX_TEST")
            local mixed, count = lookup("again")
            assert(count == 2 and mixed[1] == "b")
            assert(lookup("resolved")[1] == "a")
            change("a", "literal")
            assert(not lookup("resolved"))
            assert(lookup("again")[1] == "b")
            env.fetch_by_uri = fetch

            source.values, slots = {}, {}
            local ids, remaining = lookup("again")
            assert(not ids and remaining == 0)
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]



=== TEST 2: watch key replacements, duplicate removal and parent changes before a hit
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local consumer = require("apisix.consumer")
            local source = core.config.fetch_created_obj("/consumers")
            local function write(id, value)
                local version = source.conf_version
                local path = "/consumers/" .. id
                if value then
                    assert(core.etcd.set(path, value))
                else
                    assert(core.etcd.delete(path))
                end
                for _ = 1, 100 do
                    if version ~= source.conf_version then
                        return
                    end
                    ngx.sleep(0.02)
                end
                error("consumer watch timed out")
            end

            local function find(key)
                return consumer.find_consumer("key-auth", "key", key)
            end
            local function plugins(key)
                return {["key-auth"] = {key = key}}
            end

            -- Write directly to exercise duplicate keys already present in etcd.
            local child = "alice/credentials/one"
            write("bob", {username = "bob", plugins = plugins("shared")})
            assert(find("shared").consumer_name == "bob")
            write(child, {id = "one", plugins = plugins("shared")})
            assert(find("shared").consumer_name == "bob")
            write("alice", {username = "alice"})
            assert(find("shared").credential_id == "one")
            write("alice", {username = "alice", labels = {custom_id = "updated"}})
            assert(find("shared").custom_id == "updated")
            write("alice", nil)
            assert(find("shared").consumer_name == "bob")
            write("alice", {username = "alice"})
            assert(find("shared").credential_id == "one")

            -- Updating the older entry in place makes it the newest candidate.
            write("bob", {username = "bob", plugins = plugins("shared"), desc = "newer"})
            assert(find("shared").consumer_name == "bob")
            -- Updating a parent must not promote its older credential.
            write("alice", {username = "alice", desc = "new parent metadata"})
            assert(find("shared").consumer_name == "bob")
            write(child, {id = "one", plugins = plugins("shared"), desc = "newest"})
            assert(find("shared").credential_id == "one")

            write(child, {id = "one", plugins = plugins("rotated")})
            assert(find("shared").consumer_name == "bob")
            local matched, conf = find("rotated")
            assert(matched.credential_id == "one" and conf.conf_version == source.conf_version)
            assert(conf.len == 2 and #conf.nodes == 2)
            write(child, nil)
            assert(not find("rotated"))
            write("bob", nil)
            assert(not find("shared"))
            write("alice", nil)

            -- A provider can yield long enough for the selected key to change.
            local function basic(username)
                return {username = "carol", plugins = {
                    ["basic-auth"] = {username = username, password = "$env://INDEX_YIELD"}
                }}
            end
            write("carol", basic("before"))
            local fetch = core.env.fetch_by_uri
            core.env.fetch_by_uri = function ()
                write("carol", basic("after"))
                return "resolved"
            end
            assert(not consumer.find_consumer("basic-auth", "username", "before"))
            core.env.fetch_by_uri = fetch
            assert(consumer.find_consumer("basic-auth", "username", "after"))
            write("carol", nil)

            local calls = 0
            core.env.fetch_by_uri = function ()
                calls = calls + 1
                return "shared"
            end
            local ref = "$env://INDEX_SHARED"
            write("alice", {username = "alice", plugins = plugins("shared")})
            assert(find("shared").consumer_name == "alice")
            write(child, {id = "one", plugins = plugins(ref)})
            assert(find("shared").credential_id == "one")
            write("bob", {username = "bob", plugins = plugins(ref)})
            assert(find("shared").consumer_name == "bob")
            assert(not find(ref))
            write("bob", nil)
            assert(find("shared").credential_id == "one")
            write(child, nil)
            assert(not find("shared").credential_id and calls == 1)

            -- Drop a late result if the entry changed while the provider yielded.
            write("bob", {username = "bob", plugins = plugins(ref)})
            core.env.fetch_by_uri = function ()
                write("bob", {username = "bob", plugins = plugins("replacement")})
                return "obsolete"
            end
            assert(not find("obsolete"))
            assert(find("replacement").consumer_name == "bob")

            -- Keep a completed read across an unrelated Consumer update.
            calls = 0
            core.env.fetch_by_uri = function ()
                calls = calls + 1
                write("alice", {username = "alice", plugins = plugins("updated")})
                return "current"
            end
            write("bob", {username = "bob", plugins = plugins(ref)})
            assert(find("current").consumer_name == "bob")
            assert(find("updated").consumer_name == "alice" and calls == 1)
            core.env.fetch_by_uri = fetch
            write("bob", nil)
            write("alice", nil)
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]



=== TEST 3: resolve lookup keys per plugin and other fields only for matching IDs
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: yaml
--- apisix_yaml
consumers:
  - username: alice
    plugins:
      basic-auth:
        username: first
        password: $env://INDEX_FIRST
      key-auth:
        key: $env://INDEX_KEY
      hmac-auth:
        key_id: $env://INDEX_HMAC
        secret_key: $env://INDEX_HMAC_SECRET
      jwt-auth:
        key: $env://INDEX_JWT
        secret: jwt-test
  - username: bob
    plugins:
      basic-auth:
        username: second
        password: $env://INDEX_SECOND
      key-auth:
        key: literal
  - username: carol
    plugins:
      basic-auth:
        username: $env://INDEX_USER
        password: $env://INDEX_PASSWORD
#END
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local consumer = require("apisix.consumer")
            local find = consumer.find_consumer
            local fetch = core.env.fetch_by_uri
            local calls = {}
            core.env.fetch_by_uri = function (uri)
                calls[#calls + 1] = uri
                return "resolved"
            end

            local plugin = consumer.plugin
            consumer.plugin = function () error("unexpected full map") end
            assert(not find("basic-auth", "username", "unknown"))
            assert(#calls == 1 and calls[1] == "$env://INDEX_USER")
            local first = find("basic-auth", "username", "first")
            assert(first.auth_conf.password == "resolved")
            first.auth_conf.password = "changed"
            assert(find("basic-auth", "username", "first").auth_conf.password == "resolved")
            assert(#calls == 2 and calls[2] == "$env://INDEX_FIRST")
            local user = find("basic-auth", "username", "resolved")
            assert(user.consumer_name == "carol" and user.auth_conf.username == "resolved")
            assert(#calls == 3 and calls[3] == "$env://INDEX_PASSWORD")

            assert(find("key-auth", "key", "literal").consumer_name == "bob")
            local matched = find("key-auth", "key", "resolved")
            matched.auth_conf.key = "changed"
            assert(find("key-auth", "key", "resolved").auth_conf.key == "resolved")
            assert(#calls == 4 and calls[4] == "$env://INDEX_KEY")
            assert(not find("hmac-auth", "key_id", "unknown"))
            assert(#calls == 5 and calls[5] == "$env://INDEX_HMAC")
            assert(find("hmac-auth", "key_id", "resolved").auth_conf.key_id == "resolved")
            assert(#calls == 6 and calls[6] == "$env://INDEX_HMAC_SECRET")
            assert(find("jwt-auth", "key", "resolved").auth_conf.key == "resolved")
            assert(#calls == 7 and calls[7] == "$env://INDEX_JWT")
            consumer.plugin = plugin
            core.env.fetch_by_uri = fetch
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]



=== TEST 4: recheck the selected ID if its lookup key rotates during a password read
--- yaml_config
apisix:
  lru:
    secret:
      ttl: 1
deployment:
  role: data_plane
  role_data_plane:
    config_provider: yaml
--- apisix_yaml
consumers:
  - username: alice
    plugins:
      basic-auth:
        username: $env://INDEX_LOGIN
        password: $env://INDEX_PASSWORD
#END
--- config
    location /t {
        content_by_lua_block {
            local env = require("apisix.core").env
            local consumer = require("apisix.consumer")
            local function find(key)
                return consumer.find_consumer("basic-auth", "username", key)
            end
            local fetch, login = env.fetch_by_uri, "old"
            env.fetch_by_uri = function (uri)
                if uri == "$env://INDEX_LOGIN" then
                    return login
                end
                ngx.sleep(1.1)
                login = "new"
                -- Another lookup refreshes the index while the first is suspended.
                assert(not find("unknown"))
                return "resolved"
            end
            assert(not find("old"))
            assert(find("new").auth_conf.password == "resolved")
            env.fetch_by_uri = fetch
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
