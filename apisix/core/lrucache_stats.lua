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

-- Opt-in, worker-local accounting. A bounded shadow queue follows the public
-- get/set/delete operations, without depending on lua-resty-lrucache internals.
local log = require("apisix.core.log")
local now = ngx.now
local pairs = pairs
local type = type
local setmetatable = setmetatable
local error = error
local huge = math.huge

local caches = setmetatable({}, {__mode = "k"})
local getters = setmetatable({}, {__mode = "k"})
local _M = {}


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


local function positive(opts, name, default, integer)
    local value = opts[name]
    if value == nil then
        return default
    end
    if type(value) ~= "number" or not (value > 0 and value < huge)
       or (integer and value % 1 ~= 0)
    then
        error("lrucache stats " .. name .. " must be a positive " ..
              (integer and "integer" or "number"), 3)
    end
    return value
end


function _M.new(cache, opts, capacity)
    if type(capacity) ~= "number" or not (capacity > 0 and capacity < huge)
       or capacity % 1 ~= 0
    then
        error("lrucache stats capacity must be a positive integer", 2)
    end
    if type(opts) ~= "table" or type(opts.name) ~= "string" or opts.name == "" then
        error("lrucache stats requires a non-empty name", 2)
    end
    if opts.config ~= nil and type(opts.config) ~= "string" then
        error("lrucache stats config must be a string", 2)
    end
    local miss_ratio = opts.miss_ratio
    if miss_ratio == nil then
        miss_ratio = 0.5
    end
    if type(miss_ratio) ~= "number" or not (miss_ratio >= 0 and miss_ratio <= 1) then
        error("lrucache stats miss_ratio must be between zero and one", 2)
    end
    local stats = {
        name = opts.name,
        config = opts.config or "cache count",
        capacity = capacity,
        interval = positive(opts, "interval", 60),
        min_requests = positive(opts, "min_requests", 1000, true),
        min_evictions = positive(opts, "min_evictions", 100, true),
        consecutive_windows = positive(opts, "consecutive_windows", 2, true),
        warning_interval = positive(opts, "warning_interval", 300),
        miss_ratio = miss_ratio,
        start = now(),
        last_warning = -huge,
        consecutive = 0,
        hits = 0,
        misses = 0,
        capacity_evictions = 0,
        nodes = {},
        size = 0,
    }

    local get, set, delete = cache.get, cache.set, cache.delete
    cache.get = function(self, key)
        local value, stale, flags = get(self, key)
        local node = stats.nodes[key]
        if node then
            unlink(stats, node)
            touch(stats, node)
        end
        return value, stale, flags
    end
    cache.set = function(self, key, value, ttl, flags)
        set(self, key, value, ttl, flags)
        local node = stats.nodes[key]
        if node then
            unlink(stats, node)
        else
            if stats.size == capacity then
                node = stats.tail
                unlink(stats, node)
                stats.nodes[node.key] = nil
                -- Replacing an expired slot is not live capacity pressure.
                if node.expire < 0 or node.expire >= now() then
                    stats.capacity_evictions = stats.capacity_evictions + 1
                end
            else
                node = {}
                stats.size = stats.size + 1
            end
            node.key = key
            stats.nodes[key] = node
        end
        node.expire = ttl and now() + ttl or -1
        touch(stats, node)
    end
    cache.delete = function(self, key)
        local deleted = delete(self, key)
        if deleted then
            local node = stats.nodes[key]
            unlink(stats, node)
            stats.nodes[key] = nil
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


function _M.get(getter)
    local stats = getters[getter]
    if not stats then
        return nil
    end
    -- Return a copy: callers cannot reset counters or change warning policy.
    return {
        name = stats.name,
        config = stats.config,
        capacity = stats.capacity,
        window_start = stats.start,
        elapsed = now() - stats.start,
        hits = stats.hits,
        misses = stats.misses,
        capacity_evictions = stats.capacity_evictions,
    }
end


function _M.report()
    local current = now()
    for _, stats in pairs(caches) do
        local elapsed = current - stats.start
        if elapsed >= stats.interval then
            local requests = stats.hits + stats.misses
            if requests >= stats.min_requests
               and stats.capacity_evictions >= stats.min_evictions
               and stats.misses / requests >= stats.miss_ratio
            then
                stats.consecutive = stats.consecutive + 1
            else
                stats.consecutive = 0
            end

            if stats.consecutive >= stats.consecutive_windows
               and current - stats.last_warning >= stats.warning_interval
            then
                log.warn("lrucache capacity pressure: name=", stats.name,
                         ", capacity=", stats.capacity, ", window=", elapsed,
                         "s, hits=", stats.hits, ", misses=", stats.misses,
                         ", capacity_evictions=", stats.capacity_evictions,
                         "; consider increasing ", stats.config)
                stats.last_warning = current
            end
            stats.hits = 0
            stats.misses = 0
            stats.capacity_evictions = 0
            stats.start = current
        end
    end
end


return _M
