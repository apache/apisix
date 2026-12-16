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
local secret_keys = require("apisix.consumer_secret_keys")
local ipairs = ipairs
local next = next
local pairs = pairs
local sort = table.sort
local tonumber = tonumber


local _M = {
    fields = {
        ["key-auth"] = "key",
        ["basic-auth"] = "username",
        ["hmac-auth"] = "key_id",
        ["jwt-auth"] = "key",
    }
}


-- Keep the worker's pending changes and indexes on the instance.
function _M.new(source, limit)
    return {
        source = source,
        limit = limit,
        pending = {},
        pending_count = 0,
    }
end


function _M.changed(index, id)
    if not index.buckets or index.pending[id] then
        return
    end

    if index.pending_count >= index.limit or index.values ~= index.source.values then
        -- The next lookup will rebuild from the latest snapshot.
        index.buckets = nil
        index.values = nil
        index.pending = {}
        index.pending_count = 0
        return
    end

    index.pending[id] = true
    index.pending_count = index.pending_count + 1
end


local function newer(a, b)
    return (tonumber(a.modifiedIndex) or 0) > (tonumber(b.modifiedIndex) or 0)
end


-- Reorder only keys with multiple candidates. Use the revision of the
-- resource that defines the key, including for a Credential with a parent.
local function refresh_candidates(source, bucket, key)
    local ids = bucket.by_key[key]
    if #ids == 1 then
        if bucket.by_id[ids[1]] ~= key then
            bucket.by_key[key] = nil
        end
        return
    end

    local candidates = {}
    for _, id in ipairs(ids) do
        if bucket.by_id[id] == key then
            candidates[#candidates + 1] = source:get(id)
        end
    end

    if #candidates == 0 then
        bucket.by_key[key] = nil
        return
    end

    sort(candidates, newer)
    for i, item in ipairs(candidates) do
        ids[i] = item.value.id
    end
    for i = #ids, #candidates + 1, -1 do
        ids[i] = nil
    end
end


local function add_key(bucket, id, key)
    local ids = bucket.by_key[key] or {}
    bucket.by_key[key] = ids
    ids[#ids + 1] = id
    if #ids > 1 then
        bucket.touched[key] = true
    end
end


local function update_key(bucket, id, key)
    local old = bucket.by_id[id]
    if old == key then
        -- A metadata-only write can change the priority of a duplicate.
        local ids = old and bucket.by_key[old]
        if ids and #ids > 1 then
            bucket.touched[old] = true
        end
        return
    end

    -- An unresolved reference (false) still counts as a configured entry.
    -- Only a deletion (nil) removes the ID from the index.
    bucket.by_id[id] = key
    if old == nil then
        bucket.count = bucket.count + 1
    elseif key == nil then
        bucket.count = bucket.count - 1
    end
    if old then
        bucket.touched[old] = true
    end
    if key then
        add_key(bucket, id, key)
    end
end


local function update_entry(index, id, item)
    local plugins = item and item.value.plugins
    for name, bucket in pairs(index.buckets) do
        local conf = plugins and plugins[name]
        local key = conf and conf[_M.fields[name]] or nil
        update_key(bucket, id, secret_keys.track(bucket, id, key))
    end
end


local function rebuild(index)
    index.buckets = {}
    for name in pairs(_M.fields) do
        index.buckets[name] = {by_key = {}, by_id = {}, count = 0, generation = 0, touched = {}}
    end
    for _, item in ipairs(index.source.values or {}) do
        if item and item.value.plugins then
            update_entry(index, item.value.id, item)
        end
    end
end


local function apply_pending(index)
    for id in pairs(index.pending) do
        update_entry(index, id, index.source:get(id))
    end
end


local function finish_changes(source, bucket)
    -- Process each affected key once, even when several IDs changed together.
    for key in pairs(bucket.touched) do
        refresh_candidates(source, bucket, key)
    end
    bucket.touched = {}
end


local function sync(index)
    local source = index.source
    if index.buckets and index.values == source.values and index.version == source.conf_version then
        return
    end

    if not index.buckets or index.values ~= source.values or index.pending_count == 0 then
        rebuild(index)
    else
        apply_pending(index)
    end

    for _, bucket in pairs(index.buckets) do
        finish_changes(source, bucket)
    end

    index.version = source.conf_version
    index.values = source.values
    index.pending = {}
    index.pending_count = 0
end


local function refresh_keys(index, name, bucket)
    local state = bucket.secrets
    local ok, changed = secret_keys.refresh(state)
    if not changed then
        return ok
    end

    -- Providers may yield. Sync first so only IDs still referencing the URI
    -- receive its value. A replacement snapshot needs its own refresh.
    sync(index)
    if index.buckets[name] ~= bucket or bucket.secrets ~= state then
        return false
    end
    for _, record in ipairs(changed) do
        for id in pairs(record.ids) do
            update_key(bucket, id, record.key)
        end
    end
    if #changed > 0 then
        finish_changes(index.source, bucket)
        bucket.generation = bucket.generation + 1
    end
    return not next(state.pending)
end


function _M.lookup(index, name, key)
    sync(index)

    -- A reference can resolve to the same value as a literal key, so refresh
    -- it before a hit as well as a miss.
    local bucket = index.buckets[name]
    if bucket.secrets and not refresh_keys(index, name, bucket) then
        return nil, nil
    end
    return bucket.by_key[key], bucket.count, bucket.generation
end


function _M.key(index, name, id)
    return index.buckets[name].by_id[id]
end


function _M.current(index, name, generation)
    return index.buckets and index.buckets[name].generation == generation
end


return _M
