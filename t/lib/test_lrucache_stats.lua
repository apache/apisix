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

local _M = {}


local function check(fn)
    local log = require("apisix.core.log")
    local old_warn = log.warn
    local warnings = {}
    local clock = 100
    local old_now = ngx.now
    log.warn = function(...)
        local parts = {...}
        for i, part in ipairs(parts) do
            parts[i] = tostring(part)
        end
        warnings[#warnings + 1] = table.concat(parts)
    end
    local callbacks = {}
    local timer = ngx.timer
    local old_every = timer.every
    rawset(timer, "every", function(_, callback)
        callbacks[#callbacks + 1] = callback
        return true
    end)
    rawset(ngx, "now", function() return clock end)
    package.loaded["apisix.core.lrucache_stats"] = nil
    package.loaded["apisix.core.lrucache"] = nil
    local lru = require("apisix.core.lrucache")
    local monitor = require("apisix.core.lrucache_stats")
    rawset(timer, "every", old_every)
    rawset(ngx, "now", old_now)
    local function advance(seconds)
        clock = clock + seconds
        ngx.sleep(seconds * 0.06)
    end
    local ok, err = pcall(fn, lru, monitor, advance, warnings, callbacks)
    log.warn = old_warn
    assert(ok, err)
end


local function options(count)
    return {
        count = count,
        ttl = 1000,
        stats = {
            name = "test-cache",
            config = "example.cache_count",
            interval = 1,
            min_requests = 3,
            min_evictions = 1,
            warning_interval = 4,
        },
    }
end


local function create(value)
    return value
end


function _M.disabled()
    check(function(lru)
        local get = lru.new({count = 1})
        assert(lru.get_stats(get) == nil)
        assert(get("a", 1, create, false) == false)
        assert(get("a", 1, create, true) == false)
    end)
end


function _M.counts()
    check(function(lru)
        local get = lru.new(options(2))
        local value = {}
        assert(get("a", 1, create, value) == value)
        assert(get("a", 1, create) == value)
        assert(get("a", 1, create) == value)
        local stats = lru.get_stats(get)
        assert(stats.hits == 2 and stats.misses == 1 and stats.capacity_evictions == 0)
        stats.hits = 99
        assert(lru.get_stats(get).hits == 2)
    end)
end


function _M.capacity()
    check(function(lru)
        for count = 2, 3 do
            local get = lru.new(options(count))
            for _ = 1, 3 do
                for key = 1, 3 do
                    assert(get(key, 1, create, key) == key)
                end
            end
            local stats = lru.get_stats(get)
            if count == 2 then
                assert(stats.hits == 0 and stats.misses == 9 and stats.capacity_evictions == 7)
            else
                assert(stats.hits == 6 and stats.misses == 3 and stats.capacity_evictions == 0)
            end
        end
    end)
end


function _M.warnings()
    check(function(lru, monitor, advance, warnings)
        local get = lru.new(options(2))
        for window = 1, 6 do
            for key = 1, 3 do
                get("private-key-" .. key, 1, create, "private-value")
            end
            advance(1)
            monitor.report()
            local expected = window < 2 and 0 or (window < 6 and 1 or 2)
            assert(#warnings == expected, "warning interval or sustained window threshold")
        end
        assert(warnings[1]:find("name=test-cache", 1, true))
        assert(warnings[1]:find("capacity=2", 1, true))
        assert(warnings[1]:find("window=", 1, true))
        assert(warnings[1]:find("misses=3", 1, true))
        assert(warnings[1]:find("capacity_evictions=3", 1, true))
        assert(warnings[1]:find("example.cache_count", 1, true))
        assert(not warnings[1]:find("private", 1, true))
        local stats = lru.get_stats(get)
        assert(stats.hits == 0 and stats.misses == 0 and stats.capacity_evictions == 0)
    end)
end


function _M.high_hit_rate()
    check(function(lru, monitor, advance, warnings)
        local get = lru.new(options(2))
        for _ = 1, 4 do
            for key = 1, 3 do
                get(key, 1, create, key)
                for _ = 1, 20 do
                    get(key, 1, create, key)
                end
            end
            advance(1)
            monitor.report()
        end
        assert(#warnings == 0, "a full cache with a high hit rate must stay quiet")
    end)
end


function _M.expiry_and_versions()
    check(function(lru, monitor, advance, warnings)
        local opts = options(1)
        opts.ttl = 0.01
        opts.invalid_stale = true
        local get = lru.new(opts)
        for i = 1, 6 do
            get(i, 1, create, i)
            advance(1)
            monitor.report()
        end
        assert(#warnings == 0, "expired victims are not capacity evictions")
        for version = 1, 6 do
            get("same-key", version, create, version)
        end
        assert(lru.get_stats(get).capacity_evictions == 0, "overwrites are not evictions")
    end)
end


function _M.delete()
    check(function(_, monitor, advance)
        local cache = require("resty.lrucache").new(1)
        local stats = monitor.new(cache, options(1).stats, 1)
        cache:set("a", 1, 1)
        assert(cache:delete("a"))
        assert(not cache:delete("a"))
        cache:set("b", 2, 0.01)
        assert(stats.capacity_evictions == 0)
        advance(2)
        assert(cache:get("b") == nil)
        cache:set("c", 3, 1)
        assert(stats.capacity_evictions == 0)
        cache:set("d", 4, 1)
        assert(stats.capacity_evictions == 1)
    end)
end


function _M.negative_cache()
    check(function(lru)
        local opts = options(2)
        opts.neg_ttl = 10
        opts.neg_count = 2
        local get = lru.new(opts)
        local calls = 0
        local function fail()
            calls = calls + 1
            return nil, "failed"
        end
        local value, err = get("a", 1, fail)
        assert(value == nil and err == "failed")
        value, err = get("a", 1, fail)
        assert(value == nil and err == "failed" and calls == 1)
        local stats = lru.get_stats(get)
        assert(stats.misses == 1 and stats.hits == 0 and stats.capacity_evictions == 0)
    end)
end


function _M.serial()
    check(function(lru)
        local opts = options(2)
        opts.serial_creating = true
        local get = lru.new(opts)
        local calls = 0
        local function slow()
            calls = calls + 1
            ngx.sleep(0.02)
            return "value"
        end
        local a = ngx.thread.spawn(function() assert(get("a", 1, slow) == "value") end)
        local b = ngx.thread.spawn(function() assert(get("a", 1, slow) == "value") end)
        assert(ngx.thread.wait(a))
        assert(ngx.thread.wait(b))
        assert(get("a", 1, slow) == "value" and calls == 1)
        local stats = lru.get_stats(get)
        assert(stats.misses == 2 and stats.hits == 1 and stats.capacity_evictions == 0)
    end)
end


function _M.inactive_and_refresh()
    check(function(lru, _, advance, _, callbacks)
        lru.init_worker()
        local opts = options(1)
        opts.inactive = 0.005
        local get = lru.new(opts)
        get("a", 1, create, "a")
        advance(0.2)
        callbacks[2]() -- purge inactive entries
        get("b", 1, create, "b")
        assert(lru.get_stats(get).capacity_evictions == 0)

        opts = options(1)
        opts.ttl = 0.01
        opts.invalid_stale = true
        opts.refresh_stale = true
        get = lru.new(opts)
        get("a", 1, create, "old")
        advance(0.2)
        assert(get("a", 1, create, "new") == "old")
        callbacks[1]() -- refresh stale entries
        assert(get("a", 1, create) == "new")
        assert(lru.get_stats(get).capacity_evictions == 0)
    end)
end


function _M.validation()
    check(function(lru)
        local invalid = {
            {}, {name = ""}, {name = "ok", interval = 0},
            {name = "ok", min_requests = 1.5}, {name = "ok", min_evictions = -1},
            {name = "ok", miss_ratio = 2}, {name = "ok", config = {}},
            {name = "ok", warning_interval = math.huge},
            {name = "ok", consecutive_windows = 0}, {name = "ok", miss_ratio = false},
        }
        assert(not pcall(lru.new, {count = 1.5, stats = {name = "ok"}}))
        for _, stats in ipairs(invalid) do
            assert(not pcall(lru.new, {stats = stats}))
        end
    end)
end


function _M.collection()
    check(function(lru, monitor, advance, warnings)
        local weak
        do
            local get = lru.new(options(1))
            get("a", 1, create, "a")
            get("b", 1, create, "b")
            weak = setmetatable({get}, {__mode = "v"})
        end
        collectgarbage("collect")
        collectgarbage("collect")
        assert(weak[1] == nil, "statistics must not keep a cache alive")
        advance(10)
        monitor.report()
        assert(#warnings == 0)
    end)
end


function _M.quiet_window()
    check(function(lru, monitor, advance, warnings)
        local get = lru.new(options(2))
        local function churn()
            for key = 1, 3 do
                get(key, 1, create, key)
            end
            advance(1)
            monitor.report()
        end
        churn()
        advance(1)
        monitor.report() -- an idle interval breaks the pressure streak
        churn()
        assert(#warnings == 0)
        churn()
        assert(#warnings == 1)
        get = lru.new(options(3))
        for _ = 1, 6 do
            for key = 1, 3 do
                get(key, 1, create, key)
            end
            advance(1)
            monitor.report()
        end
        assert(#warnings == 1, "sufficient capacity should stop warnings after warmup")
    end)
end


function _M.queue_parity()
    check(function(_, monitor)
        local new = require("resty.lrucache").new
        local actual, reference = new(3), new(3)
        local stats = monitor.new(actual, options(3).stats, 3)
        local seed, evictions = 13, 0
        for i = 1, 600 do
            seed = (seed * 48271) % 2147483647
            local key = seed % 13 + 1
            local op = i % 3
            if op == 0 then
                local keys = reference:get_keys()
                local exists = false
                for _, existing in ipairs(keys) do
                    exists = exists or existing == key
                end
                if #keys == 3 and not exists then
                    evictions = evictions + 1
                end
                actual:set(key, i, 1000)
                reference:set(key, i, 1000)
            elseif op == 1 then
                assert(actual:get(key) == reference:get(key))
            else
                assert(actual:delete(key) == reference:delete(key))
            end
            local a, b = actual:get_keys(), reference:get_keys()
            assert(#a == #b and #a <= 3)
            for index, value in ipairs(a) do
                assert(value == b[index], "statistics changed LRU ordering")
            end
            assert(stats.capacity_evictions == evictions)
        end
    end)
end


function _M.real_timer()
    local lru = require("apisix.core.lrucache")
    local log = require("apisix.core.log")
    local old_warn = log.warn
    local warnings = 0
    log.warn = function()
        warnings = warnings + 1
    end
    local opts = options(2)
    opts.stats.interval = 0.1
    local get = lru.new(opts)
    lru.init_worker()
    local ok, err = pcall(function()
        for key = 1, 3 do
            get(key, 1, create, key)
        end
        ngx.sleep(1.1)
        assert(warnings == 0)
        for key = 1, 3 do
            get(key, 1, create, key)
        end
        ngx.sleep(1.1)
        assert(warnings == 1, "the worker timer must report sustained capacity pressure")
    end)
    log.warn = old_warn
    assert(ok, err)
end


return _M
