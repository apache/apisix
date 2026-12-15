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
-- Test helpers for the per-entry consumer index in apisix/consumer.lua.
local core = require("apisix.core")
local consumer = require("apisix.consumer")
local secret = require("apisix.secret")
local http = require("resty.http")

local _M = {}


-- Builds the key-auth map from scratch out of the consumers in memory: for a
-- duplicated key the entry created last wins, and credentials need their
-- consumer.
local function full_build()
    local values = core.config.fetch_created_obj("/consumers").values or {}
    local consumer_names = {}
    for _, item in ipairs(values) do
        if item and not item.key:find("/credentials/", 1, true) then
            consumer_names[item.value.id] = true
        end
    end

    local best = {}
    for _, item in ipairs(values) do
        local conf = item and item.value.plugins and item.value.plugins["key-auth"]
        if conf then
            local parent = item.key:match("/consumers/([^/]+)/credentials/")
            local key = secret.fetch_secrets(conf, false).key
            if (not parent or consumer_names[parent]) and not secret.is_secret_ref(key) then
                local cur = best[key]
                if not cur or (item.createdIndex or 0) > (cur.createdIndex or 0)
                   or item.createdIndex == cur.createdIndex and item.key > cur.key
                then
                    best[key] = item
                end
            end
        end
    end

    local expected, len = {}, 0
    for key, item in pairs(best) do
        local parent, cred = item.key:match("/consumers/([^/]+)/credentials/([^/]+)$")
        expected[key] = (parent or item.value.id) .. "/" .. (cred or "")
    end
    for _, item in ipairs(values) do
        local conf = item and item.value.plugins and item.value.plugins["key-auth"]
        local parent = item and item.key:match("/consumers/([^/]+)/credentials/")
        if conf and (not parent or consumer_names[parent]) then
            len = len + 1
        end
    end
    return expected, len
end


-- Returns nil when the index serves the same key-auth map as a full build,
-- else a description of the first difference.
function _M.diff_full_build()
    local expected, expected_len = full_build()

    local actual, len = {}, 0
    local conf = consumer.plugin("key-auth")
    if conf then
        for key, c in pairs(consumer.consumers_kv("key-auth", conf, "key")) do
            actual[key] = c.consumer_name .. "/" .. (c.credential_id or "")
        end
        len = conf.len
        if #conf.nodes ~= len then
            return "nodes has " .. #conf.nodes .. " items, len is " .. len
        end
    end

    if len ~= expected_len then
        return "len " .. len .. ", expected " .. expected_len
    end
    for key, owner in pairs(expected) do
        if actual[key] ~= owner then
            return "key " .. key .. ": " .. tostring(actual[key]) .. ", expected " .. owner
        end
    end
    for key, owner in pairs(actual) do
        if not expected[key] then
            return "key " .. key .. ": " .. owner .. ", expected none"
        end
    end
    return nil
end


-- Who the gateway authenticates for this key-auth key: "<consumer>/<credential>",
-- or the status code when the request is rejected.
function _M.who(key)
    local httpc = http.new()
    local res, err = httpc:request_uri("http://127.0.0.1:" .. ngx.var.server_port .. "/uri",
                                       {headers = {apikey = key}})
    if not res then
        return "request failed: " .. err
    end
    if res.status ~= 200 then
        return res.status
    end
    return (res.body:match("x%-consumer%-username: ([^\n]*)") or "")
           .. "/" .. (res.body:match("x%-credential%-identifier: ([^\n]*)") or "")
end


local function upvalue(fn, wanted)
    for i = 1, 200 do
        local name, value = debug.getupvalue(fn, i)
        if not name then
            break
        end
        if name == wanted then
            return value
        end
    end
    error(wanted .. " not found")
end


-- The number of entries waiting in the dirty set, and whether it overflowed.
function _M.dirty_state()
    local filter = core.config.fetch_created_obj("/consumers").filter
    local mark_dirty = upvalue(filter, "mark_dirty")
    local n = 0
    for _ in pairs(upvalue(mark_dirty, "dirty")) do
        n = n + 1
    end
    return n, upvalue(mark_dirty, "dirty_overflow")
end


return _M
