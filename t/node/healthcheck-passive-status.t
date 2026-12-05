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

=== TEST 1: response-rewrite rewriting upstream 200 to 503 does not mark healthy nodes unhealthy
--- config
location /t {
    content_by_lua_block {
        local healthcheck = require("resty.healthcheck")
        local http = require("resty.http")
        local t = require("lib.test_admin").test
        local NAME = "upstream#/apisix/routes/1"
        local SHM = "upstream-healthcheck"
        local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/server_port"

        assert(t('/apisix/admin/routes/1', ngx.HTTP_PUT, {
            uri = "/server_port",
            plugins = {
                ["response-rewrite"] = {
                    status_code = 503,
                },
            },
            upstream = {
                type = "roundrobin",
                retries = 0,
                nodes = {
                    ["127.0.0.1:1980"] = 1,
                    ["127.0.0.1:1981"] = 1,
                },
                checks = {
                    active = {
                        http_path = "/hello",
                        healthy = { interval = 100, successes = 1 },
                        unhealthy = { interval = 100, http_failures = 5 },
                    },
                    passive = {
                        healthy = { http_statuses = { 200 }, successes = 1 },
                        unhealthy = { http_statuses = { 503 }, http_failures = 1 },
                    },
                },
            },
        }) < 300)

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
        assert(seeded, "route 1 did not match")

        local ready = false
        local deadline = ngx.now() + 8
        while ngx.now() < deadline do
            local list = healthcheck.get_target_list(NAME, SHM) or {}
            if #list == 2 then
                ready = true
                break
            end
            ngx.sleep(0.1)
        end
        assert(ready, "route 1 healthcheck targets not initialized")
        ngx.sleep(0.5)

        local seen_ports = {}
        for _ = 1, 6 do
            local httpc = http.new()
            local res = assert(httpc:request_uri(uri, { method = "GET", keepalive = false }))
            assert(res.status == 503, "expected rewritten 503, got " .. tostring(res.status))
            seen_ports[res.body] = true
        end
        ngx.sleep(0.5)

        local list = healthcheck.get_target_list(NAME, SHM) or {}
        local healthy_count = 0
        local http_failures = 0
        for _, tg in ipairs(list) do
            if tg.status == "healthy" then
                healthy_count = healthy_count + 1
            end
            http_failures = http_failures + ((tg.counter and tg.counter.http_failure) or 0)
        end

        t('/apisix/admin/routes/1', ngx.HTTP_DELETE)
        ngx.say("both backends served: ",
                tostring(seen_ports["1980"] == true and seen_ports["1981"] == true))
        ngx.say("healthy nodes: ", healthy_count)
        ngx.say("passive http failures: ", http_failures)
    }
}
--- request
GET /t
--- response_body
both backends served: true
healthy nodes: 2
passive http failures: 0
--- no_error_log
[error]
unhealthy HTTP increment
--- timeout: 15



=== TEST 2: response-rewrite masking upstream 503 as 200 still marks failing node unhealthy
--- upstream_server_config
location = /fail-1981 {
    content_by_lua_block {
        if ngx.var.server_port == "1981" then
            return ngx.exit(503)
        end
        ngx.print(ngx.var.server_port)
    }
}
--- config
location /t {
    content_by_lua_block {
        local healthcheck = require("resty.healthcheck")
        local http = require("resty.http")
        local t = require("lib.test_admin").test
        local NAME = "upstream#/apisix/routes/2"
        local SHM = "upstream-healthcheck"
        local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/fail-1981"

        assert(t('/apisix/admin/routes/2', ngx.HTTP_PUT, {
            uri = "/fail-1981",
            plugins = {
                ["response-rewrite"] = {
                    status_code = 200,
                },
            },
            upstream = {
                type = "roundrobin",
                retries = 0,
                nodes = {
                    ["127.0.0.1:1980"] = 1,
                    ["127.0.0.1:1981"] = 1,
                },
                checks = {
                    active = {
                        http_path = "/hello",
                        healthy = { interval = 100, successes = 1 },
                        unhealthy = { interval = 100, http_failures = 5 },
                    },
                    passive = {
                        healthy = { http_statuses = { 200 }, successes = 1 },
                        unhealthy = { http_statuses = { 503 }, http_failures = 1 },
                    },
                },
            },
        }) < 300)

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
        assert(seeded, "route 2 did not match")

        local ready = false
        local deadline = ngx.now() + 8
        while ngx.now() < deadline do
            local list = healthcheck.get_target_list(NAME, SHM) or {}
            if #list == 2 then
                ready = true
                break
            end
            ngx.sleep(0.1)
        end
        assert(ready, "route 2 healthcheck targets not initialized")
        ngx.sleep(0.5)

        for _ = 1, 4 do
            local httpc = http.new()
            local res = assert(httpc:request_uri(uri, { method = "GET", keepalive = false }))
            assert(res.status == 200, "expected masked 200, got " .. tostring(res.status))
        end

        local marked = false
        local mark_deadline = ngx.now() + 6
        while ngx.now() < mark_deadline do
            local list = healthcheck.get_target_list(NAME, SHM) or {}
            local ok_1980, bad_1981 = false, false
            for _, tg in ipairs(list) do
                if tg.port == 1980 and tg.status == "healthy" then
                    ok_1980 = true
                elseif tg.port == 1981 and tg.status == "unhealthy" then
                    bad_1981 = true
                end
            end
            if ok_1980 and bad_1981 then
                marked = true
                break
            end
            ngx.sleep(0.1)
        end
        assert(marked, "expected 1981 to be marked unhealthy despite masked 200 status")
        ngx.sleep(0.5)

        local only_1980 = 0
        for _ = 1, 10 do
            local httpc = http.new()
            local res = assert(httpc:request_uri(uri, { method = "GET", keepalive = false }))
            if res.status == 200 and res.body == "1980" then
                only_1980 = only_1980 + 1
            end
        end

        t('/apisix/admin/routes/2', ngx.HTTP_DELETE)
        ngx.say("1981 marked unhealthy: ", marked)
        ngx.say("healthy backend responses: ", only_1980)
    }
}
--- request
GET /t
--- response_body
1981 marked unhealthy: true
healthy backend responses: 10
--- error_log
unhealthy HTTP increment (1/1) for '127.0.0.1(127.0.0.1:1981)'
--- no_error_log
[error]
--- timeout: 15



=== TEST 3: short-circuit before balancer_by_lua does not report passive failure or error
--- config
location /t {
    content_by_lua_block {
        local healthcheck = require("resty.healthcheck")
        local http = require("resty.http")
        local t = require("lib.test_admin").test
        local NAME = "upstream#/apisix/routes/3"
        local SHM = "upstream-healthcheck"
        local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/hello"

        assert(t('/apisix/admin/routes/3', ngx.HTTP_PUT, {
            uri = "/hello",
            plugins = {
                ["serverless-pre-function"] = {
                    phase = "before_proxy",
                    functions = {
                        [[return function(conf, ctx)
                            local mode = ngx.var.http_x_abort
                            if mode == "before_proxy" then
                                return require("apisix.core").response.exit(503)
                            elseif mode == "nil_ip" then
                                ctx.balancer_ip = nil
                                return require("apisix.core").response.exit(503)
                            end
                        end]],
                    },
                },
            },
            upstream = {
                type = "roundrobin",
                retries = 0,
                nodes = {
                    ["127.0.0.1:1980"] = 1,
                },
                checks = {
                    active = {
                        http_path = "/hello",
                        healthy = { interval = 100, successes = 1 },
                        unhealthy = { interval = 100, http_failures = 5 },
                    },
                    passive = {
                        unhealthy = { http_statuses = { 429, 503 }, http_failures = 1 },
                    },
                },
            },
        }) < 300)

        local seeded = false
        local seed_until = ngx.now() + 5
        while ngx.now() < seed_until do
            local httpc = http.new()
            local res = httpc:request_uri(uri, { method = "GET", keepalive = false })
            if res and res.status == 200 then
                seeded = true
                break
            end
            ngx.sleep(0.05)
        end
        assert(seeded, "route 3 did not match")

        local ready = false
        local deadline = ngx.now() + 8
        while ngx.now() < deadline do
            local list = healthcheck.get_target_list(NAME, SHM) or {}
            if #list == 1 then
                ready = true
                break
            end
            ngx.sleep(0.1)
        end
        assert(ready, "route 3 healthcheck target not initialized")
        ngx.sleep(0.5)

        for _, mode in ipairs({ "before_proxy", "before_proxy", "nil_ip", "nil_ip" }) do
            local httpc = http.new()
            local res = assert(httpc:request_uri(uri, {
                method = "GET",
                headers = { ["X-Abort"] = mode },
                keepalive = false,
            }))
            assert(res.status == 503, "expected 503 from before_proxy, got " .. tostring(res.status))
        end
        ngx.sleep(0.5)

        local list = healthcheck.get_target_list(NAME, SHM) or {}
        local node = list[1]
        local ok_after = 0
        for _ = 1, 4 do
            local httpc = http.new()
            local res = assert(httpc:request_uri(uri, { method = "GET", keepalive = false }))
            if res.status == 200 then
                ok_after = ok_after + 1
            end
        end

        t('/apisix/admin/routes/3', ngx.HTTP_DELETE)
        ngx.say("node stayed healthy: ",
                tostring(node and node.status == "healthy"
                         and (node.counter.http_failure or 0) == 0))
        ngx.say("normal 200 responses: ", ok_after)
    }
}
--- request
GET /t
--- response_body
node stayed healthy: true
normal 200 responses: 4
--- no_error_log
[error]
trying to increment a target
unhealthy HTTP increment
--- timeout: 15



=== TEST 4: upstream retry (502 then 200) with response-rewrite (200 to 503) keeps fallback peer healthy
--- config
location /t {
    content_by_lua_block {
        local healthcheck = require("resty.healthcheck")
        local http = require("resty.http")
        local t = require("lib.test_admin").test
        local NAME = "upstream#/apisix/routes/4"
        local SHM = "upstream-healthcheck"
        local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/server_port"

        assert(t('/apisix/admin/routes/4', ngx.HTTP_PUT, {
            uri = "/server_port",
            plugins = {
                ["response-rewrite"] = {
                    status_code = 503,
                },
            },
            upstream = {
                type = "roundrobin",
                retries = 1,
                nodes = {
                    ["127.0.0.1:1970"] = 1,
                    ["127.0.0.1:1980"] = 1,
                },
                checks = {
                    active = {
                        http_path = "/hello",
                        healthy = { interval = 100, successes = 1 },
                        unhealthy = {
                            interval = 100,
                            http_failures = 5,
                            tcp_failures = 5,
                        },
                    },
                    passive = {
                        healthy = { http_statuses = { 200 }, successes = 1 },
                        unhealthy = {
                            http_statuses = { 502, 503 },
                            http_failures = 1,
                            tcp_failures = 1,
                        },
                    },
                },
            },
        }) < 300)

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
        assert(seeded, "route 4 did not match")

        local ready = false
        local deadline = ngx.now() + 8
        while ngx.now() < deadline do
            local list = healthcheck.get_target_list(NAME, SHM) or {}
            if #list == 2 then
                ready = true
                break
            end
            ngx.sleep(0.1)
        end
        assert(ready, "route 4 healthcheck targets not initialized")
        ngx.sleep(0.5)

        for _ = 1, 4 do
            local httpc = http.new()
            local res = assert(httpc:request_uri(uri, { method = "GET", keepalive = false }))
            assert(res.status == 503 and res.body == "1980",
                   "expected rewritten 503 from fallback 1980, got "
                   .. tostring(res.status) .. ":" .. tostring(res.body))
        end

        local dead_1970, healthy_1980 = false, false
        local mark_deadline = ngx.now() + 6
        while ngx.now() < mark_deadline do
            local list = healthcheck.get_target_list(NAME, SHM) or {}
            dead_1970, healthy_1980 = false, false
            for _, tg in ipairs(list) do
                if tg.port == 1970 and tg.status == "unhealthy" then
                    dead_1970 = true
                elseif tg.port == 1980 and tg.status == "healthy"
                       and (tg.counter.http_failure or 0) == 0
                then
                    healthy_1980 = true
                end
            end
            if dead_1970 and healthy_1980 then
                break
            end
            ngx.sleep(0.1)
        end

        local ok_fallback = 0
        for _ = 1, 6 do
            local httpc = http.new()
            local res = assert(httpc:request_uri(uri, { method = "GET", keepalive = false }))
            if res.status == 503 and res.body == "1980" then
                ok_fallback = ok_fallback + 1
            end
        end

        t('/apisix/admin/routes/4', ngx.HTTP_DELETE)
        ngx.say("1970 marked unhealthy: ", dead_1970)
        ngx.say("1980 stayed healthy: ", healthy_1980)
        ngx.say("fallback responses: ", ok_fallback)
    }
}
--- request
GET /t
--- response_body
1970 marked unhealthy: true
1980 stayed healthy: true
fallback responses: 6
--- error_log
connect() failed
--- no_error_log
unhealthy HTTP increment (1/1) for '127.0.0.1(127.0.0.1:1980)'
lua entry thread aborted
--- timeout: 15
