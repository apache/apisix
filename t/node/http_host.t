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
worker_connections(256);
no_root_location();
no_shuffle();

run_tests();

__DATA__

=== TEST 1: set route(id: 1)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/uri",
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    }
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 2: hit routes
--- request
GET /uri
--- more_headers
Host: foo.com:1984
--- response_body
uri: /uri
host: foo.com:1984
x-real-ip: 127.0.0.1



=== TEST 3: routes on two hosts sharing one upstream
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/uri",
                    "host": "public.example",
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    }
                }]]
                )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            code, body = t('/apisix/admin/routes/2',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/uri",
                    "host": "admin.example",
                    "plugins": {
                        "ip-restriction": {
                            "blacklist": ["127.0.0.0/24"]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    }
                }]]
                )
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 4: Host header naming the restricted route is rejected
--- request
GET /uri
--- more_headers
Host: admin.example
--- error_code: 403



=== TEST 5: absolute-form target with a different Host header is rejected
--- raw_request eval
"GET http://public.example/uri HTTP/1.1\r
Host: admin.example\r
Connection: close\r
\r
"
--- error_code: 400
--- error_log
request target host public.example does not match Host header admin.example



=== TEST 6: same, with the hosts swapped
--- raw_request eval
"GET http://admin.example/uri HTTP/1.1\r
Host: public.example\r
Connection: close\r
\r
"
--- error_code: 400



=== TEST 7: absolute-form target matching the Host header is proxied
--- raw_request eval
"GET http://public.example:1984/uri HTTP/1.1\r
Host: Public.Example.:1984\r
Connection: close\r
\r
"
--- response_body
uri: /uri
host: Public.Example.:1984
x-real-ip: 127.0.0.1
