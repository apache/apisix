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

=encoding utf-8

Tests for the passthrough protocol adapter. Verifies that requests whose
body does not match any known AI protocol (e.g. OpenAI Images Generation)
are proxied to the upstream without protocol-specific transformation.

=cut

BEGIN {
    $ENV{TEST_ENABLE_CONTROL_API_V1} = "0";
}

use t::APISIX 'no_plan';

log_level("info");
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

=== TEST 1: set route for images generation (passthrough)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/v1/images/generations",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                }
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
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
--- response_body
passed



=== TEST 2: images generation request goes through passthrough protocol
--- request
POST /v1/images/generations
{"model":"dall-e-3","prompt":"A cute baby sea otter","n":1,"size":"1024x1024"}
--- more_headers
X-AI-Fixture: openai/images-generation.json
--- response_body eval
qr/baby sea otter/
--- no_error_log
no matching AI protocol



=== TEST 3: passthrough protocol is detected last (chat still matches)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/anything",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                }
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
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
--- response_body
passed



=== TEST 4: request with messages field matches openai-chat, not passthrough
--- request
POST /anything
{"messages":[{"role":"user","content":"hello"}]}
--- more_headers
X-AI-Fixture: openai/chat-basic.json
--- response_body eval
qr/1 \+ 1 = 2\./
--- no_error_log
no matching AI protocol



=== TEST 5: passthrough uses override.endpoint path
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/v1/images/generations",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                }
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980/v1/chat/completions"
                            },
                            "ssl_verify": false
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
--- response_body
passed



=== TEST 6: passthrough with override.endpoint uses endpoint path not request URI
--- request
POST /v1/images/generations
{"model":"gpt-4o","prompt":"test"}
--- more_headers
X-AI-Fixture: openai/chat-basic.json
--- response_body eval
qr/1 \+ 1 = 2\./
--- no_error_log
no matching AI protocol



=== TEST 7: set route with model rewrite for passthrough
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/v1/images/generations",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                }
                            },
                            "options": {
                                "model": "dall-e-3-override"
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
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
--- response_body
passed



=== TEST 8: passthrough rewrites model from options
--- request
POST /v1/images/generations
{"model":"dall-e-2","prompt":"test","n":1}
--- response_body eval
qr/dall-e-3-override/
--- no_error_log
no matching AI protocol



=== TEST 9: protocol detection unit test
--- config
    location /t {
        content_by_lua_block {
            local protocols = require("apisix.plugins.ai-protocols")

            -- chat body matches openai-chat
            local name = protocols.detect({messages = {{role = "user", content = "hi"}}}, {})
            ngx.say("chat: ", name)

            -- embeddings body matches openai-embeddings
            name = protocols.detect({input = "hello"}, {})
            ngx.say("embeddings: ", name)

            -- images body matches passthrough
            name = protocols.detect({prompt = "a cat", model = "dall-e-3"}, {})
            ngx.say("images: ", name)

            -- empty body does NOT match passthrough (requires at least one key)
            name = protocols.detect({}, {})
            ngx.say("empty: ", name)
        }
    }
--- response_body
chat: openai-chat
embeddings: openai-embeddings
images: passthrough
empty: nil
--- no_error_log
no matching AI protocol



=== TEST 10: set route for passthrough query/method forwarding
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/plugin_proxy_rewrite_args",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                }
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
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
--- response_body
passed



=== TEST 11: passthrough forwards the client query string to the upstream
--- request
POST /plugin_proxy_rewrite_args?name=foo
{"prompt":"x"}
--- more_headers
Content-Type: application/json
--- response_body eval
qr/name: foo/
--- no_error_log
no matching AI protocol



=== TEST 12: set route for passthrough method forwarding
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/plugin_proxy_rewrite",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                }
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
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
--- response_body
passed



=== TEST 13: passthrough forwards the client HTTP method to the upstream
--- request
PUT /plugin_proxy_rewrite
{"prompt":"x"}
--- more_headers
Content-Type: application/json
--- error_log
plugin_proxy_rewrite get method: PUT
--- no_error_log
no matching AI protocol



=== TEST 14: set route whose override.endpoint carries its own query args
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/plugin_proxy_rewrite_args",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                }
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980/plugin_proxy_rewrite_args?name=fromendpoint&ekey=eval"
                            },
                            "ssl_verify": false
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
--- response_body
passed



=== TEST 15: client query overrides the endpoint query on conflicting keys
--- request
POST /plugin_proxy_rewrite_args?name=fromclient&ckey=cval
{"prompt":"x"}
--- more_headers
Content-Type: application/json
--- response_body
uri: /plugin_proxy_rewrite_args
ckey: cval
ekey: eval
name: fromclient
--- no_error_log
no matching AI protocol



=== TEST 16: set route whose auth.query seeds a gateway-managed credential
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/plugin_proxy_rewrite_args",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                },
                                "query": {
                                    "akey": "secret"
                                }
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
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
--- response_body
passed



=== TEST 17: client query cannot override the configured auth.query credential
--- request
POST /plugin_proxy_rewrite_args?akey=attacker&zname=foo
{"prompt":"x"}
--- more_headers
Content-Type: application/json
--- response_body
uri: /plugin_proxy_rewrite_args
akey: secret
zname: foo
--- no_error_log
no matching AI protocol



=== TEST 18: set wildcard route for passthrough path encoding
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/v1/images/*",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                },
                                "query": {
                                    "akey": "secret"
                                }
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:6740"
                            },
                            "ssl_verify": false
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
--- response_body
passed



=== TEST 19: encoded percent signs in the path stay encoded
--- http_config
    server {
        listen 6740;
        location / {
            content_by_lua_block {
                ngx.say("request_uri: ", ngx.var.request_uri)
                ngx.say("x-foo: ", ngx.var.http_x_foo)
            }
        }
    }
--- request
POST /v1/images/%252e%252e/files
{"prompt":"x"}
--- more_headers
Content-Type: application/json
--- response_body
request_uri: /v1/images/%252e%252e/files?akey=secret
x-foo: nil



=== TEST 20: encoded query and fragment delimiters stay part of the path
--- http_config
    server {
        listen 6740;
        location / {
            content_by_lua_block {
                ngx.say("request_uri: ", ngx.var.request_uri)
                ngx.say("x-foo: ", ngx.var.http_x_foo)
            }
        }
    }
--- request
POST /v1/images/a%3Fakey=client%23b
{"prompt":"x"}
--- more_headers
Content-Type: application/json
--- response_body
request_uri: /v1/images/a%3Fakey=client%23b?akey=secret
x-foo: nil



=== TEST 21: encoded spaces and line breaks stay encoded
--- http_config
    server {
        listen 6740;
        location / {
            content_by_lua_block {
                ngx.say("request_uri: ", ngx.var.request_uri)
                ngx.say("x-foo: ", ngx.var.http_x_foo)
            }
        }
    }
--- request
POST /v1/images/a%20HTTP/1.1%0D%0AX-Foo:%20bar
{"prompt":"x"}
--- more_headers
Content-Type: application/json
--- response_body
request_uri: /v1/images/a%20HTTP/1.1%0D%0AX-Foo:%20bar?akey=secret
x-foo: nil



=== TEST 22: set route whose path is rewritten by proxy-rewrite before passthrough
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/llm/*",
                    "plugins": {
                        "proxy-rewrite": {
                            "regex_uri": ["^/llm/(.*)", "/$1"]
                        },
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                }
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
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
--- response_body
passed



=== TEST 23: passthrough forwards the path produced by proxy-rewrite
--- request
POST /llm/plugin_proxy_rewrite_args?name=foo
{"prompt":"x"}
--- more_headers
Content-Type: application/json
--- response_body
uri: /plugin_proxy_rewrite_args
name: foo
--- no_error_log
no matching AI protocol



=== TEST 24: set route whose primary instance has its own path and falls back
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/plugin_proxy_rewrite_args",
                    "plugins": {
                        "ai-proxy-multi": {
                            "fallback_strategy": ["http_5xx"],
                            "instances": [
                                {
                                    "name": "primary",
                                    "provider": "openai",
                                    "weight": 1,
                                    "priority": 10,
                                    "auth": {"header": {"Authorization": "Bearer token"}},
                                    "override": {"endpoint": "http://127.0.0.1:6740/primary-specific"}
                                },
                                {
                                    "name": "fallback",
                                    "provider": "openai",
                                    "weight": 1,
                                    "priority": 0,
                                    "auth": {"header": {"Authorization": "Bearer token"}},
                                    "override": {"endpoint": "http://127.0.0.1:1980"}
                                }
                            ],
                            "ssl_verify": false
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
--- response_body
passed



=== TEST 25: the fallback instance receives the request path, not the primary's
--- http_config
    server {
        listen 6740;
        default_type 'application/json';
        location / {
            content_by_lua_block {
                ngx.log(ngx.WARN, "primary instance received ", ngx.var.uri)
                ngx.status = 503
                ngx.say([[{"error":{"message":"primary unavailable"}}]])
            }
        }
    }
--- request
POST /plugin_proxy_rewrite_args?name=foo
{"prompt":"x"}
--- more_headers
Content-Type: application/json
--- response_body
uri: /plugin_proxy_rewrite_args
name: foo
--- error_log
primary instance received /primary-specific



=== TEST 26: set route whose fallback instance has its own path
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/passthrough-request-path",
                    "plugins": {
                        "ai-proxy-multi": {
                            "fallback_strategy": ["http_5xx"],
                            "instances": [
                                {
                                    "name": "primary",
                                    "provider": "openai",
                                    "weight": 1,
                                    "priority": 10,
                                    "auth": {"header": {"Authorization": "Bearer token"}},
                                    "override": {"endpoint": "http://127.0.0.1:6740"}
                                },
                                {
                                    "name": "fallback",
                                    "provider": "openai",
                                    "weight": 1,
                                    "priority": 0,
                                    "auth": {"header": {"Authorization": "Bearer token"}},
                                    "override": {"endpoint": "http://127.0.0.1:1980/plugin_proxy_rewrite_args"}
                                }
                            ],
                            "ssl_verify": false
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
--- response_body
passed



=== TEST 27: each instance keeps its own path: request path first, endpoint path on fallback
--- http_config
    server {
        listen 6740;
        default_type 'application/json';
        location / {
            content_by_lua_block {
                ngx.log(ngx.WARN, "primary instance received ", ngx.var.uri)
                ngx.status = 503
                ngx.say([[{"error":{"message":"primary unavailable"}}]])
            }
        }
    }
--- request
POST /passthrough-request-path?name=foo
{"prompt":"x"}
--- more_headers
Content-Type: application/json
--- response_body
uri: /plugin_proxy_rewrite_args
name: foo
--- error_log
primary instance received /passthrough-request-path



=== TEST 28: set route whose encoded path is rewritten by proxy-rewrite before passthrough
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/llm/*",
                    "plugins": {
                        "proxy-rewrite": {
                            "regex_uri": ["^/llm/(.*)", "/v1/$1"]
                        },
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                }
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:6740"
                            },
                            "ssl_verify": false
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
--- response_body
passed



=== TEST 29: the rewritten path is forwarded encoded once
--- http_config
    server {
        listen 6740;
        location / {
            content_by_lua_block {
                ngx.say("request_uri: ", ngx.var.request_uri)
            }
        }
    }
--- request
POST /llm/a%20b%3Fc%252e
{"prompt":"x"}
--- more_headers
Content-Type: application/json
--- response_body
request_uri: /v1/a%20b%3Fc%252e
