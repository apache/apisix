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
# apisix-jsonschema, the validator of ngx_http_apisix_rs_module, must give
# the results of jsonschema 0.9.13, which validates with
# apisix.enable_rust_module false. This validates values against every
# schema that APISIX defines, and random Lua values against schemas for the
# shapes of tables, with both, and compares the results, the messages and
# the values after validation, with the defaults inserted.
use t::APISIX 'no_plan';

repeat_each(1);
no_long_string();
no_root_location();
log_level("info");

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }
    if (!$block->no_error_log && !$block->error_log) {
        $block->set_value("no_error_log", "[error]");
    }
});

run_tests;

__DATA__

=== TEST 1: the schemas of APISIX validate as with jsonschema 0.9.13
--- config
    location /t {
        content_by_lua_block {
            local cjson = require("cjson.safe")
            local rust = require("apisix.native.jsonschema")
            local lua = require("jsonschema")
            local secret = require("apisix.secret")
            local home = require("apisix.constants").apisix_lua_home

            assert(rust.active())

            local function modules(dir, prefix)
                local list = {}
                local p = assert(io.popen("ls " .. home .. "/" .. dir))
                for file in p:lines() do
                    local name = file:match("^(.+)%.lua$")
                    if name then
                        table.insert(list, prefix .. name)
                    end
                end
                p:close()
                return list
            end

            -- every schema, with a name
            local schemas = {}
            local function add(name, schema)
                if type(schema) == "table" then
                    table.insert(schemas, {name = name, schema = schema})
                end
            end
            local mods = modules("apisix/plugins", "apisix.plugins.")
            for _, m in ipairs(modules("apisix/stream/plugins", "apisix.stream.plugins.")) do
                table.insert(mods, m)
            end
            for _, m in ipairs(mods) do
                local ok, plugin = pcall(require, m)
                if not ok then
                    ngx.say("failed to load ", m, ": ", plugin)
                elseif type(plugin) == "table" then
                    add(m, plugin.schema)
                    add(m .. ".consumer_schema", plugin.consumer_schema)
                    add(m .. ".metadata_schema", plugin.metadata_schema)
                end
            end
            for name, schema in pairs(require("apisix.schema_def")) do
                if type(schema) == "table" then
                    add("schema_def." .. name, schema)
                end
            end
            local p = assert(io.popen("ls " .. home .. "/apisix/discovery"))
            for dir in p:lines() do
                local ok, schema = pcall(require, "apisix.discovery." .. dir .. ".schema")
                if ok then
                    add("discovery." .. dir, schema)
                end
            end
            p:close()
            table.sort(schemas, function (a, b) return a.name < b.name end)

            -- Copies keep the order of insertion, so both validators see the
            -- same order of pairs().
            local function copy(v)
                if type(v) ~= "table" then
                    return v
                end
                local t = setmetatable({}, getmetatable(v))
                for k, item in pairs(v) do
                    t[k] = copy(item)
                end
                return t
            end

            local function same(a, b, seen)
                if type(a) ~= "table" or type(b) ~= "table" then
                    return a == b or (a ~= a and b ~= b)
                end
                seen = seen or {}
                if seen[a] then
                    return seen[a] == b
                end
                seen[a] = b
                if getmetatable(a) ~= getmetatable(b) or #a ~= #b then
                    return false
                end
                for k, v in pairs(a) do
                    if not same(v, b[k], seen) then
                        return false
                    end
                end
                for k in pairs(b) do
                    if a[k] == nil then
                        return false
                    end
                end
                return true
            end

            local probes = {
                ngx.null, true, false, 0, 1, -1, 1.5, 65536, 1e20, "", "x", "GET",
                "http://127.0.0.1:1980/hello", "127.0.0.1", "$secret://vault/1/key",
                "$ENV://SOME_KEY", {}, {1, 2}, {"a", "b"}, {a = 1},
                setmetatable({}, cjson.array_mt), {{}}, {{a = "b"}},
            }

            local function values_of(schema)
                local values = {}
                if type(schema) ~= "table" then
                    return values
                end
                if schema.default ~= nil then
                    table.insert(values, schema.default)
                end
                for _, v in ipairs(type(schema.enum) == "table" and schema.enum or {}) do
                    table.insert(values, v)
                end
                for _, probe in ipairs(probes) do
                    table.insert(values, probe)
                end
                return values
            end

            local lua_opts = {skip_validation = secret.is_secret_ref}
            local rust_opts = {secret_refs = true}

            -- A value of a required property that passes its schema.
            local function passing(schema)
                local ok, check = pcall(lua.generate_validator, schema, lua_opts)
                if not ok then
                    return nil
                end
                for _, v in ipairs(values_of(schema)) do
                    if check(copy(v)) then
                        return v
                    end
                end
            end

            local function inputs(schema)
                local list = {{}, ngx.null, "x", 1, {1, 2}}
                if type(schema) ~= "table" then
                    return list
                end
                local props = type(schema.properties) == "table" and schema.properties or {}
                local base = {}
                for _, name in ipairs(type(schema.required) == "table" and schema.required or {}) do
                    local v = passing(props[name])
                    if v ~= nil then
                        base[name] = v
                    end
                end
                table.insert(list, base)
                local unknown = copy(base)
                unknown.unknown_property = 1
                table.insert(list, unknown)
                for name, sub in pairs(props) do
                    for _, v in ipairs(values_of(sub)) do
                        local input = copy(base)
                        input[name] = v
                        table.insert(list, input)
                    end
                    if type(sub) == "table" and type(sub.properties) == "table" then
                        for name2, sub2 in pairs(sub.properties) do
                            for _, v in ipairs(values_of(sub2)) do
                                local input = copy(base)
                                input[name] = {[name2] = v}
                                table.insert(list, input)
                            end
                        end
                    end
                end
                return list
            end

            local nschemas, ncases, mismatches = 0, 0, 0
            for _, entry in ipairs(schemas) do
                local lok, lcheck = pcall(lua.generate_validator, entry.schema, lua_opts)
                local rok, rcheck = pcall(rust.generate_validator, entry.schema, rust_opts)
                if lok ~= rok then
                    mismatches = mismatches + 1
                    ngx.say(entry.name, ": compiles with jsonschema: ", tostring(lok),
                            ", with apisix-jsonschema: ", tostring(rok), " ",
                            tostring(lok and rcheck or lcheck))
                elseif lok then
                    nschemas = nschemas + 1
                    for _, input in ipairs(inputs(entry.schema)) do
                        local a, b = copy(input), copy(input)
                        local lvalid, lerr = lcheck(a)
                        local rvalid, rerr = rcheck(b)
                        ncases = ncases + 1
                        if (not not lvalid) ~= (not not rvalid) or lerr ~= rerr
                           or not same(a, b) then
                            mismatches = mismatches + 1
                            ngx.say(entry.name, ": ", cjson.encode(input), ": jsonschema ",
                                    tostring(lvalid), " ", tostring(lerr), " ",
                                    tostring(cjson.encode(a)), ", apisix-jsonschema ",
                                    tostring(rvalid), " ", tostring(rerr), " ",
                                    tostring(cjson.encode(b)))
                        end
                    end
                end
            end
            ngx.say("schemas: ", nschemas >= 150, ", cases: ", ncases >= 10000,
                    ", mismatches: ", mismatches)
        }
    }
--- response_body
schemas: true, cases: true, mismatches: 0
--- timeout: 120



=== TEST 2: random Lua values validate as with jsonschema 0.9.13
--- config
    location /t {
        content_by_lua_block {
            local cjson = require("cjson.safe")
            local new_tab = require("table.new")
            local rust = require("apisix.native.jsonschema")
            local lua = require("jsonschema")

            assert(rust.active())

            local schemas = {
                {type = "object"},
                {type = "array"},
                {type = "table"},
                {type = {"array", "string"}},
                {type = "array", items = {type = "number"}},
                {type = "array", items = {{type = "number"}, {type = "string"}},
                 additionalItems = false},
                {type = "array", items = {{type = "number"}},
                 additionalItems = {type = "string"}},
                {type = "array", minItems = 2, maxItems = 4},
                {type = "array", uniqueItems = true},
                {uniqueItems = true, items = {type = {"number", "string", "boolean", "table"}}},
                {type = "object", properties = {
                    a = {type = "number", default = 1},
                    b = {type = "object", default = {c = 1}, properties = {
                        c = {type = "integer"}, d = {default = "x"}}},
                }},
                {type = "object", properties = {a = {}}, additionalProperties = false},
                {type = "object", additionalProperties = {type = "number"}},
                {type = "object", patternProperties = {["^a"] = {type = "number"}},
                 additionalProperties = {type = "string"}},
                -- jsonschema checks the required properties that are not in
                -- properties in the order of an internal table
                {type = "object", properties = {a = {}, b = {}}, required = {"a", "b"}},
                {required = {"a"}},
                {type = "object", minProperties = 2, maxProperties = 3},
                {type = "object", dependencies = {
                    a = {"b"}, b = {properties = {c = {type = "string"}}}}},
                {anyOf = {{type = "array"}, {type = "object", required = {"x"}}}},
                {oneOf = {{type = "array", items = {type = "number"}},
                          {type = "array", items = {type = "string"}}}},
                {enum = {{1, 2}, {a = 1}, "x", 1, {}}},
                {const = {a = {1, 2}}},
                {const = {}},
                {["not"] = {type = "array"}},
                {items = {type = "array", items = {type = "number"}}},
                {properties = {a = {properties = {b = {type = "number", default = 2}}}}},
                {properties = {a = {type = "string", minLength = 1, maxLength = 2,
                                    pattern = "^a"}}},
                {additionalProperties = {properties = {a = {default = {1, 2}}}}},
                {items = {properties = {a = {default = "d"}}}},
                -- names that tables with __index find, as request headers do
                {type = "object", properties = {A = {type = "number"},
                    X = {type = "string", default = "dx"}}, required = {"B"}},
                {properties = {A = {type = "number"}, a_b = {type = "string"}},
                 additionalProperties = false},
                {dependencies = {A = {"B"}, X = {properties = {C = {type = "string"}}}}},
                {anyOf = {{required = {"A"}}, {required = {"X", "c"}}}},
            }

            -- A value built twice from one seed is built the same way, so
            -- that its tables have the same lengths and order of pairs().
            local function rng(seed)
                local state = seed
                return function (n)
                    state = (state * 1103515245 + 12345) % 2147483648
                    return math.floor(state / 65536) % n + 1
                end
            end

            local KEYS = {"a", "b", "c", "x", "aa", "d", "a-b"}
            local OTHER_KEYS = {1, 2, 3, 5, 1.5, -1, 0, true, "1"}
            local STRINGS = {"", "a", "b", "aa", "x", "ab"}
            local NUMBERS = {1.5, -0.0, 1e300, 2 ^ 53, -2 ^ 63}

            -- the metatable of ngx.req.get_headers(), and one whose __index
            -- is a table
            local headers_mt = {
                __index = function (t, key)
                    if type(key) ~= "string" then
                        return nil
                    end
                    key = string.lower(key)
                    local value = rawget(t, key)
                    if value == nil and string.find(key, "_", 1, true) then
                        value = rawget(t, (string.gsub(key, "_", "-")))
                    end
                    return value
                end,
            }
            local proto_mt = {__index = {A = 1, X = "x", B = true}}

            local function gen(rand, depth, made)
                local r = rand(depth > 3 and 7 or 16)
                if r == 1 then
                    return true
                elseif r == 2 then
                    return false
                elseif r == 3 then
                    return rand(5) - 2
                elseif r == 4 then
                    return NUMBERS[rand(#NUMBERS)]
                elseif r == 5 then
                    return STRINGS[rand(#STRINGS)]
                elseif r == 6 then
                    return ngx.null
                elseif r == 7 then
                    -- a table met before
                    return #made > 0 and made[rand(#made)] or {}
                end
                local t
                local kind = rand(6)
                if kind <= 2 then
                    -- a sequence, maybe with a hole and another key
                    local n = rand(5) - 1
                    local hole = rand(4) == 1 and rand(n + 1) or 0
                    local extra = rand(4) == 1
                    t = rand(2) == 1 and new_tab(n, extra and 1 or 0) or {}
                    for i = 1, n do
                        if i ~= hole then
                            t[i] = gen(rand, depth + 1, made)
                        end
                    end
                    if extra then
                        t[KEYS[rand(#KEYS)]] = gen(rand, depth + 1, made)
                    end
                    if rand(4) == 1 then
                        setmetatable(t, cjson.array_mt)
                    end
                elseif kind <= 4 then
                    t = {}
                    for _ = 1, rand(4) - 1 do
                        t[KEYS[rand(#KEYS)]] = gen(rand, depth + 1, made)
                    end
                    local mt = rand(6)
                    if mt == 1 then
                        setmetatable(t, headers_mt)
                    elseif mt == 2 then
                        setmetatable(t, proto_mt)
                    end
                else
                    t = {}
                    for _ = 1, rand(3) do
                        t[OTHER_KEYS[rand(#OTHER_KEYS)]] = gen(rand, depth + 1, made)
                    end
                end
                made[#made + 1] = t
                return t
            end

            local function same(a, b, seen)
                if type(a) ~= "table" or type(b) ~= "table" then
                    return a == b or (a ~= a and b ~= b)
                end
                seen = seen or {}
                if seen[a] then
                    return seen[a] == b
                end
                seen[a] = b
                if getmetatable(a) ~= getmetatable(b) or #a ~= #b then
                    return false
                end
                for k, v in pairs(a) do
                    if not same(v, rawget(b, k), seen) then
                        return false
                    end
                end
                for k in pairs(b) do
                    if rawget(a, k) == nil then
                        return false
                    end
                end
                return true
            end

            local ncases, mismatches = 0, 0
            for i, schema in ipairs(schemas) do
                local lcheck = lua.generate_validator(schema)
                local rcheck = rust.generate_validator(schema)
                for seed = i * 1000, i * 1000 + 599 do
                    local a = gen(rng(seed), 0, {})
                    local b = gen(rng(seed), 0, {})
                    -- skip the values on which jsonschema raises an error,
                    -- such as a key that is not a string where it expects one
                    local ok, lvalid, lerr = pcall(lcheck, a)
                    if ok then
                        local rvalid, rerr = rcheck(b)
                        ncases = ncases + 1
                        if (not not lvalid) ~= (not not rvalid) or lerr ~= rerr
                           or not same(a, b) then
                            mismatches = mismatches + 1
                            ngx.say("schema ", i, ", seed ", seed, ": jsonschema ",
                                    tostring(lvalid), " ", tostring(lerr),
                                    ", apisix-jsonschema ", tostring(rvalid), " ",
                                    tostring(rerr))
                        end
                    end
                end
            end
            ngx.say("cases: ", ncases >= 16000, ", mismatches: ", mismatches)
        }
    }
--- response_body
cases: true, mismatches: 0
--- timeout: 120
