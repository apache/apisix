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

run_tests;

__DATA__

=== TEST 1: sanity
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            ngx.say("uid: ", core.id.get())
        }
    }
--- request
GET /t
--- response_body_like eval
qr/uid: [0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/
--- error_log
not found apisix uid, generate a new one



=== TEST 2: auto-generate CSPRNG admin keys for empty admin entries and authenticate
--- yaml_config
deployment:
  role: traditional
  role_traditional:
    config_provider: etcd
  admin:
    admin_key:
      - name: admin-1
        key: ""
        role: admin
      - name: admin-2
        key: ""
        role: admin
      - name: admin-explicit
        key: "explicit-admin-secret-key"
        role: admin
      - name: viewer-empty
        key: ""
        role: viewer
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local profile = require("apisix.core.profile")
            local lyaml = require("lyaml")
            local t = require("lib.test_admin").test

            local function valid_csprng_hex(k)
                return type(k) == "string"
                    and #k == 32
                    and k:match("^[0-9a-f]+$") ~= nil
                    and k ~= string.rep("0", 32)
            end

            local mem_keys = core.config.local_conf().deployment.admin.admin_key
            local f = assert(io.open(profile:yaml_path("config"), "rb"))
            local disk_yaml = assert(f:read("*a"))
            f:close()
            local disk_conf = assert(lyaml.load(disk_yaml))
            local disk_keys = disk_conf.deployment.admin.admin_key

            ngx.say("key1 valid: ", valid_csprng_hex(mem_keys[1].key))
            ngx.say("key2 valid: ", valid_csprng_hex(mem_keys[2].key))
            ngx.say("keys distinct: ", mem_keys[1].key ~= mem_keys[2].key)
            ngx.say("explicit preserved: ", mem_keys[3].key == "explicit-admin-secret-key")
            ngx.say("viewer untouched: ", mem_keys[4].key == "")
            ngx.say("disk synced: ",
                disk_keys[1].key == mem_keys[1].key
                and disk_keys[2].key == mem_keys[2].key
                and disk_keys[3].key == "explicit-admin-secret-key"
                and disk_keys[4].key == "")

            local code1 = t("/apisix/admin/routes", ngx.HTTP_GET, nil, nil,
                            {["X-API-KEY"] = mem_keys[1].key})
            local code2 = t("/apisix/admin/routes", ngx.HTTP_GET, nil, nil,
                            {["X-API-KEY"] = mem_keys[2].key})
            local code3 = t("/apisix/admin/routes", ngx.HTTP_GET, nil, nil,
                            {["X-API-KEY"] = "explicit-admin-secret-key"})
            local code_empty = t("/apisix/admin/routes", ngx.HTTP_GET, nil, nil,
                                 {["X-API-KEY"] = ""})
            local code_wrong = t("/apisix/admin/routes", ngx.HTTP_GET, nil, nil,
                                 {["X-API-KEY"] = string.rep("0", 32)})

            ngx.say("auth key1: ", code1)
            ngx.say("auth key2: ", code2)
            ngx.say("auth explicit: ", code3)
            ngx.say("auth empty: ", code_empty)
            ngx.say("auth wrong: ", code_wrong)
        }
    }
--- request
GET /t
--- response_body
key1 valid: true
key2 valid: true
keys distinct: true
explicit preserved: true
viewer untouched: true
disk synced: true
auth key1: 200
auth key2: 200
auth explicit: 200
auth empty: 401
auth wrong: 401



=== TEST 3: control_plane role auto-generates CSPRNG admin key with private DRBG
--- yaml_config
deployment:
  role: control_plane
  role_control_plane:
    config_provider: etcd
  admin:
    admin_key:
      - name: cp-admin
        key: ""
        role: admin
--- extra_init_by_lua_start
    local real_rand = require("resty.openssl.rand")
    local resty_str = require("resty.string")
    local recorded = { calls = 0, orig = real_rand }
    package.loaded["test_csprng_spy"] = recorded
    package.loaded["resty.openssl.rand"] = {
        bytes = function(len, private, ...)
            if ngx.get_phase() ~= "init" then
                return real_rand.bytes(len, private, ...)
            end
            recorded.calls = recorded.calls + 1
            recorded.len = len
            recorded.private = private
            local out, err = real_rand.bytes(len, private, ...)
            if out then
                recorded.expected_hex = resty_str.to_hex(out)
            end
            return out, err
        end
    }
--- extra_init_by_lua
    package.loaded["resty.openssl.rand"] = package.loaded["test_csprng_spy"].orig
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local spy = package.loaded["test_csprng_spy"]
            local key = core.config.local_conf().deployment.admin.admin_key[1].key

            ngx.say("calls: ", spy.calls, ", len: ", spy.len, ", private: ", spy.private)
            ngx.say("hex32: ", #key == 32 and key:match("^[0-9a-f]+$") ~= nil)
            ngx.say("exact hex match: ", key == spy.expected_hex)
            local code = t("/apisix/admin/routes", ngx.HTTP_GET, nil, nil,
                           {["X-API-KEY"] = key})
            ngx.say("auth: ", code)
        }
    }
--- request
GET /t
--- response_body
calls: 1, len: 16, private: true
hex32: true
exact hex match: true
auth: 200



=== TEST 4: data_plane role skips admin key generation and does not rewrite config.yaml
--- yaml_config
apisix:
  enable_admin: false
deployment:
  role: data_plane
  role_data_plane:
    config_provider: yaml
  admin:
    admin_key:
      - name: admin
        key: ""
        role: admin
--- apisix_yaml
routes: []
#END
--- extra_init_by_lua_start
    local real_rand = require("resty.openssl.rand")
    local spy = { calls = 0, orig = real_rand }
    package.loaded["test_dp_spy"] = spy
    package.loaded["resty.openssl.rand"] = {
        bytes = function(len, private, ...)
            if ngx.get_phase() ~= "init" then
                return real_rand.bytes(len, private, ...)
            end
            spy.calls = spy.calls + 1
            return nil, "should not be called on data_plane"
        end
    }
--- extra_init_by_lua
    package.loaded["resty.openssl.rand"] = package.loaded["test_dp_spy"].orig
--- config
    location /t {
        content_by_lua_block {
            local profile = require("apisix.core.profile")
            local spy = package.loaded["test_dp_spy"]
            local f = assert(io.open(profile:yaml_path("config"), "rb"))
            local content = assert(f:read("*a"))
            f:close()

            ngx.say("rng calls: ", spy.calls)
            ngx.say("has trailing dots from lyaml.dump: ", content:find("\n%.%.%.") ~= nil)
        }
    }
--- request
GET /t
--- response_body
rng calls: 0
has trailing dots from lyaml.dump: false



=== TEST 5: init_by_lua fails closed without fallback when CSPRNG fails
--- yaml_config
deployment:
  role: traditional
  role_traditional:
    config_provider: etcd
  admin:
    admin_key:
      - name: admin
        key: ""
        role: admin
--- extra_init_by_lua_start
    package.loaded["resty.openssl.rand"] = {
        bytes = function(len, private)
            if len ~= 16 or private ~= true then
                return nil, "unexpected args"
            end
            return nil, "mock csprng failure"
        end
    }
--- must_die
--- error_log
failed to auto-generate admin key: failed to generate random bytes for admin key: mock csprng failure
--- no_error_log
no request found



=== TEST 6: multi-entry failure and short read leave memory and config.yaml unchanged
--- config
    location /t {
        content_by_lua_block {
            local profile = require("apisix.core.profile")
            local config_local = require("apisix.core.config_local")
            local conf_path = profile:yaml_path("config")

            local initial_yaml = table.concat({
                "deployment:",
                "  role: traditional",
                "  role_traditional:",
                "    config_provider: etcd",
                "  admin:",
                "    admin_key:",
                "      - name: admin-1",
                "        key: \"\"",
                "        role: admin",
                "      - name: admin-2",
                "        key: \"\"",
                "        role: admin",
                "",
            }, "\n")

            local function write_raw(path, data)
                local f = assert(io.open(path, "wb"))
                assert(f:write(data))
                assert(f:close())
            end

            local function read_raw(path)
                local f = assert(io.open(path, "rb"))
                local data = assert(f:read("*a"))
                f:close()
                return data
            end

            local orig_rand = package.loaded["resty.openssl.rand"]
            local orig_id = package.loaded["apisix.core.id"]

            local ok_run, run_err = pcall(function()
                -- Case A: 1st entry succeeds, 2nd entry fails -> atomic rollback, no disk write
                write_raw(conf_path, initial_yaml)
                config_local.clear_cache()
                local loaded = assert(config_local.local_conf(true))

                local calls = 0
                package.loaded["resty.openssl.rand"] = {
                    bytes = function(len, private)
                        calls = calls + 1
                        assert(len == 16 and private == true)
                        if calls == 1 then
                            return string.rep("\xab", 16)
                        end
                        return nil, "second draw failed"
                    end
                }
                package.loaded["apisix.core.id"] = nil
                local id_mod = require("apisix.core.id")

                local ok, err = pcall(id_mod.init)
                ngx.say("partial fail ok: ", ok)
                ngx.say("partial fail calls: ", calls)
                ngx.say("partial fail err matched: ",
                    tostring(err):find("second draw failed", 1, true) ~= nil)
                ngx.say("entry1 unchanged in memory: ",
                    loaded.deployment.admin.admin_key[1].key == "")
                ngx.say("entry2 unchanged in memory: ",
                    loaded.deployment.admin.admin_key[2].key == "")
                ngx.say("disk byte-identical after partial fail: ",
                    read_raw(conf_path) == initial_yaml)

                -- Case B: truncated byte buffer -> rejected fail-closed, no disk write
                package.loaded["resty.openssl.rand"] = {
                    bytes = function()
                        return "short8by"
                    end
                }
                package.loaded["apisix.core.id"] = nil
                id_mod = require("apisix.core.id")

                local ok2, err2 = pcall(id_mod.init)
                ngx.say("short read ok: ", ok2)
                ngx.say("short read err matched: ",
                    tostring(err2):find("unexpected output length", 1, true) ~= nil)
                ngx.say("disk byte-identical after short read: ",
                    read_raw(conf_path) == initial_yaml)
            end)

            package.loaded["resty.openssl.rand"] = orig_rand
            package.loaded["apisix.core.id"] = orig_id
            config_local.clear_cache()

            if not ok_run then
                error(run_err)
            end
        }
    }
--- request
GET /t
--- error_log
failed to auto-generate admin key: failed to generate random bytes for admin key: second draw failed
--- response_body
partial fail ok: false
partial fail calls: 2
partial fail err matched: true
entry1 unchanged in memory: true
entry2 unchanged in memory: true
disk byte-identical after partial fail: true
short read ok: false
short read err matched: true
disk byte-identical after short read: true



=== TEST 7: init_by_lua fails closed without ngx.exit(-1) when persisting config.yaml fails
--- yaml_config
deployment:
  role: traditional
  role_traditional:
    config_provider: etcd
  admin:
    admin_key:
      - name: admin
        key: ""
        role: admin
--- extra_init_by_lua_start
    local orig_open = io.open
    io.open = function(path, mode, ...)
        if mode == "w+" and type(path) == "string" and path:sub(-11) == "config.yaml" then
            io.open = orig_open
            return {
                write = function()
                    return nil, "No space left on device"
                end,
                close = function()
                    return true
                end,
            }
        end
        return orig_open(path, mode, ...)
    end
--- must_die
--- error_log
failed to write updated local configuration:
No space left on device
--- no_error_log
no request found
