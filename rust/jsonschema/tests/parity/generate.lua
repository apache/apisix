--
-- Licensed to the Apache Software Foundation (ASF) under one or more
-- contributor license agreements.  See the NOTICE file distributed with
-- this work for additional information regarding copyright ownership.
-- The ASF licenses this file to You under the Apache License, Version 2.0
-- (the "License"); you may not use this file except in compliance with
-- the License.  You may obtain a copy of the License at
--
--     http://www.apache.org/licenses/LICENSE-2.0
--
-- Unless required by applicable law or agreed to in writing, software
-- distributed under the License is distributed on an "AS IS" BASIS,
-- WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
-- See the License for the specific language governing permissions and
-- limitations under the License.
--

-- Records how APISIX 3.21.0 validates JSON Schema, for the parity tests of
-- apisix-jsonschema. It runs jsonschema 0.9.13, the version in APISIX
-- 3.21.0, and decodes schemas and values with lua-cjson, configured as
-- APISIX configures it:
--
--   resty -I <directory with jsonschema.lua and net/url.lua> \
--       generate.lua <the tests directory of apisix-jsonschema>
--
-- It reads the groups of suite/suite.json, suite/extra.json and
-- parity/cases.json, and writes the results of each test, in the same order,
-- to parity/suite.results.json, parity/extra.results.json and
-- parity/cases.results.json: for each group, the schema as Lua holds it,
-- and the result of each test. A result has:
--
--   input    the value as Lua holds it, before validation;
--   valid    whether the value is valid;
--   err      the message of jsonschema when it is not;
--   output   the value after validation, with the defaults it inserted;
--   compile  instead of the above, the error that compiling raised;
--   raise    instead of the above, the error that validating raised;
--   stable   false when the result depends on the order of pairs(), which
--            is random in each LuaJIT process: compiling and validating
--            copies of the schema and of the value built in other orders
--            gave another result.
--
-- The schema and the input keep the order of pairs() and the numbers of
-- lua-cjson, which reads an integer literal beyond 64 bits as 2^63: the Rust
-- tests validate them, rather than the original JSON text.
--
-- Values that JSON cannot hold are written as objects with a "__lua" member,
-- which src/json.rs of apisix-jsonschema describes. A group with
-- "options": {"secret_refs": true} is compiled with the skip_validation hook
-- of core.schema of APISIX 3.21.0, secret.is_secret_ref().

local cjson = require("cjson.safe")
cjson.decode_array_with_array_mt(true)
cjson.encode_escape_forward_slash(false)
local jsonschema = require("jsonschema")
local ffi = require("ffi")
local nkeys = require("table.nkeys")

local fmt = string.format
local insert = table.insert
local concat = table.concat

local tests_dir = assert(arg[1], "usage: generate.lua <tests directory>")
local VARIANTS = 8
math.randomseed(14350)


local function read(path)
    local f = assert(io.open(path))
    local text = f:read("*a")
    f:close()
    return assert(cjson.decode(text))
end


-- Lua values from the "__lua" members of a decoded value. Objects are made
-- once per label and id, so that references and identities hold.
local function lua_values()
    local labels, objects = {}, {}

    local function object(kind, id, number)
        local key = kind .. ":" .. tostring(id)
        if objects[key] == nil then
            if kind == "function" then
                objects[key] = function () return id end
            elseif kind == "userdata" then
                objects[key] = newproxy(false)
            elseif kind == "thread" then
                objects[key] = coroutine.create(function () end)
            elseif number ~= nil then
                objects[key] = ffi.new("int64_t", number)
            else
                objects[key] = ffi.new("struct { int id; }", id)
            end
        end
        return objects[key]
    end

    local convert
    convert = function (v)
        if type(v) ~= "table" then
            return v
        end
        local tag = v.__lua
        if tag == nil then
            local t = setmetatable({}, getmetatable(v))
            for k, item in pairs(v) do
                t[k] = convert(item)
            end
            return t
        end
        if tag == "nil" then
            return nil
        elseif tag == "nan" then
            return 0 / 0
        elseif tag == "inf" then
            return math.huge
        elseif tag == "-inf" then
            return -math.huge
        elseif tag == "bytes" then
            return (v.hex:gsub("..", function (h) return string.char(tonumber(h, 16)) end))
        elseif tag == "ref" then
            return assert(labels[v.label], v.label)
        elseif tag == "table" then
            local t = v.array_mt and setmetatable({}, cjson.array_mt) or {}
            if v.label then
                labels[v.label] = t
            end
            for _, entry in ipairs(v.entries or {}) do
                t[convert(entry[1])] = convert(entry[2])
            end
            if #t ~= (v.border or 0) then
                error(fmt("table %s: # is %d, not %d", v.label or "", #t, v.border or 0))
            end
            return t
        elseif tag == "cdata" then
            return object(tag, v.id, v.number ~= cjson.null and v.number or nil)
        else
            return object(tag, v.id)
        end
    end

    return convert
end


-- A copy of a value, with the keys of each table inserted in a random order,
-- so that pairs() may visit them in another order.
local function shuffled(v, copies)
    if type(v) ~= "table" then
        return v
    end
    copies = copies or {}
    if copies[v] then
        return copies[v]
    end
    local t = setmetatable({}, getmetatable(v))
    copies[v] = t
    local keys = {}
    for k in pairs(v) do
        insert(keys, k)
    end
    for i = #keys, 2, -1 do
        local j = math.random(i)
        keys[i], keys[j] = keys[j], keys[i]
    end
    for _, k in ipairs(keys) do
        t[shuffled(k, copies)] = shuffled(v[k], copies)
    end
    return t
end


local function valid_utf8(s)
    local i, n = 1, #s
    while i <= n do
        local c = s:byte(i)
        local len = c < 0x80 and 1 or (c >= 0xC2 and c <= 0xDF) and 2
                    or (c >= 0xE0 and c <= 0xEF) and 3 or (c >= 0xF0 and c <= 0xF4) and 4
        if not len or i + len - 1 > n then
            return false
        end
        for j = i + 1, i + len - 1 do
            local b = s:byte(j)
            if b < 0x80 or b > 0xBF then
                return false
            end
        end
        if (c == 0xE0 and s:byte(i + 1) < 0xA0) or (c == 0xED and s:byte(i + 1) > 0x9F)
           or (c == 0xF0 and s:byte(i + 1) < 0x90) or (c == 0xF4 and s:byte(i + 1) > 0x8F) then
            return false
        end
        i = i + len
    end
    return true
end


local function hex(s)
    return (s:gsub(".", function (c) return fmt("%02x", c:byte()) end))
end


-- JSON text of a Lua value, with "__lua" members for what JSON cannot hold.
-- With `sorted`, the entries of tables are sorted, to compare values.
local function encode(value, sorted)
    local ids, next_id = {}, 0
    local refs, labels, next_label = {}, {}, 0

    local function count(v)
        if type(v) ~= "table" then
            return
        end
        refs[v] = (refs[v] or 0) + 1
        if refs[v] > 1 then
            return
        end
        for k, item in pairs(v) do
            count(k)
            count(item)
        end
    end
    count(value)

    local out = {}
    local function put(v)
        local t = type(v)
        if v == nil then
            insert(out, '{"__lua":"nil"}')
        elseif v == cjson.null then
            insert(out, "null")
        elseif t == "boolean" then
            insert(out, tostring(v))
        elseif t == "number" then
            if v ~= v then
                insert(out, '{"__lua":"nan"}')
            elseif v == math.huge then
                insert(out, '{"__lua":"inf"}')
            elseif v == -math.huge then
                insert(out, '{"__lua":"-inf"}')
            else
                insert(out, fmt("%.17g", v))
            end
        elseif t == "string" then
            if valid_utf8(v) then
                insert(out, assert(cjson.encode(v)))
            else
                insert(out, '{"__lua":"bytes","hex":"' .. hex(v) .. '"}')
            end
        elseif t == "table" then
            if labels[v] then
                insert(out, '{"__lua":"ref","label":"' .. labels[v] .. '"}')
                return
            end
            local label
            if refs[v] > 1 then
                next_label = next_label + 1
                label = "t" .. next_label
                labels[v] = label
            end
            local n, keys = #v, nkeys(v)
            local array_mt = getmetatable(v) == cjson.array_mt
            local plain = not label
            local strings = n == 0
            for k in pairs(v) do
                if type(k) ~= "string" or not valid_utf8(k) then
                    strings = false
                end
            end
            if plain and n > 0 and keys == n then
                insert(out, "[")
                for i = 1, n do
                    if i > 1 then insert(out, ",") end
                    put(v[i])
                end
                insert(out, "]")
            elseif plain and keys == 0 then
                insert(out, array_mt and "[]" or "{}")
            elseif plain and strings and not array_mt then
                local items = {}
                for k, item in pairs(v) do
                    local mark = #out
                    put(item)
                    local text = concat(out, "", mark + 1)
                    for i = #out, mark + 1, -1 do out[i] = nil end
                    insert(items, assert(cjson.encode(k)) .. ":" .. text)
                end
                if sorted then
                    table.sort(items)
                end
                insert(out, "{" .. concat(items, ",") .. "}")
            else
                insert(out, '{"__lua":"table"')
                if label then
                    insert(out, ',"label":"' .. label .. '"')
                end
                insert(out, fmt(',"border":%d,"array_mt":%s,"entries":[', n, tostring(array_mt)))
                local items = {}
                for k, item in pairs(v) do
                    local mark = #out
                    insert(out, "[")
                    put(k)
                    insert(out, ",")
                    put(item)
                    insert(out, "]")
                    local text = concat(out, "", mark + 1)
                    for i = #out, mark + 1, -1 do out[i] = nil end
                    insert(items, text)
                end
                if sorted then
                    table.sort(items)
                end
                insert(out, concat(items, ",") .. "]}")
            end
        else
            if not ids[v] then
                next_id = next_id + 1
                ids[v] = next_id
            end
            if t == "cdata" then
                local number = tonumber(v)
                insert(out, fmt('{"__lua":"cdata","id":%d,"number":%s}', ids[v],
                                number and fmt("%.17g", number) or "null"))
            else
                insert(out, fmt('{"__lua":"%s","id":%d}', t, ids[v]))
            end
        end
    end
    put(value)
    return concat(out)
end


-- The message of a Lua error, without the position that error() adds.
local function message(err)
    err = tostring(err)
    return (err:gsub("^[^\n]-:%d+: ", "", 1))
end


-- secret.is_secret_ref() of APISIX 3.21.0.
local function is_secret_ref(value, schema)
    if type(value) ~= "string" or value:byte(1) ~= 36 then  -- '$'
        return false
    end
    if schema and schema.type and schema.type ~= "string" then
        return false
    end
    return value:sub(1, 10) == "$secret://" or value:upper():sub(1, 7) == "$ENV://"
end


local function run(schema, data, shuffle, options)
    if shuffle then
        schema, data = shuffled(schema), shuffled(data)
    end
    local ok, validator = pcall(jsonschema.generate_validator, schema, options)
    if not ok then
        return {compile = message(validator)}
    end
    local ok2, valid, err = pcall(validator, data)
    if not ok2 then
        return {raise = message(valid)}
    end
    return {valid = valid == true, err = err, output = data}
end


local function same(a, b)
    return a.compile == b.compile and a.raise == b.raise and a.valid == b.valid
           and a.err == b.err and encode(a.output, true) == encode(b.output, true)
end


local function results(path)
    local convert = lua_values()
    local lines = {}
    for _, group in ipairs(read(path)) do
        local schema = convert(group.schema)
        local schema_text = encode(schema)
        local options
        if type(group.options) == "table" and group.options.secret_refs then
            options = {skip_validation = is_secret_ref}
        end
        local tests = {}
        for _, case in ipairs(group.tests) do
            local data = convert(case.data)
            local input = encode(data)
            local result = run(schema, data, false, options)
            local stable = true
            for _ = 2, VARIANTS do
                if not same(result, run(schema, convert(case.data), true, options)) then
                    stable = false
                end
            end
            local fields = {'"input":' .. input}
            if result.compile then
                insert(fields, '"compile":' .. cjson.encode(result.compile))
            elseif result.raise then
                insert(fields, '"raise":' .. cjson.encode(result.raise))
            else
                insert(fields, '"valid":' .. tostring(result.valid))
                if result.err then
                    insert(fields, '"err":' .. encode(result.err))
                end
                insert(fields, '"output":' .. encode(result.output))
            end
            if not stable then
                insert(fields, '"stable":false')
            end
            insert(tests, "{" .. concat(fields, ",") .. "}")
        end
        insert(lines, '{"schema":' .. schema_text .. ',"tests":[\n'
                      .. concat(tests, ",\n") .. "]}")
    end
    return lines
end


local function write(name, lines)
    local f = assert(io.open(tests_dir .. "/parity/" .. name, "w"))
    f:write("[\n", concat(lines, ",\n"), "\n]\n")
    f:close()
end


write("suite.results.json", results(tests_dir .. "/suite/suite.json"))
write("extra.results.json", results(tests_dir .. "/suite/extra.json"))
local cases = tests_dir .. "/parity/cases.json"
if io.open(cases) then
    write("cases.results.json", results(cases))
end
