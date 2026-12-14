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

--- The record of the ssl-session-ticket plugin.
--
-- The record is the plugin metadata `/apisix/plugin_metadata/ssl-session-ticket`,
-- written through the Admin API:
--
--     {
--         "keys": ["<key>", ...]
--     }
--
-- Each key is the base64 of 80 random bytes. Like the other encrypted fields,
-- a key is stored encrypted with the `apisix.data_encryption` keyring, with the
-- `$ENC$v1$` marker, when data encryption is enabled, and in clear text
-- otherwise. A stored key is read encrypted (marked), also when the config
-- watcher received the record while the plugin was not loaded and decrypted it
-- in place. The first key issues tickets, all of them decrypt.
--
-- Errors never include key material, nor anything derived from it.

local core            = require("apisix.core")
local plugin          = require("apisix.plugin")
local state           = require("apisix.session_ticket.state")
local schema          = require("apisix.plugins.ssl-session-ticket.schema")
local data_encryption = require("apisix.core.data_encryption")
local ngx             = ngx
local type            = type
local ipairs          = ipairs
local pairs           = pairs
local tostring        = tostring
local setmetatable    = setmetatable
local str_sub         = string.sub
local encode_base64   = ngx.encode_base64
local decode_base64   = ngx.decode_base64


local NAME = "ssl-session-ticket"
local KEY_SIZE = state.KEY_SIZE
local KEY_NAME_SIZE = state.KEY_NAME_SIZE
local MAX_KEYS = state.MAX_KEYS
local REDACTED = "<redacted>"
local MARKER = data_encryption.MARKER

local _M = {
    name = NAME,
    etcd_key = "/plugin_metadata/" .. NAME,
}


-- the body of PUT /apisix/admin/plugin_metadata/ssl-session-ticket
_M.metadata_schema = schema.metadata


-- The ciphers of the keyring, read once per process like
-- apisix.core.data_encryption does.
local keyring
local function get_keyring()
    if not keyring then
        local ring = core.table.try_read_attr(core.config.local_conf(), "apisix",
                                              "data_encryption", "keyring")
        if type(ring) == "string" then
            ring = {ring}
        end
        keyring = data_encryption.init_iv_tbl(type(ring) == "table" and ring or {})
    end

    return keyring
end


-- the keyring that encrypts the stored keys, nil when they are stored in clear
-- text
local function storing_ring()
    local ring = get_keyring()
    if plugin.enable_gde() and #ring > 0 then
        return ring
    end
end


-- like data_encryption.decrypt_marked, but keeps trying the next key of the
-- keyring when a wrong one happens to produce a valid padding
local function decrypt_key(value)
    value = str_sub(value, #MARKER + 1)
    for _, cipher in ipairs(get_keyring()) do
        local plain = data_encryption.aes_cbc_decrypt({cipher}, value)
        if plain then
            local raw = decode_base64(plain)
            if raw and #raw == KEY_SIZE then
                return raw
            end
        end
    end

    return nil
end


local function key_error(i, msg)
    return "keys[" .. i .. "] " .. msg
end


-- validate a list of keys and return the raw 80-byte keys; with `stored`, an
-- item carrying the marker is decrypted with the keyring
local function decode_keys(list, stored)
    if type(list) ~= "table" or not core.table.isarray(list) then
        return nil, "keys must be an array"
    end

    if #list > MAX_KEYS then
        return nil, "too many keys, at most " .. MAX_KEYS .. " are allowed"
    end

    local raws = core.table.new(#list, 0)
    local seen = {}
    local names = {}
    for i, item in ipairs(list) do
        if type(item) ~= "string" then
            return nil, key_error(i, "must be a string")
        end

        local raw
        -- the config watcher decrypts a key itself while the plugin is not
        -- loaded, and keeps the marked one
        local marked = stored and (plugin.marked_origin(list, i)
                                   or data_encryption.has_marker(item) and item)
        if marked then
            raw = decrypt_key(marked)
            if not raw then
                return nil, key_error(i, "can not be decrypted with the data_encryption keyring")
            end

        else
            raw = decode_base64(item)
            if not raw then
                return nil, key_error(i, "is not valid base64")
            end

            if #raw ~= KEY_SIZE then
                return nil, key_error(i, "must be the base64 of " .. KEY_SIZE .. " bytes")
            end
        end

        if seen[raw] then
            return nil, key_error(i, "duplicates keys[" .. seen[raw] .. "]")
        end

        local name = str_sub(raw, 1, KEY_NAME_SIZE)
        if names[name] then
            return nil, key_error(i, "has the same key name (first " .. KEY_NAME_SIZE
                                     .. " bytes) as keys[" .. names[name] .. "]")
        end

        seen[raw] = i
        names[name] = i
        raws[i] = raw
    end

    return raws
end


--- Validate the body of an Admin API PUT.
--
-- @treturn table|nil the raw 80-byte keys, in order
-- @treturn string|nil the error
function _M.check_request(body)
    if type(body) ~= "table" then
        return nil, "the body must be an object"
    end

    local ok, err = core.schema.check(_M.metadata_schema, body)
    if not ok then
        return nil, err
    end

    return decode_keys(body.keys, false)
end


--- Parse a stored record.
--
-- With `opts.standalone`, the keys are never encrypted; otherwise a key is
-- encrypted when it carries the marker.
--
-- @treturn table|nil `{keys = {raw...}}`
-- @treturn string|nil the error
function _M.parse(value, opts)
    if type(value) ~= "table" then
        return nil, "invalid record"
    end

    local keys, err = decode_keys(value.keys, not (opts and opts.standalone))
    if not keys then
        return nil, err
    end

    return {keys = keys}
end


--- Validate a complete record given in a configuration (standalone).
function _M.check_standalone(value)
    if type(value) ~= "table" then
        return nil, "invalid record"
    end

    for k in pairs(value) do
        if k ~= "id" and k ~= "keys" and k ~= "modifiedIndex" then
            return nil, "unknown field " .. tostring(k)
        end
    end

    return _M.parse(value, {standalone = true})
end


--- Build the record to store.
--
-- @tparam table keys the raw 80-byte keys, in order
-- @treturn table|nil the record, keys encrypted if needed
-- @treturn string|nil the error
function _M.build(keys)
    local ring = storing_ring()
    local list = core.table.new(#keys, 0)
    for i, raw in ipairs(keys) do
        local value = encode_base64(raw)
        if ring then
            local encrypted, err = data_encryption.aes_cbc_encrypt(ring, value)
            if not encrypted then
                return nil, "failed to encrypt the keys: " .. (err or "unknown error")
            end
            value = MARKER .. encrypted
        end

        list[i] = value
    end

    return {
        id = NAME,
        keys = setmetatable(list, core.json.array_mt),
    }
end


--- A copy of a record without any key material, for responses and dumps.
function _M.redact(value)
    if type(value) ~= "table" then
        return value
    end

    local copy = core.table.deepcopy(value)
    if type(copy.keys) == "table" then
        local keys = core.table.new(#copy.keys, 0)
        for i = 1, #copy.keys do
            keys[i] = REDACTED
        end
        copy.keys = setmetatable(keys, core.json.array_mt)

    elseif copy.keys ~= nil then
        copy.keys = REDACTED
    end

    return copy
end


return _M
