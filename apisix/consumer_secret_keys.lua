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
local log = require("apisix.core.log")
local secret = require("apisix.secret")
local semaphore = require("ngx.semaphore")
local ttl, neg_ttl = secret.cache_ttls()
local huge = math.huge
local now = ngx.now
local next = next
local pairs = pairs
local pcall = pcall
local type = type

local _M = {}


local function unregister(state, id, uri)
    local record = state.by_uri[uri]
    record.ids[id] = nil
    state.by_id[id] = nil
    if not next(record.ids) then
        state.by_uri[uri] = nil
        state.pending[uri] = nil
        state.size = state.size - 1
    end
end


-- One record per configured URI in this worker's plugin index.
function _M.track(bucket, id, raw)
    local state = bucket.secrets
    local previous = state and state.by_id[id]
    if previous and previous ~= raw then
        unregister(state, id, previous)
        if state.size == 0 then
            state = nil
            bucket.secrets = nil
        end
    end

    if not secret.is_secret_ref(raw) then
        return raw
    end
    if not state then
        state = {by_id = {}, by_uri = {}, pending = {}, due = huge, size = 0}
        bucket.secrets = state
    end

    local record = state.by_uri[raw]
    if not record then
        record = {ids = {}, key = false}
        state.by_uri[raw] = record
        state.pending[raw] = record
        state.size = state.size + 1
    end
    record.ids[id] = true
    state.by_id[id] = raw
    return record.key
end


local function due_records(state, version, time)
    local due = state.pending
    local deadline = state.due
    if version ~= state.version or time >= deadline then
        deadline = huge
        for uri, record in pairs(state.by_uri) do
            if version ~= state.version or not record.expires or record.expires <= time then
                due[uri] = record
            elseif record.expires < deadline then
                deadline = record.expires
            end
        end
    end
    -- Watch updates arriving during the reads go into the next batch.
    -- A cancelled refresh must also recheck the deadlines.
    state.pending = {}
    state.due = 0
    return due, deadline
end


-- The shared cache can return stale values during a background refresh.
-- An index must remove a rotated key when it installs the new one.
local function resolve(uri)
    local ok, result = pcall(secret.fetch_secrets, {key = uri}, false)
    if not ok then
        log.error("failed to fetch consumer lookup key")
        return false
    end
    local key = result.key
    if type(key) ~= "string" or secret.is_secret_ref(key) then
        return false
    end
    return key
end


-- Keep results on the original URI records. Removing or changing a reference
-- detaches the ID from that record, even while a read is in flight.
local function collect(state, gate, version, due)
    local results = {}
    for uri, record in pairs(due) do
        state.reading = record
        results[record] = resolve(uri)
        local _, current = secret.secrets()
        if version ~= current or state.waiters ~= gate then
            return nil
        end
    end
    return results
end


local function publish(state, version, results, deadline)
    local changed = {}
    for record, key in pairs(results) do
        record.expires = now() + (key and ttl or neg_ttl)
        if record.expires < deadline then
            deadline = record.expires
        end
        if record.key ~= key then
            record.key = key
            changed[#changed + 1] = record
        end
    end
    state.version = version
    state.due = deadline
    return changed
end


local function wait_for_refresh(state)
    local gate = state.waiters
    while state.waiters == gate do
        -- Recover from a cancelled request, but let a long batch keep making progress.
        local reading = state.reading
        if not gate:wait(10) and state.waiters == gate and state.reading == reading then
            state.waiters = nil
        end
    end
end


function _M.refresh(state)
    local _, version = secret.secrets()
    local time = now()
    if state.version == version and time < state.due and not next(state.pending) then
        return true
    end
    if state.waiters then
        wait_for_refresh(state)
        return false
    end

    local gate = semaphore.new()
    if not gate then
        return false
    end
    local due, deadline = due_records(state, version, time)
    state.waiters = gate
    local values = collect(state, gate, version, due)
    if state.waiters == gate then
        state.waiters = nil
        state.reading = nil
    end
    local n = -gate:count()
    if n > 0 then
        gate:post(n)
    end

    if not values then
        return false
    end
    return true, publish(state, version, values, deadline)
end


return _M
