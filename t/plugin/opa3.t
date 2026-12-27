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

    if (!defined $block->request) {
        $block->set_value("request", "GET /t");
    }
});

run_tests();

__DATA__

=== TEST 1: setup route with send_headers_upstream
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                        "plugins": {
                            "opa": {
                                "host": "http://127.0.0.1:8181",
                                "policy": "example",
                                "send_headers_upstream": ["X-Foo"]
                            },
                            "serverless-post-function": {
                                "phase": "access",
                                "functions": [
                                    "return function(conf, ctx) local core = require(\"apisix.core\"); core.response.exit(200, core.request.headers(ctx)); end"
                                ]
                            }
                        },
                        "upstream": {
                            "nodes": {
                                "127.0.0.1:1980": 1
                            },
                            "type": "roundrobin"
                        },
                        "uri": "/echo"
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



=== TEST 2: client-supplied send_headers_upstream entry is cleared when OPA response omits it
--- request
GET /echo
--- more_headers
X-Foo: client-value
--- error_code: 200
--- response_body_unlike eval
qr/x-foo/



=== TEST 3: handle non-table OPA JSON responses and null fields without crashing
--- config
    location /v1/data/null_body {
        content_by_lua_block {
            ngx.say("null")
        }
    }
    location /v1/data/scalar_body {
        content_by_lua_block {
            ngx.say("123")
        }
    }
    location /v1/data/null_result {
        content_by_lua_block {
            ngx.say([[{"result":null}]])
        }
    }
    location /v1/data/null_headers {
        content_by_lua_block {
            ngx.say([[{"result":{"allow":true,"headers":null}}]])
        }
    }
    location /v1/data/null_deny {
        content_by_lua_block {
            ngx.say([[{"result":{"allow":false,"headers":null,"status_code":null,"reason":null}}]])
        }
    }
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local http = require("resty.http")
            local host = "http://127.0.0.1:" .. ngx.var.server_port
            local cases = {
                { id = "1", uri = "/opa_null_body", policy = "null_body" },
                { id = "2", uri = "/opa_scalar_body", policy = "scalar_body" },
                { id = "3", uri = "/opa_null_result", policy = "null_result" },
                { id = "4", uri = "/opa_null_headers", policy = "null_headers", send_headers = true },
                { id = "5", uri = "/opa_null_deny", policy = "null_deny" },
            }

            for _, c in ipairs(cases) do
                local opa_conf = {
                    host = host,
                    policy = c.policy,
                }
                if c.send_headers then
                    opa_conf.send_headers_upstream = { "X-User" }
                end
                local code, body = t("/apisix/admin/routes/" .. c.id, ngx.HTTP_PUT, {
                    uri = c.uri,
                    plugins = {
                        ["proxy-rewrite"] = { uri = "/hello" },
                        opa = opa_conf,
                    },
                    upstream = {
                        type = "roundrobin",
                        nodes = { ["127.0.0.1:1980"] = 1 },
                    },
                })
                assert(code < 300, body)
            end

            ngx.sleep(0.5)
            local httpc = http.new()
            for _, c in ipairs(cases) do
                local res = assert(httpc:request_uri(host .. c.uri, {
                    headers = { ["X-User"] = "spoofed" },
                }))
                ngx.say(c.policy, ": ", res.status)
            end
        }
    }
--- response_body
null_body: 503
scalar_body: 503
null_result: 503
null_headers: 200
null_deny: 403
--- no_error_log
attempt to index local
lua entry thread aborted
