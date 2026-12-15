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

repeat_each(2);
no_long_string();
no_root_location();
log_level("info");

run_tests;

__DATA__

=== TEST 1: sanity
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local schema = {
                type = "object",
                properties = {
                    i = {type = "number", minimum = 0},
                    s = {type = "string"},
                    t = {type = "array", minItems = 1},
                }
            }

            for i = 1, 10 do
                local ok, err = core.schema.check(schema,
                                    {i = i, s = "s" .. i, t = {i}})
                assert(ok)
                assert(err == nil)
            end

            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 2: same schema in different timer
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local schema = {
                type = "object",
                properties = {
                    i = {type = "number", minimum = 0},
                    s = {type = "string"},
                    t = {type = "array", minItems = 1},
                }
            }

            local count = 0
            local function test()
                for i = 1, 10 do
                    local ok, err = core.schema.check(schema,
                                        {i = i, s = "s" .. i, t = {i}})
                    assert(ok)
                    assert(err == nil)
                    count = count + 1
                end
            end

            ngx.timer.at(0, test)
            ngx.timer.at(0, test)
            ngx.timer.at(0, test)

            ngx.sleep(1)
            ngx.say("passed: ", count)
        }
    }
--- request
GET /t
--- response_body
passed: 30



=== TEST 3: collectgarbage
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local schema = {
                type = "object",
                properties = {
                    i = {type = "number", minimum = 0},
                    s = {type = "string"},
                    t = {type = "array", minItems = 1},
                }
            }

            for i = 1, 1000 do
                collectgarbage()
                local ok, err = core.schema.check(schema,
                                    {i = i, s = "s" .. i, t = {i}})
                assert(ok)
                assert(err == nil)
            end

            ngx.say("passed")
        }
    }
--- timeout: 15
--- request
GET /t
--- response_body
passed



=== TEST 4: invalid schema
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local schema = {
                type = "invalid type"
            }

            local ok, err = core.schema.check(schema, 11)
            ngx.say("ok: ", ok, " err: ", err)
        }
    }
--- request
GET /t
--- response_body eval
qr/ok: false err: .* invalid JSON type: invalid type/



=== TEST 5: check_data applies every constraint to secret reference strings
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            ngx.say("apisix-jsonschema: ", require("apisix.native.jsonschema").active())
            local schema = {
                type = "object",
                properties = {
                    id = {type = "string", pattern = "^[0-9]+$", maxLength = 5},
                    role = {enum = {"user"}},
                },
            }

            for _, data in ipairs({
                {id = "$env://abcdefgh"},
                {id = "$secret://vault/1/x"},
                {role = "$ENV://admin"},
            }) do
                local ok = core.schema.check(schema, data)
                local data_ok, err = core.schema.check_data(schema, data)
                ngx.say("check: ", ok, ", check_data: ", data_ok, " ", err)
            end

            ngx.say("valid: ", core.schema.check_data(schema, {id = "123", role = "user"}))
        }
    }
--- request
GET /t
--- response_body
apisix-jsonschema: true
check: true, check_data: false property "id" validation failed: string too long, expected at most 5, got 15
check: true, check_data: false property "id" validation failed: string too long, expected at most 5, got 19
check: true, check_data: false property "role" validation failed: matches none of the enum values
valid: true



=== TEST 6: check_data applies every constraint to secret reference strings, with jsonschema
--- yaml_config
apisix:
    node_listen: 1984
    enable_rust_module: false
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            ngx.say("apisix-jsonschema: ", require("apisix.native.jsonschema").active())
            local schema = {
                type = "object",
                properties = {
                    id = {type = "string", pattern = "^[0-9]+$", maxLength = 5},
                    role = {enum = {"user"}},
                },
            }

            for _, data in ipairs({
                {id = "$env://abcdefgh"},
                {id = "$secret://vault/1/x"},
                {role = "$ENV://admin"},
            }) do
                local ok = core.schema.check(schema, data)
                local data_ok, err = core.schema.check_data(schema, data)
                ngx.say("check: ", ok, ", check_data: ", data_ok, " ", err)
            end

            ngx.say("valid: ", core.schema.check_data(schema, {id = "123", role = "user"}))
        }
    }
--- request
GET /t
--- response_body
apisix-jsonschema: false
check: true, check_data: false property "id" validation failed: string too long, expected at most 5, got 15
check: true, check_data: false property "id" validation failed: string too long, expected at most 5, got 19
check: true, check_data: false property "role" validation failed: matches none of the enum values
valid: true
