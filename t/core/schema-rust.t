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
# apisix.enable_rust_module is true by default: ngx_http_apisix_rs_module is
# loaded, and apisix-jsonschema validates JSON Schema, through
# apisix.native.jsonschema. TEST 1 to 3 run the Lua tests of jsonschema
# 0.9.13 (t/default.lua, t/200more_variables.lua and
# spec/extra/function.lua) on it; the others test what Lua passes to it and
# gets back.
use t::APISIX 'no_plan';

repeat_each(1);
no_long_string();
no_root_location();
no_shuffle();
log_level("info");

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request && !$block->stream_request) {
        $block->set_value("request", "GET /t");
    }
    if (!$block->no_error_log && !$block->error_log) {
        $block->set_value("no_error_log", "[error]");
    }
});

run_tests;

__DATA__

=== TEST 1: the cases of t/default.lua of jsonschema 0.9.13
--- config
    location /t {
        content_by_lua_block {
            local ffi = require("ffi")
            local jsonschema = require("apisix.native.jsonschema")
            assert(jsonschema.active())

            -- table value as default
            local rule = {
                type = "object",
                properties = {
                    rule = {type = "array", default = {1, 2, 3}},
                    base = {type = "string", default = "xxxxxxxx"},
                },
            }
            local validator = jsonschema.generate_validator(rule)
            assert(rule.id == nil, "fail: schema is polluted")
            local conf = {}
            assert(validator(conf))
            assert(#conf.rule == 3 and conf.base == "xxxxxxxx", "fail: missing default value")

            rule = {
                type = "object",
                properties = {username = {type = "string"}, passwd = {type = "string"}},
                oneOf = {{required = {"username", "passwd"}}, {required = {}}},
            }
            validator = jsonschema.generate_validator(rule)
            assert(validator({passwd = "passwd", username = "name"}))
            assert(validator({}))
            assert(not validator({passwd = "passwd"}))
            ngx.say("passed: table value as default value")

            -- uniqueItems in linear time
            validator = jsonschema.generate_validator({type = "array", uniqueItems = true})
            local data = {}
            for i = 1, 1000 * 500 do
                data[i] = i
            end
            ngx.update_time()
            local start = ngx.now()
            assert(validator(data))
            ngx.update_time()
            assert(ngx.now() - start < 0.1, "fail: check uniqueItems array take more than 0.1s")
            ngx.say("passed: check uniqueItems array")

            for i = 1, 99 do
                data[i] = {a = i}
            end
            ngx.update_time()
            start = ngx.now()
            assert(validator(data))
            ngx.update_time()
            assert(ngx.now() - start < 0.1,
                   "fail: check uniqueItems array with few table items take more than 0.1s")
            ngx.say("passed: check uniqueItems array with few table items")

            -- the id of the schema is kept
            rule = {id = "root:/", type = "object", properties = {base = {type = "string"}}}
            jsonschema.generate_validator(rule)
            assert(rule.id == "root:/", "fail: schema id is removed")

            -- false as a default
            validator = jsonschema.generate_validator({
                type = "object",
                properties = {foo = {type = "boolean", default = false}},
            })
            local t = {}
            assert(validator(t))
            assert(t.foo == false, "fail: inject default false value")

            -- int64
            validator = jsonschema.generate_validator({
                type = "object",
                properties = {foo = "integer", bar = {type = "integer"}},
            })
            assert(validator({foo = 1ULL, bar = 1ULL}), "fail: failed to check uint64")
            assert(validator({foo = -2LL, bar = -2LL}), "fail: failed to check int64")
            ffi.cdef[[union bar { int i; };]]
            assert(validator({foo = ffi.new("union bar", {})}) ~= nil)
            assert(not validator({bar = ffi.new("union bar", {})}))
            ngx.say("passed: pass check int64")

            -- string lengths
            local cases = {
                {"abcd", 4}, {"☺☻☹", 3}, {"1,2,3,4", 7}, {"\xff", 1}, {"\xc2\x80", 1},
                {"\xe0\x00", 2}, {"\xe2\x80a", 3}, {"\xed\x80\x80", 1}, {"\xf0\x80", 2},
                {"\xf4\x80", 2},
            }
            for i, case in ipairs(cases) do
                validator = jsonschema.generate_validator({minLength = case[2], maxLength = case[2]})
                local ok, err = validator(case[1])
                assert(ok, string.format("fail: validate case %d, err: %s", i, err))
            end
            ngx.say("passed: check string len")

            -- a pattern with `%`
            validator = jsonschema.generate_validator({
                type = "object",
                properties = {foo = {pattern = [[^http(s)?:\/\/[a-zA-Z0-9-_.:\@%]+$]]}},
            })
            assert(validator({foo = "http://#baidu.com"}) ~= nil)
            ngx.say("passed: pass check pattern with `%`")

            -- a string keyword on an array
            validator = jsonschema.generate_validator({
                type = "array", maxLength = 10, items = {type = "string"},
            })
            local pcall_ok, valid, val_err = pcall(validator, {"a", "b", "c"})
            assert(pcall_ok and valid, tostring(val_err))
            ngx.say("passed: recursive datatype is not shared across calls")
        }
    }
--- response_body
passed: table value as default value
passed: check uniqueItems array
passed: check uniqueItems array with few table items
passed: pass check int64
passed: check string len
passed: pass check pattern with `%`
passed: recursive datatype is not shared across calls



=== TEST 2: secret references, as core.schema skips them
The skip_validation cases of t/default.lua, with the hook of APISIX,
secret.is_secret_ref(): a string field, or a field without a type, that
holds `$secret://` or `$env://` in any case, is not checked.
--- config
    location /t {
        content_by_lua_block {
            local jsonschema = require("apisix.native.jsonschema")
            local opts = {secret_refs = true}

            local validator = jsonschema.generate_validator({
                type = "object",
                properties = {
                    host = {type = "string", pattern = "^[a-z]+%.com$"},
                    scheme = {type = "string", enum = {"http", "https"}},
                    port = {type = "integer", minimum = 1, maximum = 65535, default = 6379},
                    enabled = {type = "boolean"},
                    any = {enum = {"a"}},
                    upstream = {
                        type = "object",
                        properties = {host = {type = "string"}, port = {type = "integer"}},
                        required = {"host"},
                    },
                    tags = {type = "array", items = {type = "string", minLength = 3}},
                },
            }, opts)
            local conf = {host = "$secret://vault/host", scheme = "$ENV://SCHEME",
                          any = "$eNv://ANY", tags = {"abc", "$secret://vault/tag"},
                          upstream = {host = "$secret://vault/host"}}
            assert(validator(conf))
            assert(conf.port == 6379, "fail: default value should still be set")
            for _, bad in ipairs({
                {port = "$secret://vault/port"},
                {enabled = "$secret://vault/flag"},
                {upstream = "$secret://vault/upstream"},
                {scheme = "ftp"},
                {host = "$SECRET://vault/host"},
            }) do
                local ok, err = validator(bad)
                ngx.say(ok, " ", err)
            end

            validator = jsonschema.generate_validator({
                type = "object",
                properties = {port = {type = "integer"}},
            })
            ngx.say(validator({port = "$secret://vault/port"}))
        }
    }
--- response_body
false property "port" validation failed: wrong type: expected integer, got string
false property "enabled" validation failed: wrong type: expected boolean, got string
false property "upstream" validation failed: wrong type: expected object, got string
false property "scheme" validation failed: matches none of the enum values
false property "host" validation failed: failed to match pattern "^[a-z]+%.com$" with "$SECRET://vault/host"
falseproperty "port" validation failed: wrong type: expected integer, got string



=== TEST 3: the cases of t/200more_variables.lua and spec/extra/function.lua
--- config
    location /t {
        content_by_lua_block {
            local jsonschema = require("apisix.native.jsonschema")

            local rule = {type = "object", properties = {}}
            for i = 1, 256 do
                rule.properties["key" .. i] = {type = "string"}
            end
            local ok, err = pcall(jsonschema.generate_validator, rule)
            assert(ok, err)
            ngx.say("passed: check 200 more variables")

            local validator = jsonschema.generate_validator({type = "function"})
            ngx.say(validator(function () end), " ", validator(print), " ", (validator({})))
        }
    }
--- response_body
passed: check 200 more variables
true true false



=== TEST 4: defaults are inserted into the tables of the value
--- config
    location /t {
        content_by_lua_block {
            local cjson = require("cjson.safe")
            local jsonschema = require("apisix.native.jsonschema")
            local validator = jsonschema.generate_validator({
                type = "object",
                properties = {
                    nested = {
                        type = "object",
                        properties = {
                            list = {type = "array", default = {}},
                            ratio = {type = "number", default = 1 / 3},
                            map = {type = "object", default = {a = {b = {1, 2}}}},
                        },
                    },
                    name = {type = "string", default = "local"},
                    count = {type = "integer", minimum = 1, default = 1},
                },
            })
            local mt = {__index = {parent = "kept"}}
            local nested = setmetatable({}, mt)
            local conf = {nested = nested}
            assert(validator(conf))
            -- the same tables, with their metatables
            assert(conf.nested == nested and getmetatable(nested) == mt)
            assert(conf.name == "local" and conf.count == 1)
            -- as jsonschema writes them into its code: 14 significant digits
            assert(nested.ratio == 0.33333333333333)
            assert(type(nested.list) == "table" and next(nested.list) == nil)
            assert(nested.map.a.b[2] == 2)

            -- each default is a new copy
            nested.map.a.b[1] = "changed"
            local second = {nested = {}}
            assert(validator(second))
            assert(second.nested.map.a.b[1] == 1)
            assert(second.nested.map ~= nested.map)

            -- as jsonschema does, defaults met before a failure stay: items
            -- are checked in order, unlike properties
            local items = jsonschema.generate_validator({
                type = "array",
                items = {
                    type = "object",
                    properties = {
                        list = {type = "array", default = {}},
                        count = {type = "integer", minimum = 1},
                    },
                },
            })
            local bad = {{}, {count = 0}}
            local ok, err = items(bad)
            ngx.say(ok, " ", err)
            ngx.say(cjson.encode(bad[1].list))
        }
    }
--- response_body
false failed to validate item 2: property "count" validation failed: expected 0 to be at least 1
{}



=== TEST 5: Lua values
--- config
    location /t {
        content_by_lua_block {
            local cjson = require("cjson.safe")
            local jsonschema = require("apisix.native.jsonschema")
            local function check(schema, value)
                local ok, err = jsonschema.generate_validator(schema)(value)
                ngx.say(ok, " ", err)
            end

            -- an empty table is an object and an array, whatever its
            -- metatable; cjson.empty_array is a light userdata
            check({type = "object"}, setmetatable({}, cjson.array_mt))
            check({type = "array"}, {})
            check({type = "array"}, cjson.empty_array)
            check({type = "null"}, ngx.null)
            check({type = "null"}, nil)
            -- a table with other keys than its sequence is an object
            check({type = "object", additionalProperties = false}, {"a", k = "v"})
            check({type = "array", items = {type = "string"}}, {"a", "b", 3})
            -- a table with a hole whose length is the number of its keys is
            -- an array, and its items end at the hole
            local holes = require("table.new")(3, 1)
            holes[1], holes[3], holes.x = 1, 3, 1
            check({type = "array", items = {type = "number"}}, holes)
            check({type = "object"}, holes)
            check({properties = {x = {type = "string"}}}, holes)
            -- a value that contains itself
            local cyclic = {name = "x"}
            cyclic.self = cyclic
            check({properties = {self = {properties = {name = {type = "string"}}}}}, cyclic)
            -- values nested too deeply
            local deep = {}
            local t = deep
            for _ = 1, 1001 do
                t.next = {}
                t = t.next
            end
            check({type = "object"}, deep)
            check({type = "string"}, "\0\255")
            check({type = "integer"}, 0 / 0)
        }
    }
--- response_body
true nil
true nil
false wrong type: expected array, got userdata
true nil
false wrong type: expected null, got nil
false additional properties forbidden, found 1
false failed to validate item 3: wrong type: expected string, got number
true nil
false wrong type: expected object, got table
true nil
true nil
false the value is nested too deeply
true nil
false wrong type: expected integer, got number



=== TEST 6: schemas that do not compile
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local jsonschema = require("apisix.native.jsonschema")
            for _, schema in ipairs({
                {type = "invalid type"},
                {pattern = "^(?!tag=)"},
                {pattern = "("},
                {properties = {a = {["$ref"] = "#/definitions/missing"}}},
                {enum = {}},
            }) do
                local ok, err = pcall(jsonschema.generate_validator, schema)
                ngx.say(ok, " ", err)
            end
            ngx.say(core.schema.check({type = "invalid type"}, 1))
            ngx.say(core.schema.valid({type = {"string", 1}}))
        }
    }
--- response_body
false invalid schema: invalid JSON type: invalid type
false invalid schema: unsupported regex '^(?!tag=)': lookahead assertions
false invalid schema: invalid regex '(': missing )
false invalid schema: reference not found: root:#/definitions/missing (at "definitions")
false invalid schema: enum has no value
falseinvalid schema: invalid JSON type: invalid type
nilinvalid schema: invalid JSON type: 1



=== TEST 7: compiled schemas outlive garbage collection, and are freed
--- config
    location /t {
        content_by_lua_block {
            local jsonschema = require("apisix.native.jsonschema")
            local kept = jsonschema.generate_validator({
                type = "object",
                properties = {a = {type = "integer", default = 1}},
            })
            for i = 1, 2000 do
                jsonschema.generate_validator({minimum = i})
                if i % 500 == 0 then
                    collectgarbage()
                end
            end
            collectgarbage()
            local conf = {}
            ngx.say(kept(conf), " ", conf.a)
        }
    }
--- response_body
true 1



=== TEST 8: the stream subsystem validates with apisix-jsonschema too
--- stream_enable
--- stream_server_config
    content_by_lua_block {
        local sock = ngx.req.socket()
        sock:receive()
        local core = require("apisix.core")
        local jsonschema = require("apisix.native.jsonschema")
        local ok, err = core.schema.check({type = "object", properties = {
            port = {type = "integer", minimum = 1},
        }}, {port = 0})
        ngx.say(jsonschema.active(), " ", ok, " ", err)
    }
--- stream_request
x
--- stream_response
true false property "port" validation failed: expected 0 to be at least 1



=== TEST 9: with apisix.enable_rust_module false, jsonschema validates
--- yaml_config
apisix:
    node_listen: 1984
    enable_rust_module: false
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local jsonschema = require("apisix.native.jsonschema")
            ngx.say(jsonschema.active())
            ngx.say(core.schema.check({properties = {
                port = {type = "integer", minimum = 1},
            }}, {port = 0}))
            -- jsonschema accepts a pattern with a lookahead
            ngx.say(core.schema.check({pattern = "^(?!tag=)"}, "tag=a"))
        }
    }
--- response_body
false
falseproperty "port" validation failed: expected 0 to be at least 1
falsefailed to match pattern "^(?!tag=)" with "tag=a"



=== TEST 10: the Admin API rejects a user schema with a pattern that apisix-jsonschema does not support
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "request-validation": {
                            "body_schema": {
                                "type": "object",
                                "properties": {
                                    "name": {"type": "string", "pattern": "^(?!admin)"}
                                }
                            }
                        }
                    },
                    "upstream": {
                        "nodes": {"127.0.0.1:1980": 1},
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )
            ngx.status = code
            ngx.print(body)
        }
    }
--- error_code: 400
--- response_body
{"error_msg":"failed to check the configuration of plugin request-validation err: invalid schema: unsupported regex '^(?!admin)': lookahead assertions"}



=== TEST 11: items after a table of any size
--- config
    location /t {
        content_by_lua_block {
            local jsonschema = require("apisix.native.jsonschema")
            local validator = jsonschema.generate_validator({
                type = "array",
                items = {{type = "object"}},
                additionalItems = {type = "number"},
            })
            -- the table takes most of the array of nodes, or more, and the
            -- numbers after it the rest
            local failed = 0
            for size = 100, 700 do
                local t = {}
                for i = 1, size do
                    t["k" .. i] = i
                end
                if not validator({t, 1, 2, 3, 4, 5, 6, 7, 8}) then
                    failed = failed + 1
                end
            end
            ngx.say("failed: ", failed)
            local t = {}
            for i = 1, 300 do
                t["k" .. i] = i
            end
            ngx.say(validator({t, 1, 2, "x"}))
        }
    }
--- response_body
failed: 0
falsefailed to validate additional item 4: wrong type: expected number, got string



=== TEST 12: request headers, whose properties jsonschema reads with __index
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local headers = ngx.req.get_headers()
            -- "User-Agent" is found under "user-agent", and X_Token under
            -- "x-token"
            ngx.say(core.schema.check({type = "object", required = {"User-Agent", "Host"}},
                                      headers))
            ngx.say(core.schema.check({type = "object", properties = {
                X_Token = {type = "string", pattern = "^[a-f0-9]{32}$"},
            }}, headers))
            ngx.say(core.schema.check({type = "object", required = {"X-Missing"}}, headers))
            -- a schema with such a table is invalid
            local base = {type = "string"}
            ngx.say(core.schema.check({properties = {
                a = setmetatable({}, {__index = base}),
            }}, {a = 1}))
        }
    }
--- more_headers
User-Agent: test
X-Token: not-a-token
--- response_body
true
falseproperty "X_Token" validation failed: failed to match pattern "^[a-f0-9]{32}$" with "not-a-token"
falseproperty "X-Missing" is required
falseinvalid schema: a table of the schema has an __index metamethod



=== TEST 13: set a route whose header_schema names headers as the documentation does
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "request-validation": {
                            "header_schema": {
                                "type": "object",
                                "required": ["User-Agent", "Host"],
                                "properties": {
                                    "X-Token": {"type": "string", "pattern": "^[a-f0-9]{8}$"}
                                }
                            }
                        }
                    },
                    "upstream": {
                        "nodes": {"127.0.0.1:1980": 1},
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 14: the request has the required headers
--- request
GET /hello
--- more_headers
User-Agent: test
X-Token: 0123abcd
--- response_body
hello world



=== TEST 15: a header that is not required is checked
--- request
GET /hello
--- more_headers
User-Agent: test
X-Token: not-a-token
--- error_code: 400
--- response_body_like: failed to match pattern
--- error_log
req schema validation failed



=== TEST 16: set routes whose oas-validator specs have a lookahead and another pattern
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local core = require("apisix.core")
            local function spec(path, name, pattern)
                return core.json.encode({
                    openapi = "3.0.0",
                    info = {title = "t", version = "1"},
                    paths = {[path] = {get = {
                        parameters = {{name = name, ["in"] = "query", required = true,
                                       schema = {type = "string", pattern = pattern}}},
                        responses = {["200"] = {description = "ok"}},
                    }}},
                })
            end
            for id, route in ipairs({
                {uri = "/hello", spec = spec("/hello", "name", "^(?!admin)")},
                {uri = "/hello1", spec = spec("/hello1", "id", "^[a-z]+$")},
            }) do
                local code, body = t('/apisix/admin/routes/' .. id, ngx.HTTP_PUT, {
                    plugins = {["oas-validator"] = {spec = route.spec, verbose_errors = true}},
                    upstream = {nodes = {["127.0.0.1:1980"] = 1}, type = "roundrobin"},
                    uri = route.uri,
                })
                if code >= 300 then
                    ngx.status = code
                end
                ngx.say(body)
            end
        }
    }
--- response_body
passed
passed



=== TEST 17: a schema of the spec that only jsonschema compiles fails the requests
--- request
GET /hello?name=bob
--- error_code: 400
--- response_body_like: unsupported regex '\^\(\?!admin\)': lookahead assertions
--- error_log
error occurred while validating request



=== TEST 18: apisix-jsonschema checks the parameters of the spec
--- request
GET /hello1?id=Bob1
--- error_code: 400
--- response_body_like: failed to match pattern \\"\^\[a-z\]\+\$\\" with \\"Bob1\\"
--- error_log
error occurred while validating request



=== TEST 19: a request that matches the spec
--- request
GET /hello1?id=bob
--- response_body
hello1 world



=== TEST 20: numeric keywords and $ref follow JSON Schema
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local jsonschema = require("apisix.native.jsonschema")
            -- 0.1 + 0.2 is above 0.3: values are compared with the numbers of
            -- the schema exactly, not with 14 significant digits of them
            ngx.say(core.schema.check({maximum = 0.3}, 0.1 + 0.2))
            ngx.say(core.schema.check({enum = {0.1 + 0.2}}, 0.3))
            -- 0.3 is a multiple of 0.1, as decimal numbers
            ngx.say(core.schema.check({multipleOf = 0.1}, 0.3))
            ngx.say(core.schema.check({multipleOf = 0.1}, 0.35))
            for _, schema in ipairs({
                {minimum = "5"},
                {minLength = 2.5},
                {multipleOf = 0},
                {["$ref"] = "#/definitions/list/01", definitions = {list = {{}}}},
            }) do
                local ok, err = pcall(jsonschema.generate_validator, schema)
                ngx.say(ok, " ", err)
            end
            local schema = {
                ["$id"] = "http://example.com/root.json",
                definitions = {
                    list = {{type = "integer"}, {type = "string"}},
                    ["a/b"] = {type = "boolean"},
                    port = {["$id"] = "port.json", type = "integer", maximum = 65535},
                },
                properties = {
                    item = {["$ref"] = "#/definitions/list/1"},
                    flag = {["$ref"] = "#/definitions/a~1b"},
                    port = {["$ref"] = "port.json"},
                },
            }
            ngx.say(core.schema.check(schema, {item = "x", flag = true, port = 80}))
            ngx.say(core.schema.check(schema, {item = 1}))
            ngx.say(core.schema.check(schema, {flag = "x"}))
            ngx.say(core.schema.check(schema, {port = 65536}))
        }
    }
--- response_body
falseexpected 0.3 to be at most 0.3
falsematches none of the enum values
true
falseexpected 0.35 to be a multiple of 0.1
false invalid schema: minimum must be a number, got string
false invalid schema: minLength must be a non-negative integer, got 2.5
false invalid schema: multipleOf must be a number greater than 0, got 0
false invalid schema: reference not found: root:#/definitions/list/01 (at "01")
true
falseproperty "item" validation failed: wrong type: expected string, got number
falseproperty "flag" validation failed: wrong type: expected boolean, got string
falseproperty "port" validation failed: expected 65536 to be at most 65535
