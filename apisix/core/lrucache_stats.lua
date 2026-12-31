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

-- Opt-in, worker-local accounting. A bounded queue follows the public
-- get/set/delete operations, without depending on lua-resty-lrucache internals.
local json = require("cjson.safe")
local process = require("ngx.process")
local log = require("apisix.core.log")
local ngx = ngx
local tostring = tostring
local tonumber = tonumber
local sort = table.sort
local now = ngx.now
local pairs = pairs
local type = type
local setmetatable = setmetatable
local error = error
local huge = math.huge

local caches = setmetatable({}, {__mode = "kv"})
local getters = setmetatable({}, {__mode = "kv"})
local dict = ngx.shared["lrucache-stats"]
local next_id = 0
local interval = 2
local samples = 60 / interval
local _M = {enabled = dict ~= nil}


local function unlink(stats, node)
    if node.prev then
        node.prev.next = node.next
    else
        stats.head = node.next
    end
    if node.next then
        node.next.prev = node.prev
    else
        stats.tail = node.prev
    end
end


local function touch(stats, node)
    node.prev = nil
    node.next = stats.head
    if stats.head then
        stats.head.prev = node
    else
        stats.tail = node
    end
    stats.head = node
end


function _M.new(cache, opts, capacity, cache_ttl)
    if type(capacity) ~= "number" or not (capacity > 0 and capacity < huge)
       or capacity % 1 ~= 0
    then
        error("lrucache stats capacity must be a positive integer", 2)
    end
    if type(opts) ~= "table" or type(opts.name) ~= "string" or opts.name == "" then
        error("lrucache stats requires a non-empty name", 2)
    end
    next_id = next_id + 1
    local stats = {
        id = next_id,
        name = opts.name,
        capacity = capacity,
        ttl = cache_ttl,
        start = now(),
        loads_missing = 0,
        loads_expired = 0,
        loads_version = 0,
        hits = 0,
        misses = 0,
        capacity_evictions = 0,
        size = 0,
    }

    -- Store the accounting node in the cache itself. A second key index
    -- would also have to remove and insert a key on every eviction.
    local get, set, delete = cache.get, cache.set, cache.delete
    cache.get = function(self, key)
        local value, stale, flags = get(self, key)
        local node = value or stale
        if not node then
            return nil
        end
        if node ~= stats.head then
            unlink(stats, node)
            touch(stats, node)
        end
        if stale then
            return nil, node.value, flags
        end
        return node.value, nil, flags
    end
    cache.set = function(self, key, value, ttl, flags)
        -- A stale lookup normally leaves this key at the front. Recheck
        -- after a yielding loader, since another request may have run.
        local node = stats.head
        -- Only compare primitive keys here. An __eq metamethod can consider
        -- distinct table keys equal even though they occupy different slots.
        if not node or (type(key) ~= "string" and type(key) ~= "number")
           or node.key ~= key
        then
            local live, stale = get(self, key)
            node = live or stale
        end
        local current = now()
        if not node then
            if stats.size == capacity then
                node = stats.tail
                unlink(stats, node)
                if node.expire < 0 or node.expire >= current then
                    stats.capacity_evictions = stats.capacity_evictions + 1
                end
            else
                node = {}
                stats.size = stats.size + 1
            end
            node.key = key
            touch(stats, node)
        elseif node ~= stats.head then
            unlink(stats, node)
            touch(stats, node)
        end
        node.value = value
        node.expire = ttl and current + ttl or -1
        set(self, key, node, ttl, flags)
    end
    cache.delete = function(self, key)
        local live, stale = get(self, key)
        local deleted = delete(self, key)
        if deleted then
            unlink(stats, live or stale)
            stats.size = stats.size - 1
        end
        return deleted
    end
    caches[cache] = stats
    return stats
end


function _M.bind(getter, stats)
    getters[getter] = stats
end


local function snapshot(stats)
    return {
        id = stats.id,
        name = stats.name,
        capacity = stats.capacity,
        occupied = stats.size,
        ttl = stats.ttl,
        window_start = stats.start,
        hits = stats.hits,
        misses = stats.misses,
        capacity_evictions = stats.capacity_evictions,
        loads_missing = stats.loads_missing,
        loads_expired = stats.loads_expired,
        loads_version = stats.loads_version,
    }
end


function _M.get(getter)
    local stats = getters[getter]
    if stats then
        return snapshot(stats)
    end
end


-- The stale refresh ownership check reads the stored value without
-- touching the LRU queue. Monitored caches store accounting nodes.
function _M.unwrap(cache, value)
    if value and caches[cache] then
        return value.value
    end
    return value
end


function _M.refresh(cache)
    local stats = caches[cache]
    if stats then
        stats.loads_expired = stats.loads_expired + 1
    end
end


-- Subtract the totals from 30 ticks ago. No per-request timestamp or bucket writes.
local function recent(stats, timestamp)
    local row = snapshot(stats)
    local history = stats.history
    if not history then
        history = {}
        stats.history = history
        stats.cursor = 1
    end
    local previous = history[stats.cursor]
    history[stats.cursor] = {
        timestamp = timestamp, hits = row.hits, misses = row.misses,
        capacity_evictions = row.capacity_evictions, loads_missing = row.loads_missing,
        loads_expired = row.loads_expired, loads_version = row.loads_version,
    }
    stats.cursor = stats.cursor % samples + 1
    if not previous then
        return row
    end

    row.window_start = previous.timestamp
    row.hits = row.hits - previous.hits
    row.misses = row.misses - previous.misses
    row.capacity_evictions = row.capacity_evictions - previous.capacity_evictions
    row.loads_missing = row.loads_missing - previous.loads_missing
    row.loads_expired = row.loads_expired - previous.loads_expired
    row.loads_version = row.loads_version - previous.loads_version
    return row
end


local function publish(premature)
    if premature or ngx.worker.exiting() then
        return
    end

    local timestamp = now()
    local rows = setmetatable({}, json.array_mt)
    for _, stats in pairs(caches) do
        rows[#rows + 1] = recent(stats, timestamp)
    end
    local role = process.type()
    local slot = role == "privileged agent" and role or tostring(ngx.worker.id())
    local data, err = json.encode({
        pid = ngx.worker.pid(),
        role = role,
        sampled_at = timestamp,
        caches = rows,
    })
    if data then
        -- Replace a whole process atomically. Never evict another worker's snapshot.
        local ok
        ok, err = dict:safe_set(slot, data, 3 * interval)
        if ok then
            return
        end
    end
    log.error("failed to publish LRU cache statistics: ", err)
end


function _M.init_worker()
    if not dict then
        return
    end
    publish(false)
    local ok, err = ngx.timer.every(interval, publish)
    if not ok then
        log.error("failed to start LRU cache statistics timer: ", err)
    end
end


function _M.read()
    local processes = setmetatable({}, json.array_mt)
    local missing = setmetatable({}, json.array_mt)
    local result = {enabled = _M.enabled, processes = processes, missing = missing}
    if not dict then
        return result
    end

    local function append(slot)
        local data = dict:get(slot)
        local row = data and json.decode(data)
        if row then
            row.worker_id = tonumber(slot)
            sort(row.caches, function(a, b) return a.id < b.id end)
            processes[#processes + 1] = row
        else
            -- A missing slot has no reliable PID or counters.
            local id = tonumber(slot)
            missing[#missing + 1] = {role = id and "worker" or slot, worker_id = id}
        end
    end

    for id = 0, ngx.worker.count() - 1 do
        append(tostring(id))
    end
    append("privileged agent")
    return result
end


return _M
