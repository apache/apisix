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

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!defined $block->request && !defined $block->raw_request) {
        $block->set_value("request", "GET /t");
    }
});

run_tests();

__DATA__

=== TEST 1: setup a denying auth service and a route with allow_degradation
--- config
    location /t {
        content_by_lua_block {
            local data = {
                {
                    url = "/apisix/admin/routes/auth",
                    data = [[{
                        "plugins": {
                            "serverless-pre-function": {
                                "phase": "rewrite",
                                "functions": ["return function() require(\"apisix.core\").response.exit(401); end"]
                            }
                        },
                        "uri": "/auth"
                    }]],
                },
                {
                    url = "/apisix/admin/routes/1",
                    data = [[{
                        "plugins": {
                            "forward-auth": {
                                "uri": "http://127.0.0.1:1984/auth",
                                "request_headers": ["Authorization"],
                                "allow_degradation": true,
                                "status_on_error": 503
                            },
                            "serverless-post-function": {
                                "phase": "access",
                                "functions": ["return function() require(\"apisix.core\").response.exit(200, \"upstream reached\"); end"]
                            }
                        },
                        "upstream": {
                            "nodes": {
                                "127.0.0.1:1984": 1
                            },
                            "type": "roundrobin"
                        },
                        "uri": "/degraded*"
                    }]],
                }
            }

            local t = require("lib.test_admin").test

            for _, data in ipairs(data) do
                local code, body = t(data.url, ngx.HTTP_PUT, data.data)
                ngx.say(body)
            end
        }
    }
--- response_body eval
"passed\n" x 2



=== TEST 2: the auth service decides a plain request
--- request
GET /degraded
--- error_code: 401



=== TEST 3: CR and LF in the decoded path fail the request instead of degrading
--- request
GET /degraded%0d%0aX-I:%201
--- error_code: 503
--- response_body_unlike: upstream reached
--- error_log
failed to process forward auth, err: invalid characters found in header value



=== TEST 4: a control character in the decoded path fails the request instead of degrading
--- request
GET /degraded%01
--- error_code: 503
--- response_body_unlike: upstream reached
--- error_log
failed to process forward auth, err: invalid characters found in header value



=== TEST 5: a control character in a forwarded client header fails the request instead of degrading
--- raw_request eval
"GET /degraded HTTP/1.1\r\nHost: localhost\r\nAuthorization: a\x01b\r\nConnection: close\r\n\r\n"
--- error_code: 503
--- response_body_unlike: upstream reached
--- error_log
failed to process forward auth, err: invalid characters found in header value



=== TEST 6: a tab in the decoded path still reaches the auth service
--- request
GET /degraded%09
--- error_code: 401
--- no_error_log
invalid characters found in header value
