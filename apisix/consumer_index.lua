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


local _M = {
    fields = {
        ["key-auth"] = "key",
        ["basic-auth"] = "username",
        ["hmac-auth"] = "key_id",
        ["jwt-auth"] = "key",
    }
}


-- A worker indexes only resource IDs. The consumer and its credentials are
-- separate resources, and either can change without the other being rewritten.
function _M.new(source, limit)
    local index = {}
    local pending, size = {}, 0
    local buckets, version, values

    function index.changed(id)
        if not buckets or pending[id] then
            return
        end
        if size >= limit or values ~= source.values then
            buckets, values, pending, size = nil, nil, {}, 0
            return
        end
        pending[id] = true
        size = size + 1
    end

    -- Match the full scan: the last loaded valid entry wins. An etcd update
    -- keeps its slot, whereas deleting and recreating an entry can move it.
    local function later(a, b)
        return source.values_hash[a] > source.values_hash[b]
    end

    local function update(name, bucket, id, plugins, touched)
        local conf = plugins and plugins[name]
        local key = conf and conf[_M.fields[name]]
        local old = bucket.by_id[id]
        if not old and not key then
            return
        end
        if old then
            if secret.is_secret_ref(old) then
                bucket.refs = bucket.refs - 1
            else
                touched[old] = true
            end
            bucket.count = bucket.count - 1
        end

        bucket.by_id[id] = key
        if not key then
            return
        end
        bucket.count = bucket.count + 1
        if secret.is_secret_ref(key) then
            bucket.refs = bucket.refs + 1
            return
        end

        local ids = bucket.by_key[key] or {}
        bucket.by_key[key] = ids
        if key ~= old then
            ids[#ids + 1] = id
        end
        if touched then
            touched[key] = true
        end
    end

    local function apply(name, bucket)
        local touched = {}
        for id, item in pairs(pending) do
            update(name, bucket, id, item and item.value.plugins or nil, touched)
        end

        -- Compact each affected list once, even when a whole batch shares a key.
        for key in pairs(touched) do
            local ids = bucket.by_key[key]
            local n = 0
            for _, id in ipairs(ids) do
                if bucket.by_id[id] == key then
                    n = n + 1
                    ids[n] = id
                end
            end
            for i = #ids, n + 1, -1 do
                ids[i] = nil
            end
            if n == 0 then
                bucket.by_key[key] = nil
            elseif n > 1 then
                sort(ids, later)
            end
        end
    end

    local function rebuild()
        buckets = {}
        for name in pairs(_M.fields) do
            buckets[name] = {by_key = {}, by_id = {}, count = 0, refs = 0}
        end
        local items = source.values or {}
        for i = #items, 1, -1 do
            local item = items[i]
            if item and item.value.plugins then
                for name, bucket in pairs(buckets) do
                    update(name, bucket, item.value.id, item.value.plugins)
                end
            end
        end
    end

    function index.lookup(name, key)
        if not buckets or values ~= source.values or version ~= source.conf_version then
            if not buckets or values ~= source.values or size == 0 then
                rebuild()
            else
                for id in pairs(pending) do
                    pending[id] = source:get(id) or false
                end
                for plugin, bucket in pairs(buckets) do
                    apply(plugin, bucket)
                end
            end
            version, values = source.conf_version, source.values
            pending, size = {}, 0
        end

        local bucket = buckets[name]
        -- A reference can resolve to any literal key, including a duplicate.
        -- Delegate the entire plugin to the existing map in that case.
        if bucket.refs > 0 then
            return nil, nil
        end
        return bucket.by_key[key], bucket.count
    end

    return index
end


return _M
