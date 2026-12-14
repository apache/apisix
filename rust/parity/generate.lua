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

-- Records how APISIX 3.21.0 parses numbers, matches IP addresses and
-- evaluates expressions, for the parity tests of the crates of the Rust
-- workspace. It runs lua-resty-expr 1.3.2 and lua-resty-ipmatcher 0.6.1, the
-- versions in APISIX 3.21.0, on apisix-runtime, and decodes rules and
-- contexts with lua-cjson, as APISIX decodes its configuration:
--
--   resty -I <lua-resty-expr>/lib -I <lua-resty-ipmatcher> \
--       rust/parity/generate.lua rust [fixture ...]
--
-- It writes, into the directory of the workspace:
--
--   - expr/tests/parity/expr.json, regex.json and ip.json, for apisix-expr;
--   - ip/tests/parity/ipmatcher.json, for apisix-ip;
--   - lua/tests/parity/numbers.json, for apisix-lua.
--
-- With fixture names, such as ipmatcher.json, it writes only those. The
-- random cases do not change: every fixture is generated, in the same order.
--
-- expr.json, regex.json, ip.json and numbers.json were recorded on
-- apisix-runtime 1.4.3, the runtime of APISIX 3.21.0, and ipmatcher.json on
-- apisix-runtime 2.0.0-alpha.1, which writes the same four files as 1.4.3.
--
-- A result has one character for each context or subject: "1" or "0" for
-- true or false, "E" when 3.21.0 raises a Lua error, and "S" for a case left
-- to the Rust tests, where apisix-expr differs from 3.21.0 on purpose.

local cjson = require("cjson.safe")
local expr = require("resty.expr.v1")
local ipmatcher = require("resty.ipmatcher")
local ffi = require("ffi")

local fmt = string.format
local insert = table.insert
local concat = table.concat

local workspace = arg[1] or "."
local only = {}
for i = 2, #arg do
    only[arg[i]] = true
end
local DIRECTORY = {
    ["expr.json"] = "expr",
    ["regex.json"] = "expr",
    ["ip.json"] = "expr",
    ["ipmatcher.json"] = "ip",
    ["numbers.json"] = "lua",
}
math.randomseed(14350)
if cjson.encode_escape_forward_slash then
    cjson.encode_escape_forward_slash(false)
end


local function str(s)
    return assert(cjson.encode(s))
end


local function hex(s)
    return (s:gsub(".", function (c) return fmt("%02x", c:byte()) end))
end


local function decode(text)
    local value, err = cjson.decode(text)
    if err then
        error("bad JSON: " .. text .. ": " .. err)
    end
    return value
end


local function write(name, lines)
    if next(only) and not only[name] then
        return
    end
    local path = workspace .. "/" .. DIRECTORY[name] .. "/tests/parity/" .. name
    local f = assert(io.open(path, "w"))
    f:write(concat(lines, "\n"), "\n")
    f:close()
end


-- Writes a list of JSON texts, one per line.
local function list(lines, key, items, last)
    insert(lines, '"' .. key .. '": [')
    for i, item in ipairs(items) do
        insert(lines, item .. (i < #items and "," or ""))
    end
    insert(lines, "]" .. (last and "" or ","))
end


----------------------------------------------------------------------------
-- expr.json: rules and contexts.

-- Compiles a rule as APISIX does. Returns the expression and "ok", or nil
-- and "error" with the message, or nil and "throw" for a Lua error.
local function compile(rule_text)
    local ok, ex, err = pcall(expr.new, decode(rule_text))
    if not ok then
        return nil, "throw"
    end
    if not ex then
        return nil, "error", err
    end
    return ex, "ok"
end


local function eval(ex, ctx_text)
    local ok, res = pcall(ex.eval, ex, decode(ctx_text))
    if not ok then
        return "E"
    end
    return res and "1" or "0"
end


-- The JSON text of a case. `results` gives the result for each context.
local function case(rule_text, results, extra)
    local _, status, err = compile(rule_text)
    local text = '{"rule": ' .. rule_text
    if extra then
        text = text .. ", " .. extra
    end
    if status == "throw" then
        return text .. ', "throw": true}'
    end
    if status == "error" then
        return text .. ', "error": ' .. str(err) .. "}"
    end
    return text .. ', "results": ' .. str(results()) .. "}"
end


-- The values of the variable x, and the operands of the operators.
local VALUES = {
    '"1"', '"1.0"', '" 1 "', '"0x10"', '"1e2"', '"16"', '"abc"', '"ABC"', '""',
    '"a\\nb"', '"true"', '"nan"', '"inf"', '"127.0.0.1"', '"::1"', '"table: 0x1"',
    '1', '1.5', '16', '0', '-0.0', '1e300', 'true', 'false', 'null',
    '[]', '["1"]', '["a", 1, null, true]', '[[1]]', '{}', '{"1": "a"}',
}
-- The operands that are not strings come first: ngx.re.find() accepts a
-- number as a pattern only when its cache already holds the same pattern,
-- compiled from a string, and raises an error otherwise.
local OPERANDS = {
    false, '1', '1.5', '16', '0', '1e2', 'true', 'false', 'null', '[]', '{}',
    '["1", 1, null, true]', '["abc", "ABC"]', '[["1"]]', '["127.0.0.1", "::1"]',
    '"1"', '"1.0"', '" 1 "', '"0x10"', '"16"', '"abc"', '"ABC"', '""', '"a"', '"^a"',
    '"1e2"', '"nan"', '"table"', '"127.0.0.1"', '"127.0.0.0/8"', '"::1"',
}
local OPERATORS = {
    '"=="', '"~="', '">"', '">="', '"<"', '"<="', '"~~"', '"~*"', '"in"', '"has"',
    '"ipmatch"',
}
-- Other spellings and invalid operators, with fewer operands.
local OTHER_OPERATORS = {
    '"IN"', '"Has"', '"IPMATCH"', '"~=="', '"="', '"!"', '"foo"', '"AND"', '5', '1e20',
    'true', 'null', '[]',
}
local OTHER_OPERANDS = {false, '"1"', '"abc"', 'null', '["1"]', '"127.0.0.1"'}


local function operator_cases()
    local contexts = {"{}"}
    for _, value in ipairs(VALUES) do
        insert(contexts, '{"x": ' .. value .. "}")
    end

    local cases = {}
    local function add(op, operand, negate)
        local parts = {'"x"'}
        if negate then
            insert(parts, '"!"')
        end
        insert(parts, op)
        if operand then
            insert(parts, operand)
        end
        local rule_text = "[[" .. concat(parts, ", ") .. "]]"
        local name = decode(op)
        name = type(name) == "string" and name:lower()
        local pattern = operand and type(decode(operand)) == "string"
        insert(cases, case(rule_text, function ()
            local ex = compile(rule_text)
            local results = {}
            for i, ctx_text in ipairs(contexts) do
                local value = decode(ctx_text).x
                local set = value ~= nil and value ~= false
                if (name == "~~" or name == "~*") and pattern and type(value) == "table" then
                    -- Lua matches "table: 0x..."; apisix-expr never matches.
                    results[i] = "S"
                elseif name == "ipmatch" and set and type(value) ~= "string" then
                    -- ipmatch takes strings; the Rust tests cover the rest.
                    results[i] = "S"
                else
                    results[i] = eval(ex, ctx_text)
                end
            end
            return concat(results)
        end))
    end

    for _, op in ipairs(OPERATORS) do
        for _, operand in ipairs(OPERANDS) do
            add(op, operand, false)
            add(op, operand, true)
        end
    end
    for _, op in ipairs(OTHER_OPERATORS) do
        for _, operand in ipairs(OTHER_OPERANDS) do
            add(op, operand, false)
            add(op, operand, true)
        end
    end
    return contexts, cases
end


local XY = {'{}', '{"x": "1"}', '{"y": "2"}', '{"x": "1", "y": "2"}', '{"x": "2", "y": "1"}'}
local NULLS = {'{}', '{"x": null}', '{"x": "a"}', '{"x": false}', '{"x": "null"}'}

-- Rules of every shape, with their contexts.
local RULES = {
    {'false'}, {'true'}, {'null'}, {'0'}, {'1'}, {'""', {'{}'}}, {'"abc"'},
    {'"AND"'}, {'[]', {'{}', '{"x": "1"}'}}, {'{}', {'{}'}}, {'{"a": 1}', {'{}'}},
    {'[[]]'}, {'[{}]'}, {'[[[]]]'}, {'[[{}]]'}, {'[[""]]'}, {'[""]'},
    {'["AND"]'}, {'["AND", ["x", "==", "1"]]'}, {'["AND", []]'},
    {'["AND", ["x", "==", "1"], ["y", "==", "2"]]', XY},
    {'["and", ["x", "==", "1"], ["y", "==", "2"]]', XY},
    {'["Or", ["x", "==", "1"], ["y", "==", "2"]]', XY},
    {'["!and", ["x", "==", "1"], ["y", "==", "2"]]', XY},
    {'["!OR", ["x", "==", "1"], ["y", "==", "2"]]', XY},
    {'["OR", ["x", "==", "1"], ["y", "==", "2"], ["x", "==", "2"]]', XY},
    {'["AND", ["x", "==", "1"], [["y", "==", "2"]], ["OR", ["x", "==", "3"], ["y", "==", "2"]]]',
     XY},
    {'["NOT", ["x", "==", "1"], ["y", "==", "2"]]'},
    {'["x", "==", "1"]'}, {'["x"]'}, {'["AND", "x", "y"]'},
    {'[5]'}, {'[5, ["x", "==", "1"], ["y", "==", "2"]]'}, {'[1e20]'},
    {'[true]'}, {'[false]'}, {'[null]'},
    {'[["x", "==", "1"], "y"]'}, {'[["x", "==", "1"], ""]'}, {'[["x", "==", "1"], 5]'},
    {'[["x", "==", "1"], null]'}, {'[["x", "==", "1"], true]'},
    {'[["x", "==", "1"], false]'}, {'[["x", "==", "1"], []]'},
    {'[["x", "==", "1"], {}]'}, {'[["x", "==", "1"], "AND"]'},
    {'["AND", ["x", "==", "1"], "y"]'}, {'["AND", ["x", "==", "1"], ["y", "==", "2"], ["AND"]]'},
    {'["AND", ["x", "==", "1"], ["y", "==", "2"], ["x", "foo", "1"]]'},
    {'["AND", ["x", "==", "1"], ["y", "foo", "2"], ["x", true, "1"]]'},
    {'["AND", ["x", true, "1"], ["y", "foo", "2"]]'},
    {'[["x"]]'}, {'[["x", "!"]]'}, {'[["x", "!", "=="]]'},
    {'[["x", "!", "==", "1"]]', {'{}', '{"x": "1"}', '{"x": "2"}'}},
    {'[["x", "==", "1", "2"]]'}, {'[["!", "x", "==", "1"]]'},
    {'[["x", "==", "1", "2", "3"]]', {'{"x": "1"}', '{"x": "2"}'}},
    {'[["x", "!", "==", "1", "2"]]'}, {'[["x", "!", "foo", null]]'},
    {'[["x", "!", "in"]]'}, {'[["x", "!", "ipmatch"]]'},
    {'[["x", "foo"]]', {'{"x": "foo"}', '{"x": "FOO"}', '{}'}},
    {'[["x", "GET"]]', {'{"x": "get"}', '{"x": "GET"}'}},
    {'[["x", ""]]', {'{"x": ""}', '{}'}},
    {'[["x", 5]]', {'{"x": "5"}', '{"x": 5}'}},
    {'[["x", 1e20]]', {'{"x": "1e+20"}', '{"x": "100000000000000000000"}'}},
    {'[["x", 0.1]]', {'{"x": "0.1"}'}},
    {'[["x", 100000000000000]]', {'{"x": "1e+14"}', '{"x": "100000000000000"}'}},
    {'[["x", 123456789012345]]', {'{"x": "1.2345678901234e+14"}'}},
    {'[["x", -0.0]]', {'{"x": "-0"}', '{"x": "0"}'}},
    {'[["x", 1.5]]', {'{"x": "1.5"}', '{"x": 1.5}'}},
    {'[["x", "==", null]]', NULLS}, {'[["x", "~=", null]]', NULLS},
    {'[["x", "!", "==", null]]', NULLS}, {'[["x", "in", [null]]]', NULLS},
    {'[["x", "in", [null, "a"]]]', NULLS}, {'[["x", "has", null]]', {'{"x": [null]}'}},
    {'[["x", "==", "null"]]', NULLS}, {'[["x", "~~", "NULL"]]', NULLS},
    {'[["x", "~~", "^userdata: NULL$"]]', NULLS},
    {'[["x", "~~", "^true$"]]', {'{"x": true}', '{"x": "true"}', '{"x": false}'}},
    {'[["x", "~~", "^false$"]]', {'{"x": false}', '{"x": "false"}'}},
    {'[["x", "~~", "^1e\\\\+14$"]]', {'{"x": 100000000000000}', '{"x": 1e14}'}},
    {'[["x", "~~", "^-0$"]]', {'{"x": -0.0}', '{"x": 0}'}},
    {'[["x", "~~", "^0.1$"]]', {'{"x": 0.1}'}},
    {'[["x", "==", "inf"]]', {'{"x": "inf"}', '{"x": "1e999"}'}},
    {'[["x", ">=", "inf"]]', {'{"x": "1e999"}', '{"x": "-inf"}', '{"x": "nan"}'}},
    {'[["x", ">", "1e2"]]', {'{"x": "101"}', '{"x": "0x65"}', '{"x": " 101 "}'}},
    {'[["x", "<", "abc"]]', {'{"x": "1"}'}},
    {'[["x", "==", "1"], ["y", "!", "in", ["a", "b"]], ["z", "has", "c"]]',
     {'{"x": "1", "y": "c", "z": ["c"]}', '{"x": "1", "y": "a", "z": ["c"]}',
      '{"x": "1", "y": "c", "z": "c"}'}},
    -- Evaluation stops as soon as the result is known.
    {'["OR", ["x", "==", "1"], ["y", "ipmatch", "1.2.3.4"]]',
     {'{"x": "1", "y": 5}', '{"x": "2", "y": 5}', '{"x": "2", "y": "1.2.3.4"}'}},
    {'["AND", ["x", "==", "1"], ["y", "~~", 5]]',
     {'{"x": "2", "y": "a"}', '{"x": "1", "y": "a"}', '{"x": "1"}', '{"x": "1", "y": false}'}},
    {'[["x", "==", "1"], ["y", "ipmatch", "1.2.3.4"]]',
     {'{"x": "2", "y": true}', '{"x": "1", "y": true}', '{"x": "1", "y": "1.2.3.4"}'}},
    {'["!OR", ["x", "==", "1"], ["y", "!", "~*", null]]',
     {'{"x": "1", "y": "a"}', '{"x": "2", "y": "a"}', '{"x": "2"}'}},
    {'[["x", "ipmatch", ["1.2.3.4", "10.0.0.0/8"]], ["y", "!", "ipmatch", "::1"]]',
     {'{"x": "10.1.2.3", "y": "::2"}', '{"x": "10.1.2.3", "y": "::1"}',
      '{"x": "1.2.3.4"}', '{"y": "::1"}'}},
}

-- Deep nesting.
local deep = '["x", "==", "1"]'
for _ = 1, 100 do
    deep = "[" .. deep .. "]"
end
insert(RULES, {deep, {'{"x": "1"}', '{"x": "2"}'}})
local deep_or = '["x", "==", "1"]'
for i = 1, 50 do
    deep_or = '["' .. (i % 2 == 0 and "OR" or "!AND") .. '", ' .. deep_or .. ', ["y", "==", "'
        .. i .. '"]]'
end
insert(RULES, {deep_or, {'{"x": "1"}', '{"x": "2"}', '{"y": "50"}', '{"y": "1"}'}})


local function rule_cases()
    local cases = {}
    for _, item in ipairs(RULES) do
        local rule_text, contexts = item[1], item[2] or {"{}"}
        local ctx_list = {}
        for i, ctx in ipairs(contexts) do
            ctx_list[i] = ctx
        end
        insert(cases, case(rule_text, function ()
            local ex = compile(rule_text)
            local results = {}
            for i, ctx_text in ipairs(contexts) do
                results[i] = eval(ex, ctx_text)
            end
            return concat(results)
        end, '"contexts": [' .. concat(ctx_list, ", ") .. "]"))
    end
    return cases
end


local function write_expr()
    local contexts, operators = operator_cases()
    local lines = {"{"}
    list(lines, "contexts", contexts)
    list(lines, "operators", operators)
    list(lines, "rules", rule_cases(), true)
    insert(lines, "}")
    write("expr.json", lines)
end


----------------------------------------------------------------------------
-- regex.json: ngx.re.find(subject, pattern, "jo"), or "joi" for ~*.

-- Whether `pattern` matches, as lua-resty-expr sees it: an error of the
-- match itself (such as a subject that is not UTF-8 after "(*UTF8)") is
-- no match.
local function find(subject, pattern, opts)
    local from = ngx.re.find(subject, pattern, opts)
    return from and "1" or "0"
end


-- The error of compiling `pattern`, if any, without the pattern that
-- ngx.re.find() quotes in it.
local function compile_error(pattern, opts)
    local _, _, err = ngx.re.find("", pattern, opts)
    if not err then
        return nil
    end
    local plain = assert(err:match('^pcre_compile%(%) failed: (.-) in "'), err)
    return plain
end


-- The bytes that `^X$` matches, as a bitmap of 32 bytes in hex.
local function byte_bitmap(pattern, opts)
    local err = compile_error(pattern, opts)
    if err then
        return nil, err
    end
    local bytes = {}
    for k = 0, 31 do
        local bits = 0
        for j = 0, 7 do
            if find(string.char(k * 8 + j), pattern, opts) == "1" then
                bits = bits + 2 ^ j
            end
        end
        bytes[k + 1] = fmt("%02x", bits)
    end
    return concat(bytes)
end


-- Single characters and classes, matched against every byte.
local CLASSES = {
    "a", "A", "_", "-", "\\a", "\\e", "\\f", "\\n", "\\r", "\\t", "\\x", "\\x4", "\\x41",
    "\\x{ff}", "\\x{0}", "\\o{101}", "\\o{0}", "\\0", "\\01", "\\012", "\\07", "\\177",
    "\\377", "\\8", "\\9", "\\10", "\\11", "\\12", "\\cA", "\\ca", "\\cz", "\\c?", "\\c{",
    "\\c1", "\\c@", "\\c[", "\\c\\\\", "\\d", "\\D", "\\w", "\\W", "\\s", "\\S", "\\h",
    "\\H", "\\v", "\\V", "\\N", "(?s)\\N", ".", "(?s).", "(?s:.)", "\\C", "\\i", "\\y",
    "\\F", "\\-", "\\]", "\\_", "[abc]", "[^abc]", "[a-c]", "[^a-c]", "[]a]", "[^]a]",
    "[\\d-z]", "[%--]", "[a-]", "[-a]", "[a-b-c]", "[\\b]", "[\\x00-\\b]",
    "[\\A\\B\\C\\G\\K\\R\\X\\Z\\z\\g\\k]", "[\\1\\7\\8\\9]", "[\\18]", "[\\0]",
    "[\\x41-\\x43]", "[\\o{101}-\\o{103}]", "[\\Q]\\E]", "[\\Q\\E]]", "[\\E]]",
    "[a\\Q-\\Ez]", "[\\Qa-z\\E]", "[a-\\Qz\\E]", "[\\Qa\\E-z]", "[a-\\E\\Ez]", "[\\Q^\\E]",
    "[^\\Q^\\E]", "[\\c]]", "[\\ca-\\cz]", "[\\h]", "[\\v]", "[\\H\\V]", "[^\\s\\S]",
    "[^\\x00-\\xff]", "[\\x80-\\xff]", "[^\\x80-\\xff]", "[\\w-]", "[\\w-z]",
    "[[:alpha:]]", "[[:^alpha:]]", "[[:alnum:]]", "[[:ascii:]]", "[[:blank:]]",
    "[[:cntrl:]]", "[[:digit:]]", "[[:graph:]]", "[[:lower:]]", "[[:^lower:]]",
    "[[:print:]]", "[[:punct:]]", "[[:space:]]", "[[:upper:]]", "[[:^upper:]]",
    "[[:word:]]", "[[:xdigit:]]", "[[:digit:][:upper:]]", "[[:alpha:]-z]",
    "[[:alpha:]\\d]", "[^[:alpha:]]", "[^[:^alpha:]]", "[[:al]", "[a[:digit:]b]",
    "[\\x{41}]", "[\\101]", "[\\i\\j]", "[\\-]", "[\\\\]", "[\\^]", "[\\[]", "[[]", "[a^]",
    "[^^]", "(?i)[^a]", "(?i)a", "(?i)[k-m]", "(?i)[Z-a]", "(?i)[^[:lower:]]",
    "(?i)\\x41", "(?-i)a", "(?i)[\\W]", "(?i)\\W", "(?i)[[:^upper:]]", "[é]",
}

-- Common subjects of the patterns below.
local SUBJECTS = {
    "", "a", "A", "b", "ab", "abc", "ABC", "aBc", "abcabc", "xabcx", "a\nb", "a\n", "\n",
    "\na", "a\r\n", "\r", "123", "a1", "_", " ", "\t", "\11", "a b", "a.b", "a-b", "a\\b",
    "\0", "a\0b", "\233", "\195\169", "\133", "\160", "\255", "x{2}", "x{,3}", "aaa",
    "aaaa", "/api/v1/users/42", "/api/v2/users/x", "foo.jpg", "FOO.JPG",
    "Mozilla/5.0 (X11)", "Bearer abc.DEF-123_", "GET", "get", "127.0.0.1",
    "user@example.com", "v1.20.3", "${x}", "[a]", "(a)", "a|b", "*", "^$", "true",
    "userdata: NULL", "1e+14", "-0", "\1", "\27", "\12", "\7", "S4", "81", "\0018", "\8",
}

local PATTERNS = {
    -- Literals and metacharacters.
    "", "a", "abc", "ABC", "a.c", "a\\.c", "^abc", "abc$", "^abc$", "^$", "^", "$", "x*",
    "a|b", "a|", "|a", "|", "ab|cd|", "(a|b)c", "a(b|c)d", "\\$", "^\\^", "a b", "é", "^é$",
    -- Escapes.
    "\\a", "\\e", "\\f", "\\n", "\\r", "\\t", "\\x", "\\xg", "\\x4", "\\x41", "\\x414",
    "\\x{41}", "\\x{0041}", "\\x{}", "\\x{100}", "\\x{41", "\\x{4g}", "\\x{ff}", "\\xff",
    "\\o{101}", "\\o{}", "\\o", "\\o{8}", "\\o{400}", "\\o{377}", "\\0", "\\01", "\\012",
    "\\0123", "\\08", "\\1", "\\7", "\\8", "\\9", "\\81", "\\18", "\\10", "\\11", "\\177",
    "\\377", "\\400", "\\1234", "(a)\\1", "\\1(a)", "(a)(a)(a)(a)(a)(a)(a)(a)(a)(a)\\10",
    "\\10(a)(a)(a)(a)(a)(a)(a)(a)(a)(a)", "(?:(a))\\2", "(a)\\8", "\\99999999999",
    "\\cA", "\\ca", "\\c?", "\\c{", "\\c", "\\c\\\\", "\\c1", "\\i", "\\j", "\\m", "\\q",
    "\\y", "\\F", "\\I", "\\J", "\\M", "\\O", "\\T", "\\Y", "\\E", "a\\Eb", "\\Q", "a\\Q",
    "\\Qa.b\\E", "\\Qa$", "\\Q\\E", "\\Q\\Ea", "a\\Q\\E*", "\\Q\\E*", "\\Qa\\E+",
    "\\Q(\\E", "\\l", "\\L", "\\u", "\\U", "\\N", "\\N{2}", "\\N{name}", "\\N{2", "\\N+",
    "(?s)\\N", "\\C", "\\C+", "\\d", "\\D", "\\w", "\\W", "\\s", "\\S", "\\h", "\\H",
    "\\v", "\\V", "\\b", "\\B", "\\ba", "a\\b", "\\Ba", "\\A", "\\Aa", "a\\A", "\\z",
    "a\\z", "\\Z", "a\\Z", "\\G", "\\Ga", "a\\G", "\\K", "a\\Kb", "\\R", "\\X", "\\pL",
    "\\p{L}", "\\PL", "\\p", "\\p{", "\\p{Xx}", "\\g{1}", "(a)\\g{1}", "(a)\\g1",
    "(a)\\g-1", "\\g", "\\gx", "\\g{", "\\g{1", "\\g-1", "(a)\\g{-2}", "(?<n>a)\\g{n}",
    "(?<n>a)\\g<n>", "(a)\\g'1'", "\\k<n>", "(?<n>a)\\k<n>", "(?<n>a)\\k'n'",
    "(?<n>a)\\k{n}", "\\kx", "\\k", "\\", "a\\", "\\.", "\\*", "\\\\", "\\/", "\\-", "\\ ",
    "\\#", "\\_", "\\é",
    -- Classes.
    "[abc]", "[^abc]", "[a-c]", "[]a]", "[^]a]", "[]", "[^]", "[a", "[\\]]", "[\\\\]",
    "[a-\\d]", "[a-\\b]", "[z-a]", "[\\N]", "[\\E]", "[\\Q]", "[\\c]", "[a-\\Q]", "[\\Q",
    "[\\u]", "[\\L]", "[\\pL]", "[\\p{L}]", "[[:foo:]]", "[[:^:]]", "[[::]]", "[[.a.]]",
    "[[=a=]]", "[:alpha:]", "[:a]", "[.a.]", "[=a=]", "[[:alpha:]", "[[:al]pha:]]",
    "[a-[:digit:]]", "[[:alpha\\]:]]", "[[:al\\]pha:]]", "[\\x{100}]", "[\\o{400}]",
    "[\\400]", "[\\x{41]", "a|[^\\x00-\\xff]",
    -- Quantifiers.
    "a*", "a+", "a?", "a*?", "a+?", "a??", "a{2}", "a{2,}", "a{2,3}", "a{2,3}?", "a{0}",
    "a{0,0}", "a{,3}", "a{1, 3}", "a{", "a{2", "a{2,", "a{x}", "a**", "a{2}{3}", "a*?+",
    "a+*", "a*+", "a++", "a?+", "a{2}+", "*", "+", "?", "{2}", "{", "a|*", "(*", "(?:*)",
    "x{2,1}", "x{65536}", "x{65535}", "x{65535,}", "x{0,65535}", "(ab)*", "(ab)+",
    "(ab){2}", "(?:a|b)*c", "()*", "(?:)+", "(a*)*", "(a*)+b", "(a|b)*?c", "a(?#c)*",
    "a\\E*", "(?#c)*", "(?#c", "\\b*", "\\B+", "^*", "$?", "\\A+", "\\z*", "\\Z*", "\\G*",
    "(?:^)*a", "(?:$)?", "(?:\\b)+a", "(?:\\b)*", "a{2}?b", "(a{2}){2}",
    -- Groups and options.
    "(a)", "(?:a)", "(?<n>a)", "(?'n'a)", "(?P<n>a)", "(?''a)", "(?P<>a)", "(?<>a)",
    "(?''a)(?P<>b)", "(?<1a>x)", "(?<a-b>x)", "(?<a>x)(?<a>y)", "(?J)(?<a>x)(?<a>y)",
    "(?<a>x)(?J)(?<a>y)", "((?J)(?<a>x))(?<a>y)", "(?<aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa>x)",
    "(?<aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa>x)", "(?<a", "(?'a", "(?P<a",
    "(?P=n)", "(?<n>a)(?P=n)", "(?P>n)", "(?Px)", "(?)", "(?-)", "(?i-)", "(?--i)", "(?i",
    "(?q)", "(?n)", "(?i)*", "(?i)a", "(?-i)a", "a(?i)b", "(a(?i)b|c)", "a(?i)|b",
    "(?i:a)b", "(?i:a|b)c", "(?i-i)a", "(?i)(?-i:a)b", "(?s).", "(?s:.)", "(?x)a b",
    "(?x)a #c\nb", "(?x)a +", "(?x)[ ]", "(?x)\\ ", "(?x)a{2 }", "(?x)( ?i)",
    "(?x)a\\Q b\\E", "(?x)a#", "(?x)\ta", "(?x)a\11b", "(?-x)a b", "(?x)(?-x)a b",
    "(?x)a(?#c) b", "(?U)a+", "(?U)a+?", "(?X)a", "(?X)\\i", "(?X)[\\i]", "(?X)[\\A]",
    "(?X)[\\g]", "(?X)\\A", "(?X)\\_", "(?m)a", "(?m)^a", "(?m)a$", "(?m)^$", "(?m)^a$",
    "(?m)a\n^b", "(?m)(?:^)", "(?m)\\Aa\\Z", "(?m)^\\w+$", "(?m)^(a|b)", "(?m)(^a|^b)c",
    "(?m:^a)", "(", ")", "a)", "(a", "((a)", "(a))", "(?:", "(?<n>", "(?=a)", "(?!a)",
    "a(?=b)", "(?<=a)b", "(?<!a)b", "(?>a)", "(?|a)", "(?|(a)|(b))", "(?(1)a|b)",
    "(a)(?1)", "(?R)", "(?+1)(a)", "(?-1)", "(?&n)(?<n>a)", "(?C)", "(?C1)a", "(?=a",
    "(*FAIL)", "(*F)", "(*ACCEPT)", "(*COMMIT)", "(*:a)", "(*MARK:a)", "(*UTF8)a",
    "(*UCP)a", "(*CR)a", "(*)", "(*x)", "(*a",
    -- Anchors.
    "a$", "a\\Z", "^(a$)+", "^(\\n$){2}", "a$\n", "a\\Z\n", "a$b", "$a", "a$$", "a$|b",
    "(a$|b)", "(a$|b)c", "a$\\z", "^a$|^b$", "(a$)?", "(a$){0}b", "(?:a$|b$)+",
    -- Real-world patterns.
    "^/api/v1/users/\\d+$", "^/api/v[12]/", "\\.(jpg|png|gif)$", "^Mozilla/\\d+\\.\\d+",
    "^Bearer [A-Za-z0-9._-]+$", "^[\\w.+-]+@[\\w-]+\\.[\\w.]+$",
    "^v?(\\d+)\\.(\\d+)(?:\\.(\\d+))?$", "^(GET|POST)$", "^127\\.0\\.0\\.1$",
    "(?i)^mozilla", "^\\$\\{\\w+\\}$", "^\\[a\\]$", "^\\(a\\)$", "^a\\|b$", "^[*+?]$",
    ".*", ".+", "^.*$", "^\\s*$", "\\S+", "^[^/]+/[^/]+$", "(?i)\\.JPG$",
    -- Bytes beyond ASCII.
    "[é]", "\\xe9", "[\\xe9]", "[\\x80-\\xff]", "^.$", "^..$", "^\\xc3\\xa9$",
    -- Case.
    "^a$", "^[a-z]+$", "^[^a]$", "^[[:lower:]]$", "^[[:^lower:]]$", "^\\x41$",
    "^[\\x41]$", "^\\W$", "^(?-i)a$", "^(?i)A$",
}

-- Deep nesting: PCRE allows 250 levels of parentheses.
for _, depth in ipairs({50, 250, 251}) do
    insert(PATTERNS, string.rep("(", depth) .. "a" .. string.rep(")", depth))
    insert(PATTERNS, string.rep("(?:", depth) .. "a" .. string.rep(")", depth))
    insert(PATTERNS, string.rep("(?:", depth) .. "a" .. string.rep("|b)+", depth))
end


local function pattern_case(pattern, subjects)
    local err = compile_error(pattern, "jo")
    assert((err == nil) == (compile_error(pattern, "joi") == nil), pattern)
    if err then
        return '{"pattern": ' .. str(pattern) .. ', "error": ' .. str(err) .. "}"
    end
    local text = '{"pattern": ' .. str(pattern)
    for _, opts in ipairs({"jo", "joi"}) do
        local results = {}
        for i, subject in ipairs(subjects) do
            results[i] = find(subject, pattern, opts)
        end
        text = text .. ', "' .. opts .. '": ' .. str(concat(results))
    end
    return text .. "}"
end


-- Random patterns from the tokens below. A "$" goes only at the end.
local TOKENS = {
    "a", "a", "b", "b", "c", "A", "B", "1", "_", "-", " ", ".", ".", "\\.", "\\d", "\\D",
    "\\w", "\\W", "\\s", "\\S", "\\b", "\\B", "\\n", "\\x41", "\\t", "\\0", "\\cA", "[abc]",
    "[^ab]", "[a-c]", "[A-Z0-9]", "[[:alpha:]]", "[\\d_]", "[^\\n]", "[a-]", "[]a]", "(",
    "(", "(", "(?:", "(?i)", "(?-i)", "(?i:", "(?s)", "(?x)", "(?<n>", ")", ")", ")", "|",
    "|", "*", "*", "+", "+", "?", "*?", "+?", "??", "{2}", "{1,}", "{0,2}", "{1,3}?", "^",
    "\\A", "\\z", "\\G", "{", "}", "]", "\\Q.\\E", "(?#c)", "\\", "#",
}
local SUBJECT_CHARS = {"a", "b", "c", "A", "B", "C", "1", "_", "-", " ", ".", "\n", "\t", "\0",
                       "x", "{", "}"}

local function random_string(chars, max_len)
    local out = {}
    for i = 1, math.random(0, max_len) do
        out[i] = chars[math.random(#chars)]
    end
    return concat(out)
end


local function write_regex()
    local lines = {"{"}

    local classes = {}
    for _, class in ipairs(CLASSES) do
        local pattern = "^" .. class .. "$"
        local jo, err = byte_bitmap(pattern, "jo")
        if err then
            insert(classes, '{"pattern": ' .. str(pattern) .. ', "error": ' .. str(err) .. "}")
        else
            local joi = assert(byte_bitmap(pattern, "joi"))
            insert(classes, '{"pattern": ' .. str(pattern) .. ', "jo": "' .. jo
                   .. '", "joi": "' .. joi .. '"}')
        end
    end
    list(lines, "bytes", classes)

    local subjects = {}
    for i, subject in ipairs(SUBJECTS) do
        subjects[i] = '"' .. hex(subject) .. '"'
    end
    list(lines, "subjects", subjects)
    local patterns = {}
    for _, pattern in ipairs(PATTERNS) do
        insert(patterns, pattern_case(pattern, SUBJECTS))
    end
    list(lines, "patterns", patterns)

    local random_subjects = {"", "a", "\n", "aa", "a\n", "A"}
    while #random_subjects < 32 do
        insert(random_subjects, random_string(SUBJECT_CHARS, 6))
    end
    subjects = {}
    for i, subject in ipairs(random_subjects) do
        subjects[i] = '"' .. hex(subject) .. '"'
    end
    list(lines, "random_subjects", subjects)

    -- [pattern, caseless, results], where results is null if PCRE rejects
    -- the pattern.
    local cases = {}
    for _ = 1, 800 do
        local pattern = random_string(TOKENS, 8)
        if math.random() < 0.15 then
            pattern = pattern .. "$"
        end
        local opts = math.random() < 0.3 and "joi" or "jo"
        local results = "null"
        if not compile_error(pattern, opts) then
            local bits = {}
            for i, subject in ipairs(random_subjects) do
                bits[i] = find(subject, pattern, opts)
            end
            results = '"' .. concat(bits) .. '"'
        end
        insert(cases, "[" .. str(pattern) .. ", " .. tostring(opts == "joi") .. ", "
                      .. results .. "]")
    end
    list(lines, "random", cases, true)
    insert(lines, "}")
    write("regex.json", lines)
end


----------------------------------------------------------------------------
-- ip.json: [["ip", "ipmatch", operand]] against {"ip": subject}.

local IP_OPERANDS = {
    '"127.0.0.1"', '"127.0.0.0/8"', '"127.0.0.0/24"', '"10.0.0.0/33"', '"128.0.0.0/1"',
    '"0.0.0.0/0"', '"1.2.3.4/0"', '"1.2.3.4/-0"', '"1.2.3.4/32"', '"1.2.3.4/31"',
    '"1.2.3.4/24.5"', '"1.2.3.4/24.4999"', '"1.2.3.4/23.5"', '"1.2.3.4/0.4"',
    '"1.2.3.4/0.5"', '"1.2.3.4/0x18"', '"1.2.3.4/ 24"', '"1.2.3.4/24 "', '"1.2.3.4/abc"',
    '"1.2.3.4/"', '"1.2.3.4/inf"', '"1.2.3.4/-inf"', '"1.2.3.4/64"', '"1.2.3.4/-8"',
    '"1.2.3.4/1e1"', '"1.2.3.4/24/8"', '"1.2.3.4/nan"', '"1.2.3.4/32.0"', '"1.2.3.4/033"',
    '"::1"', '"::1/128"', '"::/0"', '"::1/0"', '"fe80::/10"', '"fe80::1/64"',
    '"2001:db8::/32"', '"2001:db8::/33"', '"2001:db8::/48"', '"2001:db8::/96.5"',
    '"2001:db8::/64.5"', '"2001:db8::/129"', '"2001:db8::/200"', '"2001:db8::/-1"',
    '"2001:db8::/inf"', '"2001:db8::/-inf"', '"2001:db8::/0.5"', '"::1/nan"',
    '"[::1]"', '"[::1]/127"', '"::ffff:1.2.3.4"', '"::ffff:1.2.3.4/120"', '"1::"',
    '"1:2:3:4:5:6:7:8"', '"1:2:3:4:5:6:1.2.3.4"', '"FE80::1"', '"fe80::1%eth0"',
    '"01.2.3.4"', '"1.2.3.04"', '"1.2.3.400"', '"1.2.3"', '"1.2.3.4.5"', '" 1.2.3.4"',
    '"1.2.3.4 "', '"::1::"', '"1:::2"', '"12345::"', '":1::"', '"1:2:3:4:5:6:7:8:9"',
    '"1:2:3:4:5:6:7::"', '"::1:2:3:4:5:6:7"', '"::1:2:3:4:5:6:7:8"', '"1::2:3:4:5:6:7:8"',
    '"::1.2.3.4"', '"::1.2.3"', '"1:2:3:4:5:6:7:1.2.3.4"', '"::1:2:3:4:5:6:1.2.3.4"',
    '"[::1"', '"::1]"', '"[]"', '"[1.2.3.4]"', '"localhost"', '""', '"/24"',
    '"1.2.3.4\\u0000junk"', '"[::1\\u0000x]"', '"[::1]\\u0000"', '"0.0.0.0"',
    '"255.255.255.255"', '"256.0.0.0"', '"0x1.2.3.4"',
    '["1.2.3.4", "::1"]', '["10.0.0.0/8", "192.168.0.0/16", "172.16.0.0/12"]',
    '["1.2.3.4", "1.2.3.4/32", "1.2.3.0/24", "1.2.0.0/16"]', '["1.2.3.400", 5]',
    '[5, "1.2.3.400"]', '["1.2.3.4", 5]', '[]', '{}', '{"a": "1.2.3.4"}', '5', 'true',
    'false', 'null', '["1.2.3.4", null]', '[["1.2.3.4"]]',
}
local IP_SUBJECTS = {
    "1.2.3.4", "1.2.3.5", "1.2.3.200", "1.2.4.4", "1.3.3.4", "2.2.3.4", "127.0.0.1",
    "127.255.255.255", "128.0.0.1", "10.1.1.1", "10.255.255.255", "11.0.0.1",
    "192.168.1.1", "172.16.5.4", "172.32.0.1", "200.1.1.1", "0.0.0.0", "255.255.255.255",
    "::1", "::2", "[::1]", "::", "fe80::1", "fe80::1:2", "febf::", "fec0::", "2001:db8::1",
    "2001:db8:7fff::", "2001:db8:8000::", "2001:db8:0:ffff::", "2001:db8:0:0:8000::",
    "2001:db8:0:0:0:0:1:0", "2001:db9::", "2001:db8:ffff::", "::ffff:1.2.3.4",
    "::ffff:1.2.3.5", "::ffff:1.2.3.255", "1:2:3:4:5:6:7:8", "1:2:3:4:5:6:102:304",
    "FE80::1", "1.2.3.4\0x", "[::1\0x]", "1.2.3.4 ", "abc", "", "01.2.3.4", "1::",
    "::1.2.3.4", "0:0:0:0:0:0:0:1", "[1.2.3.4]",
}


local function write_ip()
    local lines = {"{"}
    local subjects = {}
    for i, subject in ipairs(IP_SUBJECTS) do
        subjects[i] = str(subject)
    end
    list(lines, "subjects", subjects)
    local cases = {}
    for _, operand in ipairs(IP_OPERANDS) do
        local rule_text = '[["ip", "ipmatch", ' .. operand .. "]]"
        local ex, status, err = compile(rule_text)
        local text = '{"operand": ' .. operand
        if status == "throw" then
            text = text .. ', "throw": true}'
        elseif status == "error" then
            text = text .. ', "error": ' .. str(err) .. "}"
        else
            local results = {}
            for i, subject in ipairs(IP_SUBJECTS) do
                results[i] = eval(ex, '{"ip": ' .. str(subject) .. "}")
            end
            text = text .. ', "results": "' .. concat(results) .. '"}'
        end
        insert(cases, text)
    end
    list(lines, "cases", cases, true)
    insert(lines, "}")
    write("ip.json", lines)
end


----------------------------------------------------------------------------
-- numbers.json: tonumber() of strings, and tostring() of numbers.

local function repr(n)
    return fmt("%.17g", n)
end

local TONUMBER = {
    "10", " 10 ", "\t10\n", "+5", "-5", "0x10", "0X1F", "0x", "0x.8", "0x1p4", "0x1P-1",
    "1e2", "1E2", "1e", "1e+", ".5", "5.", ".", "", " ", "inf", "-inf", "INF", "Infinity",
    "-Infinity", "nan", "NaN", "-nan", "+nan", "infinity ", "infx", "infini", " inf",
    "0b101", "0B11", "0b", "0b2", "0b1.1", "0b1e1", "1LL", "1ULL", "1i", "1u", "010",
    "1 2", "1e2.5", "1e999", "1e1048576", "1e1048575", "1e-1048576", "-0", "0.1",
    "1.5e+3", "1_000", "0x1.8p1", "123456789012345678901234567890", "4.35",
    "0x7fffffffffffffffff", "1e-400", "+inf", "+0x10", "-0x10", "0x-1", "--1", "+-1",
    "\v1", "\f1", "1\0", "\0", "١", "0e0", "00", "00.5", "0..5", "1.2.3", "0x1e", "0x1E2",
    "0x1p", "0x1p+", "0x.p1", "0x1.", "0x.1", "0x1.fffffffffffffp1023", "0x1p1024",
    "0x1p-1074", "0x1p-1075", "0x1.8p-1075", "0x3p-1076", "0x1p-1022",
    "0x0.0000000000001p-1022", "4.9e-324", "2.4703282292062327e-324",
    "2.4703282292062328e-324", "2.2250738585072011e-308", "2.2250738585072014e-308",
    "1.7976931348623157e308", "1.7976931348623158e308", "1.7976931348623159e308",
    "9007199254740993", "9007199254740992.5", "18446744073709551615",
    "18446744073709551616", "2147483647", "2147483648", "-2147483648", "-2147483649",
    "4294967295", "4294967296", "1234567890", "9999999999", "0000000000000000000001",
    "0.000000000000000000000000000001", "100000000000000000000000",
    "0x123456789abcdef0123", "0xffffffffffffffff", "0x10000000000000000",
    "0x8000000000000001", "0x0.8000000000000001p1", "1." .. string.rep("0", 30) .. "1",
    "0." .. string.rep("0", 400) .. "1e400", "1" .. string.rep("0", 400) .. "e-400",
    string.rep("9", 830), "0." .. string.rep("9", 830), string.rep("1", 801) .. "5",
    "1" .. string.rep("0", 799) .. "1" .. "e-799", "123.456e-300", "0.5e-323",
    "7.4109846876186981626485318930233205854758970392148714663837852375101326090531312779794975454245398856969484704316857659638998506553390969459816219401617281718945106978546710679176872575177347315553307795408549809608457500958111373034747658096871009590975442271004757307809711118935784838675653998783503015228055934046593739791790738723868299395818481660169122019456499931289798411362062484498678713572180352209017023903285791732520220528974020802906854021606612375549983402671300035812486479041385743401875520901590172592547146296175134159774938718574737870961645638908718119841271673056017045493004705269590165763776884908267986972573366521765567941072508764337560846003984904972149117463085539556354188641513168478436313080237596295773983001708984375e-324",
}
local TOSTRING = {
    0, -0.0, 1, -1, 0.1, 1 / 3, 2 / 3, 1e14, 1e15, 1e16, 123456789012345,
    99999999999999.5, 999999999999999, 99999999999999.4, 1e-4, 1e-5, 0.00012345678901234,
    1.5, 2.5, 0.5, 1e21, 1e22, 1e100, 1e300, 5e-324, 2.2250738585072014e-308,
    1.7976931348623157e308, 1 / 0, -1 / 0, 0 / 0, 2 ^ 53, 2 ^ 63, 2 ^ 64, -2 ^ 63,
    12345678901234.5, 12345678901235.5, 10000000000000.5, 10000000000001.5,
    0.30000000000000004, 1e-300, 123456.789, 3.14159265358979, 100, 1e2, 255, 65535,
    4294967296, 0.000001, 0.0000001, 1234567890123.45,
}


local function random_double()
    local u = ffi.new("union { uint64_t u; double d; }")
    local hi = math.random(0, 0xffff) * 65536 + math.random(0, 0xffff)
    local lo = math.random(0, 0xffff) * 65536 + math.random(0, 0xffff)
    u.u = ffi.cast("uint64_t", hi) * 4294967296ULL + lo
    return u.d
end


local function write_numbers()
    local lines = {"{"}
    local strings = {}
    for _, s in ipairs(TONUMBER) do
        insert(strings, s)
    end
    local chars = {"0", "1", "5", "9", ".", "e", "E", "+", "-", "x", "a", "f", "p", "P", "b",
                   "n", "i", " "}
    for _ = 1, 400 do
        insert(strings, random_string(chars, 10))
    end
    local cases = {}
    for _, s in ipairs(strings) do
        local n = tonumber(s)
        insert(cases, "[" .. str(s) .. ", " .. (n and str(repr(n)) or "null") .. "]")
    end
    list(lines, "tonumber", cases)

    local numbers = {}
    for _, n in ipairs(TOSTRING) do
        insert(numbers, n)
    end
    for _ = 1, 200 do
        insert(numbers, random_double())
        insert(numbers, math.random(0, 999999) / 10 ^ math.random(0, 20)
                        * 10 ^ math.random(0, 20))
    end
    cases = {}
    for _, n in ipairs(numbers) do
        insert(cases, "[" .. str(repr(n)) .. ", " .. str(tostring(n)) .. "]")
    end
    list(lines, "tostring", cases, true)
    insert(lines, "}")
    write("numbers.json", lines)
end


----------------------------------------------------------------------------
-- ipmatcher.json: parse_ipv4(), parse_ipv6(), and the matchers of new()
-- with match() and match_bin(). A result of match() is "1" or "0" for true or
-- false, and "I" for false with an error: the subject is not an address.

local PARSE = {
    "0.0.0.0", "1.2.3.4", "127.0.0.1", "192.168.1.1", "255.255.255.255", "256.0.0.0",
    "1.2.3", "1.2.3.4.5", "01.2.3.4", "1.2.3.04", "1.2.3.4 ", " 1.2.3.4", "1.2.3.4.",
    ".1.2.3.4", "1..2.3", "0x1.2.3.4", "1.2.3.-1", "+1.2.3.4", "1.2.3.4/24", "1.2.3.4:80",
    "[1.2.3.4]", "1.2.3.4\0x", "1.2.3.4\0", "\0" .. "1.2.3.4", "::", "::1", "1::",
    "fe80::1", "FE80::1", "2001:db8::1", "2001:0db8:85a3:0000:0000:8a2e:0370:7334",
    "::ffff:1.2.3.4", "1:2:3:4:5:6:7:8", "1:2:3:4:5:6:1.2.3.4", "1:2:3:4:5:6:7::",
    "::2:3:4:5:6:7:8", "::ffff", "[::1]", "[fe80::1]", "0:0:0:0:0:0:0:1", "[::1\0x]",
    "::1::", "1:::2", "12345::", ":1::", "1:2:3:4:5:6:7:8:9", "1:2:3:4:5:6:7", "::1.2.3",
    "::1.2.3.04", "1:2:3:4:5:6:7:1.2.3.4", "fe80::1%eth0", "[::1", "::1]", "[]", "[",
    "]", "[[::1]]", "::1/128", "g::1", "::ffff:256.1.1.1", "[::1]\0", "::1 ", " ::1",
    "", "localhost", "abc", "1",
}

local MATCHERS = {
    '["127.0.0.1", "127.0.0.2", "192.168.0.0/16"]', '["::1", "fe80::/32"]',
    '["fe80::/8"]', '["::/0", "0.0.0.0/0"]', '["192.168.0.0/16", "192.0.0.0/16"]',
    '["2409:8928:6a00::/39", "2409:8928:a000::/39"]',
    '["2001:0db8:85a3:0000:0000:8a2e:0370:7334"]', '["::ffff:192.0.2.128"]',
    '["1.2.3.4", "1.2.3.4"]', '["1.2.3.0/24", "1.2.3.4/24", "1.2.3.4/24.0"]',
    '["1.2.3.4/24", "1.2.3.4/56"]', '["10.0.0.0/8", "192.168.0.0/16", "172.16.0.0/12"]',
    '["1.2.3.4", "1.2.3.4/32", "1.2.3.0/24", "1.2.0.0/16"]', '["::1", "::1/128", "[::1]"]',
    '["2001:db8::/32", "2001:db8::/33", "2001:db8::/64", "2001:db8::/96", "2001:db8::/127"]',
    '["2001:db8::/95", "2001:db8::/97", "2001:db8::/129"]',
    '["2001:db8::/32.5", "2001:db8::/64.4", "2001:db8::/0.5"]', '["1.2.3.4", "::1"]',
    '["1.2.3.4", "1.2.3.400"]', '["1.2.3.400", "1.2.3.4/nan"]',
    '["1.2.3.4/nan", "1.2.3.400"]', '["::1", "localhost", "1.2.3.4"]', '[]',
}

local MATCH_SUBJECTS = {
    "2409:8928:6a00:2a57:1:1:d823:4521", "2409:8928:6a01::", "2409:8928:a0f8::",
    "2409:8928:a100::", "2409:8928:a200::", "192.0.1.100", "192.168.0.0",
    "192.167.255.255", "fe80::", "fe81::", "ff80::", "2001:db8::", "2001:db8::ffff:ffff",
    "2001:db8::1:0:0", "2001:db8:0:0:1::", "2001:db8:1::", "2001:db8::2",
    "2001:db8::3", "::ffff:c000:0280", "::ffff:192.0.2.128",
    "2001:db8:85a3::8a2e:370:7334",
}

-- binary addresses, in hex
local BIN_SUBJECTS = {
    "7f000001", "7f000002", "0a010101", "c0a80101", "c0a80016", "b6a80016", "01020304",
    "00000000", "ffffffff", "00000000000000000000000000000001",
    "00000000000000000000000000000002", "fe800000000000000000000000000001",
    "fe810000000000000000000000000000", "ff800000000000000000000000000000",
    "20010db8000000000000000000000001", "20010db8000080000000000000000000",
    "00000000000000000000ffff01020304", "", "7f", "7f0000", "7f00000100",
    "0000000000000000000000000000000100",
}


local function unhex(s)
    return (s:gsub("..", function (h) return string.char(tonumber(h, 16)) end))
end


local function parse_case(s)
    local v4 = ipmatcher.parse_ipv4(s)
    local v6 = ipmatcher.parse_ipv6(s)
    local v6_text = "false"
    if v6 then
        local words = {}
        for i, word in ipairs(v6) do
            words[i] = fmt("%.0f", word)
        end
        v6_text = "[" .. concat(words, ", ") .. "]"
    end
    return "[" .. str(s) .. ", " .. (v4 and fmt("%.0f", v4) or "false") .. ", "
           .. v6_text .. "]"
end


local function match_result(m, method, subject)
    local ok, res, err = pcall(m[method], m, subject)
    if not ok then
        return "E"
    end
    if res then
        return "1"
    end
    return err and "I" or "0"
end


local function matcher_case(entries_text, subjects)
    local text = '{"entries": ' .. entries_text
    local ok, m, err = pcall(ipmatcher.new, decode(entries_text))
    if not ok then
        return text .. ', "throw": true}'
    end
    if not m then
        return text .. ', "error": ' .. str(err) .. "}"
    end
    local results = {}
    for i, subject in ipairs(subjects) do
        results[i] = match_result(m, "match", subject)
    end
    local bin = {}
    for i, subject in ipairs(BIN_SUBJECTS) do
        bin[i] = match_result(m, "match_bin", unhex(subject))
    end
    return text .. ', "results": "' .. concat(results) .. '", "bin": "' .. concat(bin)
           .. '"}'
end


local function write_ipmatcher()
    local lines = {"{"}
    local cases = {}
    for _, s in ipairs(PARSE) do
        insert(cases, parse_case(s))
    end
    list(lines, "parse", cases)

    local subjects = {}
    for _, subject in ipairs(IP_SUBJECTS) do
        insert(subjects, subject)
    end
    for _, subject in ipairs(MATCH_SUBJECTS) do
        insert(subjects, subject)
    end
    local texts = {}
    for i, subject in ipairs(subjects) do
        texts[i] = str(subject)
    end
    list(lines, "subjects", texts)
    texts = {}
    for i, subject in ipairs(BIN_SUBJECTS) do
        texts[i] = str(subject)
    end
    list(lines, "bin_subjects", texts)

    -- each string operand of ip.json alone, then lists of entries
    cases = {}
    for _, operand in ipairs(IP_OPERANDS) do
        if operand:sub(1, 1) == '"' then
            insert(cases, matcher_case("[" .. operand .. "]", subjects))
        end
    end
    for _, entries in ipairs(MATCHERS) do
        insert(cases, matcher_case(entries, subjects))
    end
    list(lines, "matchers", cases, true)
    insert(lines, "}")
    write("ipmatcher.json", lines)
end


write_expr()
write_regex()
write_ip()
write_numbers()
-- last, so that the random cases of the others do not change
write_ipmatcher()
