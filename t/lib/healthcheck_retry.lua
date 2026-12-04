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
local healthcheck = require("resty.healthcheck")
local new = healthcheck.new
local state = {
    failures = 0,
    restore_failures = 0,
    created = 0,
    set_calls = 0,
    update_checks_calls = 0,
}

-- Fail the selected dictionary write. A staging failure rejects the proposed
-- batch atomically; a failed primary write can still commit the staged list.
local methods = getmetatable(ngx.shared["upstream-healthcheck"]).__index
local shm_set = methods.set
for _, operation in ipairs({ "set", "safe_set", "safe_add" }) do
    local original = methods[operation]
    methods[operation] = function(dict, key, value, ...)
        if state.fail_write == key then
            if state.fail_remaining and state.fail_remaining > 1 then
                state.fail_remaining = state.fail_remaining - 1
            else
                state.fail_remaining = nil
                state.fail_write = nil
            end
            state.failures = state.failures + 1
            if state.delete_on_failure then
                shm_set(dict, key, nil)
            end
            if state.keep_primary_unavailable then
                state.unavailable_primary = key
            end
            return nil, "no memory"
        end
        if state.unavailable_primary == key then
            state.restore_failures = state.restore_failures + 1
            return nil, "no memory"
        end
        return original(dict, key, value, ...)
    end
end

function state.arm_list_write(checker)
    local primary = checker.TARGET_LIST
    local stage = checker.TARGET_LIST_STAGING
    if stage and not state.fail_primary and ngx.shared["upstream-healthcheck"]:get(primary) then
        state.fail_write = stage
    else
        state.fail_write = primary
    end
end

healthcheck.new = function(...)
    local checker, err = new(...)
    if not checker then
        return nil, err
    end
    state.created = state.created + 1
    state.current = checker

    local set_targets = checker.set_targets
    checker.set_targets = function(self, targets)
        state.set_calls = state.set_calls + 1
        if state.before_set_targets then
            state.before_set_targets(self, targets)
        end
        local armed = state.armed ~= nil
        if armed then
            state.armed = nil
            state.arm_list_write(self)
        end
        local ok, method_err = set_targets(self, targets)
        if state.after_set_targets then
            state.after_set_targets(self, targets, ok, method_err)
        end
        if armed then
            state.update_committed = ok == true
            state.republication_failed = state.restore_failures > 0
            assert(state.fail_remaining or not state.fail_write,
                   "the selected target-list write did not run")
        end
        return ok, method_err
    end

    local update_checks = checker.update_checks
    checker.update_checks = function(self, checks)
        state.update_checks_calls = state.update_checks_calls + 1
        return update_checks(self, checks)
    end

    return checker
end

function state.wait_for(condition, timeout)
    local deadline = ngx.now() + (timeout or 10)
    while not condition() do
        ngx.update_time()
        if ngx.now() >= deadline then
            return false
        end
        ngx.sleep(0.05)
    end
    return true
end

function state.put(interval, keep_dead, extra_port)
    local nodes = { { host = "127.0.0.1", port = 1980, weight = 1 } }
    if keep_dead then
        nodes[#nodes + 1] = { host = "127.0.0.1", port = 1970, weight = 1 }
    end
    if extra_port then
        nodes[#nodes + 1] = { host = "127.0.0.1", port = extra_port, weight = 1 }
    end
    local code = require("lib.test_admin").test("/apisix/admin/routes/1", ngx.HTTP_PUT, {
        uri = state.uri,
        upstream = {
            type = "roundrobin", retries = 0, nodes = nodes,
            checks = { active = {
                type = "tcp", timeout = 1,
                healthy = { interval = interval, successes = 1 },
                unhealthy = { interval = 1, tcp_failures = 1 },
            } },
        },
    })
    assert(code < 300, code)
end

function state.seed()
    local test = require("lib.test_admin").test
    local code
    assert(state.wait_for(function()
        code = test(state.uri, ngx.HTTP_GET)
        return code == 200 or code == 502
    end), "route did not match, last status: " .. tostring(code))
end

function state.targets()
    local targets, err = healthcheck.get_target_list("upstream#/apisix/routes/1",
                                                     "upstream-healthcheck")
    return assert(targets, err)
end

function state.unhealthy()
    return state.current
           and state.current:get_target_status("127.0.0.1", 1970) == false
end

function state.prepare_nodes_update(extra_port)
    state.put(1, true, extra_port)
    state.seed()
    assert(state.wait_for(function()
        return state.unhealthy() and (not extra_port or
               state.current:get_target_status("127.0.0.1", extra_port) == false)
    end), "initial probes did not finish")

    -- Slow down probes of healthy targets in place before the nodes-only change
    -- so active probes cannot mask a wrongly reset status during retries.
    local prev_updates = state.update_checks_calls
    state.put(60, true, extra_port)
    assert(state.wait_for(function()
        return state.update_checks_calls > prev_updates
               and state.current.checks.active.healthy.interval == 60
               and state.unhealthy()
    end), "in-place slow-probe update did not finish")
    assert(state.created == 1, "checks update unexpectedly rebuilt the checker")
    state.delete_on_failure = true
    return state.current
end

function state.shared_status(port)
    local key = state.current.TARGET_STATE .. ":127.0.0.1:" .. port .. ":127.0.0.1"
    return ngx.shared["upstream-healthcheck"]:get(key)
end

function state.removed()
    local status, err
    if state.current then
        status, err = state.current:get_target_status("127.0.0.1", 1970)
    end
    return status == nil and err == "target not found"
end

function state.traffic(label, second_healthy)
    local test = require("lib.test_admin").test
    local healthy = 0
    for _ = 1, 40 do
        local code, _, body = test(state.uri, ngx.HTTP_GET)
        if code == 200 and (body == "1980" or (second_healthy and body == second_healthy)) then
            healthy = healthy + 1
        end
    end
    ngx.say(label or "healthy responses: ", healthy)
end

return state
