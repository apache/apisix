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

log_level("info");
repeat_each(1);
no_long_string();
no_root_location();


add_block_preprocessor(sub {
    my ($block) = @_;

    if (!defined $block->request) {
        $block->set_value("request", "GET /t");
    }

    my $http_config = $block->http_config // <<'_EOC_';
        server {
            server_name echo-sparkray;
            listen 127.0.0.1:6742;
            default_type 'application/json';

            location = /v1/chat/completions {
                content_by_lua_block {
                    local json = require("cjson.safe")
                    ngx.req.read_body()
                    local raw = ngx.req.get_body_data() or ""
                    local payload = json.encode({
                        path = ngx.var.request_uri,
                        auth = ngx.req.get_headers()["authorization"],
                        body = json.decode(raw),
                    })
                    ngx.status = 200
                    ngx.say(json.encode({
                        id = "chatcmpl-sparkray-1",
                        object = "chat.completion",
                        model = "echo",
                        choices = {{
                            index = 0,
                            message = { role = "assistant", content = payload },
                            finish_reason = "stop",
                        }},
                        usage = {
                            prompt_tokens = 12,
                            completion_tokens = 6,
                            total_tokens = 18,
                        },
                    }))
                }
            }

            location = /v1/responses {
                content_by_lua_block {
                    local json = require("cjson.safe")
                    ngx.req.read_body()
                    local raw = ngx.req.get_body_data() or ""
                    local payload = json.encode({
                        path = ngx.var.request_uri,
                        auth = ngx.req.get_headers()["authorization"],
                        body = json.decode(raw),
                    })
                    ngx.status = 200
                    ngx.say(json.encode({
                        id = "resp_sparkray_1",
                        object = "response",
                        created_at = 1,
                        model = "echo",
                        output = {{
                            type = "message",
                            role = "assistant",
                            content = {{ type = "output_text", text = payload }},
                        }},
                        usage = {
                            input_tokens = 10,
                            output_tokens = 5,
                            total_tokens = 15,
                        },
                    }))
                }
            }

            location = /v1/embeddings {
                content_by_lua_block {
                    local json = require("cjson.safe")
                    ngx.req.read_body()
                    local raw = ngx.req.get_body_data() or ""
                    local decoded = json.decode(raw)
                    ngx.status = 200
                    ngx.say(json.encode({
                        object = "list",
                        data = {{
                            object = "embedding",
                            embedding = { 0.1, 0.2, 0.3 },
                            index = 0,
                        }},
                        model = decoded and decoded.model or "echo",
                        usage = { prompt_tokens = 8, total_tokens = 8 },
                        echo = {
                            path = ngx.var.request_uri,
                            auth = ngx.req.get_headers()["authorization"],
                            body = decoded,
                        },
                    }))
                }
            }

            location = /custom/v1/chat {
                content_by_lua_block {
                    local json = require("cjson.safe")
                    ngx.req.read_body()
                    local raw = ngx.req.get_body_data() or ""
                    local payload = json.encode({
                        path = ngx.var.request_uri,
                        auth = ngx.req.get_headers()["authorization"],
                        body = json.decode(raw),
                    })
                    ngx.status = 200
                    ngx.say(json.encode({
                        id = "chatcmpl-sparkray-custom",
                        object = "chat.completion",
                        model = "echo",
                        choices = {{
                            index = 0,
                            message = { role = "assistant", content = payload },
                            finish_reason = "stop",
                        }},
                        usage = {
                            prompt_tokens = 5,
                            completion_tokens = 5,
                            total_tokens = 10,
                        },
                    }))
                }
            }

            location = /fail-429 {
                content_by_lua_block {
                    ngx.status = 429
                    ngx.say([[{"error":{"message":"rate limit exceeded"}}]])
                }
            }

            location = /upstream-echo {
                content_by_lua_block {
                    ngx.req.read_body()
                    ngx.say(ngx.req.get_body_data() or "")
                }
            }
        }
_EOC_

    $block->set_value("http_config", $http_config);
});

run_tests();

__DATA__

=== TEST 1: sparkray provider defaults and build_request
--- config
    location /t {
        content_by_lua_block {
            local sparkray = require("apisix.plugins.ai-providers.sparkray")
            ngx.say("host: ", sparkray.host)
            ngx.say("port: ", sparkray.port)
            ngx.say("chat: ", sparkray.capabilities["openai-chat"].path)
            ngx.say("responses: ", sparkray.capabilities["openai-responses"].path)
            ngx.say("embeddings: ", sparkray.capabilities["openai-embeddings"].path)

            local params, err = sparkray:build_request(
                { ssl_verify = true },
                { model = "openai/gpt-6.2-sol/chat", messages = {{ role = "user", content = "hi" }} },
                {
                    name = "ai-proxy-sparkray",
                    auth = { header = { Authorization = "Bearer test-key" } },
                    target_path = sparkray.capabilities["openai-chat"].path,
                    target_protocol = "openai-chat",
                }
            )
            assert(params, err)
            ngx.say("req_scheme: ", params.scheme)
            ngx.say("req_host: ", params.host)
            ngx.say("req_port: ", params.port)
            ngx.say("req_sni: ", params.ssl_server_name)
            ngx.say("req_path: ", params.path)
            ngx.say("req_auth: ", params.headers["authorization"])
        }
    }
--- response_body
host: api.sparkray.ai
port: 443
chat: /v1/chat/completions
responses: /v1/responses
embeddings: /v1/embeddings
req_scheme: https
req_host: api.sparkray.ai
req_port: 443
req_sni: api.sparkray.ai
req_path: /v1/chat/completions
req_auth: Bearer test-key



=== TEST 2: schema validation accepts sparkray in ai-proxy, ai-proxy-multi, and ai-request-rewrite
--- config
    location /t {
        content_by_lua_block {
            local ai_proxy = require("apisix.plugins.ai-proxy")
            local ai_proxy_multi = require("apisix.plugins.ai-proxy-multi")
            local ai_rewrite = require("apisix.plugins.ai-request-rewrite")

            local ok1, err1 = ai_proxy.check_schema({
                provider = "sparkray",
                auth = { header = { Authorization = "Bearer test-key" } },
                options = { model = "openai/gpt-6.2-sol/chat" },
            })
            ngx.say("ai-proxy: ", ok1, err1 and (" " .. err1) or "")

            local ok2, err2 = ai_proxy_multi.check_schema({
                instances = {
                    {
                        name = "sparkray-1",
                        provider = "sparkray",
                        weight = 1,
                        auth = { header = { Authorization = "Bearer test-key" } },
                        options = { model = "openai/gpt-6.2-sol/chat" },
                    },
                },
            })
            ngx.say("ai-proxy-multi: ", ok2, err2 and (" " .. err2) or "")

            local ok3, err3 = ai_rewrite.check_schema({
                prompt = "rewrite this request",
                provider = "sparkray",
                auth = { header = { Authorization = "Bearer test-key" } },
                options = { model = "openai/gpt-6.2-sol/chat" },
            })
            ngx.say("ai-request-rewrite: ", ok3, err3 and (" " .. err3) or "")

            local ok4 = ai_proxy.check_schema({
                provider = "unknown-provider",
                auth = { header = { Authorization = "Bearer test-key" } },
            })
            ngx.say("unknown-rejected: ", not ok4)
        }
    }
--- response_body
ai-proxy: true
ai-proxy-multi: true
ai-request-rewrite: true
unknown-rejected: true



=== TEST 3: set ai-proxy route with sparkray provider and host-only override.endpoint
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uris": ["/chat", "/v1/responses", "/embeddings"],
                    "plugins": {
                        "ai-proxy": {
                            "provider": "sparkray",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer test-key"
                                }
                            },
                            "options": {
                                "model": "openai/gpt-6.2-sol/chat"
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



=== TEST 4: non-streaming chat completion via ai-proxy
--- request
POST /chat
{"model":"openai/gpt-6.2-sol/chat","messages":[{"role":"system","content":"You are a mathematician"},{"role":"user","content":"What is 1+1?"}]}
--- more_headers
X-AI-Fixture: openai/chat-basic.json
--- error_code: 200
--- response_body eval
qr/"content":\s*"1 \+ 1 = 2\."/
--- access_log eval
qr/127\.0\.0\.1:1980 200 [\d.]+ "http:\/\/\S+\/v1\/chat\/completions" openai\/gpt-6\.2-sol\/chat openai\/gpt-6\.2-sol\/chat [\d.]+ 23 8 31 false/



=== TEST 5: streaming chat completion with usage via ai-proxy
--- request
POST /chat
{"model":"openai/gpt-6.2-sol/chat","messages":[{"role":"user","content":"Hello"}],"stream":true}
--- more_headers
X-AI-Fixture: openai/chat-streaming.sse
--- error_code: 200
--- response_headers_like
Content-Type: text/event-stream
--- response_body_like
data: \[DONE\]
--- access_log eval
qr/127\.0\.0\.1:1980 200 [\d.]+ "http:\/\/\S+\/v1\/chat\/completions" openai\/gpt-6\.2-sol\/chat openai\/gpt-6\.2-sol\/chat [\d.]+ 10 8 18 true/



=== TEST 6: OpenAI Responses API non-streaming via ai-proxy
--- request
POST /v1/responses
{"model":"openai/gpt-6.2-sol/chat","input":"What is 1+1?"}
--- more_headers
X-AI-Fixture: openai/responses-basic.json
--- error_code: 200
--- response_body_like eval
qr/"text":\s*"1 \+ 1 = 2\."/
--- access_log eval
qr/127\.0\.0\.1:1980 200 [\d.]+ "http:\/\/\S+\/v1\/responses" openai\/gpt-6\.2-sol\/chat openai\/gpt-6\.2-sol\/chat [\d.]+ 10 5 15 false/



=== TEST 7: OpenAI Responses API streaming with usage via ai-proxy
--- request
POST /v1/responses
{"model":"openai/gpt-6.2-sol/chat","input":"Hello","stream":true}
--- more_headers
X-AI-Fixture: openai/responses-streaming.sse
--- error_code: 200
--- response_headers_like
Content-Type: text/event-stream
--- response_body_like
event: response\.completed
--- access_log eval
qr/127\.0\.0\.1:1980 200 [\d.]+ "http:\/\/\S+\/v1\/responses" openai\/gpt-6\.2-sol\/chat openai\/gpt-6\.2-sol\/chat [\d.]+ 10 5 15 true/



=== TEST 8: OpenAI Embeddings API via ai-proxy
--- request
POST /embeddings
{"model":"openai/gpt-6.2-sol/chat","input":"hello world"}
--- more_headers
X-AI-Fixture: openai/embeddings-list.json
--- error_code: 200
--- response_body_like eval
qr/"object":\s*"list"/
--- access_log eval
qr/127\.0\.0\.1:1980 200 [\d.]+ "http:\/\/\S+\/v1\/embeddings" openai\/gpt-6\.2-sol\/chat openai\/gpt-6\.2-sol\/chat [\d.]+ 8 0 8 false/



=== TEST 9: set ai-proxy route with echo upstream and override.llm_options.max_tokens
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/2',
                ngx.HTTP_PUT,
                [[{
                    "uris": ["/echo/chat", "/echo/v1/responses", "/echo/embeddings"],
                    "plugins": {
                        "ai-proxy": {
                            "provider": "sparkray",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer sparkray-secret"
                                }
                            },
                            "options": {
                                "model": "anthropic/claude-sonnet-5.6/chat"
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:6742",
                                "llm_options": {
                                    "max_tokens": 256
                                }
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



=== TEST 10: chat completion maps override.llm_options.max_tokens to max_tokens and overrides client auth
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http").new()
            local cjson = require("cjson.safe")
            local res, err = http:request_uri(
                "http://127.0.0.1:" .. ngx.var.server_port .. "/echo/chat",
                {
                    method = "POST",
                    headers = {
                        ["Content-Type"] = "application/json",
                        ["Authorization"] = "Bearer client-token",
                    },
                    body = cjson.encode({
                        messages = {{ role = "user", content = "hi" }},
                        max_tokens = 999,
                    }),
                }
            )
            assert(res, err)
            local outer = cjson.decode(res.body)
            local echoed = cjson.decode(outer.choices[1].message.content)
            ngx.say("status: ", res.status)
            ngx.say("path: ", echoed.path)
            ngx.say("auth: ", echoed.auth)
            ngx.say("model: ", echoed.body.model)
            ngx.say("max_tokens: ", echoed.body.max_tokens)
            ngx.say("max_completion_tokens: ", tostring(echoed.body.max_completion_tokens))
            ngx.say("max_output_tokens: ", tostring(echoed.body.max_output_tokens))
        }
    }
--- response_body
status: 200
path: /v1/chat/completions
auth: Bearer sparkray-secret
model: anthropic/claude-sonnet-5.6/chat
max_tokens: 256
max_completion_tokens: nil
max_output_tokens: nil



=== TEST 11: Responses API maps override.llm_options.max_tokens to max_output_tokens
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http").new()
            local cjson = require("cjson.safe")
            local res, err = http:request_uri(
                "http://127.0.0.1:" .. ngx.var.server_port .. "/echo/v1/responses",
                {
                    method = "POST",
                    headers = { ["Content-Type"] = "application/json" },
                    body = cjson.encode({
                        input = "hi",
                        max_output_tokens = 999,
                    }),
                }
            )
            assert(res, err)
            local outer = cjson.decode(res.body)
            local echoed = cjson.decode(outer.output[1].content[1].text)
            ngx.say("status: ", res.status)
            ngx.say("path: ", echoed.path)
            ngx.say("auth: ", echoed.auth)
            ngx.say("model: ", echoed.body.model)
            ngx.say("max_output_tokens: ", echoed.body.max_output_tokens)
            ngx.say("max_tokens: ", tostring(echoed.body.max_tokens))
        }
    }
--- response_body
status: 200
path: /v1/responses
auth: Bearer sparkray-secret
model: anthropic/claude-sonnet-5.6/chat
max_output_tokens: 256
max_tokens: nil



=== TEST 12: Embeddings API routes to /v1/embeddings without injecting max_tokens
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http").new()
            local cjson = require("cjson.safe")
            local res, err = http:request_uri(
                "http://127.0.0.1:" .. ngx.var.server_port .. "/echo/embeddings",
                {
                    method = "POST",
                    headers = { ["Content-Type"] = "application/json" },
                    body = cjson.encode({
                        input = "embed this text",
                    }),
                }
            )
            assert(res, err)
            local outer = cjson.decode(res.body)
            ngx.say("status: ", res.status)
            ngx.say("path: ", outer.echo.path)
            ngx.say("auth: ", outer.echo.auth)
            ngx.say("input: ", outer.echo.body.input)
            ngx.say("max_tokens: ", tostring(outer.echo.body.max_tokens))
            ngx.say("max_output_tokens: ", tostring(outer.echo.body.max_output_tokens))
        }
    }
--- response_body
status: 200
path: /v1/embeddings
auth: Bearer sparkray-secret
input: embed this text
max_tokens: nil
max_output_tokens: nil



=== TEST 13: override.endpoint preserves custom path and query string verbatim
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/3',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/custom-endpoint",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "sparkray",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer sparkray-secret"
                                }
                            },
                            "options": {
                                "model": "google/gemini-3.8-flash/chat"
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:6742/custom/v1/chat?trace=1"
                            },
                            "ssl_verify": false
                        }
                    }
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            require("lib.test_admin").wait_config_sync("/routes")

            local http = require("resty.http").new()
            local cjson = require("cjson.safe")
            local res, err = http:request_uri(
                "http://127.0.0.1:" .. ngx.var.server_port .. "/custom-endpoint",
                {
                    method = "POST",
                    headers = { ["Content-Type"] = "application/json" },
                    body = cjson.encode({
                        messages = {{ role = "user", content = "hello" }},
                    }),
                }
            )
            assert(res, err)
            local outer = cjson.decode(res.body)
            local echoed = cjson.decode(outer.choices[1].message.content)
            ngx.say("status: ", res.status)
            ngx.say("path: ", echoed.path)
            ngx.say("auth: ", echoed.auth)
            ngx.say("model: ", echoed.body.model)
        }
    }
--- response_body
status: 200
path: /custom/v1/chat?trace=1
auth: Bearer sparkray-secret
model: google/gemini-3.8-flash/chat



=== TEST 14: set ai-proxy-multi route with sparkray provider
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/4',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/multi",
                    "plugins": {
                        "ai-proxy-multi": {
                            "instances": [
                                {
                                    "name": "sparkray-primary",
                                    "provider": "sparkray",
                                    "weight": 1,
                                    "auth": {
                                        "header": {
                                            "Authorization": "Bearer multi-key"
                                        }
                                    },
                                    "options": {
                                        "model": "deepseek/v4.1-flash/chat"
                                    },
                                    "override": {
                                        "endpoint": "http://127.0.0.1:1980"
                                    }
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



=== TEST 15: ai-proxy-multi non-streaming chat completion with sparkray
--- request
POST /multi
{"model":"deepseek/v4.1-flash/chat","messages":[{"role":"user","content":"What is 1+1?"}]}
--- more_headers
X-AI-Fixture: openai/chat-basic.json
--- error_code: 200
--- response_body eval
qr/"content":\s*"1 \+ 1 = 2\."/
--- access_log eval
qr/127\.0\.0\.1:1980 200 [\d.]+ "http:\/\/\S+\/v1\/chat\/completions" deepseek\/v4\.1-flash\/chat deepseek\/v4\.1-flash\/chat [\d.]+ 23 8 31 false/



=== TEST 16: ai-proxy-multi streaming chat completion with usage via sparkray
--- request
POST /multi
{"model":"deepseek/v4.1-flash/chat","messages":[{"role":"user","content":"Hello"}],"stream":true}
--- more_headers
X-AI-Fixture: openai/chat-streaming.sse
--- error_code: 200
--- response_headers_like
Content-Type: text/event-stream
--- response_body_like
data: \[DONE\]
--- access_log eval
qr/127\.0\.0\.1:1980 200 [\d.]+ "http:\/\/\S+\/v1\/chat\/completions" deepseek\/v4\.1-flash\/chat deepseek\/v4\.1-flash\/chat [\d.]+ 10 8 18 true/



=== TEST 17: ai-proxy-multi http_429 fallback across sparkray instances
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/5',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/multi-fallback",
                    "plugins": {
                        "ai-proxy-multi": {
                            "fallback_strategy": "http_429",
                            "instances": [
                                {
                                    "name": "sparkray-primary",
                                    "provider": "sparkray",
                                    "priority": 2,
                                    "weight": 1,
                                    "auth": {
                                        "header": {
                                            "Authorization": "Bearer primary-key"
                                        }
                                    },
                                    "options": {
                                        "model": "openai/gpt-6.2-sol/chat"
                                    },
                                    "override": {
                                        "endpoint": "http://127.0.0.1:6742/fail-429"
                                    }
                                },
                                {
                                    "name": "sparkray-backup",
                                    "provider": "sparkray",
                                    "priority": 1,
                                    "weight": 1,
                                    "auth": {
                                        "header": {
                                            "Authorization": "Bearer backup-key"
                                        }
                                    },
                                    "options": {
                                        "model": "anthropic/claude-sonnet-5.6/chat"
                                    },
                                    "override": {
                                        "endpoint": "http://127.0.0.1:6742"
                                    }
                                }
                            ],
                            "ssl_verify": false
                        }
                    }
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            require("lib.test_admin").wait_config_sync("/routes")

            local http = require("resty.http").new()
            local cjson = require("cjson.safe")
            local res, err = http:request_uri(
                "http://127.0.0.1:" .. ngx.var.server_port .. "/multi-fallback",
                {
                    method = "POST",
                    headers = { ["Content-Type"] = "application/json" },
                    body = cjson.encode({
                        messages = {{ role = "user", content = "fallback test" }},
                    }),
                }
            )
            assert(res, err)
            local outer = cjson.decode(res.body)
            local echoed = cjson.decode(outer.choices[1].message.content)
            ngx.say("status: ", res.status)
            ngx.say("path: ", echoed.path)
            ngx.say("auth: ", echoed.auth)
            ngx.say("model: ", echoed.body.model)
        }
    }
--- response_body
status: 200
path: /v1/chat/completions
auth: Bearer backup-key
model: anthropic/claude-sonnet-5.6/chat



=== TEST 18: ai-request-rewrite end-to-end with sparkray provider
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/6',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/upstream-echo",
                    "plugins": {
                        "ai-request-rewrite": {
                            "prompt": "rewrite:",
                            "provider": "sparkray",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                }
                            },
                            "options": {
                                "model": "openai/gpt-6.2-sol/chat"
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:6742": 1
                        }
                    }
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            require("lib.test_admin").wait_config_sync("/routes")

            local http = require("resty.http").new()
            local res, err = http:request_uri(
                "http://127.0.0.1:" .. ngx.var.server_port .. "/upstream-echo",
                {
                    method = "POST",
                    headers = { ["Content-Type"] = "text/plain" },
                    body = "original payload",
                }
            )
            assert(res, err)
            ngx.say("status: ", res.status)
            ngx.print("body: ", res.body)
        }
    }
--- response_body
status: 200
body: rewrite: original payload
