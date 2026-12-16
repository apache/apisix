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

repeat_each(2);
no_long_string();
no_root_location();
no_shuffle();
run_tests;

__DATA__

=== TEST 1: add consumer with basic-auth and key-auth plugins
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/consumers',
                ngx.HTTP_PUT,
                [[{
                    "username": "foo",
                    "plugins": {
                        "basic-auth": {
                            "username": "foo",
                            "password": "bar"
                        },
                        "key-auth": {
                            "key": "auth-one"
                        }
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



=== TEST 2: enable multi auth plugin using admin api
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {
                                    "basic-auth": {}
                                },
                                {
                                    "key-auth": {
                                        "query": "apikey",
                                        "hide_credentials": true,
                                        "header": "apikey"
                                    }
                                },
                                {
                                    "jwt-auth": {
                                        "cookie": "jwt",
                                        "query": "jwt",
                                        "hide_credentials": true,
                                        "header": "authorization"
                                    }
                                }
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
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



=== TEST 3: verify, missing authorization
--- request
GET /hello
--- error_code: 401
--- response_body
{"message":"Authorization Failed"}



=== TEST 4: verify basic-auth
--- request
GET /hello
--- more_headers
Authorization: Basic Zm9vOmJhcg==
--- response_body
hello world
--- error_log
find consumer foo



=== TEST 5: verify key-auth
--- request
GET /hello
--- more_headers
apikey: auth-one
--- response_body
hello world



=== TEST 6: verify, invalid basic credentials
--- request
GET /hello
--- more_headers
Authorization: Basic YmFyOmJhcgo=
--- error_code: 401
--- response_body
{"message":"Authorization Failed"}



=== TEST 7: verify, invalid api key
--- request
GET /hello
--- more_headers
apikey: auth-two
--- error_code: 401
--- response_body
{"message":"Authorization Failed"}



=== TEST 8: enable multi auth plugin with invalid plugin conf in first auth_plugin
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {
                                    "basic-auth": {
                                        "hide_credentials": "false"
                                    }
                                },
                                {
                                    "key-auth": {}
                                },
                                {
                                    "jwt-auth": {}
                                }
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.print(body)
        }
    }
--- request
GET /t
--- error_code: 400
--- response_body
{"error_msg":"failed to check the configuration of plugin multi-auth err: plugin basic-auth check schema failed: property \"hide_credentials\" validation failed: wrong type: expected boolean, got string"}



=== TEST 9: enable multi auth plugin with invalid plugin conf in second auth_plugins
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {
                                    "key-auth": {}
                                },
                                {
                                    "basic-auth": "blah"
                                },
                                {
                                    "jwt-auth": {}
                                }
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.print(body)
        }
    }
--- request
GET /t
--- error_code: 400
--- response_body
{"error_msg":"failed to check the configuration of plugin multi-auth err: plugin basic-auth check schema failed: wrong type: expected object, got string"}



=== TEST 10: enable multi auth plugin with invalid plugin conf in third auth_plugins
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {
                                    "key-auth": {}
                                },
                                {
                                    "basic-auth": {}
                                },
                                {
                                    "jwt-auth": {
                                        "header": 123
                                    }
                                }
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.print(body)
        }
    }
--- request
GET /t
--- error_code: 400
--- response_body
{"error_msg":"failed to check the configuration of plugin multi-auth err: plugin jwt-auth check schema failed: property \"header\" validation failed: wrong type: expected string, got number"}



=== TEST 11: enable multi auth plugin with default plugin conf
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {
                                    "basic-auth": {}
                                },
                                {
                                    "key-auth": {}
                                },
                                {
                                    "jwt-auth": {}
                                }
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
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



=== TEST 12: verify, missing authorization
--- request
GET /hello
--- error_code: 401
--- response_body
{"message":"Authorization Failed"}



=== TEST 13: verify basic-auth
--- request
GET /hello
--- more_headers
Authorization: Basic Zm9vOmJhcg==
--- response_body
hello world
--- error_log
find consumer foo



=== TEST 14: verify key-auth
--- request
GET /hello
--- more_headers
apikey: auth-one
--- response_body
hello world



=== TEST 15: verify, invalid basic credentials
--- request
GET /hello
--- more_headers
Authorization: Basic YmFyOmJhcgo=
--- error_code: 401
--- response_body
{"message":"Authorization Failed"}



=== TEST 16: verify, invalid api key
--- request
GET /hello
--- more_headers
apikey: auth-two
--- error_code: 401
--- response_body
{"message":"Authorization Failed"}



=== TEST 17: enable multi auth plugin using admin api, without any auth_plugins configuration
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": { }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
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
--- error_code: 400
--- response_body_like eval
qr/\{"error_msg":"failed to check the configuration of plugin multi-auth err: property \\"auth_plugins\\" is required"\}/



=== TEST 18: enable multi auth plugin using admin api, with auth_plugins configuration but with one authorization plugin
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {
                                    "basic-auth": {}
                                }
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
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
--- error_code: 400
--- response_body_like eval
qr/\{"error_msg":"failed to check the configuration of plugin multi-auth err: property \\"auth_plugins\\" validation failed: expect array to have at least 2 items"\}/



=== TEST 19: add consumer with username and jwt-auth plugins
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/consumers',
                ngx.HTTP_PUT,
                [[{
                    "username": "jack",
                    "plugins": {
                        "jwt-auth": {
                            "key": "user-key",
                            "secret": "my-secret-key"
                        }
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



=== TEST 20: sign / verify jwt-auth
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test

            local sign = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJrZXkiOiJ1c2VyLWtleSIsIm5iZiI6MTcyNzI3NDk4M30.N6ebc4U5ms976pwKZ_iQ88w_uJKqUVNtTYZ_nXhRpWo"
            local code, _, res = t('/hello?jwt=' .. sign,
                ngx.HTTP_GET
            )

            ngx.status = code
            ngx.print(res)
        }
    }
--- request
GET /t
--- response_body
hello world



=== TEST 21: verify multi-auth with plugin config will cause the conf_version change
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test

            local code, err = t('/apisix/admin/plugin_configs/1',
                ngx.HTTP_PUT,
                [[{
                    "desc": "Multiple Authentication",
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {
                                    "basic-auth": {}
                                },
                                {
                                    "key-auth": {
                                        "query": "apikey",
                                        "hide_credentials": true,
                                        "header": "apikey"
                                    }
                                },
                                {
                                    "jwt-auth": {
                                        "cookie": "jwt",
                                        "query": "jwt",
                                        "hide_credentials": true,
                                        "header": "authorization"
                                    }
                                }
                            ]
                        }
                    }
                  }]]
            )
            if code > 300 then
                ngx.log(ngx.ERR, err)
                return
            end

            local code, err = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello",
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "plugin_config_id": 1
                }]]
            )
            if code > 300 then
                ngx.log(ngx.ERR, err)
                return
            end
            ngx.sleep(0.1)

            local sign = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJrZXkiOiJ1c2VyLWtleSIsIm5iZiI6MTcyNzI3NDk4M30.N6ebc4U5ms976pwKZ_iQ88w_uJKqUVNtTYZ_nXhRpWo"
            local code, _, res = t('/hello?jwt=' .. sign,
                ngx.HTTP_GET
            )

            ngx.status = code
            ngx.print(res)
        }
    }
--- request
GET /t
--- response_body
hello world



=== TEST 22: auth plugin returning a code with nil error message does not raise
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugin")
            local orig_get = plugin.get
            plugin.get = function(name)
                return {
                    type = "auth",
                    rewrite = function()
                        -- mimic an auth plugin that returns a status code
                        -- without an accompanying error message
                        return 401, nil
                    end,
                }
            end

            local multi_auth = require("apisix.plugins.multi-auth")
            local conf = {
                auth_plugins = {
                    { ["fake-auth-1"] = {} },
                    { ["fake-auth-2"] = {} },
                }
            }
            local ctx = { var = {} }
            local ok, code = pcall(multi_auth.rewrite, conf, ctx)
            plugin.get = orig_get

            if not ok then
                ngx.say("error: ", code)
                return
            end
            ngx.say("code: ", code)
        }
    }
--- request
GET /t
--- response_body
code: 401
--- no_error_log
[error]



=== TEST 23: add a Wolf consumer and configure Wolf before key-auth
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/consumers',
                ngx.HTTP_PUT,
                [[{
                    "username": "wolf-client",
                    "plugins": {
                        "wolf-rbac": {
                            "appid": "multi-auth-wolf-app",
                            "server": "http://127.0.0.1:1982"
                        }
                    }
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {
                                    "wolf-rbac": {
                                        "header_prefix": "X-Wolf-"
                                    }
                                },
                                {
                                    "key-auth": {}
                                }
                            ]
                        },
                        "serverless-post-function": {
                            "phase": "access",
                            "functions": [
                                "return function(conf, ctx) local core = require(\"apisix.core\"); local names = {\"X-Wolf-UserId\", \"X-Wolf-Username\", \"X-Wolf-Nickname\", \"X-Consumer-Username\"}; local values = {}; for i, name in ipairs(names) do values[i] = core.request.header(ctx, name) or \"nil\"; end; core.response.exit(200, table.concat(values, \",\")); end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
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



=== TEST 24: Wolf clears its Route header namespace before fallback
--- request
GET /hello
--- more_headers
apikey: auth-one
X-Wolf-UserId: admin-001
X-Wolf-Username: admin
X-Wolf-Nickname: administrator
--- response_body eval
"nil,nil,nil,foo"



=== TEST 25: malformed Wolf token does not preserve Route identity headers
--- request
GET /hello
--- more_headers
x-rbac-token: malformed
apikey: auth-one
X-Wolf-UserId: forged
X-Wolf-Username: forged
X-Wolf-Nickname: forged
--- response_body eval
"nil,nil,nil,foo"



=== TEST 26: Wolf headers are cleared when key-auth succeeds first
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {
                                    "key-auth": {}
                                },
                                {
                                    "wolf-rbac": {
                                        "header_prefix": "X-Wolf-"
                                    }
                                }
                            ]
                        },
                        "serverless-post-function": {
                            "phase": "access",
                            "functions": [
                                "return function(conf, ctx) local core = require(\"apisix.core\"); local names = {\"X-Wolf-UserId\", \"X-Wolf-Username\", \"X-Wolf-Nickname\", \"X-Consumer-Username\"}; local values = {}; for i, name in ipairs(names) do values[i] = core.request.header(ctx, name) or \"nil\"; end; core.response.exit(200, table.concat(values, \",\")); end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local code, _, body = t('/hello', ngx.HTTP_GET, nil, nil, {
                apikey = "auth-one",
                ["X-Wolf-UserId"] = "admin-001",
                ["X-Wolf-Username"] = "admin",
                ["X-Wolf-Nickname"] = "administrator",
            })
            ngx.status = code
            ngx.print(body)
        }
    }
--- request
GET /t
--- response_body eval
"nil,nil,nil,foo"



=== TEST 27: successful Wolf authentication sets the Route header namespace
--- request
GET /hello
--- more_headers
x-rbac-token: V1#multi-auth-wolf-app#wolf-rbac-token
X-Wolf-UserId: forged
X-Wolf-Username: forged
X-Wolf-Nickname: forged
--- response_headers
X-Wolf-UserId: 100
X-Wolf-Username: admin
X-Wolf-Nickname: administrator
--- response_body eval
"100,admin,administrator,wolf-client"



=== TEST 28: empty Wolf configuration uses the default header prefix
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {"key-auth": {}},
                                {"wolf-rbac": {}}
                            ]
                        },
                        "serverless-post-function": {
                            "phase": "access",
                            "functions": [
                                "return function(conf, ctx) local core = require(\"apisix.core\"); local names = {\"X-UserId\", \"X-Username\", \"X-Nickname\", \"X-Consumer-Username\"}; local values = {}; for i, name in ipairs(names) do values[i] = core.request.header(ctx, name) or \"nil\"; end; core.response.exit(200, table.concat(values, \",\")); end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            code, _, body = t('/hello', ngx.HTTP_GET, nil, nil, {
                apikey = "auth-one",
                ["X-UserId"] = "forged",
                ["X-Username"] = "forged",
                ["X-Nickname"] = "forged",
            })
            ngx.status = code
            ngx.print(body)
        }
    }
--- request
GET /t
--- response_body eval
"nil,nil,nil,foo"



=== TEST 29: add a jwe-decrypt consumer and configure key-auth before jwe-decrypt
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/consumers',
                ngx.HTTP_PUT,
                [[{
                    "username": "jwe-client",
                    "plugins": {
                        "jwe-decrypt": {
                            "key": "user-key",
                            "secret": "12345678901234567890123456789012"
                        }
                    }
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {
                                    "key-auth": {}
                                },
                                {
                                    "jwe-decrypt": {
                                        "header": "Authorization",
                                        "forward_header": "Authorization"
                                    }
                                }
                            ]
                        },
                        "serverless-post-function": {
                            "phase": "access",
                            "functions": [
                                "return function(conf, ctx) local core = require(\"apisix.core\"); local names = {\"Authorization\", \"X-Consumer-Username\"}; local values = {}; for i, name in ipairs(names) do values[i] = core.request.header(ctx, name) or \"nil\"; end; core.response.exit(200, table.concat(values, \",\")); end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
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



=== TEST 30: jwe-decrypt forward_header is cleared when key-auth succeeds first
--- request
GET /hello
--- more_headers
apikey: auth-one
Authorization: client-value
--- response_body eval
"nil,foo"



=== TEST 31: jwe-decrypt still forwards the decrypted token when key-auth fails
--- request
GET /hello
--- more_headers
Authorization: Bearer eyJraWQiOiJ1c2VyLWtleSIsImFsZyI6ImRpciIsImVuYyI6IkEyNTZHQ00ifQ..MTIzNDU2Nzg5MDEy.6JeRgm0.rNt131nG5wMvUD1KXbwLGA
--- response_body eval
"hello,nil"



=== TEST 32: key-auth and jwe-decrypt share the upstream identity header
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {
                                    "key-auth": {}
                                },
                                {
                                    "jwe-decrypt": {
                                        "header": "Authorization",
                                        "forward_header": "x-consumer-username"
                                    }
                                }
                            ]
                        },
                        "serverless-post-function": {
                            "phase": "access",
                            "functions": [
                                "return function(conf, ctx) local core = require(\"apisix.core\"); core.response.exit(200, core.request.header(ctx, \"X-Consumer-Username\") or \"nil\"); end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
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



=== TEST 33: identity written by key-auth is kept when jwe-decrypt is skipped
--- request
GET /hello
--- more_headers
apikey: auth-one
X-Consumer-Username: forged
--- response_body eval
"foo"



=== TEST 34: jwe-decrypt fills the shared header when key-auth fails
--- request
GET /hello
--- more_headers
Authorization: Bearer eyJraWQiOiJ1c2VyLWtleSIsImFsZyI6ImRpciIsImVuYyI6IkEyNTZHQ00ifQ..MTIzNDU2Nzg5MDEy.6JeRgm0.rNt131nG5wMvUD1KXbwLGA
--- response_body eval
"hello"



=== TEST 35: skipped jwe-decrypt forward_header differs from the consumer header only by separators
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {
                                    "key-auth": {}
                                },
                                {
                                    "jwe-decrypt": {
                                        "header": "Authorization",
                                        "forward_header": "X_Consumer_Username"
                                    }
                                }
                            ]
                        },
                        "serverless-post-function": {
                            "phase": "access",
                            "functions": [
                                "return function() require(\"apisix.core\").response.exit(200, ngx.req.get_headers(0)); end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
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



=== TEST 36: key-auth header is kept and the skipped forward_header is cleared
--- request
GET /hello
--- more_headers
apikey: auth-one
X_Consumer_Username: forged
--- response_body_like eval
qr/"x-consumer-username":"foo"/
--- response_body_unlike eval
qr/forged|x_consumer_username/



=== TEST 37: key-auth before jwe-decrypt with a distinct forward_header
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {
                                    "key-auth": {}
                                },
                                {
                                    "jwe-decrypt": {
                                        "header": "Authorization",
                                        "forward_header": "X-Decrypted"
                                    }
                                }
                            ]
                        },
                        "serverless-post-function": {
                            "phase": "access",
                            "functions": [
                                "return function(conf, ctx) local core = require(\"apisix.core\"); local names = {\"X-Consumer-Username\", \"X-Credential-Identifier\", \"X-Consumer-Custom-ID\", \"X-Decrypted\"}; local values = {}; for i, name in ipairs(names) do values[i] = core.request.header(ctx, name) or \"nil\"; end; core.response.exit(200, table.concat(values, \",\")); end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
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



=== TEST 38: consumer headers are cleared when jwe-decrypt authenticates
--- request
GET /hello
--- more_headers
Authorization: Bearer eyJraWQiOiJ1c2VyLWtleSIsImFsZyI6ImRpciIsImVuYyI6IkEyNTZHQ00ifQ..MTIzNDU2Nzg5MDEy.6JeRgm0.rNt131nG5wMvUD1KXbwLGA
X-Consumer-Username: admin
X-Credential-Identifier: admin-cred
X-Consumer-Custom-ID: admin-id
X-Decrypted: forged
--- response_body eval
"nil,nil,nil,hello"



=== TEST 39: key-auth sets the consumer headers and the skipped forward_header is cleared
--- request
GET /hello
--- more_headers
apikey: auth-one
X-Consumer-Username: admin
X-Credential-Identifier: admin-cred
X-Consumer-Custom-ID: admin-id
X-Decrypted: forged
--- response_body eval
"foo,nil,nil,nil"



=== TEST 40: nested multi-auth wins and a skipped outer sibling shares its output header
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {
                                    "multi-auth": {
                                        "auth_plugins": [
                                            {
                                                "key-auth": {}
                                            },
                                            {
                                                "jwe-decrypt": {
                                                    "header": "Authorization",
                                                    "forward_header": "X-Decrypted"
                                                }
                                            }
                                        ]
                                    }
                                },
                                {
                                    "jwe-decrypt": {
                                        "header": "X-Other-Token",
                                        "forward_header": "X-Decrypted"
                                    }
                                }
                            ]
                        },
                        "serverless-post-function": {
                            "phase": "access",
                            "functions": [
                                "return function(conf, ctx) local core = require(\"apisix.core\"); core.response.exit(200, core.request.header(ctx, \"X-Decrypted\") or \"nil\"); end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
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



=== TEST 41: header written by the nested winner is kept
--- request
GET /hello
--- more_headers
Authorization: Bearer eyJraWQiOiJ1c2VyLWtleSIsImFsZyI6ImRpciIsImVuYyI6IkEyNTZHQ00ifQ..MTIzNDU2Nzg5MDEy.6JeRgm0.rNt131nG5wMvUD1KXbwLGA
--- response_body eval
"hello"



=== TEST 42: outer key-auth wins before a nested multi-auth with jwe-decrypt
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "multi-auth": {
                            "auth_plugins": [
                                {
                                    "key-auth": {}
                                },
                                {
                                    "multi-auth": {
                                        "auth_plugins": [
                                            {
                                                "basic-auth": {}
                                            },
                                            {
                                                "jwe-decrypt": {
                                                    "header": "X-Jwe-Token",
                                                    "forward_header": "X-Decrypted"
                                                }
                                            }
                                        ]
                                    }
                                }
                            ]
                        },
                        "serverless-post-function": {
                            "phase": "access",
                            "functions": [
                                "return function(conf, ctx) local core = require(\"apisix.core\"); core.response.exit(200, core.request.header(ctx, \"X-Decrypted\") or \"nil\"); end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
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



=== TEST 43: forward_header inside the skipped nested multi-auth is cleared
--- request
GET /hello
--- more_headers
apikey: auth-one
X-Decrypted: client-value
--- response_body eval
"nil"
