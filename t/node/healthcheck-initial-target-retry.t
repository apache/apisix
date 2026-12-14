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

=== TEST 1: an initial set_targets failure is retried without route traffic or config updates
--- extra_init_worker_by_lua
    require("lib.healthcheck_retry")
--- config
location /t {
    content_by_lua_block {
        local state = require("lib.healthcheck_retry")
        state.uri = "/server_port"
        state.armed = "set"
        state.put(1, true)
        state.seed()

        assert(state.wait_for(function()
            return state.set_calls >= 2 and state.unhealthy()
        end), "initial set_targets retry did not finish")
        ngx.say("failed writes: ", state.failures)
        ngx.say("set_targets calls: ", state.set_calls)
        ngx.say("checkers created: ", state.created)
        ngx.say("registered targets: ", #state.targets())
        ngx.say("dead node unhealthy: ", tostring(state.unhealthy()))
        state.traffic()
    }
}
--- request
GET /t
--- response_body
failed writes: 1
set_targets calls: 2
checkers created: 1
registered targets: 2
dead node unhealthy: true
healthy responses: 40
--- error_log
failed to sync healthcheck targets for /apisix/routes/1:
--- no_error_log
failed to run timer_create_checker
failed to run timer_working_pool_check
lua entry thread aborted
--- timeout: 30



=== TEST 2: a checks-config update updates in place without delayed_clear and survives >12s retry delay
--- extra_init_worker_by_lua
    require("lib.healthcheck_retry")
--- config
location /t {
    content_by_lua_block {
        local state = require("lib.healthcheck_retry")
        state.uri = "/server_port_route2"
        state.put(1, true)
        state.seed()
        assert(state.wait_for(state.unhealthy), "initial probes did not finish")
        local checker = state.current

        -- Hold failure across 12 ticks (exceeding DELAYED_CLEAR_TIMEOUT = 10s),
        -- then let the retry succeed. Because checks updates run in place via
        -- update_checks without delayed_clear, surviving targets are never purged.
        state.armed = "set"
        state.fail_remaining = 12
        local prev_set = state.set_calls
        state.put(60, true, 1981)
        assert(state.wait_for(function()
            return state.failures >= 12 and #state.targets() == 3
                   and state.current:get_target_status("127.0.0.1", 1981) == true
        end, 25), "long retry after checks update did not converge")

        ngx.say("same checker: ", state.current == checker)
        ngx.say("checkers created: ", state.created)
        ngx.say("update_checks calls: ", state.update_checks_calls)
        ngx.say("retried set_targets: ", state.set_calls > prev_set + 1)
        ngx.say("registered targets: ", #state.targets())
        ngx.say("dead node unhealthy: ", tostring(state.unhealthy()))
        state.traffic("healthy responses: ", "1981")
    }
}
--- request
GET /t
--- response_body
same checker: true
checkers created: 1
update_checks calls: 1
retried set_targets: true
registered targets: 3
dead node unhealthy: true
healthy responses: 40
--- grep_error_log eval
qr/failed to sync healthcheck targets for \/apisix\/routes\/1:/
--- grep_error_log_out
failed to sync healthcheck targets for /apisix/routes/1:
--- no_error_log
failed to run timer_create_checker
failed to run timer_working_pool_check
lua entry thread aborted
--- timeout: 45



=== TEST 3: a failed stale-target removal during a checks+nodes update is retried in place
--- extra_init_worker_by_lua
    require("lib.healthcheck_retry")
--- config
location /t {
    content_by_lua_block {
        local state = require("lib.healthcheck_retry")
        state.uri = "/server_port_hello"
        state.put(1, true)
        state.seed()
        assert(state.wait_for(state.unhealthy), "initial probes did not finish")

        state.armed = "set"
        state.put(2, false)
        assert(state.wait_for(function()
            return state.failures == 1 and #state.targets() == 1
                   and state.removed()
        end), "stale-target removal retry did not finish")
        ngx.say("failed writes: ", state.failures)
        ngx.say("checkers created: ", state.created)
        ngx.say("update_checks calls: ", state.update_checks_calls)
        local ports = {}
        for _, target in ipairs(state.targets()) do
            ports[#ports + 1] = target.port
        end
        table.sort(ports)
        ngx.say("registered ports: ", table.concat(ports, ","))
        state.traffic()
    }
}
--- request
GET /t
--- response_body
failed writes: 1
checkers created: 1
update_checks calls: 1
registered ports: 1980
healthy responses: 40
--- error_log
failed to sync healthcheck targets for /apisix/routes/1:
--- no_error_log
failed to run timer_create_checker
failed to run timer_working_pool_check
lua entry thread aborted
--- timeout: 40



=== TEST 4: a failed list replacement with eviction keeps a surviving target unhealthy
--- extra_init_worker_by_lua
    require("lib.healthcheck_retry")
--- config
location /t {
    content_by_lua_block {
        local state = require("lib.healthcheck_retry")
        state.uri = "/server_port"
        state.put(1, true)
        state.seed()
        assert(state.wait_for(state.unhealthy), "initial probes did not finish")

        state.armed = "set"
        state.delete_on_failure = true
        local prev_set = state.set_calls
        state.put(60, true, 1981)
        assert(state.wait_for(function()
            return state.failures == 1 and state.set_calls >= prev_set + 2
                   and #state.targets() == 3
        end), "target reconstruction did not finish")
        assert(state.wait_for(state.unhealthy),
               "reconstructed target did not remain unhealthy")

        ngx.say("failed writes: ", state.failures)
        ngx.say("checkers created: ", state.created)
        ngx.say("shared dead-node state: ", state.shared_status(1970))
        ngx.say("dead node unhealthy: ", tostring(state.unhealthy()))
        state.traffic("healthy responses: ", "1981")
    }
}
--- request
GET /t
--- response_body
failed writes: 1
checkers created: 1
shared dead-node state: 2
dead node unhealthy: true
healthy responses: 40
--- error_log
failed to sync healthcheck targets for /apisix/routes/1:
--- no_error_log
failed to run timer_create_checker
failed to run timer_working_pool_check
lua entry thread aborted
--- timeout: 60



=== TEST 5: retrying a failed list replacement removes the dropped target and re-adds it fresh
--- extra_init_worker_by_lua
    require("lib.healthcheck_retry")
--- config
location /t {
    content_by_lua_block {
        local state = require("lib.healthcheck_retry")
        state.uri = "/server_port_hello"
        state.put(1, true)
        state.seed()
        assert(state.wait_for(state.unhealthy), "initial probes did not finish")

        state.armed = "set"
        state.delete_on_failure = true
        state.put(60, false)
        assert(state.wait_for(function()
            return state.failures == 1 and #state.targets() == 1 and state.removed()
        end), "stale-target removal did not finish")

        local ports = {}
        for _, target in ipairs(state.targets()) do
            ports[#ports + 1] = target.port
        end
        table.sort(ports)
        local removed_status, removed_err = state.current:get_target_status("127.0.0.1", 1970)
        ngx.say("failed writes: ", state.failures)
        ngx.say("checkers created: ", state.created)
        ngx.say("registered ports: ", table.concat(ports, ","))
        ngx.say("removed target status: ", tostring(removed_status), "/", tostring(removed_err))
        state.traffic()

        state.put(60, true)
        assert(state.wait_for(function()
            return state.current:get_target_status("127.0.0.1", 1970) == true
        end), "the re-added target did not use the default health state")
        ngx.say("re-added target healthy: ",
                tostring(state.current:get_target_status("127.0.0.1", 1970)))
        state.traffic("healthy responses after re-add: ")

        state.put(1, true)
        assert(state.wait_for(state.unhealthy), "the re-added dead node was not probed")
        state.traffic("healthy responses after final probe: ")
    }
}
--- request
GET /t
--- response_body
failed writes: 1
checkers created: 1
registered ports: 1980
removed target status: nil/target not found
healthy responses: 40
re-added target healthy: true
healthy responses after re-add: 20
healthy responses after final probe: 40
--- error_log
failed to sync healthcheck targets for /apisix/routes/1:
--- no_error_log
failed to run timer_create_checker
failed to run timer_working_pool_check
lua entry thread aborted
--- timeout: 90



=== TEST 6: cold-start create_checker retry removes peer stale target and preserves peer unhealthy target
--- extra_init_worker_by_lua
    require("lib.healthcheck_retry")
--- config
location /t {
    content_by_lua_block {
        local state = require("lib.healthcheck_retry")
        local healthcheck = require("resty.healthcheck")
        state.uri = "/server_port"

        -- Simulate a peer worker that already registered 1980 (healthy),
        -- 1970 (unhealthy), and a now-dropped 1960 (unhealthy) in shared shm.
        local peer = assert(healthcheck.new({
            name = "upstream#/apisix/routes/1",
            shm_name = "upstream-healthcheck",
            events_module = "resty.events",
            checks = { active = { type = "tcp",
                healthy = { interval = 60, successes = 1 },
                unhealthy = { interval = 60, tcp_failures = 1 } } },
        }))
        assert(peer:set_targets({
            { ip = "127.0.0.1", port = 1980, is_healthy = true },
            { ip = "127.0.0.1", port = 1970, is_healthy = false },
            { ip = "127.0.0.1", port = 1960, is_healthy = false },
        }))
        -- Reset instrumentation counters so only manager-created checkers count.
        state.created = 0
        state.set_calls = 0

        state.armed = "set"
        state.delete_on_failure = true
        state.put(60, true)
        state.seed()
        assert(state.wait_for(function()
            return state.failures == 1 and state.set_calls >= 2
                   and #state.targets() == 2
                   and state.current:get_target_status("127.0.0.1", 1960) == nil
                   and state.unhealthy()
        end), "create_checker retry did not finish")

        local ports = {}
        for _, target in ipairs(state.targets()) do
            ports[#ports + 1] = target.port
        end
        table.sort(ports)
        ngx.say("failed writes: ", state.failures)
        ngx.say("checkers created: ", state.created)
        ngx.say("registered ports: ", table.concat(ports, ","))
        ngx.say("shared dead-node state: ", state.shared_status(1970))
        ngx.say("shared stale-node state: ", tostring(state.shared_status(1960)))
        state.traffic()
    }
}
--- request
GET /t
--- response_body
failed writes: 1
checkers created: 1
registered ports: 1970,1980
shared dead-node state: 2
shared stale-node state: nil
healthy responses: 40
--- error_log
failed to sync healthcheck targets for /apisix/routes/1:
--- no_error_log
failed to run timer_create_checker
failed to run timer_working_pool_check
lua entry thread aborted
--- timeout: 60



=== TEST 7: retry a nodes-only addition with the same checker after a list write fails
--- extra_init_worker_by_lua
    require("lib.healthcheck_retry")
--- config
location /t {
    content_by_lua_block {
        local state = require("lib.healthcheck_retry")
        state.uri = "/server_port_aa"
        local checker = state.prepare_nodes_update()

        local prev_upd = state.update_checks_calls
        state.armed = "set"
        state.put(60, true, 1981)
        assert(state.wait_for(function()
            return state.failures == 1 and #state.targets() == 3
                   and state.current:get_target_status("127.0.0.1", 1981) == true
        end), "the manager timer did not finish the addition")

        ngx.say("same checker: ", checker == state.current)
        ngx.say("update_checks skipped: ", state.update_checks_calls == prev_upd)
        ngx.say("shared dead-node state: ", state.shared_status(1970))
        ngx.say("dead node unhealthy: ", tostring(state.unhealthy()))
        state.traffic("healthy responses: ", "1981")
    }
}
--- request
GET /t
--- response_body
same checker: true
update_checks skipped: true
shared dead-node state: 2
dead node unhealthy: true
healthy responses: 40
--- error_log
failed to sync healthcheck targets for /apisix/routes/1:
--- no_error_log
failed to run timer_create_checker
failed to run timer_working_pool_check
lua entry thread aborted
--- timeout: 60



=== TEST 8: retry a nodes-only removal and allow a later addition to start healthy
--- extra_init_worker_by_lua
    require("lib.healthcheck_retry")
--- config
location /t {
    content_by_lua_block {
        local state = require("lib.healthcheck_retry")
        state.uri = "/server_port_route2"
        local checker = state.prepare_nodes_update(1960)

        state.armed = "set"
        state.put(60, true)
        assert(state.wait_for(function()
            local status, err = state.current:get_target_status("127.0.0.1", 1960)
            return state.failures == 1 and #state.targets() == 2
                   and status == nil and err == "target not found"
                   and state.shared_status(1960) == nil
        end), "the manager timer did not finish the removal")

        ngx.say("same checker: ", checker == state.current)
        ngx.say("shared dead-node state: ", state.shared_status(1970))
        ngx.say("surviving dead node unhealthy: ", tostring(state.unhealthy()))
        state.traffic()

        state.put(60, true, 1960)
        assert(state.wait_for(function()
            return #state.targets() == 3
                   and state.current:get_target_status("127.0.0.1", 1960) == true
        end), "the re-added node did not start healthy")
        ngx.say("same checker after re-add: ", checker == state.current)
        ngx.say("shared re-added node state: ", state.shared_status(1960))
    }
}
--- request
GET /t
--- response_body
same checker: true
shared dead-node state: 2
surviving dead node unhealthy: true
healthy responses: 40
same checker after re-add: true
shared re-added node state: 1
--- error_log
failed to sync healthcheck targets for /apisix/routes/1:
--- no_error_log
failed to run timer_create_checker
failed to run timer_working_pool_check
lua entry thread aborted
--- timeout: 60



=== TEST 9: replacing the probe Host starts a fresh registration on the same address
--- extra_init_worker_by_lua
    require("lib.healthcheck_retry")
--- upstream_server_config
location = /host-health {
    content_by_lua_block {
        if ngx.var.server_port == "1981" and ngx.var.host == "old.example" then
            return ngx.exit(503)
        end
        return ngx.exit(200)
    }
}
--- config
location /t {
    content_by_lua_block {
        local state = require("lib.healthcheck_retry")
        local test = require("lib.test_admin").test
        state.uri = "/server_port_aa"
        local upstream = {
            type = "roundrobin", retries = 0,
            nodes = { ["127.0.0.1:1980"] = 1, ["127.0.0.1:1981"] = 1 },
            pass_host = "rewrite", upstream_host = "old.example",
            checks = { active = {
                type = "http", http_path = "/host-health",
                healthy = { interval = 1, successes = 1 },
                unhealthy = { interval = 60, http_failures = 1 },
            } },
        }
        local route = { uri = state.uri, upstream = upstream }
        assert(test("/apisix/admin/routes/1", ngx.HTTP_PUT, route) < 300)
        state.seed()
        assert(state.wait_for(function()
            return state.current and state.current:get_target_status("127.0.0.1", 1981) == false
        end), "the old Host was not marked unhealthy")
        local checker = state.current

        upstream.upstream_host = "new.example"
        assert(test("/apisix/admin/routes/1", ngx.HTTP_PUT, route) < 300)
        assert(state.wait_for(function()
            local targets = state.targets()
            local healthy = state.current:get_target_status("127.0.0.1", 1981)
            return #targets == 2 and targets[1].hostheader == "new.example"
                   and targets[2].hostheader == "new.example"
                   and healthy == (state.shared_status(1981) == 1)
        end), "the new probe Host was not configured")
        ngx.say("same checker: ", state.current == checker)
        ngx.say("new registration shared state: ", state.shared_status(1981))

        local responses = { ["1980"] = 0, ["1981"] = 0 }
        for _ = 1, 40 do
            local code, _, port = test(state.uri, ngx.HTTP_GET)
            assert(code == 200 and responses[port], "unexpected upstream response")
            responses[port] = responses[port] + 1
        end
        ngx.say("responses per upstream: ", responses["1980"], "/", responses["1981"])
    }
}
--- request
GET /t
--- response_body
same checker: true
new registration shared state: 1
responses per upstream: 20/20
--- no_error_log
failed to run timer_create_checker
failed to run timer_working_pool_check
lua entry thread aborted
--- timeout: 40



=== TEST 10: path-hinted waiting pool reconciles even if config advances before first tick
--- extra_init_worker_by_lua
    require("lib.healthcheck_retry")
--- config
location /t {
    content_by_lua_block {
        local state = require("lib.healthcheck_retry")
        local resource = require("apisix.resource")
        state.uri = "/server_port"
        state.put(1, false)
        state.seed()
        local before_conf = assert(resource.fetch_latest_conf("/apisix/routes/1"))

        -- Immediately advance the route to a new modifiedIndex (adding 1981)
        -- with zero traffic on the new version before the 1s timer creates the checker.
        state.put(2, false, 1981)
        assert(state.wait_for(function()
            local cur = resource.fetch_latest_conf("/apisix/routes/1")
            return cur and cur.modifiedIndex ~= before_conf.modifiedIndex
        end), "worker did not load updated route")

        assert(state.wait_for(function()
            return state.created == 1 and #state.targets() == 2
        end), "path-hinted reconcile dropped checker creation on version advance")
        ngx.say("checkers created: ", state.created)
        ngx.say("registered targets: ", #state.targets())
    }
}
--- request
GET /t
--- response_body
checkers created: 1
registered targets: 2
--- no_error_log
failed to run timer_create_checker
failed to run timer_working_pool_check
lua entry thread aborted
--- timeout: 20
