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
local xmlhandler   = require("xmlhandler.tree")
local error        = error
local ipairs       = ipairs
local str_byte     = string.byte
local str_char     = string.char
local str_find     = string.find
local str_format   = string.format
local str_gmatch   = string.gmatch
local str_gsub     = string.gsub
local str_match    = string.match
local str_sub      = string.sub
local tonumber     = tonumber

local SLASH = str_byte("/")

local ATTR_PATTERNS = {
    '%f[%w-:_]([%w-:_]+)%s*=%s*"(.-)"',
    "%f[%w-:_]([%w-:_]+)%s*=%s*'(.-)'",
}

local ENTITIES = {
    lt = "<",
    gt = ">",
    amp = "&",
    quot = '"',
    apos = "'",
}

-- brackets inside these parts of a DOCTYPE have no meaning
local DOCTYPE_CLOSERS = {
    ['"'] = '"',
    ["'"] = "'",
    ["<!--"] = "-->",
    ["<?"] = "?>",
}

local _M = {}


local function noop() end


local function raise(msg, pos)
    error(str_format("%s [char=%d]\n", msg, pos), 0)
end


local function decode_entity(name)
    local code = tonumber(str_match(name, "^#(%d+)$"))
                 or tonumber(str_match(name, "^#x(%x+)$") or "", 16)
    if code then
        return code < 256 and str_char(code) or nil
    end
    return ENTITIES[name]
end


local function unescape(s)
    return (str_gsub(s, "&(#?%w+);", decode_entity))
end


local function trim(s)
    local from = str_find(s, "%S")
    return from and str_match(s, "^.*%S", from) or ""
end


local function parse_attrs(s)
    local attrs
    for _, pattern in ipairs(ATTR_PATTERNS) do
        for name, value in str_gmatch(s, pattern) do
            attrs = attrs or {}
            attrs[name] = unescape(value)
        end
    end
    if attrs then
        -- xml2lua drops this name
        attrs._ = nil
    end
    return attrs
end


-- position of the ">" that ends a DOCTYPE; pos is behind its "<"
local function find_doctype_end(data, pos)
    local in_subset = false
    while true do
        local at, _, token = str_find(data, "([\"'<>%[%]])", pos)
        if not at then
            return nil
        end
        if token == ">" and not in_subset then
            return at
        end

        if token == "[" then
            in_subset = true
        elseif token == "]" then
            in_subset = false
        elseif token == "<" then
            token = str_match(data, "^<!%-%-", at) or str_match(data, "^<%?", at)
        end

        local closer = token and DOCTYPE_CLOSERS[token]
        if closer then
            _, at = str_find(data, closer, at + #token, true)
            if not at then
                return nil
            end
        end
        pos = at + 1
    end
end


-- skip a declaration, processing instruction, comment or DOCTYPE, or add the
-- text of a CDATA section; returns the position of its last character
local function parse_special(data, tag, lt, handler)
    local _, last
    if str_sub(tag, 1, 1) == "?" then
        if lt ~= 1 and str_find(tag, "^%?xml%s") then
            raise("XMLDecl not at start of document", lt)
        end
        _, last = str_find(data, "?>", lt + 2, true)

    elseif str_sub(tag, 1, 3) == "!--" then
        _, last = str_find(data, "-->", lt + 4, true)

    elseif str_sub(tag, 1, 8) == "![CDATA[" then
        _, last = str_find(data, "]]>", lt + 9, true)
        if last then
            handler:text(str_sub(data, lt + 9, last - 3))
        end

    elseif str_sub(tag, 1, 8) == "!DOCTYPE" then
        last = find_doctype_end(data, lt + 1)
    end

    if not last then
        raise("Error Parsing XML", lt)
    end
    return last
end


-- Parse an XML document into the table built by xmlhandler.tree. xml2lua gives
-- the same result, but its patterns backtrack over the whole input.
-- Throws on malformed input.
function _M.parse(data)
    local handler = xmlhandler:new()
    handler.parseAttributes = true
    -- the handler reduces the whole tree after each top-level element, so do it
    -- once at the end instead
    handler.reduce = noop

    local stack = {}
    local depth = 0
    local pos = 1
    while true do
        local lt = str_find(data, "<", pos, true)
        local gt = lt and str_find(data, ">", lt + 1, true)
        if not gt then
            if lt or str_find(data, "%S", pos) then
                raise("Error Parsing XML", pos)
            end
            if depth > 0 then
                raise("Incomplete XML Document", pos)
            end
            handler.reduce = nil
            handler:reduce(handler.root)
            return handler.root
        end

        local text = unescape(trim(str_sub(data, pos, lt - 1)))
        if text ~= "" then
            handler:text(text)
        end

        local tag = str_sub(data, lt + 1, gt - 1)
        if str_find(tag, "^[?!]") then
            gt = parse_special(data, tag, lt, handler)

        elseif str_byte(tag) == SLASH then
            local name = str_match(tag, "^/(%S*)")
            if depth == 0 or stack[depth] ~= name then
                raise("Unbalanced Tag (/" .. name .. ")", pos)
            end
            if parse_attrs(tag) then
                raise("End Tag Attributes Invalid (/" .. name .. ")", pos)
            end
            depth = depth - 1
            handler:endtag({name = name}, lt)

        else
            local closed = str_byte(tag, -1) == SLASH
            if closed then
                tag = str_sub(tag, 1, -2)
            end
            local elem = {name = str_match(tag, "^%S*"), attrs = parse_attrs(tag)}
            handler:starttag(elem)
            if closed then
                handler:endtag(elem, lt)
            else
                depth = depth + 1
                stack[depth] = elem.name
            end
        end
        pos = gt + 1
    end
end


return _M
