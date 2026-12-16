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
local secret = require("apisix.secret")
local ipairs = ipairs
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
    if a.modifiedIndex ~= b.modifiedIndex then
        return a.modifiedIndex > b.modifiedIndex
    end

    -- Entries in a YAML snapshot often share a revision. Keep the last
    -- loaded entry first when there is no newer revision to distinguish them.
    return a.position > b.position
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
            local position = source.values_hash[id]
            local item = source.values[position]
            candidates[#candidates + 1] = {
                id = id,
                modifiedIndex = tonumber(item.modifiedIndex) or 0,
                position = position,
            }
        end
    end

    if #candidates == 0 then
        bucket.by_key[key] = nil
        return
    end

    sort(candidates, newer)
    for i, candidate in ipairs(candidates) do
        ids[i] = candidate.id
    end
    for i = #ids, #candidates + 1, -1 do
        ids[i] = nil
    end
end


local function add_key(bucket, id, key)
    bucket.by_id[id] = key
    bucket.count = bucket.count + 1
    if secret.is_secret_ref(key) then
        bucket.refs = bucket.refs + 1
        return
    end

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

    if old then
        bucket.by_id[id] = nil
        bucket.count = bucket.count - 1
        if secret.is_secret_ref(old) then
            bucket.refs = bucket.refs - 1
        else
            bucket.touched[old] = true
        end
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
        update_key(bucket, id, key)
    end
end


local function rebuild(index)
    index.buckets = {}
    for name in pairs(_M.fields) do
        index.buckets[name] = {by_key = {}, by_id = {}, count = 0, refs = 0, touched = {}}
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

    -- Process each affected key once, even when several IDs changed together.
    for _, bucket in pairs(index.buckets) do
        for key in pairs(bucket.touched) do
            refresh_candidates(source, bucket, key)
        end
        bucket.touched = {}
    end

    index.version = source.conf_version
    index.values = source.values
    index.pending = {}
    index.pending_count = 0
end


function _M.lookup(index, name, key)
    sync(index)

    local bucket = index.buckets[name]
    -- A reference can resolve to any literal key, including a duplicate.
    -- Delegate the entire plugin to the existing map in that case.
    if bucket.refs > 0 then
        return nil, nil
    end
    return bucket.by_key[key], bucket.count
end


return _M
