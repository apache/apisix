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

=== TEST 1: log the resource when delayed_clear fails for a released checker
--- extra_init_worker_by_lua
    local healthcheck = require("resty.healthcheck")
    local new = healthcheck.new
    healthcheck.new = function(...)
        local obj = new(...)
        obj.delayed_clear = function()
            return nil, "failed to store target_list in shm: no memory"
        end
        return obj
    end

--- config
location /t {
    content_by_lua_block {
        local t = require("lib.test_admin").test
        local code = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
            "upstream": {
                "nodes": {
                    "127.0.0.1:1980": 1
                },
                "type": "roundrobin",
                "checks": {
                    "active": {
                        "http_path": "/status",
                        "healthy": {
                            "interval": 1,
                            "successes": 1
                        },
                        "unhealthy": {
                            "interval": 1,
                            "http_failures": 2
                        }
                    }
                }
            },
            "uri": "/hello"
        }]])
        assert(code < 300)
        -- the first request makes the manager create a checker for the route
        t('/hello', ngx.HTTP_GET)
        ngx.sleep(2)
        code = t('/apisix/admin/routes/1', ngx.HTTP_DELETE)
        assert(code < 300)
        -- the manager releases the checker of the deleted route
        ngx.sleep(3)
    }
}

--- request
GET /t
--- error_log
try to release checker
failed to delayed_clear checker for resource: /apisix/routes/1, error: failed to store target_list in shm: no memory
--- timeout: 8
