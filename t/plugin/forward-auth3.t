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

=== TEST 1: setup routes
--- config
    location /t {
        content_by_lua_block {
            local data = {
                {
                    url = "/apisix/admin/upstreams/u1",
                    data = [[{
                        "nodes": {
                            "127.0.0.1:1984": 1
                        },
                        "type": "roundrobin"
                    }]],
                },
                {
                    url = "/apisix/admin/routes/auth",
                    data = {
                        plugins = {
                            ["serverless-pre-function"] = {
                                phase = "rewrite",
                                functions =  {
                                    [[return function(conf, ctx)
                                        local core = require("apisix.core")
                                        -- auth succeeds without setting X-User-ID
                                        core.response.exit(200)
                                    end]]
                                }
                            }
                        },
                        uri = "/auth"
                    },
                },
                {
                    url = "/apisix/admin/routes/1",
                    data = [[{
                        "plugins": {
                            "forward-auth": {
                                "uri": "http://127.0.0.1:1984/auth",
                                "upstream_headers": ["X-User-ID"]
                            },
                            "serverless-post-function": {
                                "phase": "access",
                                "functions": [
                                    "return function(conf, ctx) local core = require(\"apisix.core\"); core.response.exit(200, core.request.headers(ctx)); end"
                                ]
                            }
                        },
                        "upstream_id": "u1",
                        "uri": "/hello"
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
"passed\n" x 3



=== TEST 2: client-supplied upstream_headers are cleared when auth response omits them
--- request
GET /hello
--- more_headers
X-User-ID: injected-value
--- response_body_unlike eval
qr/x-user-id/



=== TEST 3: setup route with an unavailable auth server and allow_degradation
--- config
    location /t {
        content_by_lua_block {
            local data = {
                {
                    url = "/apisix/admin/routes/crashed-auth",
                    data = [[{
                        "plugins": {
                            "serverless-pre-function": {
                                "phase": "rewrite",
                                "functions" : ["return function() require(\"apisix.core\").response.exit(444); end"]
                            }
                        },
                        "upstream_id": "u1",
                        "uri": "/crashed-auth"
                    }]],
                },
                {
                    url = "/apisix/admin/routes/2",
                    data = [[{
                        "plugins": {
                            "forward-auth": {
                                "uri": "http://127.0.0.1:1984/crashed-auth",
                                "upstream_headers": ["X-User-ID"],
                                "allow_degradation": true
                            },
                            "serverless-post-function": {
                                "phase": "access",
                                "functions": [
                                    "return function(conf, ctx) local core = require(\"apisix.core\"); core.response.exit(200, core.request.headers(ctx)); end"
                                ]
                            }
                        },
                        "upstream_id": "u1",
                        "uri": "/degraded"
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



=== TEST 4: client-supplied upstream_headers are cleared when the auth server is unavailable
--- request
GET /degraded
--- more_headers
X-User-ID: injected-value
--- response_body_unlike eval
qr/x-user-id/



=== TEST 5: setup routes that echo every request header
--- config
    location /t {
        content_by_lua_block {
            local echo = [[return function() ]]
                .. [[require("apisix.core").response.exit(200, ngx.req.get_headers(0)) end]]
            local data = {
                {
                    url = "/apisix/admin/routes/auth-with-id",
                    data = {
                        plugins = {
                            ["serverless-pre-function"] = {
                                phase = "rewrite",
                                functions = {
                                    [[return function(conf, ctx)
                                        local core = require("apisix.core")
                                        core.response.set_header("X-User-ID", "verified-id")
                                        core.response.exit(200)
                                    end]]
                                }
                            }
                        },
                        uri = "/auth-with-id"
                    },
                },
                {
                    url = "/apisix/admin/routes/3",
                    data = {
                        plugins = {
                            ["forward-auth"] = {
                                uri = "http://127.0.0.1:1984/auth",
                                upstream_headers = {"X-User-ID"}
                            },
                            ["serverless-post-function"] = {
                                phase = "access",
                                functions = {echo}
                            }
                        },
                        upstream_id = "u1",
                        uri = "/variant-omitted"
                    },
                },
                {
                    url = "/apisix/admin/routes/4",
                    data = {
                        plugins = {
                            ["forward-auth"] = {
                                uri = "http://127.0.0.1:1984/auth-with-id",
                                upstream_headers = {"X-User-ID"}
                            },
                            ["serverless-post-function"] = {
                                phase = "access",
                                functions = {echo}
                            }
                        },
                        upstream_id = "u1",
                        uri = "/variant-returned"
                    },
                },
                {
                    url = "/apisix/admin/routes/5",
                    data = {
                        plugins = {
                            ["forward-auth"] = {
                                uri = "http://127.0.0.1:1984/crashed-auth",
                                upstream_headers = {"X-User-ID"},
                                allow_degradation = true
                            },
                            ["serverless-post-function"] = {
                                phase = "access",
                                functions = {echo}
                            }
                        },
                        upstream_id = "u1",
                        uri = "/variant-degraded"
                    },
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
"passed\n" x 4



=== TEST 6: underscore spellings of upstream_headers are removed when auth response omits them
--- request
GET /variant-omitted
--- more_headers
X_User_ID: injected-value
x_USER-id: injected-value
--- response_body_unlike eval
qr/x.user.id/i



=== TEST 7: underscore spellings of upstream_headers are replaced by the auth response value
--- request
GET /variant-returned
--- more_headers
X_User_ID: injected-value
--- response_body_like eval
qr/"x-user-id":"verified-id"/
--- response_body_unlike eval
qr/injected-value|x_user_id/



=== TEST 8: underscore spellings of upstream_headers are removed when the auth server is unavailable
--- request
GET /variant-degraded
--- more_headers
X_User_ID: injected-value
--- response_body_unlike eval
qr/x.user.id/i



=== TEST 9: spellings after the readable header limit are removed too
--- request
GET /variant-omitted
--- more_headers eval
join("", map { "X-Filler-$_: v\n" } 1 .. 120) . "X_User_ID: injected-value\n"
--- response_body_unlike eval
qr/x.user.id/i



=== TEST 10: setup route with two spellings of one header in upstream_headers
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t("/apisix/admin/routes/6", ngx.HTTP_PUT, {
                plugins = {
                    ["forward-auth"] = {
                        uri = "http://127.0.0.1:1984/auth-with-id",
                        upstream_headers = {"X-User-ID", "X_User_ID"}
                    },
                    ["serverless-pre-function"] = {
                        phase = "rewrite",
                        functions = {
                            [[return function(conf, ctx)
                                local _ = ctx.var.http_x_user_id
                            end]]
                        }
                    },
                    ["serverless-post-function"] = {
                        phase = "access",
                        functions = {
                            [[return function(conf, ctx)
                                require("apisix.core").response.exit(200, {
                                    headers = ngx.req.get_headers(0),
                                    var = ctx.var.http_x_user_id,
                                })
                            end]]
                        }
                    }
                },
                upstream_id = "u1",
                uri = "/variant-both"
            })
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 11: the auth response value is kept and the cached variable is refreshed
--- request
GET /variant-both
--- more_headers
X-User-ID: injected-value
X_User_ID: injected-value
--- response_body_like eval
qr/"x-user-id":"verified-id".*"var":"verified-id"|"var":"verified-id".*"x-user-id":"verified-id"/
--- response_body_unlike eval
qr/injected-value|x_user_id/
