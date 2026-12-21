#
# Licensed to the Apache Software Foundation (ASF) under one or more
# contributor license agreements.  See the NOTICE file distributed with
# this work for additional information regarding copyright ownership.
# The ASF licenses this file to You under the Apache License, Version 2.0
# (the "License"); you may not use this file except in compliance with
# the License.  You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
use t::APISIX 'no_plan';

repeat_each(1);
no_long_string();
no_root_location();
log_level("info");

run_tests;

__DATA__

=== TEST 1: sanity
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local idx = 0
            local function create_obj()
                idx = idx + 1
                return {idx = idx}
            end

            local obj = core.lrucache.global("key", nil, create_obj)
            ngx.say("obj: ", require("toolkit.json").encode(obj))

            obj = core.lrucache.global("key", nil, create_obj)
            ngx.say("obj: ", require("toolkit.json").encode(obj))

            obj = core.lrucache.global("key", "1", create_obj)
            ngx.say("obj: ", require("toolkit.json").encode(obj))
        }
    }
--- request
GET /t
--- response_body
obj: {"idx":1}
obj: {"idx":1}
obj: {"idx":2}



=== TEST 2: new
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local idx = 0
            local function create_obj()
                idx = idx + 1
                return {idx = idx}
            end

            local lru_get = core.lrucache.new()

            local obj = lru_get("key", nil, create_obj)
            ngx.say("obj: ", require("toolkit.json").encode(obj))

            obj = lru_get("key", nil, create_obj)
            ngx.say("obj: ", require("toolkit.json").encode(obj))

            obj = lru_get("key", "1", create_obj)
            ngx.say("obj: ", require("toolkit.json").encode(obj))

            obj = lru_get("key", "1", create_obj)
            ngx.say("obj: ", require("toolkit.json").encode(obj))

            obj = lru_get("key-different", "1", create_obj)
            ngx.say("obj: ", require("toolkit.json").encode(obj))
        }
    }
--- request
GET /t
--- response_body
obj: {"idx":1}
obj: {"idx":1}
obj: {"idx":2}
obj: {"idx":2}
obj: {"idx":3}



=== TEST 3: cache the non-table object, eg: number or string
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local idx = 0
            local function create_num()
                idx = idx + 1
                return idx
            end

            local obj = core.lrucache.global("key", nil, create_num)
            ngx.say("obj: ", require("toolkit.json").encode(obj))

            obj = core.lrucache.global("key", nil, create_num)
            ngx.say("obj: ", require("toolkit.json").encode(obj))

            obj = core.lrucache.global("key", "1", create_num)
            ngx.say("obj: ", require("toolkit.json").encode(obj))
        }
    }
--- request
GET /t
--- response_body
obj: 1
obj: 1
obj: 2



=== TEST 4: invalid_stale = true
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local idx = 0
            local function create_obj()
                idx = idx + 1
                return {idx = idx}
            end

            local lru_get = core.lrucache.new({
                ttl = 0.1, count = 256, invalid_stale = true,
            })

            local obj = lru_get("key", "ver", create_obj)
            ngx.say("obj: ", require("toolkit.json").encode(obj))
            local obj = lru_get("key", "ver", create_obj)
            ngx.say("obj: ", require("toolkit.json").encode(obj))

            ngx.sleep(0.15)
            local obj = lru_get("key", "ver", create_obj)
            ngx.say("obj: ", require("toolkit.json").encode(obj))
        }
    }
--- request
GET /t
--- response_body
obj: {"idx":1}
obj: {"idx":1}
obj: {"idx":2}



=== TEST 5: when creating cached objects, use resty-lock to avoid repeated creation.
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local idx = 0
            local function create_obj()
                idx = idx + 1
                ngx.sleep(0.1)
                return {idx = idx}
            end

            local lru_get = core.lrucache.new({
                ttl = 1, count = 256, invalid_stale = true, serial_creating = true,
            })

            local function f()
                local obj = lru_get("key", "ver", create_obj)
                ngx.say("obj: ", require("toolkit.json").encode(obj))
            end

            ngx.thread.spawn(f)
            ngx.thread.spawn(f)

            ngx.sleep(0.3)
        }
    }
--- request
GET /t
--- response_body
obj: {"idx":1}
obj: {"idx":1}



=== TEST 6: different `key` and `ver`, cached same one table
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local item = {}
            local idx = 0
            local function create_obj()
                idx = idx + 1
                ngx.say("create obj ", idx, " time")
                return item
            end

            local lru_get = core.lrucache.new({
                ttl = 10, count = 256
            })

            local obj = lru_get("key", "ver", create_obj)
            ngx.say("fetch obj: ", obj == item)

            obj = lru_get("key2", "ver2", create_obj)
            ngx.say("fetch obj: ", obj == item)

            obj = lru_get("key", "ver", create_obj)
            ngx.say("fetch obj: ", obj == item)
        }
    }
--- request
GET /t
--- response_body
create obj 1 time
fetch obj: true
create obj 2 time
fetch obj: true
fetch obj: true



=== TEST 7: a dropped lrucache releases its cached objects
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 10, count = 256, invalid_stale = true, refresh_stale = true,
            })
            local probe = setmetatable({}, {__mode = "v"})
            lru_get("key", "ver", function ()
                local obj = {}
                probe[1] = obj
                return obj
            end)

            lru_get = nil
            collectgarbage()
            collectgarbage()
            ngx.say("released: ", probe[1] == nil)
        }
    }
--- request
GET /t
--- response_body
released: true



=== TEST 8: inactive: an item not accessed within `inactive` is purged
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 1, count = 256, invalid_stale = true, refresh_stale = true,
                inactive = 1,
            })
            local probe = setmetatable({}, {__mode = "v"})
            local created = 0
            local function create_obj()
                created = created + 1
                local obj = {}
                probe[created] = obj
                return obj
            end

            lru_get("key", "ver", create_obj)
            -- purged once the 1s purge timer runs after `inactive`
            local deadline = ngx.now() + 5
            repeat
                ngx.sleep(0.2)
                collectgarbage()
                collectgarbage()
            until probe[1] == nil or ngx.now() > deadline
            ngx.say("released: ", probe[1] == nil)

            lru_get("key", "ver", create_obj)
            ngx.say("created: ", created)
        }
    }
--- request
GET /t
--- response_body
released: true
created: 2
--- timeout: 8



=== TEST 9: inactive: an item still in use is kept while its refresh keeps failing
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 0.5, count = 256, invalid_stale = true, refresh_stale = true,
                inactive = 1,
            })
            local created = 0
            local function create_obj()
                created = created + 1
                if created > 1 then
                    return nil, "refresh failure"
                end
                return {gen = created}
            end

            local obj = lru_get("key", "ver", create_obj)
            local same = true
            for _ = 1, 10 do
                ngx.sleep(0.3)
                if lru_get("key", "ver", create_obj) ~= obj then
                    same = false
                end
            end
            ngx.say("served the first object: ", same)
            ngx.say("refreshed: ", created > 1)
        }
    }
--- request
GET /t
--- response_body
served the first object: true
refreshed: true
--- error_log
refresh failure
--- timeout: 6



=== TEST 10: inactive: purging an item drops its pending refresh
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 0.2, count = 256, invalid_stale = true, refresh_stale = true,
                inactive = 1,
            })
            local created = 0
            local function create_obj()
                created = created + 1
                if created > 1 then
                    return nil, "refresh failure"
                end
                return {}
            end

            lru_get("key", "ver", create_obj)
            ngx.sleep(0.3)
            -- served stale, queues a refresh that keeps failing
            lru_get("key", "ver", create_obj)
            -- the purge itself is not observable here: leave it a wide margin
            ngx.sleep(3.5)
            local after_purge = created
            ngx.sleep(2.5)
            ngx.say("refresh retried after the purge: ", created > after_purge)
        }
    }
--- request
GET /t
--- response_body
refresh retried after the purge: false
--- error_log
refresh failure
--- timeout: 10



=== TEST 11: inactive: a refresh in flight does not bring a purged item back
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 0.5, count = 256, invalid_stale = true, refresh_stale = true,
                inactive = 1,
            })
            local created = 0
            local function create_obj()
                created = created + 1
                local gen = created
                if ngx.get_phase() == "timer" then
                    -- the item is purged while this refresh is running
                    ngx.sleep(4)
                end
                return {gen = gen}
            end

            lru_get("key", "ver", create_obj)
            ngx.sleep(0.6)
            -- served stale, queues the slow refresh
            lru_get("key", "ver", create_obj)
            ngx.sleep(5.5)

            ngx.say("gen: ", lru_get("key", "ver", create_obj).gen)
        }
    }
--- request
GET /t
--- response_body
gen: 3
--- timeout: 10



=== TEST 12: inactive: a dropped lrucache releases its cached objects
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 10, count = 256, invalid_stale = true, refresh_stale = true,
                inactive = 10,
            })
            local probe = setmetatable({}, {__mode = "v"})
            lru_get("key", "ver", function ()
                local obj = {}
                probe[1] = obj
                return obj
            end)

            lru_get = nil
            collectgarbage()
            collectgarbage()
            ngx.say("released: ", probe[1] == nil)
        }
    }
--- request
GET /t
--- response_body
released: true



=== TEST 13: an lrucache without inactive keeps idle items
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({ttl = 0.5, count = 256})
            local created = 0
            local function create_obj()
                created = created + 1
                return {}
            end

            local obj = lru_get("key", "ver", create_obj)
            ngx.sleep(2.5)
            ngx.say("same object: ", lru_get("key", "ver", create_obj) == obj)
            ngx.say("created: ", created)
        }
    }
--- request
GET /t
--- response_body
same object: true
created: 1
--- timeout: 5



=== TEST 14: refresh_stale: a refresh reporting the object gone deletes the item
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 0.2, count = 256, invalid_stale = true, refresh_stale = true,
            })
            local created = 0
            local function create_obj()
                created = created + 1
                if ngx.get_phase() == "timer" then
                    return nil, "object deleted", true
                end
                return {gen = created}
            end

            lru_get("key", "ver", create_obj)
            ngx.sleep(0.3)
            ngx.say("stale gen: ", lru_get("key", "ver", create_obj).gen)
            local deadline = ngx.now() + 5
            repeat
                ngx.sleep(0.1)
            until created >= 2 or ngx.now() > deadline
            ngx.say("gen after removal: ", lru_get("key", "ver", create_obj).gen)
            ngx.sleep(1.5)
            ngx.say("created: ", created)
        }
    }
--- request
GET /t
--- response_body
stale gen: 1
gen after removal: 3
created: 3
--- error_log
removed stale obj for key key: object deleted
--- timeout: 10



=== TEST 15: refresh_stale: failed refreshes keep the stale items, retry, and log once per lrucache
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 0.2, count = 256, invalid_stale = true, refresh_stale = true,
            })
            local created = 0
            local function create_obj()
                created = created + 1
                if ngx.get_phase() == "timer" then
                    return nil, "upstream unavailable"
                end
                return {gen = created}
            end

            local obj = lru_get("key", "ver", create_obj)
            lru_get("other", "ver", create_obj)
            ngx.sleep(0.3)
            lru_get("key", "ver", create_obj)
            lru_get("other", "ver", create_obj)
            local deadline = ngx.now() + 8
            repeat
                ngx.sleep(0.1)
            until created >= 8 or ngx.now() > deadline
            ngx.say("stale item served: ", lru_get("key", "ver", create_obj) == obj)
            ngx.say("retried: ", created >= 8)
        }
    }
--- request
GET /t
--- response_body
stale item served: true
retried: true
--- grep_error_log eval
qr/failed to refresh stale objs \d+ time\(s\) since the last report, keep serving them, e.g. key \w+: upstream unavailable/
--- grep_error_log_out eval
qr/^failed to refresh stale objs 1 time\(s\) since the last report, keep serving them, e.g. key (key|other): upstream unavailable\n$/
--- no_error_log
[error]
--- timeout: 12



=== TEST 16: refresh_stale: a refresh queued for a replaced item does not touch its replacement
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 0.2, count = 256, invalid_stale = true, refresh_stale = true,
            })
            local created = 0
            local probe_refreshed = false
            local function create_obj(ver)
                if ver == "probe" then
                    if ngx.get_phase() == "timer" then
                        probe_refreshed = true
                    end
                    return {}
                end

                created = created + 1
                if ngx.get_phase() == "timer" then
                    if ver == "v1" then
                        return nil, "object deleted", true
                    end
                    return nil, "refresh failed"
                end
                return {gen = created}
            end

            lru_get("key", "v1", create_obj, "v1")
            lru_get("probe", "v1", create_obj, "probe")
            ngx.sleep(0.3)
            -- served stale, queues a refresh of v1
            lru_get("key", "v1", create_obj, "v1")
            -- replaced synchronously before the refresh runs
            local obj = lru_get("key", "v2", create_obj, "v2")

            -- a stale item of the same lrucache queued now is refreshed in the
            -- same run as the v1 refresh, had it still been pending
            lru_get("probe", "v1", create_obj, "probe")
            local deadline = ngx.now() + 5
            repeat
                ngx.sleep(0.1)
            until probe_refreshed or ngx.now() > deadline
            ngx.say("refresh timer ran: ", probe_refreshed)
            ngx.say("created: ", created)
            -- v2 has expired by now: this lookup queues a refresh of v2, which
            -- only fails and so cannot remove anything
            ngx.say("replacement kept: ", lru_get("key", "v2", create_obj, "v2") == obj)
        }
    }
--- request
GET /t
--- response_body
refresh timer ran: true
created: 2
replacement kept: true
--- no_error_log
removed stale obj
--- timeout: 10



=== TEST 17: refresh_stale: a refresh queued for an item evicted for capacity is dropped
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 0.2, count = 3, invalid_stale = true, refresh_stale = true,
            })
            local refreshed = {}
            local function create_obj(key)
                if ngx.get_phase() == "timer" then
                    refreshed[key] = true
                end
                return {key = key}
            end

            lru_get("a", "ver", create_obj, "a")
            lru_get("probe", "ver", create_obj, "probe")
            ngx.sleep(0.3)
            -- served stale, queues a refresh of a
            lru_get("a", "ver", create_obj, "a")
            -- a stale item of the same lrucache, refreshed in the same run as a
            lru_get("probe", "ver", create_obj, "probe")
            -- two newer items evict a before its refresh runs
            local b = lru_get("b", "ver", create_obj, "b")
            local c = lru_get("c", "ver", create_obj, "c")
            local deadline = ngx.now() + 5
            repeat
                ngx.sleep(0.1)
            until refreshed["probe"] or ngx.now() > deadline
            ngx.say("refresh timer ran: ", refreshed["probe"])

            ngx.say("evicted item refreshed: ", refreshed["a"] == true)
            ngx.say("newer items kept: ", lru_get("b", "ver", create_obj, "b") == b
                                          and lru_get("c", "ver", create_obj, "c") == c)
        }
    }
--- request
GET /t
--- response_body
refresh timer ran: true
evicted item refreshed: false
newer items kept: true
--- timeout: 10



=== TEST 18: refresh_stale: a refresh whose item is evicted while it runs does not write it back
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 0.2, count = 2, invalid_stale = true, refresh_stale = true,
            })
            local refresh_started, refresh_done = false, false
            local function create_obj(key)
                if ngx.get_phase() == "timer" and key == "a" then
                    refresh_started = true
                    ngx.sleep(0.5)
                    refresh_done = true
                end
                return {key = key}
            end

            lru_get("a", "ver", create_obj, "a")
            ngx.sleep(0.3)
            -- served stale, queues a refresh of a
            lru_get("a", "ver", create_obj, "a")
            local deadline = ngx.now() + 5
            repeat
                ngx.sleep(0.05)
            until refresh_started or ngx.now() > deadline

            -- two newer items evict a while its refresh waits
            local b = lru_get("b", "ver", create_obj, "b")
            local c = lru_get("c", "ver", create_obj, "c")
            repeat
                ngx.sleep(0.05)
            until refresh_done or ngx.now() > deadline
            ngx.sleep(0.05)

            ngx.say("refresh done: ", refresh_done)
            ngx.say("newer items kept: ", lru_get("b", "ver", create_obj, "b") == b
                                          and lru_get("c", "ver", create_obj, "c") == c)
        }
    }
--- request
GET /t
--- response_body
refresh done: true
newer items kept: true
--- no_error_log
successfully refresh stale obj for key a
--- timeout: 10



=== TEST 19: refresh_stale: a refresh raising an error keeps its stale item and does not stop the others
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 0.2, count = 8, invalid_stale = true, refresh_stale = true,
            })
            local function create_obj(key, gen)
                if ngx.get_phase() == "timer" and key == "broken" then
                    error("bad object")
                end
                return {gen = gen}
            end

            local broken = lru_get("broken", "ver", create_obj, "broken", 1)
            lru_get("fine", "ver", create_obj, "fine", 1)
            ngx.sleep(0.3)
            -- served stale, queues both refreshes
            lru_get("broken", "ver", create_obj, "broken", 2)
            lru_get("fine", "ver", create_obj, "fine", 2)

            local deadline = ngx.now() + 5
            local fine
            repeat
                ngx.sleep(0.1)
                fine = lru_get("fine", "ver", create_obj, "fine", 2)
            until fine.gen == 2 or ngx.now() > deadline
            ngx.say("other item refreshed: ", fine.gen == 2)
            ngx.say("stale item served: ",
                    lru_get("broken", "ver", create_obj, "broken", 2) == broken)
        }
    }
--- request
GET /t
--- response_body
other item refreshed: true
stale item served: true
--- error_log
failed to refresh stale objs 1 time(s) since the last report, keep serving them, e.g. key broken:
bad object
--- timeout: 10



=== TEST 20: refresh_stale: a slow refresh does not delay the refreshes of another lrucache
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local slow = core.lrucache.new({
                ttl = 0.2, count = 8, invalid_stale = true, refresh_stale = true,
            })
            local function create_slow(key)
                if ngx.get_phase() == "timer" then
                    ngx.sleep(2)
                end
                return {key = key}
            end

            local fast = core.lrucache.new({
                ttl = 0.2, count = 8, invalid_stale = true, refresh_stale = true,
            })
            local fast_refreshes = 0
            local function create_fast()
                if ngx.get_phase() == "timer" then
                    fast_refreshes = fast_refreshes + 1
                end
                return {}
            end

            for i = 1, 5 do
                slow("key" .. i, "ver", create_slow, "key" .. i)
            end
            fast("key", "ver", create_fast)
            ngx.sleep(0.3)
            -- the slow lrucache needs 10s to refresh its five items
            for i = 1, 5 do
                slow("key" .. i, "ver", create_slow, "key" .. i)
            end

            local deadline = ngx.now() + 5
            while ngx.now() < deadline do
                fast("key", "ver", create_fast)
                ngx.sleep(0.25)
            end
            ngx.say("refreshed meanwhile: ", fast_refreshes >= 3)
        }
    }
--- request
GET /t
--- response_body
refreshed meanwhile: true
--- timeout: 15



=== TEST 21: refresh_retry_interval: a failed refresh is retried after the interval, and other items are not held back
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 0.2, count = 8, invalid_stale = true, refresh_stale = true,
                refresh_retry_interval = 2,
            })
            local attempts = {}
            local good_refreshes = 0
            local function create_obj(key)
                if ngx.get_phase() == "timer" then
                    if key == "failing" then
                        attempts[#attempts + 1] = ngx.now()
                        return nil, "source unavailable"
                    end
                    good_refreshes = good_refreshes + 1
                end
                return {key = key}
            end

            lru_get("failing", "ver", create_obj, "failing")
            lru_get("good", "ver", create_obj, "good")
            ngx.sleep(0.3)
            local deadline = ngx.now() + 5
            while ngx.now() < deadline do
                -- served stale, and their refreshes queued again
                lru_get("failing", "ver", create_obj, "failing")
                lru_get("good", "ver", create_obj, "good")
                ngx.sleep(0.1)
            end

            local shortest = math.huge
            for i = 2, #attempts do
                shortest = math.min(shortest, attempts[i] - attempts[i - 1])
            end
            ngx.say("failing item retried: ", #attempts >= 2)
            ngx.say("not before the interval: ", shortest >= 1.95)
            ngx.say("other item refreshed meanwhile: ", good_refreshes >= 4)
        }
    }
--- request
GET /t
--- response_body
failing item retried: true
not before the interval: true
other item refreshed meanwhile: true
--- timeout: 10



=== TEST 22: refresh_retry_interval: an item created again synchronously is refreshed without waiting
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 0.2, count = 8, invalid_stale = true, refresh_stale = true,
                refresh_retry_interval = 30,
            })
            local attempts = {}
            local function create_obj(ver)
                if ngx.get_phase() == "timer" then
                    attempts[ver] = (attempts[ver] or 0) + 1
                    return nil, "source unavailable"
                end
                return {ver = ver}
            end

            lru_get("key", "v1", create_obj, "v1")
            ngx.sleep(0.3)
            lru_get("key", "v1", create_obj, "v1")
            local deadline = ngx.now() + 3
            repeat
                ngx.sleep(0.1)
            until attempts["v1"] or ngx.now() > deadline
            ngx.say("v1 refresh failed: ", attempts["v1"])
            -- served stale, and its refresh waits for the interval
            for _ = 1, 15 do
                lru_get("key", "v1", create_obj, "v1")
                ngx.sleep(0.1)
            end

            -- a new version is created synchronously; its own refresh does
            -- not inherit the 30s wait of the failed v1 refresh
            lru_get("key", "v2", create_obj, "v2")
            ngx.sleep(0.3)
            deadline = ngx.now() + 3
            repeat
                lru_get("key", "v2", create_obj, "v2")
                ngx.sleep(0.1)
            until attempts["v2"] or ngx.now() > deadline
            ngx.say("v2 refreshed at once: ", attempts["v2"] ~= nil)
            ngx.say("v1 not retried: ", attempts["v1"])
        }
    }
--- request
GET /t
--- response_body
v1 refresh failed: 1
v2 refreshed at once: true
v1 not retried: 1
--- timeout: 10



=== TEST 23: refresh_gone_hook: called before the removal, and only by a refresh that still owns the item
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local hooked = {}
            local started = {}
            local lru_get, create_obj
            lru_get = core.lrucache.new({
                ttl = 0.2, count = 8, invalid_stale = true, refresh_stale = true,
                refresh_gone_hook = function (key, err)
                    -- the item is still cached when the hook runs
                    local cached = lru_get(key, "v1", create_obj, key, "v1") ~= nil
                    hooked[#hooked + 1] = key .. " (" .. err .. ", cached: "
                                          .. tostring(cached) .. ")"
                end,
            })
            create_obj = function (key, ver)
                if ngx.get_phase() == "timer" then
                    started[key] = true
                    if key == "replaced" then
                        ngx.sleep(0.5)
                    end
                    return nil, "deleted", true
                end
                return {ver = ver}
            end

            lru_get("gone", "v1", create_obj, "gone", "v1")
            lru_get("replaced", "v1", create_obj, "replaced", "v1")
            ngx.sleep(0.3)
            lru_get("gone", "v1", create_obj, "gone", "v1")
            lru_get("replaced", "v1", create_obj, "replaced", "v1")

            -- created again synchronously while its refresh waits
            local deadline = ngx.now() + 3
            repeat
                ngx.sleep(0.05)
            until started["replaced"] or ngx.now() > deadline
            local replacement = lru_get("replaced", "v2", create_obj, "replaced", "v2")
            ngx.sleep(1)

            ngx.say("hooked: ", table.concat(hooked, ", "))
            ngx.say("replacement kept: ",
                    lru_get("replaced", "v2", create_obj, "replaced", "v2") == replacement)
        }
    }
--- request
GET /t
--- response_body
hooked: gone (deleted, cached: true)
replacement kept: true
--- timeout: 10



=== TEST 24: refresh_stale: an lrucache keeps refreshing after its refresh timer was dropped
--- extra_init_by_lua_start
    -- drop the first refresh timer of an lrucache uncalled, as nginx does
    -- when running timers or connections are exhausted when it fires
    local timer_at = ngx.timer.at
    ngx.timer.at = function (delay, handler, ...)
        local caller = debug.getinfo(2, "S").source
        if not _G.lrucache_timer_dropped and caller:find("core/lrucache.lua", 1, true) then
            _G.lrucache_timer_dropped = true
            return true
        end
        return timer_at(delay, handler, ...)
    end
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 0.2, count = 8, invalid_stale = true, refresh_stale = true,
            })
            local refreshed = false
            local function create_obj()
                if ngx.get_phase() == "timer" then
                    refreshed = true
                end
                return {}
            end

            lru_get("key", "ver", create_obj)
            ngx.sleep(0.3)
            local deadline = ngx.now() + 4
            repeat
                lru_get("key", "ver", create_obj)
                ngx.sleep(0.1)
            until refreshed or ngx.now() > deadline
            ngx.say("timer dropped: ", _G.lrucache_timer_dropped)
            ngx.say("refreshed: ", refreshed)
        }
    }
--- request
GET /t
--- response_body
timer dropped: true
refreshed: true
--- timeout: 10



=== TEST 25: refresh_stale: the refresh runs of an lrucache never overlap
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")

            local lru_get = core.lrucache.new({
                ttl = 0.2, count = 8, invalid_stale = true, refresh_stale = true,
            })
            local running, most_running, runs = 0, 0, 0
            local function create_obj()
                if ngx.get_phase() == "timer" then
                    running = running + 1
                    most_running = math.max(most_running, running)
                    ngx.sleep(1.5)
                    running = running - 1
                    runs = runs + 1
                end
                return {}
            end

            lru_get("key", "ver", create_obj)
            ngx.sleep(0.3)
            local deadline = ngx.now() + 5
            while ngx.now() < deadline do
                lru_get("key", "ver", create_obj)
                ngx.sleep(0.1)
            end
            ngx.say("refreshed more than once: ", runs >= 2)
            ngx.say("most refreshes at once: ", most_running)
        }
    }
--- request
GET /t
--- response_body
refreshed more than once: true
most refreshes at once: 1
--- timeout: 10
