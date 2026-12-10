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
log_level('info');
no_root_location();
no_shuffle();

run_tests();

__DATA__

=== TEST 1: stream route dynamic node updates and in-place checks updates preserve unhealthy filtering
--- stream_conf_enable
--- extra_stream_config
    server {
        listen 1996;

        content_by_lua_block {
            local sock = ngx.req.socket()
            sock:receive("1")
            ngx.say("hello 1996")
        }
    }
--- config
location /t {
    content_by_lua_block {
        local core = require("apisix.core")
        local t = require("lib.test_admin").test

        local function put_stream_route(nodes, healthy_interval)
            return t('/apisix/admin/stream_routes/1', ngx.HTTP_PUT, {
                remote_addr = "127.0.0.1",
                upstream = {
                    type = "roundrobin",
                    retries = 0,
                    nodes = nodes,
                    checks = {
                        active = {
                            type = "tcp",
                            timeout = 1,
                            healthy = {
                                interval = healthy_interval,
                                successes = 1,
                            },
                            unhealthy = {
                                interval = 1,
                                tcp_failures = 1,
                                timeouts = 1,
                            },
                        },
                    },
                },
            })
        end

        local function query_stream_hc()
            local code, _, body = t('/v1/healthcheck/stream_routes/1', ngx.HTTP_GET)
            if code ~= 200 or not body then
                return nil
            end
            local decoded = core.json.decode(body)
            return decoded and decoded.nodes or nil
        end

        local function send_stream_req()
            local sock = ngx.socket.tcp()
            sock:settimeout(2000)
            local ok, err = sock:connect("127.0.0.1", 1985)
            if not ok then
                return nil, "connect: " .. tostring(err)
            end
            local bytes, send_err = sock:send("m")
            if not bytes then
                sock:close()
                return nil, "send: " .. tostring(send_err)
            end
            local line, recv_err = sock:receive()
            sock:close()
            if not line then
                return nil, "receive: " .. tostring(recv_err)
            end
            return line
        end

        assert(put_stream_route({
            ["127.0.0.1:1995"] = 1,
            ["127.0.0.1:1970"] = 1,
        }, 1) < 300)

        -- Seed stream traffic until the stream healthchecker initializes and marks 1970 unhealthy.
        local init_deadline = ngx.now() + 10
        local ready = false
        while ngx.now() < init_deadline do
            local nodes = query_stream_hc()
            if not nodes or #nodes == 0 then
                send_stream_req()
            else
                local ok_1995, dead_1970 = false, false
                for _, n in ipairs(nodes) do
                    if n.port == 1995 and n.status == "healthy" then
                        ok_1995 = true
                    elseif n.port == 1970 and n.status == "unhealthy" then
                        dead_1970 = true
                    end
                end
                if #nodes == 2 and ok_1995 and dead_1970 then
                    ready = true
                    break
                end
            end
            ngx.sleep(0.1)
        end
        assert(ready, "stream healthchecker did not mark 1970 unhealthy")

        -- Expand nodes (add 1996) and update checks.active.healthy.interval in place:
        -- 1970 must stay filtered across both the transition window and target sync.
        assert(put_stream_route({
            ["127.0.0.1:1995"] = 1,
            ["127.0.0.1:1996"] = 1,
            ["127.0.0.1:1970"] = 1,
        }, 30) < 300)

        local expand_deadline = ngx.now() + 10
        local expanded = false
        while ngx.now() < expand_deadline do
            local nodes = query_stream_hc() or {}
            if #nodes == 3 then
                expanded = true
                break
            end
            ngx.sleep(0.1)
        end
        assert(expanded, "stream target expansion to 3 nodes did not converge")

        local seen = {}
        local ok_expanded = 0
        for _ = 1, 20 do
            local line, err = send_stream_req()
            assert(line, "unexpected L4 failure after expansion: " .. tostring(err))
            seen[line] = true
            ok_expanded = ok_expanded + 1
        end

        -- Shrink 1995 out while preserving 1970's unhealthy state and routing 100% to 1996.
        assert(put_stream_route({
            ["127.0.0.1:1996"] = 1,
            ["127.0.0.1:1970"] = 1,
        }, 30) < 300)

        local shrink_deadline = ngx.now() + 10
        local shrunk = false
        local dead_preserved = false
        while ngx.now() < shrink_deadline do
            local nodes = query_stream_hc() or {}
            if #nodes == 2 then
                shrunk = true
                for _, n in ipairs(nodes) do
                    if n.port == 1970 and n.status == "unhealthy" then
                        dead_preserved = true
                    end
                end
                break
            end
            ngx.sleep(0.1)
        end
        assert(shrunk, "stream target shrink to 2 nodes did not converge")

        local ok_shrunk = 0
        for _ = 1, 10 do
            local line, err = send_stream_req()
            assert(line == "hello 1996",
                   "unexpected L4 response after shrink: " .. tostring(line or err))
            ok_shrunk = ok_shrunk + 1
        end

        t('/apisix/admin/stream_routes/1', ngx.HTTP_DELETE)
        ngx.say("expanded L4 ok: ", ok_expanded)
        ngx.say("both healthy L4 backends served: ",
                tostring(seen["hello world"] == true and seen["hello 1996"] == true))
        ngx.say("dead L4 stayed unhealthy: ", dead_preserved)
        ngx.say("shrunk L4 ok: ", ok_shrunk)
    }
}
--- request
GET /t
--- response_body
expanded L4 ok: 20
both healthy L4 backends served: true
dead L4 stayed unhealthy: true
shrunk L4 ok: 10
--- grep_error_log eval
qr/create new checker: table: 0x|reused checker with incremental targets: table: 0x/
--- grep_error_log_out
create new checker: table: 0x
reused checker with incremental targets: table: 0x
reused checker with incremental targets: table: 0x
--- no_error_log
trying to remove an unknown target
failed to run timer_working_pool_check
failed to run timer_create_checker
lua entry thread aborted
--- timeout: 35
