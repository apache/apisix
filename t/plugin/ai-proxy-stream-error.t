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

    my $user_yaml_config = <<_EOC_;
plugins:
  - ai-proxy
_EOC_
    $block->set_value("extra_yaml_config", $user_yaml_config);

    my $http_config = $block->http_config // <<_EOC_;
        server {
            listen 7790;

            location /v1/chat/completions-sse-error {
                content_by_lua_block {
                    ngx.req.read_body()
                    ngx.header["Content-Type"] = "text/event-stream"
                    local function send(s)
                        ngx.print("data: ", s, "\\n\\n")
                        ngx.flush(true)
                    end
                    send([[{"id":"gen-example","model":"chat-sample","object":"chat.completion.chunk","created":1700000000,"choices":[{"index":0,"delta":{"content":"alpha"},"finish_reason":null}]}]])
                    ngx.sleep(0.01)
                    send([[{"error":{"message":"test service busy","code":503}}]])
                    send("[DONE]")
                }
            }

            location /v1/chat/completions-error-finish {
                content_by_lua_block {
                    ngx.req.read_body()
                    ngx.header["Content-Type"] = "text/event-stream"
                    local function send(s)
                        ngx.print("data: ", s, "\\n\\n")
                        ngx.flush(true)
                    end
                    send([[{"id":"gen-example","model":"chat-sample","object":"chat.completion.chunk","created":1700000000,"choices":[{"index":0,"delta":{"content":"alpha"},"finish_reason":null}]}]])
                    ngx.sleep(0.01)
                    send([[{"id":"gen-example","model":"chat-sample","object":"chat.completion.chunk","created":1700000000,"error":{"message":"second failure","type":"server_error"},"choices":[{"index":0,"delta":{},"finish_reason":"error"}]}]])
                    send([[{"id":"gen-example","model":"chat-sample","object":"chat.completion.chunk","created":1700000000,"choices":[],"usage":{"prompt_tokens":3,"completion_tokens":2,"total_tokens":5}}]])
                    send("[DONE]")
                }
            }

            location /v1/chat/completions-normal {
                content_by_lua_block {
                    ngx.req.read_body()
                    ngx.header["Content-Type"] = "text/event-stream"
                    local function send(s)
                        ngx.print("data: ", s, "\\n\\n")
                        ngx.flush(true)
                    end
                    send([[{"id":"gen-example","model":"chat-sample","object":"chat.completion.chunk","created":1700000000,"choices":[{"index":0,"delta":{"content":"alpha"},"finish_reason":null}]}]])
                    send([[{"id":"gen-example","model":"chat-sample","object":"chat.completion.chunk","created":1700000000,"choices":[{"index":0,"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":3,"completion_tokens":2,"total_tokens":5}}]])
                    send("[DONE]")
                }
            }
        }
_EOC_
    $block->set_value("http_config", $http_config);
});

run_tests();

__DATA__

=== TEST 1: set route for an OpenAI-compatible upstream that sends an SSE error
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
                "uri": "/v1/messages",
                "plugins": {
                    "ai-proxy": {
                        "provider": "openai-compatible",
                        "auth": {"header": {"Authorization": "Bearer mock"}},
                        "options": {"model": "chat-sample", "stream": true},
                        "override": {
                            "endpoint": "http://127.0.0.1:7790/v1/chat/completions-sse-error"
                        }
                    }
                }
            }]])
            if code >= 300 then ngx.status = code end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 2: an upstream SSE error after partial output becomes an Anthropic stream error
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local httpc = http.new()
            local ok, err = httpc:connect({
                scheme = "http",
                host = "localhost",
                port = ngx.var.server_port,
            })
            local res = httpc:request({
                method = "POST",
                path = "/v1/messages",
                headers = {
                    ["Content-Type"] = "application/json",
                    ["Connection"] = "close",
                },
                body = [[{"model":"chat-sample","stream":true,"max_tokens":48,"messages":[{"role":"user","content":"hello"}]}]],
            })
            local chunks = {}
            while true do
                local chunk = res.body_reader()
                if not chunk then break end
                table.insert(chunks, chunk)
            end
            local body = table.concat(chunks, "")
            local has_alpha = body:find('"text":"alpha"', 1, true) ~= nil
            local has_error_event = body:find("event: error\n", 1, true) ~= nil
            local has_message = body:find('"message":"test service busy"', 1, true) ~= nil
            local has_end_turn = body:find('"stop_reason":"end_turn"', 1, true) ~= nil
            local has_message_stop = body:find('"type":"message_stop"', 1, true) ~= nil
            if not has_alpha then
                ngx.say("FAIL: partial text was not preserved")
            elseif not has_error_event then
                ngx.say("FAIL: missing Anthropic stream error event")
            elseif not has_message then
                ngx.say("FAIL: upstream error message was not forwarded")
            elseif has_end_turn or has_message_stop then
                ngx.say("FAIL: error was turned into a successful end_turn/message_stop")
            else
                ngx.say("OK: upstream SSE error forwarded as stream error")
            end
        }
    }
--- response_body
OK: upstream SSE error forwarded as stream error



=== TEST 3: set route for an upstream that combines an error with finish_reason error
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
                "uri": "/v1/messages",
                "plugins": {
                    "ai-proxy": {
                        "provider": "openai-compatible",
                        "auth": {"header": {"Authorization": "Bearer mock"}},
                        "options": {"model": "chat-sample", "stream": true},
                        "override": {
                            "endpoint": "http://127.0.0.1:7790/v1/chat/completions-error-finish"
                        }
                    }
                }
            }]])
            if code >= 300 then ngx.status = code end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 4: finish_reason error plus trailing usage and DONE stays an error
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local httpc = http.new()
            local ok, err = httpc:connect({
                scheme = "http",
                host = "localhost",
                port = ngx.var.server_port,
            })
            local res = httpc:request({
                method = "POST",
                path = "/v1/messages",
                headers = {
                    ["Content-Type"] = "application/json",
                    ["Connection"] = "close",
                },
                body = [[{"model":"chat-sample","stream":true,"max_tokens":48,"messages":[{"role":"user","content":"hello"}]}]],
            })
            local chunks = {}
            while true do
                local chunk = res.body_reader()
                if not chunk then break end
                table.insert(chunks, chunk)
            end
            local body = table.concat(chunks, "")
            local has_alpha = body:find('"text":"alpha"', 1, true) ~= nil
            local has_error_event = body:find("event: error\n", 1, true) ~= nil
            local has_message = body:find('"message":"second failure"', 1, true) ~= nil
            local has_end_turn = body:find('"stop_reason":"end_turn"', 1, true) ~= nil
            local has_message_delta = body:find('"type":"message_delta"', 1, true) ~= nil
            local has_message_stop = body:find('"type":"message_stop"', 1, true) ~= nil
            if not has_alpha then
                ngx.say("FAIL: partial text was not preserved")
            elseif not has_error_event then
                ngx.say("FAIL: missing Anthropic stream error event")
            elseif not has_message then
                ngx.say("FAIL: upstream error message was not forwarded")
            elseif has_end_turn or has_message_delta or has_message_stop then
                ngx.say("FAIL: trailing usage/DONE completed the errored stream")
            else
                ngx.say("OK: finish_reason error with trailing usage/DONE stays an error")
            end
        }
    }
--- response_body
OK: finish_reason error with trailing usage/DONE stays an error



=== TEST 5: set route for a normal upstream stream
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
                "uri": "/v1/messages",
                "plugins": {
                    "ai-proxy": {
                        "provider": "openai-compatible",
                        "auth": {"header": {"Authorization": "Bearer mock"}},
                        "options": {"model": "chat-sample", "stream": true},
                        "override": {
                            "endpoint": "http://127.0.0.1:7790/v1/chat/completions-normal"
                        }
                    }
                }
            }]])
            if code >= 300 then ngx.status = code end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 6: a normal stream still completes with end_turn and message_stop
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local httpc = http.new()
            local ok, err = httpc:connect({
                scheme = "http",
                host = "localhost",
                port = ngx.var.server_port,
            })
            local res = httpc:request({
                method = "POST",
                path = "/v1/messages",
                headers = {
                    ["Content-Type"] = "application/json",
                    ["Connection"] = "close",
                },
                body = [[{"model":"chat-sample","stream":true,"max_tokens":48,"messages":[{"role":"user","content":"hello"}]}]],
            })
            local chunks = {}
            while true do
                local chunk = res.body_reader()
                if not chunk then break end
                table.insert(chunks, chunk)
            end
            local body = table.concat(chunks, "")
            local has_alpha = body:find('"text":"alpha"', 1, true) ~= nil
            local has_end_turn = body:find('"stop_reason":"end_turn"', 1, true) ~= nil
            local has_message_stop = body:find('"type":"message_stop"', 1, true) ~= nil
            local has_error_event = body:find("event: error\n", 1, true) ~= nil
            if not has_alpha then
                ngx.say("FAIL: text was not preserved")
            elseif not has_end_turn then
                ngx.say("FAIL: normal stream is missing end_turn")
            elseif not has_message_stop then
                ngx.say("FAIL: normal stream is missing message_stop")
            elseif has_error_event then
                ngx.say("FAIL: normal stream unexpectedly emitted an error event")
            else
                ngx.say("OK: normal stream completed normally")
            end
        }
    }
--- response_body
OK: normal stream completed normally
