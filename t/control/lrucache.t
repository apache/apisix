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
workers(2);
run_tests;

__DATA__

=== TEST 1: read snapshots from both workers and the privileged agent
--- http_config
    add_header X-Test-Worker $pid;
    lua_shared_dict lrucache-stats 1m;
--- extra_init_worker_by_lua
    local lru = require("apisix.core.lrucache")
    local get = lru.new({count = 2, ttl = 120, stats = {name = "cache-" .. ngx.worker.pid()}})
    local other = lru.new({count = 8, ttl = 30, stats = {name = "second-" .. ngx.worker.pid()}})
    package.loaded.test_cache = {get, other}
    other("other", 1, function() return 7 end)
    get("item", 1, function() return 42 end)
    get("item", 1)
--- config
    listen 127.0.0.1:1987 reuseport;
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin")
            local json = require("cjson")
            local get = require("apisix.core.lrucache").new({stats = {name = "<test>"}})
            get("secret-key", 1, function() return "secret-value" end)
            ngx.sleep(2.2)
            local code, _, body, headers = t.test("/v1/lrucache", ngx.HTTP_GET)
            assert(code == 200 and not body:find("secret%-key")
                   and not body:find("secret%-value"))
            local data = json.decode(body)
            assert(data.enabled and #data.processes == 3 and #data.missing == 0, body)
            local seen = {}
            local rows = 0
            for i, proc in ipairs(data.processes) do
                assert(not seen[proc.pid] and #proc.caches > 0)
                assert(proc.worker_id == (i < 3 and i - 1 or nil))
                local found
                rows = rows + #proc.caches
                for _, cache in ipairs(proc.caches) do
                    if cache.name == "second-" .. proc.pid then
                        assert(cache.capacity == 8 and cache.hits == 0 and cache.misses == 1)
                        found = true
                    end
                    if cache.name == "cache-" .. proc.pid then
                        assert(cache.capacity == 2 and cache.occupied == 1 and cache.ttl == 120)
                        assert(cache.hits == 1 and cache.misses == 1 and cache.loads_missing == 1)
                        seen[proc.pid] = true
                    end
                end
                assert(found and seen[proc.pid])
                assert(proc.role == (i == 3 and "privileged agent" or "worker"))
            end
            -- A shared listening socket can keep waking the same worker.
            -- Use reuseport for independent connections and verify both PIDs.
            local first = tonumber(headers["X-Test-Worker"])
            local one, two = data.processes[1].pid, data.processes[2].pid
            assert(first == one or first == two)
            local http = require("resty.http")
            local other
            for _ = 1, 32 do
                local res = assert(http.new():request_uri("http://127.0.0.1:1987/v1/lrucache",
                                                         {keepalive = false}))
                assert(res.status == 200)
                if tonumber(res.headers["X-Test-Worker"]) == (first == one and two or one) then
                    other = json.decode(res.body)
                    break
                end
            end
            assert(other and #other.processes == 3 and #other.missing == 0)
            for i, proc in ipairs(other.processes) do
                local expected = data.processes[i]
                assert(proc.pid == expected.pid and #proc.caches == #expected.caches)
                for j, cache in ipairs(proc.caches) do
                    assert(cache.id == expected.caches[j].id)
                    assert(cache.name == expected.caches[j].name)
                end
            end
            local status, _, html = t.test("/v1/lrucache", ngx.HTTP_GET, nil, nil,
                                           {Accept = "text/html"})
            assert(status == 200 and html:find("&lt;test&gt;") and html:find("<details>"), html)
            local _, open = html:gsub('class="process" open', "")
            local _, count = html:gsub('<summary class="row">', "")
            assert(count == rows and open == 1 and html:find("50.0%%"))
            assert(html:find("Worker 01") and html:find("Worker 02"))
            assert(html:find("Privileged agent") and html:find("Total loads"))
            assert(not html:find("secret%-key") and not html:find("secret%-value"))
            for pid in pairs(seen) do
                assert(html:find("PID " .. pid) and html:find("second-" .. pid, 1, true))
            end
            assert(get("secret-key", 1) == "secret-value")
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- timeout: 6
--- no_error_log
[error]
[alert]



=== TEST 2: missing snapshots do not appear as empty caches
--- http_config
    lua_shared_dict lrucache-stats 1m;
--- config
    location = /v1/lrucache {
        content_by_lua_block {
            local dict = ngx.shared["lrucache-stats"]
            dict:delete("0")
            dict:delete("privileged agent")
            apisix.http_control()
        }
    }
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin")
            local status, _, body = t.test("/v1/lrucache", ngx.HTTP_GET)
            assert(status == 200)
            local data = require("cjson").decode(body)
            assert(#data.processes == 1 and data.processes[1].worker_id == 1)
            assert(#data.missing == 2 and data.missing[1].worker_id == 0)
            assert(data.missing[2].role == "privileged agent")
            for _, slot in ipairs(data.missing) do
                assert(not slot.pid and not slot.caches)
            end
            local code, _, html = t.test("/v1/lrucache", ngx.HTTP_GET, nil, nil,
                                         {Accept = "text/html"})
            assert(code == 200 and html:find("Snapshot unavailable"))
            assert(html:find("Worker 01") and html:find("Privileged agent"))
            assert(html:find("Worker 02") and html:find("1 of 3"))
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]



=== TEST 3: disabled by default
--- request
GET /v1/lrucache
--- response_body_like
.*"enabled":false.*
--- no_error_log
[error]
[alert]
