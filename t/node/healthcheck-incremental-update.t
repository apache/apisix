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
log_level('warn');
no_root_location();
no_shuffle();

run_tests();

__DATA__

=== TEST 1: node-only change reuses the checker (no destroy-and-rebuild)
--- extra_init_worker_by_lua
    local healthcheck = require("resty.healthcheck")
    local new = healthcheck.new
    healthcheck.new = function(...)
        ngx.log(ngx.WARN, "create new checker")
        local obj = new(...)
        local clear = obj.delayed_clear
        obj.delayed_clear = function(...)
            ngx.log(ngx.WARN, "clear checker")
            return clear(...)
        end
        return obj
    end

--- config
location /t {
    content_by_lua_block {
        local checks = [[{
            "active":{
                "http_path":"/hello",
                "timeout":1,
                "type":"http",
                "healthy":{ "interval":1, "successes":1 },
                "unhealthy":{ "interval":1, "http_failures":2 }
            }
        }]]
        local function cfg(nodes)
            return [[{
                "upstream": {
                    "nodes": ]] .. nodes .. [[,
                    "type": "roundrobin",
                    "checks": ]] .. checks .. [[
                },
                "uri": "/hello"
            }]]
        end

        local t = require("lib.test_admin").test
        -- initial config: one node -> creates the checker
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT,
                 cfg('{"127.0.0.1:1980": 1}')) < 300)
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(2)

        -- node-only change (checks unchanged): should reconcile in place,
        -- NOT create a new checker nor delayed_clear the old one
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT,
                 cfg('{"127.0.0.1:1980": 1, "127.0.0.1:1981": 1}')) < 300)
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(2)
        ngx.say("done")
    }
}

--- request
GET /t
--- response_body
done
--- no_error_log
clear checker
--- error_log
create new checker
--- timeout: 8



=== TEST 2: checks-config change updates the checker in place (no destroy-and-rebuild)
--- extra_init_worker_by_lua
    local healthcheck = require("resty.healthcheck")
    local new = healthcheck.new
    healthcheck.new = function(...)
        ngx.log(ngx.WARN, "create new checker")
        local obj = new(...)
        local clear = obj.delayed_clear
        obj.delayed_clear = function(...)
            ngx.log(ngx.WARN, "clear checker")
            return clear(...)
        end
        local update_checks = obj.update_checks
        obj.update_checks = function(...)
            ngx.log(ngx.WARN, "update checker checks")
            return update_checks(...)
        end
        return obj
    end

--- config
location /t {
    content_by_lua_block {
        local function cfg(interval)
            return [[{
                "upstream": {
                    "nodes": {"127.0.0.1:1980": 1},
                    "type": "roundrobin",
                    "checks": {
                        "active":{
                            "http_path":"/hello",
                            "timeout":1,
                            "type":"http",
                            "healthy":{ "interval":]] .. interval .. [[, "successes":1 },
                            "unhealthy":{ "interval":1, "http_failures":2 }
                        }
                    }
                },
                "uri": "/hello"
            }]]
        end

        local t = require("lib.test_admin").test
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, cfg(1)) < 300)
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(2)
        -- change the checks config -> updates checks in place without delayed_clear or rebuild
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, cfg(2)) < 300)
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(2)
        ngx.say("done")
    }
}

--- request
GET /t
--- response_body
done
--- no_error_log
clear checker
--- grep_error_log eval
qr/create new checker|update checker checks/
--- grep_error_log_out
create new checker
update checker checks
--- timeout: 8



=== TEST 3: surviving targets are not purged after an in-place checks-config update
# Changing the checks config updates the checker in place via update_checks()
# without calling delayed_clear(), so surviving nodes stay registered past the
# delayed-clear window.
--- config
location /t {
    content_by_lua_block {
        local json = require("apisix.core.json")
        local t = require("lib.test_admin").test
        local function cfg(interval)
            return [[{
                "upstream": {
                    "nodes": {"127.0.0.1:1980": 1, "127.0.0.1:1981": 1},
                    "type": "roundrobin",
                    "checks": {
                        "active":{
                            "http_path":"/hello",
                            "type":"http",
                            "healthy":{ "interval":]] .. interval .. [[, "successes":1 },
                            "unhealthy":{ "interval":1, "http_failures":2 }
                        }
                    }
                },
                "uri": "/hello"
            }]]
        end
        local function count_nodes()
            local _, _, res = t('/v1/healthcheck', ngx.HTTP_GET)
            local n = 0
            for _, info in ipairs(json.decode(res)) do
                n = n + #(info.nodes or {})
            end
            return n
        end

        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, cfg(1)) < 300)
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(2)

        -- change the checks config (interval 1 -> 2) while keeping both nodes:
        -- updates the checker in place without calling delayed_clear()
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, cfg(2)) < 300)
        t('/hello', ngx.HTTP_GET)

        -- wait past DELAYED_CLEAR_TIMEOUT (10s) plus a cleanup window
        ngx.sleep(15)

        -- both surviving nodes must still be present in the live checker
        ngx.say("nodes_after: ", count_nodes())
    }
}
--- request
GET /t
--- response_body
nodes_after: 2
--- no_error_log
failed to run timer_working_pool_check
failed to run timer_create_checker
failed to create healthcheck
failed to add healthcheck target
failed to remove healthcheck target
--- timeout: 30



=== TEST 4: a node-only update keeps filtering an already-unhealthy node during the transition
# Before the fetch_checker fix, a node-only version change made fetch_checker()
# return nil until the 1s timer reconciled, so api_ctx.up_checker was nil and the
# balancer fell back to all nodes -- a node already known unhealthy could take
# traffic during the transition (apache/apisix#13282 health-filter bypass window).
--- config
location /t {
    content_by_lua_block {
        local t = require("lib.test_admin").test
        local http = require("resty.http")

        local function put(nodes)
            return t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
                "uri": "/hello",
                "upstream": {
                    "type": "roundrobin",
                    "retries": 0,
                    "nodes": ]] .. nodes .. [[,
                    "checks": {
                        "active": {
                            "type": "tcp",
                            "healthy":   { "interval": 1, "successes": 1 },
                            "unhealthy": { "interval": 1, "tcp_failures": 1 }
                        }
                    }
                }
            }]])
        end

        -- start with only the healthy node so the checker is created without the
        -- dead node ever being in the picker yet
        assert(put('{"127.0.0.1:1980": 1}') < 300)
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(1)

        -- add the dead node (node-only change) and let active checks mark it
        -- unhealthy; a request is needed to enqueue the reconcile
        assert(put('{"127.0.0.1:1980": 1, "127.0.0.1:1970": 1}') < 300)
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(3)

        -- another node-only update opens a fresh version-transition window;
        -- immediately burst requests before timer_create_checker reconciles
        assert(put('{"127.0.0.1:1980": 1, "127.0.0.1:1970": 1}') < 300)
        local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/hello"
        local errors = 0
        for _ = 1, 20 do
            local httpc = http.new()
            local res = httpc:request_uri(uri, { method = "GET", keepalive = false })
            if not res or res.status ~= 200 then
                errors = errors + 1
            end
        end
        -- the already-unhealthy dead node must stay filtered throughout
        ngx.say("errors: ", errors)
    }
}
--- request
GET /t
--- response_body
errors: 0
--- error_log
unhealthy TCP increment
--- timeout: 15



=== TEST 5: create_checker removes targets left stale in the shm by another worker
# Multi-worker: a peer worker created the checker with a node that was later
# removed, leaving it in the shared shm. A worker that never had the checker
# reaches create_checker(), which must reconcile the shm (not just add) so the
# stale node stops being probed and reported by /v1/healthcheck
# (apache/apisix#13282, multi-worker).
--- config
location /t {
    content_by_lua_block {
        local json = require("apisix.core.json")
        local t = require("lib.test_admin").test

        -- simulate a peer worker: seed route 1's checker shm target list with a
        -- node (1970) that the config below will not contain
        local healthcheck = require("resty.healthcheck")
        local seed = healthcheck.new({
            name = "upstream#/apisix/routes/1",
            shm_name = "upstream-healthcheck",
            events_module = "resty.events",
            checks = { active = { type = "tcp",
                healthy = { interval = 100, successes = 1 },
                unhealthy = { interval = 100, tcp_failures = 1 } } },
        })
        seed:add_target("127.0.0.1", 1970, nil, true)

        -- this worker has no checker in its working pool, so the first request
        -- goes through create_checker() for the current config {1980}
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
            "uri": "/hello",
            "upstream": {
                "type": "roundrobin",
                "nodes": {"127.0.0.1:1980": 1},
                "checks": { "active": { "type": "tcp",
                    "healthy": { "interval": 1, "successes": 1 },
                    "unhealthy": { "interval": 1, "tcp_failures": 1 } } }
            }
        }]]) < 300)
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(2)

        -- create_checker's reconcile must have removed the stale 1970
        local _, _, res = t('/v1/healthcheck', ngx.HTTP_GET)
        local has_1970 = false
        for _, info in ipairs(json.decode(res)) do
            for _, node in ipairs(info.nodes or {}) do
                if node.port == 1970 then has_1970 = true end
            end
        end
        ngx.say("stale_1970: ", tostring(has_1970))
    }
}
--- request
GET /t
--- response_body
stale_1970: false
--- no_error_log
failed to run timer_working_pool_check
failed to run timer_create_checker
failed to create healthcheck
failed to add healthcheck target
failed to remove healthcheck target
--- timeout: 8



=== TEST 6: in-place checks update on an idle worker does not purge a peer worker's live shm targets
# Multi-worker: after a checks-config change, a worker that did NOT serve traffic
# reconciles its existing checker in place via update_checks() + set_targets()
# without calling delayed_clear(), so a peer worker's live targets remain intact
# past the delayed-clear window (apache/apisix#13282, multi-worker).
--- config
location /t {
    content_by_lua_block {
        local healthcheck = require("resty.healthcheck")
        local t = require("lib.test_admin").test

        local NAME = "upstream#/apisix/routes/1"
        local SHM = "upstream-healthcheck"

        -- peer worker (worker A): a live, running checker for the same resource
        -- that owns the shared shm target list and holds node 1980
        local peer = healthcheck.new({
            name = NAME, shm_name = SHM, events_module = "resty.events",
            checks = { active = { type = "tcp",
                healthy = { interval = 1, successes = 1 },
                unhealthy = { interval = 1, tcp_failures = 1 } } },
        })
        peer:add_target("127.0.0.1", 1980, nil, true)

        local function cfg(interval)
            return [[{
                "uri": "/hello",
                "upstream": {
                    "type": "roundrobin",
                    "nodes": {"127.0.0.1:1980": 1},
                    "checks": { "active": { "type": "tcp",
                        "healthy": { "interval": ]] .. interval .. [[, "successes": 1 },
                        "unhealthy": { "interval": 1, "tcp_failures": 1 } } }
                }
            }]]
        end

        -- this worker builds its own checker at checks-interval 1 (serves once)
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, cfg(1)) < 300)
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(2)

        -- change the checks config but send NO request to route 1: the worker
        -- timer updates the existing checker in place without delayed_clear().
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, cfg(2)) < 300)

        -- wait past DELAYED_CLEAR_TIMEOUT (10s) + a cleanup window
        ngx.sleep(15)

        -- the peer's live target must survive in the shared shm
        local list = healthcheck.get_target_list(NAME, SHM) or {}
        local live_1980 = false
        for _, tg in ipairs(list) do
            if tg.port == 1980 then live_1980 = true end
        end
        ngx.say("live_1980: ", tostring(live_1980))
    }
}
--- request
GET /t
--- response_body
live_1980: true
--- no_error_log
failed to run timer_working_pool_check
failed to run timer_create_checker
failed to create healthcheck
failed to add healthcheck target
failed to remove healthcheck target
--- timeout: 30



=== TEST 7: recreating the same upstream id during the delayed-clear window keeps its targets
# Deleting an upstream schedules a delayed_clear() of its shm target list. If the
# same id is recreated within that window and served, create_checker() re-adds the
# targets, which must un-mark the pending purge_time so the recreated node is NOT
# purged when the window elapses (apache/apisix#13282).
--- config
location /t {
    content_by_lua_block {
        local healthcheck = require("resty.healthcheck")
        local t = require("lib.test_admin").test
        local NAME = "upstream#/apisix/routes/1"
        local SHM = "upstream-healthcheck"

        local cfg = [[{
            "uri": "/hello",
            "upstream": {
                "type": "roundrobin",
                "nodes": {"127.0.0.1:1980": 1},
                "checks": { "active": { "type": "tcp",
                    "healthy": { "interval": 1, "successes": 1 },
                    "unhealthy": { "interval": 1, "tcp_failures": 1 } } }
            }
        }]]

        -- create + build checker
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, cfg) < 300)
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(2)

        -- delete: timer_working_pool_check destroys and delayed_clear()s the shm
        assert(t('/apisix/admin/routes/1', ngx.HTTP_DELETE) < 300)
        ngx.sleep(2)  -- let the destroy fire, still within the 10s clear window

        -- recreate the SAME id within the window and serve it -> create_checker re-adds
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, cfg) < 300)
        t('/hello', ngx.HTTP_GET)

        -- wait past the original delayed_clear window
        ngx.sleep(12)

        local list = healthcheck.get_target_list(NAME, SHM) or {}
        local live_1980 = false
        for _, tg in ipairs(list) do
            if tg.port == 1980 then live_1980 = true end
        end
        ngx.say("live_1980: ", tostring(live_1980))
    }
}
--- request
GET /t
--- response_body
live_1980: true
--- no_error_log
failed to run timer_working_pool_check
failed to run timer_create_checker
failed to create healthcheck
failed to add healthcheck target
failed to remove healthcheck target
--- timeout: 40



=== TEST 8: deleting an upstream cleans its shm target list
# Deleting an upstream (with a live checker) must eventually remove its targets
# from the shared shm so a stale node is no longer probed or reported by
# /v1/healthcheck.
--- config
location /t {
    content_by_lua_block {
        local healthcheck = require("resty.healthcheck")
        local t = require("lib.test_admin").test
        local NAME = "upstream#/apisix/routes/1"
        local SHM = "upstream-healthcheck"

        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
            "uri": "/hello",
            "upstream": {
                "type": "roundrobin",
                "nodes": {"127.0.0.1:1980": 1},
                "checks": { "active": { "type": "tcp",
                    "healthy": { "interval": 1, "successes": 1 },
                    "unhealthy": { "interval": 1, "tcp_failures": 1 } } }
            }
        }]]) < 300)
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(2)

        assert(t('/apisix/admin/routes/1', ngx.HTTP_DELETE) < 300)
        -- wait past the delayed_clear window plus a cleanup margin
        ngx.sleep(15)

        local list = healthcheck.get_target_list(NAME, SHM) or {}
        ngx.say("targets_after_delete: ", #list)
    }
}
--- request
GET /t
--- response_body
targets_after_delete: 0
--- no_error_log
failed to run timer_working_pool_check
failed to run timer_create_checker
failed to create healthcheck
failed to add healthcheck target
failed to remove healthcheck target
--- timeout: 30



=== TEST 9: create_checker applies a Host-header-only change instead of wiping the target
# Multi-worker: a peer worker registered node 1980 with Host header "old.com".
# The config now wants the same ip+port but Host header "new.com". Since
# resty.healthcheck keys a target by ip+port+hostname (not the Host header),
# create_checker must remove the stale key BEFORE adding -- otherwise the add is
# a no-op on the existing identity and the following remove wipes the target
# entirely (apache/apisix#13282).
--- config
location /t {
    content_by_lua_block {
        local healthcheck = require("resty.healthcheck")
        local t = require("lib.test_admin").test
        local NAME = "upstream#/apisix/routes/1"
        local SHM = "upstream-healthcheck"

        -- peer worker: same identity (127.0.0.1:1980) with Host header "old.com"
        local seed = healthcheck.new({
            name = NAME, shm_name = SHM, events_module = "resty.events",
            checks = { active = { type = "tcp",
                healthy = { interval = 100, successes = 1 },
                unhealthy = { interval = 100, tcp_failures = 1 } } },
        })
        seed:add_target("127.0.0.1", 1980, nil, true, "old.com")

        -- this worker has no checker; the first request runs create_checker() for
        -- a config that wants the same node with Host header "new.com"
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
            "uri": "/hello",
            "upstream": {
                "type": "roundrobin",
                "nodes": {"127.0.0.1:1980": 1},
                "pass_host": "rewrite",
                "upstream_host": "new.com",
                "checks": { "active": { "type": "tcp",
                    "healthy": { "interval": 1, "successes": 1 },
                    "unhealthy": { "interval": 1, "tcp_failures": 1 } } }
            }
        }]]) < 300)
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(2)

        -- the target must survive with the new Host header, not be wiped
        local list = healthcheck.get_target_list(NAME, SHM) or {}
        local hdr = "<absent>"
        for _, tg in ipairs(list) do
            if tg.port == 1980 then hdr = tostring(tg.hostheader) end
        end
        ngx.say("hdr: ", hdr)
    }
}
--- request
GET /t
--- response_body
hdr: new.com
--- no_error_log
failed to run timer_working_pool_check
failed to run timer_create_checker
failed to create healthcheck
failed to add healthcheck target
failed to remove healthcheck target
--- timeout: 8



=== TEST 10: create_checker removes a stale target when checks.active.host (hostname) changes
# resty.healthcheck keys a target by ip+port+hostname, and checks.active.host maps
# to that hostname. A multi-worker cold start where a peer registered the node
# under one active-check host and the config now uses another must remove the
# stale identity, not leave both probed and reported (apache/apisix#13282).
--- config
location /t {
    content_by_lua_block {
        local healthcheck = require("resty.healthcheck")
        local t = require("lib.test_admin").test
        local NAME = "upstream#/apisix/routes/1"
        local SHM = "upstream-healthcheck"

        -- peer worker: node 1980 registered with active-check hostname "old-host"
        local seed = healthcheck.new({
            name = NAME, shm_name = SHM, events_module = "resty.events",
            checks = { active = { type = "http", http_path = "/status",
                healthy = { interval = 100, successes = 1 },
                unhealthy = { interval = 100, http_failures = 1 } } },
        })
        seed:add_target("127.0.0.1", 1980, "old-host", true)

        -- this worker has no checker; create_checker runs for a config whose
        -- checks.active.host is "new-host" (same ip+port, different identity)
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
            "uri": "/hello",
            "upstream": {
                "type": "roundrobin",
                "nodes": {"127.0.0.1:1980": 1},
                "checks": { "active": { "type": "http", "http_path": "/status",
                    "host": "new-host",
                    "healthy": { "interval": 1, "successes": 1 },
                    "unhealthy": { "interval": 1, "http_failures": 1 } } }
            }
        }]]) < 300)
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(2)

        -- the stale "old-host" identity must be gone; only "new-host" remains
        local list = healthcheck.get_target_list(NAME, SHM) or {}
        local hosts = {}
        for _, tg in ipairs(list) do
            if tg.port == 1980 then hosts[#hosts + 1] = tostring(tg.hostname) end
        end
        table.sort(hosts)
        ngx.say("hostnames: ", table.concat(hosts, ","))
    }
}
--- request
GET /t
--- response_body
hostnames: new-host
--- no_error_log
failed to run timer_working_pool_check
failed to run timer_create_checker
failed to create healthcheck
failed to add healthcheck target
failed to remove healthcheck target
--- timeout: 8



=== TEST 11: a nodes-only update reconciles the checker even without traffic
# timer_working_pool_check keeps the checker alive on a nodes-only change, but the
# reconcile runs in timer_create_checker which drains waiting_pool. waiting_pool
# is normally filled by fetch_checker (request-driven), so without this worker's
# timer enqueuing the new version, a nodes-only update on an upstream that gets no
# further traffic would keep probing/reporting the old node set (apache/apisix#13282).
--- config
location /t {
    content_by_lua_block {
        local healthcheck = require("resty.healthcheck")
        local t = require("lib.test_admin").test
        local NAME = "upstream#/apisix/routes/1"
        local SHM = "upstream-healthcheck"
        local function cfg(nodes)
            return [[{
                "uri": "/hello",
                "upstream": {
                    "type": "roundrobin",
                    "nodes": ]] .. nodes .. [[,
                    "checks": { "active": { "type": "tcp",
                        "healthy": { "interval": 1, "successes": 1 },
                        "unhealthy": { "interval": 1, "tcp_failures": 1 } } }
                }
            }]]
        end
        local function shm_ports()
            local list = healthcheck.get_target_list(NAME, SHM) or {}
            local ports = {}
            for _, tg in ipairs(list) do
                ports[#ports + 1] = tg.port
            end
            table.sort(ports)
            return table.concat(ports, ",")
        end

        -- build the checker with the initial node set (one request)
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT,
                 cfg('{"127.0.0.1:1980": 1, "127.0.0.1:1981": 1}')) < 300)
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(2)

        -- nodes-only change (remove 1981, add 1982) but send NO request to route 1;
        -- the reconcile must still happen, driven by timer_working_pool_check
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT,
                 cfg('{"127.0.0.1:1980": 1, "127.0.0.1:1982": 1}')) < 300)
        ngx.sleep(3)

        ngx.say("ports: ", shm_ports())
    }
}
--- request
GET /t
--- response_body
ports: 1980,1982
--- no_error_log
failed to run timer_working_pool_check
failed to run timer_create_checker
failed to create healthcheck
failed to add healthcheck target
failed to remove healthcheck target
--- timeout: 8



=== TEST 12: a checks-config change reconciles without traffic (no orphaned shm targets)
# On a checks-config change, timer_working_pool_check marks waiting_pool dirty
# so timer_create_checker updates the existing checker in place via
# update_checks() + set_targets() on its per-worker timer, without traffic
# (apache/apisix#13282).
--- config
location /t {
    content_by_lua_block {
        local healthcheck = require("resty.healthcheck")
        local t = require("lib.test_admin").test
        local NAME = "upstream#/apisix/routes/1"
        local SHM = "upstream-healthcheck"
        local function cfg(interval, nodes)
            return [[{
                "uri": "/hello",
                "upstream": {
                    "type": "roundrobin",
                    "nodes": ]] .. nodes .. [[,
                    "checks": { "active": { "type": "tcp",
                        "healthy": { "interval": ]] .. interval .. [[, "successes": 1 },
                        "unhealthy": { "interval": 1, "tcp_failures": 1 } } }
                }
            }]]
        end
        local function shm_ports()
            local list = healthcheck.get_target_list(NAME, SHM) or {}
            local ports = {}
            for _, tg in ipairs(list) do
                ports[#ports + 1] = tg.port
            end
            table.sort(ports)
            return table.concat(ports, ",")
        end

        -- build the checker (one request)
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT,
                 cfg(1, '{"127.0.0.1:1980": 1, "127.0.0.1:1981": 1}')) < 300)
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(2)

        -- change the checks config (and the nodes) but send NO request to route 1;
        -- the shm must still reconcile to the new node set, driven by the timers
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT,
                 cfg(2, '{"127.0.0.1:1980": 1, "127.0.0.1:1982": 1}')) < 300)
        ngx.sleep(3)

        ngx.say("ports: ", shm_ports())
    }
}
--- request
GET /t
--- response_body
ports: 1980,1982
--- no_error_log
failed to run timer_working_pool_check
failed to run timer_create_checker
failed to create healthcheck
failed to add healthcheck target
failed to remove healthcheck target
--- timeout: 8



=== TEST 13: idle updates preserve resolved domain targets, default portless HTTP nodes, and isolate invalid checks
--- config
location /t {
    content_by_lua_block {
        local healthcheck = require("resty.healthcheck")
        local t = require("lib.test_admin").test
        local SHM = "upstream-healthcheck"

        local function seed(uri)
            local until_t = ngx.now() + 5
            while ngx.now() < until_t do
                local code = t(uri, ngx.HTTP_GET)
                if code ~= 404 then
                    return
                end
                ngx.sleep(0.05)
            end
            error("route did not match: " .. uri)
        end

        -- 1. Domain nodes: resolve localhost on request, probe 1970 unhealthy,
        -- then update checks while idle -- resolved IP & unhealthy state must stay.
        local function domain_cfg(interval)
            return [[{
                "uri": "/hello",
                "upstream": {
                    "type": "roundrobin",
                    "nodes": {"localhost:1980": 1, "localhost:1970": 1},
                    "checks": { "active": { "type": "tcp",
                        "healthy": { "interval": ]] .. interval .. [[, "successes": 1 },
                        "unhealthy": { "interval": 1, "tcp_failures": 1 } } }
                }
            }]]
        end
        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, domain_cfg(1)) < 300)
        seed('/hello')
        local deadline = ngx.now() + 8
        local dead_ready = false
        while ngx.now() < deadline do
            local list = healthcheck.get_target_list("upstream#/apisix/routes/1", SHM) or {}
            for _, tg in ipairs(list) do
                if tg.ip == "127.0.0.1" and tg.port == 1970 and tg.status == "unhealthy" then
                    dead_ready = true
                end
            end
            if dead_ready then
                break
            end
            ngx.sleep(0.1)
        end
        assert(dead_ready, "domain route 1970 did not converge to unhealthy")

        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, domain_cfg(2)) < 300)
        ngx.sleep(2.5)
        local dlist = healthcheck.get_target_list("upstream#/apisix/routes/1", SHM) or {}
        local kept_ip_unhealthy = false
        local has_raw_localhost = false
        for _, tg in ipairs(dlist) do
            if tg.ip == "localhost" then
                has_raw_localhost = true
            end
            if tg.ip == "127.0.0.1" and tg.port == 1970 and tg.status == "unhealthy" then
                kept_ip_unhealthy = true
            end
        end
        ngx.say("domain kept ip unhealthy: ", kept_ip_unhealthy and not has_raw_localhost)

        -- 2. Portless HTTP node {"127.0.0.1": 1} defaults to port 80 on idle update
        -- without throwing in timer_create_checker.
        local function portless_cfg(interval)
            return [[{
                "uri": "/portless",
                "upstream": {
                    "type": "roundrobin",
                    "scheme": "http",
                    "nodes": {"127.0.0.1": 1},
                    "checks": { "active": { "type": "tcp",
                        "healthy": { "interval": ]] .. interval .. [[, "successes": 1 },
                        "unhealthy": { "interval": 1, "tcp_failures": 1 } } }
                }
            }]]
        end
        assert(t('/apisix/admin/routes/2', ngx.HTTP_PUT, portless_cfg(1)) < 300)
        seed('/portless')
        local p_deadline = ngx.now() + 8
        local p_ready = false
        while ngx.now() < p_deadline do
            local cur = healthcheck.get_target_list("upstream#/apisix/routes/2", SHM) or {}
            if #cur == 1 then
                p_ready = true
                break
            end
            ngx.sleep(0.1)
        end
        assert(p_ready, "portless route 2 did not initialize target list")
        assert(t('/apisix/admin/routes/2', ngx.HTTP_PUT, portless_cfg(2)) < 300)
        ngx.sleep(2.5)
        local plist = healthcheck.get_target_list("upstream#/apisix/routes/2", SHM) or {}
        ngx.say("portless default port: ", plist[1] and plist[1].port or "nil")

        -- 3. Invalid http_path with whitespace on route 3 is caught via pcall and
        -- does not starve checker creation on route 4.
        assert(t('/apisix/admin/routes/3', ngx.HTTP_PUT, [[{
            "uri": "/hello1",
            "upstream": {
                "type": "roundrobin",
                "nodes": {"127.0.0.1:1980": 1},
                "checks": { "active": { "type": "http", "http_path": "/bad path",
                    "healthy": { "interval": 1, "successes": 1 },
                    "unhealthy": { "interval": 1, "http_failures": 1 } } }
            }
        }]]) < 300)
        assert(t('/apisix/admin/routes/4', ngx.HTTP_PUT, [[{
            "uri": "/server_port",
            "upstream": {
                "type": "roundrobin",
                "nodes": {"127.0.0.1:1980": 1},
                "checks": { "active": { "type": "tcp",
                    "healthy": { "interval": 1, "successes": 1 },
                    "unhealthy": { "interval": 1, "tcp_failures": 1 } } }
            }
        }]]) < 300)
        seed('/hello1')
        seed('/server_port')
        local g_deadline = ngx.now() + 8
        local glist = {}
        while ngx.now() < g_deadline do
            glist = healthcheck.get_target_list("upstream#/apisix/routes/4", SHM) or {}
            if #glist == 1 then
                break
            end
            ngx.sleep(0.1)
        end
        ngx.say("route 4 isolated ok: ", #glist == 1 and glist[1].port == 1980)

        for i = 1, 4 do
            t('/apisix/admin/routes/' .. i, ngx.HTTP_DELETE)
        end
    }
}
--- request
GET /t
--- response_body
domain kept ip unhealthy: true
portless default port: 80
route 4 isolated ok: true
--- error_log
failed to create healthcheck:
--- no_error_log
failed to run timer_working_pool_check
failed to run timer_create_checker
lua entry thread aborted
--- timeout: 25



=== TEST 14: DNS-discovered multi-IP domain tracks per-IP health across in-place checks updates
--- log_level: info
--- extra_yaml_config
discovery:
  dns:
    servers:
      - "127.0.0.1:1053"
--- upstream_server_config
location = /multi-ip-status {
    content_by_lua_block {
        if ngx.var.server_addr == "127.0.0.2" then
            return ngx.exit(503)
        end
        return ngx.exit(200)
    }
}
location = /multi-ip-echo {
    content_by_lua_block {
        if ngx.var.server_addr == "127.0.0.2" then
            return ngx.exit(503)
        end
        ngx.print(ngx.var.server_addr)
    }
}
--- config
location /t {
    content_by_lua_block {
        local healthcheck = require("resty.healthcheck")
        local http = require("resty.http")
        local t = require("lib.test_admin").test
        local NAME = "upstream#/apisix/routes/1"
        local SHM = "upstream-healthcheck"
        local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/multi-ip-echo"

        local function put_dns_route(healthy_interval)
            return t('/apisix/admin/routes/1', ngx.HTTP_PUT, {
                uri = "/multi-ip-echo",
                upstream = {
                    type = "roundrobin",
                    retries = 0,
                    service_name = "sd.test.local:1980",
                    discovery_type = "dns",
                    checks = {
                        active = {
                            type = "http",
                            http_path = "/multi-ip-status",
                            healthy = {
                                interval = healthy_interval,
                                successes = 1,
                            },
                            unhealthy = {
                                interval = 1,
                                http_failures = 1,
                            },
                        },
                    },
                },
            })
        end

        assert(put_dns_route(1) < 300)
        local seeded = false
        local seed_until = ngx.now() + 5
        while ngx.now() < seed_until do
            local httpc = http.new()
            local res = httpc:request_uri(uri, { method = "GET", keepalive = false })
            if res and res.status ~= 404 then
                seeded = true
                break
            end
            ngx.sleep(0.05)
        end
        assert(seeded, "DNS route did not match /multi-ip-echo")

        local deadline = ngx.now() + 10
        local converged = false
        while ngx.now() < deadline do
            local list = healthcheck.get_target_list(NAME, SHM) or {}
            local ip1_ok, ip2_bad = false, false
            for _, tg in ipairs(list) do
                if tg.ip == "127.0.0.1" and tg.port == 1980 and tg.status == "healthy" then
                    ip1_ok = true
                elseif tg.ip == "127.0.0.2" and tg.port == 1980 and tg.status == "unhealthy" then
                    ip2_bad = true
                end
            end
            if #list == 2 and ip1_ok and ip2_bad then
                converged = true
                break
            end
            ngx.sleep(0.1)
        end
        assert(converged, "expected sd.test.local IPs to converge to 1 healthy + 1 unhealthy")

        -- Update checks in place while idle, then burst requests across both the
        -- transition window and post-reconcile state: 127.0.0.2 must stay filtered.
        assert(put_dns_route(30) < 300)
        ngx.sleep(2.5)

        local ok_ip1 = 0
        for _ = 1, 20 do
            local httpc = http.new()
            local res = assert(httpc:request_uri(uri, { method = "GET", keepalive = false }))
            if res.status == 200 and res.body == "127.0.0.1" then
                ok_ip1 = ok_ip1 + 1
            end
        end

        ngx.sleep(2.5)
        for _ = 1, 10 do
            local httpc = http.new()
            local res = assert(httpc:request_uri(uri, { method = "GET", keepalive = false }))
            if res.status == 200 and res.body == "127.0.0.1" then
                ok_ip1 = ok_ip1 + 1
            end
        end

        local list = healthcheck.get_target_list(NAME, SHM) or {}
        local ip2_still_unhealthy = false
        for _, tg in ipairs(list) do
            if tg.ip == "127.0.0.2" and tg.port == 1980 and tg.status == "unhealthy" then
                ip2_still_unhealthy = true
            end
        end

        t('/apisix/admin/routes/1', ngx.HTTP_DELETE)
        ngx.say("healthy ip responses: ", ok_ip1)
        ngx.say("dead ip stayed unhealthy: ", ip2_still_unhealthy)
    }
}
--- request
GET /t
--- response_body
healthy ip responses: 30
dead ip stayed unhealthy: true
--- grep_error_log eval
qr/create new checker: table: 0x|reused checker with incremental targets: table: 0x/
--- grep_error_log_out
create new checker: table: 0x
reused checker with incremental targets: table: 0x
--- no_error_log
failed to run timer_working_pool_check
failed to run timer_create_checker
lua entry thread aborted
--- timeout: 25



=== TEST 15: probe timeout with interval < timeout preserves unhealthy state across live updates
--- log_level: info
--- config
location /t {
    content_by_lua_block {
        local healthcheck = require("resty.healthcheck")
        local http = require("resty.http")
        local t = require("lib.test_admin").test
        local NAME = "upstream#/apisix/routes/1"
        local SHM = "upstream-healthcheck"
        local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/server_port"

        local function put_timeout_route(probe_timeout, healthy_interval, extra_port)
            local nodes = {
                ["127.0.0.1:1980"] = 1,
                -- Port 1986 accepts TCP and sleeps 30s without writing HTTP bytes,
                -- exercising real socket read timeouts rather than TCP ECONNREFUSED.
                ["127.0.0.1:1986"] = 1,
            }
            if extra_port then
                nodes["127.0.0.1:" .. extra_port] = 1
            end
            return t('/apisix/admin/routes/1', ngx.HTTP_PUT, {
                uri = "/server_port",
                upstream = {
                    type = "roundrobin",
                    retries = 0,
                    timeout = {
                        connect = 1,
                        send = 1,
                        read = 0.5,
                    },
                    nodes = nodes,
                    checks = {
                        active = {
                            type = "http",
                            http_path = "/server_port",
                            timeout = probe_timeout,
                            healthy = {
                                interval = healthy_interval,
                                successes = 1,
                            },
                            unhealthy = {
                                interval = 1,
                                timeouts = 1,
                                tcp_failures = 254,
                                http_failures = 254,
                            },
                        },
                    },
                },
            })
        end

        -- interval (1s) < timeout (1.5s) overlaps timer ticks with a stalled probe.
        assert(put_timeout_route(1.5, 1, nil) < 300)
        local seeded = false
        local seed_until = ngx.now() + 5
        while ngx.now() < seed_until do
            local code = t('/server_port', ngx.HTTP_GET)
            if code ~= 404 then
                seeded = true
                break
            end
            ngx.sleep(0.05)
        end
        assert(seeded, "timeout route did not match /server_port")

        local deadline = ngx.now() + 12
        local timed_out = false
        while ngx.now() < deadline do
            local list = healthcheck.get_target_list(NAME, SHM) or {}
            for _, tg in ipairs(list) do
                if tg.port == 1986 and tg.status == "unhealthy" then
                    timed_out = true
                end
            end
            if timed_out then
                break
            end
            ngx.sleep(0.1)
        end
        assert(timed_out, "stalled node 1986 was not marked unhealthy by probe timeout")

        -- Hot-update checks.active.timeout + healthy.interval and expand nodes while
        -- unhealthy probes continue timing out against 1986.
        assert(put_timeout_route(0.5, 30, 1981) < 300)
        local expand_deadline = ngx.now() + 10
        local expanded = false
        while ngx.now() < expand_deadline do
            local list = healthcheck.get_target_list(NAME, SHM) or {}
            if #list == 3 then
                expanded = true
                break
            end
            ngx.sleep(0.1)
        end
        assert(expanded, "target expansion during probe timeouts did not converge")

        local ok_200 = 0
        local ports = {}
        for _ = 1, 24 do
            local httpc = http.new()
            httpc:set_timeout(2000)
            local res = assert(httpc:request_uri(uri, {
                method = "GET",
                keepalive = false,
            }))
            if res.status == 200 then
                ok_200 = ok_200 + 1
                ports[res.body] = true
            end
        end

        local list = healthcheck.get_target_list(NAME, SHM) or {}
        local still_unhealthy = false
        for _, tg in ipairs(list) do
            if tg.port == 1986 and tg.status == "unhealthy" then
                still_unhealthy = true
            end
        end

        t('/apisix/admin/routes/1', ngx.HTTP_DELETE)
        ngx.say("200 responses: ", ok_200)
        ngx.say("both healthy backends served: ",
                tostring(ports["1980"] == true and ports["1981"] == true))
        ngx.say("1986 stayed unhealthy: ", still_unhealthy)
    }
}
--- request
GET /t
--- response_body
200 responses: 24
both healthy backends served: true
1986 stayed unhealthy: true
--- error_log
failed to receive status line from '127.0.0.1 (127.0.0.1:1986)': timeout
unhealthy TIMEOUT increment (1/1) for '127.0.0.1(127.0.0.1:1986)'
--- grep_error_log eval
qr/create new checker: table: 0x|reused checker with incremental targets: table: 0x/
--- grep_error_log_out
create new checker: table: 0x
reused checker with incremental targets: table: 0x
--- no_error_log
failed to run timer_working_pool_check
failed to run timer_create_checker
lua entry thread aborted
--- timeout: 30



=== TEST 16: in-flight slow active probes do not resurrect shrunk targets or crash deleted checkers
--- log_level: info
--- upstream_server_config
location = /slow-probe-shrink {
    content_by_lua_block {
        if ngx.var.server_port == "1981" then
            local shm = ngx.shared["upstream-healthcheck"]
            shm:set("test16:shrink_inflight", true)
            local deadline = ngx.now() + 10
            while ngx.now() < deadline and not shm:get("test16:shrink_release") do
                ngx.sleep(0.05)
            end
            return ngx.exit(503)
        end
        return ngx.exit(200)
    }
}
location = /slow-probe-delete {
    content_by_lua_block {
        local shm = ngx.shared["upstream-healthcheck"]
        shm:set("test16:del_inflight", true)
        local deadline = ngx.now() + 10
        while ngx.now() < deadline and not shm:get("test16:del_release") do
            ngx.sleep(0.05)
        end
        return ngx.exit(503)
    }
}
--- config
location /t {
    content_by_lua_block {
        local healthcheck = require("resty.healthcheck")
        local t = require("lib.test_admin").test
        local SHM = "upstream-healthcheck"
        local shm = ngx.shared[SHM]

        shm:delete("test16:shrink_inflight")
        shm:delete("test16:shrink_release")
        shm:delete("test16:del_inflight")
        shm:delete("test16:del_release")

        local function seed(uri)
            local until_t = ngx.now() + 5
            while ngx.now() < until_t do
                if t(uri, ngx.HTTP_GET) ~= 404 then
                    return
                end
                ngx.sleep(0.05)
            end
            error("route did not match: " .. uri)
        end

        -- 1. Shrink node 1981 out while its active probe is mid-flight, then let
        -- the slow probe return 503: 1981 must not be resurrected in shm.
        local function shrink_cfg(include_1981)
            local nodes = { ["127.0.0.1:1980"] = 1 }
            if include_1981 then
                nodes["127.0.0.1:1981"] = 1
            end
            return {
                uri = "/hello",
                upstream = {
                    type = "roundrobin",
                    retries = 0,
                    nodes = nodes,
                    checks = {
                        active = {
                            type = "http",
                            http_path = "/slow-probe-shrink",
                            timeout = 12,
                            healthy = { interval = 1, successes = 1 },
                            unhealthy = { interval = 1, http_failures = 1 },
                        },
                    },
                },
            }
        end

        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, shrink_cfg(true)) < 300)
        seed('/hello')

        local w1 = ngx.now() + 8
        while ngx.now() < w1 and not shm:get("test16:shrink_inflight") do
            ngx.sleep(0.05)
        end
        assert(shm:get("test16:shrink_inflight"),
               "expected active probe on 1981 to enter flight")

        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, shrink_cfg(false)) < 300)
        local s_deadline = ngx.now() + 8
        local shrunk = false
        while ngx.now() < s_deadline do
            local list = healthcheck.get_target_list("upstream#/apisix/routes/1", SHM) or {}
            if #list == 1 and list[1].port == 1980 then
                shrunk = true
                break
            end
            ngx.sleep(0.05)
        end
        assert(shrunk, "expected route 1 target list to shrink to 1980 while probe stalled")

        shm:set("test16:shrink_release", true)
        ngx.sleep(0.6)

        local r1_list = healthcheck.get_target_list("upstream#/apisix/routes/1", SHM) or {}
        local r1_state_key = "lua-resty-healthcheck:upstream#/apisix/routes/1"
                             .. ":state:127.0.0.1:1981:127.0.0.1"
        local r1_ctr_key = "lua-resty-healthcheck:upstream#/apisix/routes/1"
                           .. ":counter:127.0.0.1:1981:127.0.0.1"
        ngx.say("shrunk target stayed absent: ",
                #r1_list == 1 and r1_list[1].port == 1980
                and shm:get(r1_state_key) == nil
                and shm:get(r1_ctr_key) == nil)

        -- 2. Delete route 2 while its active probe is mid-flight, let manager
        -- stop + delayed_clear the checker, then release the slow 503 response.
        assert(t('/apisix/admin/routes/2', ngx.HTTP_PUT, {
            uri = "/hello1",
            upstream = {
                type = "roundrobin",
                retries = 0,
                nodes = { ["127.0.0.1:1981"] = 1 },
                checks = {
                    active = {
                        type = "http",
                        http_path = "/slow-probe-delete",
                        timeout = 12,
                        healthy = { interval = 1, successes = 1 },
                        unhealthy = { interval = 1, http_failures = 1 },
                    },
                },
            },
        }) < 300)
        seed('/hello1')

        local w2 = ngx.now() + 8
        while ngx.now() < w2 and not shm:get("test16:del_inflight") do
            ngx.sleep(0.05)
        end
        assert(shm:get("test16:del_inflight"),
               "expected active probe on route 2 to enter flight")

        assert(t('/apisix/admin/routes/2', ngx.HTTP_DELETE) < 300)
        -- Let timer_working_pool_check run delayed_clear + stop while probe is stalled.
        ngx.sleep(2.2)
        shm:set("test16:del_release", true)
        ngx.sleep(0.3)
        -- Force full LuaJIT GC so any unanchored stopped checker would be collected
        -- from weak `hcs` before the 10s delayed_clear purge runs.
        collectgarbage("collect")
        collectgarbage("collect")
        -- Poll past DELAYED_CLEAR_TIMEOUT (10s) + CLEANUP_INTERVAL (2.5s).
        local r2_state_key = "lua-resty-healthcheck:upstream#/apisix/routes/2"
                             .. ":state:127.0.0.1:1981:127.0.0.1"
        local r2_list = {}
        local purge_deadline = ngx.now() + 16
        while ngx.now() < purge_deadline do
            r2_list = healthcheck.get_target_list("upstream#/apisix/routes/2", SHM) or {}
            if #r2_list == 0 and shm:get(r2_state_key) == nil then
                break
            end
            ngx.sleep(0.2)
        end
        ngx.say("deleted route targets cleared: ",
                #r2_list == 0 and shm:get(r2_state_key) == nil)

        t('/apisix/admin/routes/1', ngx.HTTP_DELETE)
    }
}
--- request
GET /t
--- response_body
shrunk target stayed absent: true
deleted route targets cleared: true
--- error_log
try to release checker:
--- no_error_log
failed to run timer_working_pool_check
failed to run timer_create_checker
lua entry thread aborted
--- timeout: 45
