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
            local function item(id, key)
                return {value = {id = id, plugins = {["key-auth"] = {key = key}}}}
            end
            local source = {
                values = {item("b", "same"), item("a", "same")},
                values_hash = {b = 1, a = 2},
                conf_version = 1,
            }
            local reads = 0
            function source:get(id)
                reads = reads + 1
                return self.values[self.values_hash[id]]
            end

            local index = require("apisix.consumer_index").new(source, 1)
            local function change(id, key)
                source.values[source.values_hash[id]] = item(id, key)
                source.conf_version = source.conf_version + 1
                index.changed(id)
            end
            local function lookup(key)
                return index.lookup("key-auth", key)
            end

            assert(table.concat(lookup("same"), ",") == "a,b")
            change("a", "transient")
            change("a", "new")
            assert(lookup("same")[1] == "b")
            assert(not lookup("transient"))
            assert(lookup("new")[1] == "a" and reads == 1)

            change("a", "again")
            change("b", "again")
            assert(table.concat(lookup("again"), ",") == "a,b" and reads == 1)
            change("a", "$ENV://INDEX_TEST")
            local _, count = lookup("again")
            assert(count == nil)
            change("a", "literal")
            assert(lookup("again")[1] == "b")

            source.values, source.values_hash = {}, {}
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
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]



=== TEST 3: a literal lookup resolves only the selected fields and caches by secret URI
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
  - username: bob
    plugins:
      basic-auth:
        username: second
        password: $env://INDEX_SECOND
      key-auth:
        key: literal
#END
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local find = require("apisix.consumer").find_consumer
            local fetch = core.env.fetch_by_uri
            local calls = {}
            core.env.fetch_by_uri = function (uri)
                calls[#calls + 1] = uri
                return "resolved"
            end

            assert(not find("basic-auth", "username", "unknown"))
            assert(#calls == 0)
            local first = find("basic-auth", "username", "first")
            assert(first.auth_conf.password == "resolved")
            first.auth_conf.password = "changed"
            assert(find("basic-auth", "username", "first").auth_conf.password == "resolved")
            assert(#calls == 1 and calls[1] == "$env://INDEX_FIRST")

            -- The lookup key itself is a reference for one key-auth entry.
            -- Only this plugin needs the existing full map.
            assert(find("key-auth", "key", "resolved").consumer_name == "alice")
            assert(find("key-auth", "key", "literal").consumer_name == "bob")
            assert(#calls == 2 and calls[2] == "$env://INDEX_KEY")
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
