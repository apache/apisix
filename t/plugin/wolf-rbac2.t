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
no_shuffle();

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!defined $block->request) {
        $block->set_value("request", "GET /t");
    }
});

run_tests;

__DATA__

=== TEST 1: add consumers and a route
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local consumers = {
                {username = "wolf_rbac_plain", appid = "wolf-rbac-app",
                 server = "http://127.0.0.1:1982"},
                -- 1983 serves a certificate for test.com
                {username = "wolf_rbac_tls", appid = "wolf-rbac-app-tls",
                 server = "https://127.0.0.1:1983"},
                {username = "wolf_rbac_tls_no_verify", appid = "wolf-rbac-app-no-verify",
                 server = "https://127.0.0.1:1983", ssl_verify = false},
            }
            for _, c in ipairs(consumers) do
                local code, body = t('/apisix/admin/consumers',
                    ngx.HTTP_PUT,
                    {
                        username = c.username,
                        plugins = {
                            ["wolf-rbac"] = {
                                appid = c.appid,
                                server = c.server,
                                ssl_verify = c.ssl_verify,
                            }
                        }
                    }
                )
                if code >= 300 then
                    ngx.status = code
                    ngx.say(body)
                    return
                end
            end

            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "wolf-rbac": {}
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello*"
                }]]
                )
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 2: a valid token is accepted
--- request
GET /hello
--- more_headers
x-rbac-token: V1#wolf-rbac-app#wolf-rbac-token
--- response_body
hello world



=== TEST 3: a 200 response with ok=false is rejected
--- request
GET /hello
--- more_headers
x-rbac-token: V1#wolf-rbac-app#bad-token
--- error_code: 401
--- response_body
{"message":"ERR_TOKEN_INVALID"}
--- error_log
ERR_TOKEN_INVALID



=== TEST 4: a 200 response that is not JSON is rejected
--- request
GET /hello/not_json
--- more_headers
x-rbac-token: V1#wolf-rbac-app#wolf-rbac-token
--- error_code: 500
--- response_body
{"message":"check permission failed! parse response json failed!"}
--- error_log
parse response json failed



=== TEST 5: ssl_verify defaults to true
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.wolf-rbac")
            local conf = {appid = "wolf-rbac-app", server = "https://127.0.0.1:1983"}
            local ok, err = plugin.check_schema(conf,
                require("apisix.core").schema.TYPE_CONSUMER)
            if not ok then
                ngx.say(err)
                return
            end
            ngx.say(conf.ssl_verify)
        }
    }
--- response_body
true



=== TEST 6: the Wolf server certificate is verified by default
--- request
GET /hello
--- more_headers
x-rbac-token: V1#wolf-rbac-app-tls#wolf-rbac-token
--- error_code: 500
--- response_body_like eval
qr/request to wolf-server failed/
--- error_log
request to wolf-server failed



=== TEST 7: ssl_verify=false skips the certificate check
--- request
GET /hello
--- more_headers
x-rbac-token: V1#wolf-rbac-app-no-verify#wolf-rbac-token
--- response_body
hello world
