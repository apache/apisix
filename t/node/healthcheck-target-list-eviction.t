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

=== TEST 1: independent shared-list eviction plus failed initial recovery cleans removed node on retry
--- extra_init_worker_by_lua
    require("lib.healthcheck_retry")
--- config
location /t {
    content_by_lua_block {
        local state = require("lib.healthcheck_retry")
        local healthcheck = require("resty.healthcheck")
        state.uri = "/server_port_hello"
        local checker = state.prepare_nodes_update(1960)

        -- Independently evict TARGET_LIST right before set_targets runs, and
        -- fail the first recovery write so background reconciliation runs while
        -- TARGET_LIST is still absent in shm.
        local evicted = false
        state.before_set_targets = function(self)
            if not evicted then
                local dict = ngx.shared["upstream-healthcheck"]
                assert(dict:get(self.TARGET_LIST), "the shared target list was already absent")
                dict:delete(self.TARGET_LIST)
                assert(#state.targets() == 0, "a protected registration list is still readable")
                evicted = true
                state.before_set_targets = nil
            end
        end
        state.after_set_targets = function(_, _, ok)
            if not ok then
                state.after_set_targets = nil
                if healthcheck._reconcile then
                    healthcheck._reconcile()
                end
                state.local_retained_on_fail =
                    checker:get_target_status("127.0.0.1", 1960) == false
            end
        end

        state.armed = "set"
        state.put(60, true, 1981)
        assert(state.wait_for(function()
            return evicted and state.failures == 1
                   and #state.targets() == 3
                   and state.shared_status(1960) == nil
                   and checker:get_target_status("127.0.0.1", 1960) == nil
        end, 20), "manager did not finish post-eviction removal")

        ngx.say("independent list eviction: ", evicted)
        ngx.say("retained local knowledge during failed write: ", state.local_retained_on_fail)
        ngx.say("same checker: ", checker == state.current)
        ngx.say("surviving dead node unhealthy: ", tostring(state.unhealthy()))
        state.traffic("healthy responses: ", "1981")

        state.put(60, true, 1960)
        assert(state.wait_for(function()
            return state.current:get_target_status("127.0.0.1", 1960) == true
        end), "removed node was not re-added as healthy")
        ngx.say("shared re-added node state: ", state.shared_status(1960))
    }
}
--- request
GET /t
--- response_body
independent list eviction: true
retained local knowledge during failed write: true
same checker: true
surviving dead node unhealthy: true
healthy responses: 40
shared re-added node state: 1
--- error_log
failed to sync healthcheck targets for /apisix/routes/1:
--- no_error_log
failed to run timer_create_checker
failed to run timer_working_pool_check
trying to remove an unknown target
lua entry thread aborted
--- timeout: 45
