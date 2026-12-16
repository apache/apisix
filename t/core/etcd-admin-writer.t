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

workers(1);
repeat_each(1);
no_long_string();
no_root_location();

run_tests;

__DATA__

=== TEST 1: an Admin writer expires with the request that created it
--- config
    location /t {
        content_by_lua_block {
            local admin = require("lib.test_admin").test
            local routes = require("apisix.admin.routes")
            local put = routes.put
            local saved
            -- Observe the writer passed to the real resource handler.
            function routes:put(id, conf, sub_path, args, writer)
                saved = writer
                return put(self, id, conf, sub_path, args, writer)
            end

            local key = "/routes/writer-lifetime"
            local uri = "/apisix/admin" .. key
            local code = admin(uri, ngx.HTTP_PUT, {
                uri = "/writer-lifetime",
                upstream = {type = "roundrobin", nodes = {["127.0.0.1:1980"] = 1}},
            })
            routes.put = nil
            assert(code == 201 and saved)

            local function check_expired()
                local res, err = saved.delete(key)
                return res == nil and err or "unexpected result"
            end
            ngx.say("other request: ", check_expired())
            local done = require("ngx.semaphore").new()
            local result
            assert(ngx.timer.at(0, function()
                result = check_expired()
                done:post()
            end))
            assert(done:wait(2))
            ngx.say("timer: ", result)
            local route = assert(require("apisix.core.etcd").get(key))
            ngx.say("stored: ", route.body.node.value.uri)
            assert(admin(uri, ngx.HTTP_DELETE) == 200)
        }
    }
--- request
GET /t
--- response_body
other request: etcd write is only allowed in control plane admin context
timer: etcd write is only allowed in control plane admin context
stored: /writer-lifetime
--- error_log
etcd write is only allowed in control plane admin context
