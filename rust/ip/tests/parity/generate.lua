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

-- Records how lua-resty-ipmatcher 0.6.1, the IP matcher of APISIX 3.21.0,
-- parses and matches standard addresses and networks, for the parity tests
-- of apisix-ip (tests/parity.rs). Prefix lengths are integers in range, and
-- no text has a NUL byte: apisix-ip refuses the others. It runs on
-- apisix-runtime:
--
--   resty -I <lua-resty-ipmatcher> generate.lua <output directory>
--
-- It writes ipmatcher.json. A result has one character for each subject:
-- "1" or "0" for true or false, and "I" for false with an error, when the
-- subject is not an address.

local cjson = require("cjson.safe")
local bit = require("bit")
local ipmatcher = require("resty.ipmatcher")

local fmt = string.format
local insert = table.insert
local concat = table.concat

local out_dir = arg[1] or "."
if cjson.encode_escape_forward_slash then
    cjson.encode_escape_forward_slash(false)
end


local function str(s)
    return assert(cjson.encode(s))
end


local function decode(text)
    local value, err = cjson.decode(text)
    if err then
        error("bad JSON: " .. text .. ": " .. err)
    end
    return value
end


local function unhex(s)
    return (s:gsub("..", function (h) return string.char(tonumber(h, 16)) end))
end


-- Writes a list of JSON texts, one per line.
local function list(lines, key, items, last)
    insert(lines, '"' .. key .. '": [')
    for i, item in ipairs(items) do
        insert(lines, item .. (i < #items and "," or ""))
    end
    insert(lines, "]" .. (last and "" or ","))
end


-- Strings for parse_ipv4() and parse_ipv6().
local PARSE = {
    "0.0.0.0", "1.2.3.4", "127.0.0.1", "192.168.1.1", "255.255.255.255", "256.0.0.0",
    "1.2.3", "1.2.3.4.5", "01.2.3.4", "1.2.3.04", "1.2.3.4 ", " 1.2.3.4", "1.2.3.4.",
    ".1.2.3.4", "1..2.3", "0x1.2.3.4", "1.2.3.-1", "+1.2.3.4", "1.2.3.4/24", "1.2.3.4:80",
    "[1.2.3.4]", "::", "::1", "1::", "fe80::1", "FE80::1", "2001:db8::1",
    "2001:0db8:85a3:0000:0000:8a2e:0370:7334", "::ffff:1.2.3.4", "1:2:3:4:5:6:7:8",
    "1:2:3:4:5:6:1.2.3.4", "1:2:3:4:5:6:7::", "::2:3:4:5:6:7:8", "::ffff", "[::1]",
    "[fe80::1]", "0:0:0:0:0:0:0:1", "::1::", "1:::2", "12345::", ":1::", "1:2:3:4:5:6:7:8:9",
    "1:2:3:4:5:6:7", "::1.2.3", "::1.2.3.04", "1:2:3:4:5:6:7:1.2.3.4", "fe80::1%eth0",
    "[::1", "::1]", "[]", "[", "]", "[[::1]]", "::1/128", "g::1", "::ffff:256.1.1.1",
    "::1 ", " ::1", "", "localhost", "abc", "1",
}

-- Lists of entries. Each is either valid, or has an invalid address, which
-- both libraries refuse with the same message.
local MATCHERS = {
    '["127.0.0.1", "127.0.0.2", "192.168.0.0/16"]', '["::1", "fe80::/32"]', '["fe80::/8"]',
    '["::/0", "0.0.0.0/0"]', '["192.168.0.0/16", "192.0.0.0/16"]',
    '["2409:8928:6a00::/39", "2409:8928:a000::/39"]',
    '["2001:0db8:85a3:0000:0000:8a2e:0370:7334"]', '["::ffff:192.0.2.128"]',
    '["1.2.3.4", "1.2.3.4"]', '["1.2.3.0/24", "1.2.3.4/24"]',
    '["10.0.0.0/8", "192.168.0.0/16", "172.16.0.0/12"]',
    '["1.2.3.4", "1.2.3.4/32", "1.2.3.0/24", "1.2.0.0/16"]', '["::1", "::1/128", "[::1]"]',
    '["2001:db8::/32", "2001:db8::/33", "2001:db8::/64", "2001:db8::/96", "2001:db8::/127"]',
    '["[2001:db8::]/48", "[::1]/127"]', '["::ffff:1.2.3.4/120"]', '["1.2.3.4", "::1"]', '[]',
    '["1.2.3.4", "1.2.3.400"]', '["::1", "localhost", "1.2.3.4"]', '["1.2.3.400/24"]',
    '["fe80::1%eth0"]', '["[1.2.3.4]"]', '["/24"]', '[""]', '["1:2:3:4:5:6:7:8:9/64"]',
    '["[::1"]', '["01.2.3.4/8"]',
}

local SUBJECTS = {
    "1.2.3.4", "1.2.3.5", "1.2.3.200", "1.2.4.4", "1.3.3.4", "2.2.3.4", "127.0.0.1",
    "127.0.0.2", "127.255.255.255", "128.0.0.1", "10.1.1.1", "10.255.255.255", "11.0.0.1",
    "192.168.1.1", "192.0.1.100", "192.168.0.0", "192.167.255.255", "172.16.5.4",
    "172.32.0.1", "200.1.1.1", "0.0.0.0", "255.255.255.255", "::1", "::2", "[::1]", "::",
    "fe80::", "fe80::1", "fe80::1:2", "fe81::", "febf::", "fec0::", "ff80::", "2001:db8::",
    "2001:db8::1", "2001:db8::2", "2001:db8::3", "2001:db8:7fff::", "2001:db8:8000::",
    "2001:db8:0:ffff::", "2001:db8:0:0:8000::", "2001:db8:0:0:0:0:1:0", "2001:db9::",
    "2001:db8:ffff::", "2001:db8::ffff:ffff", "2001:db8::1:0:0", "2001:db8:1::",
    "2409:8928:6a00:2a57:1:1:d823:4521", "2409:8928:6a01::", "2409:8928:a0f8::",
    "2409:8928:a100::", "2409:8928:a200::", "::ffff:1.2.3.4", "::ffff:1.2.3.5",
    "::ffff:1.2.3.255", "::ffff:c000:0280", "::ffff:192.0.2.128",
    "2001:db8:85a3::8a2e:370:7334", "1:2:3:4:5:6:7:8", "FE80::1", "1.2.3.4 ", "abc", "",
    "01.2.3.4", "1::", "::1.2.3.4", "0:0:0:0:0:0:0:1", "[1.2.3.4]", "1.2.3.4/24",
}

-- Binary addresses, in hex.
local BIN_SUBJECTS = {
    "7f000001", "7f000002", "0a010101", "c0a80101", "c0a80016", "b6a80016", "01020304",
    "00000000", "ffffffff", "00000000000000000000000000000001",
    "00000000000000000000000000000002", "fe800000000000000000000000000001",
    "fe810000000000000000000000000000", "ff800000000000000000000000000000",
    "20010db8000000000000000000000001", "20010db8000080000000000000000000",
    "00000000000000000000ffff01020304", "", "7f", "7f0000", "7f00000100",
    "0000000000000000000000000000000100",
}

-- Every prefix length of one network of each family, against its address
-- with each of its bits flipped.
local V4_BASE = {192, 168, 137, 201}
local V6_BASE = {0x2001, 0x0db8, 0x85a3, 0x1234, 0x5678, 0x8a2e, 0x0370, 0x7334}


local function v4_text(octets)
    return concat(octets, ".")
end


local function v6_text(groups)
    local hex = {}
    for i, g in ipairs(groups) do
        hex[i] = fmt("%x", g)
    end
    return concat(hex, ":")
end


-- The address with the bit `k` flipped, counting from the lowest bit.
local function flip(base, bits, k)
    local copy = {}
    for i, v in ipairs(base) do
        copy[i] = v
    end
    local i = #base - math.floor(k / bits)
    copy[i] = bit.bxor(copy[i], bit.lshift(1, k % bits))
    return copy
end


local function sweep_subjects()
    local subjects = {v4_text(V4_BASE), v6_text(V6_BASE)}
    for k = 0, 31 do
        insert(subjects, v4_text(flip(V4_BASE, 8, k)))
    end
    for k = 0, 127 do
        insert(subjects, v6_text(flip(V6_BASE, 16, k)))
    end
    return subjects
end


local function sweep_matchers()
    local matchers = {}
    for len = 0, 32 do
        insert(matchers, str({v4_text(V4_BASE) .. "/" .. len}))
    end
    for len = 0, 128 do
        insert(matchers, str({v6_text(V6_BASE) .. "/" .. len}))
    end
    return matchers
end


local function parse_case(s)
    local v4 = ipmatcher.parse_ipv4(s)
    local v6 = ipmatcher.parse_ipv6(s)
    local v6_words = "false"
    if v6 then
        local words = {}
        for i, word in ipairs(v6) do
            words[i] = fmt("%.0f", word)
        end
        v6_words = "[" .. concat(words, ", ") .. "]"
    end
    return "[" .. str(s) .. ", " .. (v4 and fmt("%.0f", v4) or "false") .. ", "
           .. v6_words .. "]"
end


local function match_result(m, method, subject)
    local res, err = m[method](m, subject)
    if res then
        return "1"
    end
    return err and "I" or "0"
end


local function matcher_case(entries_text, subjects)
    local text = '{"entries": ' .. entries_text
    local m, err = ipmatcher.new(decode(entries_text))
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


local lines = {"{"}
local cases = {}
for _, s in ipairs(PARSE) do
    insert(cases, parse_case(s))
end
list(lines, "parse", cases)

local subjects = {}
for _, subject in ipairs(SUBJECTS) do
    insert(subjects, subject)
end
for _, subject in ipairs(sweep_subjects()) do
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

cases = {}
for _, entries in ipairs(MATCHERS) do
    insert(cases, matcher_case(entries, subjects))
end
for _, entries in ipairs(sweep_matchers()) do
    insert(cases, matcher_case(entries, subjects))
end
list(lines, "matchers", cases, true)
insert(lines, "}")

local f = assert(io.open(out_dir .. "/ipmatcher.json", "w"))
f:write(concat(lines, "\n"), "\n")
f:close()
