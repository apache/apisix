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

    my $user_yaml_config = <<_EOC_;
plugins:
  - ai-proxy
  - ai-proxy-multi
  - ai-request-rewrite
  - prometheus
_EOC_
    $block->set_value("extra_yaml_config", $user_yaml_config);
});

run_tests();

__DATA__

=== TEST 1: set route with right auth header
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/anything",
                    "plugins": {
                        "ai-proxy-multi": {
                            "instances": [
                                {
                                    "name": "opencode",
                                    "provider": "opencode",
                                    "weight": 1,
                                    "auth": {
                                        "header": {
                                            "Authorization": "Bearer token"
                                        }
                                    },
                                    "options": {
                                        "model": "glm-5.3-flash",
                                        "max_tokens": 512,
                                        "temperature": 1.0
                                    },
                                    "override": {
                                        "endpoint": "http://127.0.0.1:1980/v1/chat/completions"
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



=== TEST 2: send request
--- request
POST /anything
{ "messages": [ { "role": "system", "content": "You are a mathematician" }, { "role": "user", "content": "What is 1+1?"} ] }
--- more_headers
Authorization: Bearer token
X-AI-Fixture: openai/chat-basic.json
--- error_code: 200
--- response_body eval
qr/\{ "content": "1 \+ 1 = 2\.", "role": "assistant" \}/



=== TEST 3: set route with stream = true (SSE)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/anything",
                    "plugins": {
                        "ai-proxy-multi": {
                            "instances": [
                                {
                                    "name": "opencode",
                                    "provider": "opencode",
                                    "weight": 1,
                                    "auth": {
                                        "header": {
                                            "Authorization": "Bearer token"
                                        }
                                    },
                                    "options": {
                                        "model": "glm-5.3-flash",
                                        "max_tokens": 512,
                                        "temperature": 1.0,
                                        "stream": true
                                    },
                                    "override": {
                                        "endpoint": "http://localhost:7737/v1/chat/completions"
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



=== TEST 4: test SSE works as expected
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local httpc = http.new()
            local core = require("apisix.core")

            local ok, err = httpc:connect({
                scheme = "http",
                host = "localhost",
                port = ngx.var.server_port,
            })

            if not ok then
                ngx.status = 500
                ngx.say(err)
                return
            end

            local params = {
                method = "POST",
                headers = {
                    ["Content-Type"] = "application/json",
                },
                path = "/anything",
                body = [[{
                    "messages": [
                        { "role": "system", "content": "some content" }
                    ],
                    "stream": true
                }]],
            }

            local res, err = httpc:request(params)
            if not res then
                ngx.status = 500
                ngx.say(err)
                return
            end

            local final_res = {}
            while true do
                local chunk, err = res.body_reader()
                if err then
                    core.log.error("failed to read response chunk: ", err)
                    break
                end
                if not chunk then
                    break
                end
                core.table.insert_tail(final_res, chunk)
            end

            ngx.print(#final_res .. final_res[6])
        }
    }
--- response_body_like eval
qr/6data: \[DONE\]\n\n/



=== TEST 5: schema check for ai-proxy and ai-request-rewrite without override.endpoint
--- config
    location /t {
        content_by_lua_block {
            local ai_proxy = require("apisix.plugins.ai-proxy")
            local ok, err = ai_proxy.check_schema({
                provider = "opencode",
                auth = {
                    header = {
                        Authorization = "Bearer token",
                    },
                },
                options = {
                    model = "glm-5.3-flash",
                },
            })
            ngx.say(ok and "ai-proxy: ok" or ("ai-proxy: " .. tostring(err)))

            local rewrite = require("apisix.plugins.ai-request-rewrite")
            local ok2, err2 = rewrite.check_schema({
                prompt = "summarize",
                provider = "opencode",
                auth = {
                    header = {
                        Authorization = "Bearer token",
                    },
                },
            })
            ngx.say(ok2 and "ai-request-rewrite: ok" or ("ai-request-rewrite: " .. tostring(err2)))
        }
    }
--- response_body
ai-proxy: ok
ai-request-rewrite: ok



=== TEST 6: default endpoints, override.endpoint, auth, and x-opencode-session forwarding
--- config
    location /t {
        content_by_lua_block {
            local opencode = require("apisix.plugins.ai-providers.opencode")
            local conf = { ssl_verify = true }
            local auth = { header = { Authorization = "Bearer token" } }

            for _, proto in ipairs({
                "openai-chat",
                "openai-responses",
                "openai-embeddings",
                "anthropic-messages",
            }) do
                local cap = opencode.capabilities[proto]
                local params, err = opencode:build_request(conf, {}, {
                    name = "opencode",
                    target_protocol = proto,
                    target_path = cap.path,
                    auth = auth,
                })
                if not params then
                    ngx.say(proto, ": err=", err)
                else
                    ngx.say(proto, ": ", params.scheme, "://", params.host,
                            ":", params.port, params.path)
                end
            end

            local with_session = opencode:build_request(conf, {}, {
                name = "opencode",
                target_protocol = "openai-chat",
                target_path = opencode.capabilities["openai-chat"].path,
                auth = auth,
                client_headers = {
                    ["X-OpenCode-Session"] = "ses_test_123",
                },
            })
            ngx.say("auth: ", with_session.headers["authorization"])
            ngx.say("session present: ", tostring(with_session.headers["x-opencode-session"]))

            local without_session = opencode:build_request(conf, {}, {
                name = "opencode",
                target_protocol = "openai-chat",
                target_path = opencode.capabilities["openai-chat"].path,
                auth = auth,
                client_headers = {},
            })
            ngx.say("session absent: ", tostring(without_session.headers["x-opencode-session"]))

            local go_params = opencode:build_request(conf, {}, {
                name = "opencode",
                target_protocol = "openai-chat",
                target_path = opencode.capabilities["openai-chat"].path,
                endpoint = "https://opencode.ai/inference/go/openai/v1/chat/completions",
                auth = auth,
            })
            ngx.say("go override: ", go_params.scheme, "://", go_params.host,
                    ":", go_params.port, go_params.path)
        }
    }
--- response_body
openai-chat: https://opencode.ai:443/inference/openai/v1/chat/completions
openai-responses: https://opencode.ai:443/inference/openai/v1/responses
openai-embeddings: https://opencode.ai:443/inference/openai/v1/embeddings
anthropic-messages: https://opencode.ai:443/inference/anthropic/v1/messages
auth: Bearer token
session present: ses_test_123
session absent: nil
go override: https://opencode.ai:443/inference/go/openai/v1/chat/completions



=== TEST 7: provider-aware max_tokens mapping
--- config
    location /t {
        content_by_lua_block {
            local opencode = require("apisix.plugins.ai-providers.opencode")

            local chat = opencode:build_body({ max_tokens = 10 }, {
                target_protocol = "openai-chat",
                override_llm_options = { max_tokens = 128 },
            })
            ngx.say("chat max_tokens=", tostring(chat.max_tokens),
                    " max_completion_tokens=", tostring(chat.max_completion_tokens))

            local resp = opencode:build_body({ max_output_tokens = 10 }, {
                target_protocol = "openai-responses",
                override_llm_options = { max_tokens = 256 },
            })
            ngx.say("responses max_output_tokens=", tostring(resp.max_output_tokens),
                    " max_tokens=", tostring(resp.max_tokens))

            local msg = opencode:build_body({ max_tokens = 10 }, {
                target_protocol = "anthropic-messages",
                override_llm_options = { max_tokens = 512 },
            })
            ngx.say("messages max_tokens=", tostring(msg.max_tokens))

            local emb = opencode:build_body({ input = "hello" }, {
                target_protocol = "openai-embeddings",
                override_llm_options = { max_tokens = 64 },
            })
            ngx.say("embeddings max_tokens=", tostring(emb.max_tokens))
        }
    }
--- response_body
chat max_tokens=128 max_completion_tokens=nil
responses max_output_tokens=256 max_tokens=nil
messages max_tokens=512
embeddings max_tokens=nil
