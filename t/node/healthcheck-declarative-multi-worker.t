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
workers(2);

run_tests();

__DATA__

=== TEST 1: multi-worker declarative updates converge across workers without resetting probed status
--- extra_init_worker_by_lua
    local hc = require("resty.healthcheck")
    local orig_new = hc.new
    hc.new = function(...)
        ngx.shared["upstream-healthcheck"]:set("worker_init:" .. ngx.worker.id(), true)
        return orig_new(...)
    end
--- config
location /t {
    content_by_lua_block {
        local test = require("lib.test_admin").test
        local http = require("resty.http")
        local healthcheck = require("resty.healthcheck")
        local shm = ngx.shared["upstream-healthcheck"]
        local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/server_port"

        local function put_route(interval, extra_port, desc)
            local nodes = {
                ["127.0.0.1:1980"] = 1,
                ["127.0.0.1:1970"] = 1,
            }
            if extra_port then
                nodes["127.0.0.1:" .. extra_port] = 1
            end
            assert(test("/apisix/admin/routes/1", ngx.HTTP_PUT, {
                uri = "/server_port",
                desc = desc,
                upstream = {
                    type = "roundrobin",
                    retries = 0,
                    nodes = nodes,
                    checks = {
                        active = {
                            type = "tcp",
                            timeout = 1,
                            healthy = { interval = interval, successes = 1 },
                            unhealthy = { interval = 1, tcp_failures = 1 },
                        },
                    },
                },
            }) < 300)
        end

        put_route(1, 1981)
        -- Send requests until both workers initialize their checkers.
        local w_deadline = ngx.now() + 10
        while ngx.now() < w_deadline do
            if shm:get("worker_init:0") and shm:get("worker_init:1") then
                break
            end
            local httpc = http.new()
            httpc:request_uri(uri, { method = "GET", keepalive = false })
            ngx.sleep(0.05)
        end
        assert(shm:get("worker_init:0") and shm:get("worker_init:1"),
               "expected both workers 0 and 1 to initialize healthcheckers")

        local deadline = ngx.now() + 10
        local ready = false
        while ngx.now() < deadline do
            local list = healthcheck.get_target_list("upstream#/apisix/routes/1",
                                                     "upstream-healthcheck") or {}
            local dead_marked = false
            for _, item in ipairs(list) do
                if item.port == 1970 and item.status == "unhealthy" then
                    dead_marked = true
                end
            end
            if #list == 3 and dead_marked then
                ready = true
                break
            end
            ngx.sleep(0.1)
        end
        assert(ready, "initial multi-worker healthcheck state did not converge")

        -- Update checks + drop 1981 across both workers: 1970 must stay unhealthy
        -- throughout without any 502 responses on either worker.
        put_route(60, nil)
        local shrink_deadline = ngx.now() + 10
        local shrunk = false
        while ngx.now() < shrink_deadline do
            local cur = healthcheck.get_target_list("upstream#/apisix/routes/1",
                                                    "upstream-healthcheck") or {}
            if #cur == 2 then
                shrunk = true
                break
            end
            ngx.sleep(0.1)
        end
        assert(shrunk, "target shrink to 2 did not converge")
        ngx.sleep(1.5)

        -- Unrelated route field update (modifiedIndex bumps, checks & nodes unchanged)
        -- must be content-idempotent across both workers (zero TARGET_VERSION bumps).
        local ver_key = "lua-resty-healthcheck:upstream#/apisix/routes/1:version"
        local ver_before = assert(shm:get(ver_key))
        put_route(60, nil, "noop")
        ngx.sleep(2.5)
        local ver_after = assert(shm:get(ver_key))

        local ok_200 = 0
        for _ = 1, 40 do
            local httpc = http.new()
            local res = assert(httpc:request_uri(uri, { method = "GET", keepalive = false }))
            if res.status == 200 and res.body == "1980" then
                ok_200 = ok_200 + 1
            end
        end
        local list = assert(healthcheck.get_target_list("upstream#/apisix/routes/1",
                                                        "upstream-healthcheck"))
        ngx.say("both workers initialized: true")
        ngx.say("version unchanged on noop: ", ver_after == ver_before)
        ngx.say("targets after shrink: ", #list)
        ngx.say("200 responses: ", ok_200)
    }
}
--- request
GET /t
--- response_body
both workers initialized: true
version unchanged on noop: true
targets after shrink: 2
200 responses: 40
--- no_error_log
releasing existing checker:
trying to remove an unknown target
failed to run timer_create_checker
failed to run timer_working_pool_check
lua entry thread aborted
--- timeout: 30
