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
});

run_tests();

__DATA__

=== TEST 1: sanity
--- config
    location /t {
        content_by_lua_block {
            local configs = {
                {
                    time_window = 60,
                },
                {
                    limit = 30,
                },
                {
                    limit = 30,
                    time_window = 60,
                    rejected_code = 199,
                },
                {
                    limit = 30,
                    time_window = 60,
                    limit_strategy = "invalid",
                },
                {
                    limit = 30,
                    time_window = 60,
                    instances = {
                        {
                            name = "instance1",
                            limit = 30,
                            time_window = 60,
                        },
                        {
                            limit = 30,
                            time_window = 60,
                        }
                    },
                },
                {
                    time_window = 60,
                    instances = {
                        {
                            name = "instance1",
                            limit = 30,
                            time_window = 60,
                        }
                    },
                },
                {
                    limit = 30,
                    instances = {
                        {
                            name = "instance1",
                            limit = 30,
                            time_window = 60,
                        }
                    },
                },
                {
                    instances = {
                        {
                            name = "instance1",
                            limit = 30,
                            time_window = 60,
                        }
                    },
                },
                {
                    limit = 30,
                    time_window = 60,
                    rejected_code = 403,
                    rejected_msg = "rate limit exceeded",
                    limit_strategy = "completion_tokens",
                },
                {
                    limit = 30,
                    time_window = 60,
                    instances = {
                        {
                            name = "instance1",
                            limit = 30,
                            time_window = 60,
                        }
                    },
                }
            }
            local core = require("apisix.core")
            local plugin = require("apisix.plugins.ai-rate-limiting")
            for _, config in ipairs(configs) do
                local ok, err = plugin.check_schema(config)
                if not ok then
                    ngx.say(err)
                else
                    ngx.say("passed")
                end
            end
            ngx.say("done")
        }
    }
--- response_body
property "limit" is required when "time_window" is set
property "time_window" is required when "limit" is set
property "rejected_code" validation failed: expected 199 to be at least 200
property "limit_strategy" validation failed: matches none of the enum values
property "instances" validation failed: failed to validate item 2: property "name" is required
property "limit" is required when "time_window" is set
property "time_window" is required when "limit" is set
passed
passed
passed
done



=== TEST 2: set route 1, default limit_strategy: total_tokens
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/ai",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                }
                            },
                            "options": {
                                "model": "gpt-35-turbo-instruct",
                                "max_tokens": 512,
                                "temperature": 1.0
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {
                            "limit": 30,
                            "time_window": 60
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "canbeanything.com": 1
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



=== TEST 3: reject the 3th request
--- pipelined_requests eval
[
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
]
--- more_headers
Authorization: Bearer token
X-AI-Fixture: openai/chat-model-echo.json
--- error_code eval
[200, 200, 200, 503]



=== TEST 4: set rejected_code to 403, rejected_msg to "rate limit exceeded"
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/ai",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                }
                            },
                            "options": {
                                "model": "gpt-35-turbo-instruct",
                                "max_tokens": 512,
                                "temperature": 1.0
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {
                            "limit": 30,
                            "time_window": 60,
                            "rejected_code": 403,
                            "rejected_msg": "rate limit exceeded"
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "canbeanything.com": 1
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



=== TEST 5: check code and message
--- pipelined_requests eval
[
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
]
--- more_headers
Authorization: Bearer token
X-AI-Fixture: openai/chat-model-echo.json
--- error_code eval
[200, 200, 200, 403]
--- response_body eval
[
    qr/\{ "content": "1 \+ 1 = 2\.", "role": "assistant" \}/,
    qr/\{ "content": "1 \+ 1 = 2\.", "role": "assistant" \}/,
    qr/\{ "content": "1 \+ 1 = 2\.", "role": "assistant" \}/,
    qr/\{"error_msg":"rate limit exceeded"\}/,
]



=== TEST 6: check rate limit headers
--- request
POST /ai
{ "messages": [ { "role": "system", "content": "You are a mathematician" }, { "role": "user", "content": "What is 1+1?"} ] }
--- more_headers
Authorization: Bearer token
X-AI-Fixture: openai/chat-model-echo.json
--- response_headers
X-AI-RateLimit-Limit-ai-proxy-openai: 30
X-AI-RateLimit-Remaining-ai-proxy-openai: 30
X-AI-RateLimit-Reset-ai-proxy-openai: 60



=== TEST 7: check rate limit headers after 4 requests
--- pipelined_requests eval
[
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
]
--- more_headers
Authorization: Bearer token
X-AI-Fixture: openai/chat-model-echo.json
--- error_code eval
[200, 200, 200, 403]
--- response_headers eval
[
    "X-AI-RateLimit-Remaining-ai-proxy-openai: 30",
    "X-AI-RateLimit-Remaining-ai-proxy-openai: 20",
    "X-AI-RateLimit-Remaining-ai-proxy-openai: 10",
    "X-AI-RateLimit-Remaining-ai-proxy-openai: 0",
]



=== TEST 8: set route2 with limit_strategy: completion_tokens
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/2',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/ai2",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                }
                            },
                            "options": {
                                "model": "gpt-35-turbo-instruct",
                                "max_tokens": 512,
                                "temperature": 1.0
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {
                            "limit": 20,
                            "time_window": 45,
                            "limit_strategy": "completion_tokens"
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "canbeanything.com": 1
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



=== TEST 9: reject the 5th request
--- pipelined_requests eval
[
    "POST /ai2\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai2\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai2\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai2\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai2\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
]
--- more_headers
Authorization: Bearer token
X-AI-Fixture: openai/chat-model-echo.json
--- error_code eval
[200, 200, 200, 200, 503]



=== TEST 10: check rate limit headers
--- request
POST /ai2
{ "messages": [ { "role": "system", "content": "You are a mathematician" }, { "role": "user", "content": "What is 1+1?"} ] }
--- more_headers
Authorization: Bearer token
X-AI-Fixture: openai/chat-model-echo.json
--- response_headers
X-AI-RateLimit-Limit-ai-proxy-openai: 20
X-AI-RateLimit-Remaining-ai-proxy-openai: 20
X-AI-RateLimit-Reset-ai-proxy-openai: 45



=== TEST 11: multi-request
--- pipelined_requests eval
[
    "POST /ai2\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai2\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai2\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai2\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai2\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
]
--- more_headers
Authorization: Bearer token
X-AI-Fixture: openai/chat-model-echo.json
--- error_code eval
[200, 200, 200, 200, 503]
--- response_headers eval
[
    "X-AI-RateLimit-Remaining-ai-proxy-openai: 20",
    "X-AI-RateLimit-Remaining-ai-proxy-openai: 15",
    "X-AI-RateLimit-Remaining-ai-proxy-openai: 10",
    "X-AI-RateLimit-Remaining-ai-proxy-openai: 5",
    "X-AI-RateLimit-Remaining-ai-proxy-openai: 0",
]



=== TEST 12: request route 1 and route 2
--- pipelined_requests eval
[
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai2\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai2\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai2\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai2\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai2\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
]
--- more_headers
Authorization: Bearer token
X-AI-Fixture: openai/chat-model-echo.json
--- error_code eval
[200, 200, 200, 200, 200, 200, 200, 403, 503]



=== TEST 13: ai-rate-limiting & ai-proxy-multi, with instance_health_and_rate_limiting strategy
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/ai",
                    "plugins": {
                        "ai-proxy-multi": {
                            "fallback_strategy": "instance_health_and_rate_limiting",
                            "instances": [
                                {
                                    "name": "openai-gpt4",
                                    "provider": "openai",
                                    "weight": 1,
                                    "priority": 1,
                                    "auth": {
                                        "header": {
                                            "Authorization": "Bearer token"
                                        }
                                    },
                                    "options": {
                                        "model": "gpt-4"
                                    },
                                    "override": {
                                        "endpoint": "http://127.0.0.1:1980"
                                    }
                                },
                                {
                                    "name": "openai-gpt3",
                                    "provider": "openai",
                                    "weight": 1,
                                    "priority": 0,
                                    "auth": {"header": {"Authorization": "Bearer token"}},
                                    "options": {"model": "gpt-3"},
                                    "override": {"endpoint": "http://127.0.0.1:1980"}
                                }
                            ],
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {
                            "limit": 10,
                            "time_window": 60
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "canbeanything.com": 1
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



=== TEST 14: fallback strategy should works
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local core = require("apisix.core")
            local code, _, body = t("/ai",
                ngx.HTTP_POST,
                [[{
                    "messages": [
                        { "role": "system", "content": "You are a mathematician" },
                        { "role": "user", "content": "What is 1+1?" }
                    ]
                }]],
                nil,
                {
                    ["Content-Type"] = "application/json",
                    ["X-AI-Fixture"] = "openai/chat-model-echo.json",
                }
            )

            assert(code == 200, "first request should be successful")
            assert(core.string.find(body, "gpt-4"),
                        "first request should be handled by higher priority instance")

            local code, _, body = t("/ai",
                ngx.HTTP_POST,
                [[{
                    "messages": [
                        { "role": "system", "content": "You are a mathematician" },
                        { "role": "user", "content": "What is 1+1?" }
                    ]
                }]],
                nil,
                {
                    ["Content-Type"] = "application/json",
                    ["X-AI-Fixture"] = "openai/chat-model-echo.json",
                }
            )

            assert(code == 200, "second request should be successful")
            assert(core.string.find(body, "gpt-3"),
                        "second request should be handled by lower priority instance")

            local code, body  = t("/ai",
                ngx.HTTP_POST,
                [[{
                    "messages": [
                        { "role": "system", "content": "You are a mathematician" },
                        { "role": "user", "content": "What is 1+1?" }
                    ]
                }]],
                nil,
                {
                    ["Content-Type"] = "application/json",
                    ["X-AI-Fixture"] = "openai/chat-model-echo.json",
                }
            )

            assert(code == 503, "third request should be failed")
            assert(core.string.find(body, "all servers tried"), "all servers tried")

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 15: limiting to only one instance
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/ai",
                    "plugins": {
                        "ai-proxy-multi": {
                            "fallback_strategy": "instance_health_and_rate_limiting",
                            "instances": [
                                {
                                    "name": "openai-gpt4",
                                    "provider": "openai",
                                    "weight": 1,
                                    "priority": 1,
                                    "auth": {"header": {"Authorization": "Bearer token"}},
                                    "options": {"model": "gpt-4"},
                                    "override": {"endpoint": "http://127.0.0.1:1980"}
                                },
                                {
                                    "name": "openai-gpt3",
                                    "provider": "openai",
                                    "weight": 1,
                                    "priority": 0,
                                    "auth": {"header": {"Authorization": "Bearer token"}},
                                    "options": {"model": "gpt-3"},
                                    "override": {"endpoint": "http://127.0.0.1:1980"}
                                }
                            ],
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {
                            "instances": [
                                {
                                    "name": "openai-gpt4",
                                    "limit": 20,
                                    "time_window": 60
                                }
                            ]
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "canbeanything.com": 1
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



=== TEST 16: 10 requests, 8 should be handled by gpt-3, 2 should be handled by gpt-4
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local core = require("apisix.core")

            local instances_count = {}
            for i = 1, 10 do
                local code, _, body = t("/ai",
                    ngx.HTTP_POST,
                    [[{
                        "messages": [
                            { "role": "system", "content": "You are a mathematician" },
                            { "role": "user", "content": "What is 1+1?" }
                        ]
                    }]],
                    nil,
                    {
                        ["Content-Type"] = "application/json",
                        ["X-AI-Fixture"] = "openai/chat-model-echo.json",
                    }
                )
                assert(code == 200, "first request should be successful")
                if core.string.find(body, "gpt-4") then
                    instances_count["gpt-4"] = (instances_count["gpt-4"] or 0) + 1
                else
                    instances_count["gpt-3"] = (instances_count["gpt-3"] or 0) + 1
                end
            end

            ngx.log(ngx.INFO, "instances_count test:", core.json.delay_encode(instances_count))

            assert(instances_count["gpt-4"] <= 2, "gpt-4 should be handled by higher priority instance")
            assert(instances_count["gpt-3"] >= 8, "gpt-3 should be handled by lower priority instance")
            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 17: each instance uses different current limiting
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/ai",
                    "plugins": {
                        "ai-proxy-multi": {
                            "fallback_strategy": "instance_health_and_rate_limiting",
                            "instances": [
                                {
                                    "name": "openai-gpt4",
                                    "provider": "openai",
                                    "weight": 1,
                                    "priority": 1,
                                    "auth": {
                                        "header": {
                                            "Authorization": "Bearer token"
                                        }
                                    },
                                    "options": {
                                        "model": "gpt-4"
                                    },
                                    "override": {
                                        "endpoint": "http://127.0.0.1:1980"
                                    }
                                },
                                {
                                    "name": "openai-gpt3",
                                    "provider": "openai",
                                    "weight": 1,
                                    "priority": 0,
                                    "auth": {"header": {"Authorization": "Bearer token"}},
                                    "options": {"model": "gpt-3"},
                                    "override": {"endpoint": "http://127.0.0.1:1980"}
                                }
                            ],
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {"instances": [{"name": "openai-gpt3","limit": 50,"time_window": 60},{"name": "openai-gpt4","limit": 20,"time_window": 60}]
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "canbeanything.com": 1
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



=== TEST 18: gpt3 allows 5 requests, gpt4 allows 2 requests
--- pipelined_requests eval
[
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
]
--- more_headers
Authorization: Bearer token
X-AI-Fixture: openai/chat-model-echo.json
--- error_code eval
[200, 200, 200, 200, 200, 200, 200, 503, 503]



=== TEST 19: set limit & instances
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/ai",
                    "plugins": {
                        "ai-proxy-multi": {
                            "fallback_strategy": "instance_health_and_rate_limiting",
                            "instances": [
                                {
                                    "name": "openai-gpt4",
                                    "provider": "openai",
                                    "weight": 1,
                                    "priority": 1,
                                    "auth": {
                                        "header": {
                                            "Authorization": "Bearer token"
                                        }
                                    },
                                    "options": {
                                        "model": "gpt-4"
                                    },
                                    "override": {
                                        "endpoint": "http://127.0.0.1:1980"
                                    }
                                },
                                {
                                    "name": "openai-gpt3",
                                    "provider": "openai",
                                    "weight": 1,
                                    "priority": 0,
                                    "auth": {"header": {"Authorization": "Bearer token"}},
                                    "options": {"model": "gpt-3"},
                                    "override": {"endpoint": "http://127.0.0.1:1980"}
                                }
                            ],
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {"limit": 20, "time_window": 60, "instances": [{"name": "openai-gpt3","limit": 50,"time_window": 60}]
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "canbeanything.com": 1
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



=== TEST 20: gpt3 allows 5 requests, gpt4 allows 2 requests
--- pipelined_requests eval
[
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
    "POST /ai\n" . "{ \"messages\": [ { \"role\": \"system\", \"content\": \"You are a mathematician\" }, { \"role\": \"user\", \"content\": \"What is 1+1?\"} ] }",
]
--- more_headers
Authorization: Bearer token
X-AI-Fixture: openai/chat-model-echo.json
--- error_code eval
[200, 200, 200, 200, 200, 200, 200, 503, 503]



=== TEST 21: use variable in count and time_window with default value
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local data = {
                uri = "/ai",
                plugins = {
                    ["ai-proxy-multi"] = {
                        fallback_strategy = "instance_health_and_rate_limiting",
                        instances = {
                            {
                                name = "deepseek",
                                provider = "openai",
                                weight = 1,
                                priority = 1,
                                auth = {
                                    header = {
                                        Authorization = "Bearer token"
                                    }
                                },
                                override = {
                                    endpoint = "http://127.0.0.1:1980"
                                }
                            },
                            {
                                name = "openai",
                                provider = "openai",
                                weight = 1,
                                priority = 0,
                                auth = {
                                    header = {
                                        Authorization = "Bearer token"
                                    }
                                },
                                override = {
                                    endpoint = "http://127.0.0.1:1980"
                                }
                            }
                        },
                        ssl_verify = false
                    },
                    ["ai-rate-limiting"] = {
                        limit = "${http_count ?? 10}",
                        time_window = "${http_time_window ?? 60}",
                        instances = {
                            {
                                name = "openai",
                                limit = "${http_openai_count ?? 20}",
                                time_window = "${http_time_window ?? 60}"
                            }
                        }
                    }
                },
                upstream = {
                    type = "roundrobin",
                    nodes = {
                        ["canbeanything.com"] = 1
                    }
                }
            }

            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 core.json.encode(data)
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 22: request with default variable values
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")

            local test_cases = {
                { code = 200 },
                { code = 200 },
                { code = 200 },
                { code = 503 },
            }

            local httpc = http.new()
            for i, case in ipairs(test_cases) do
                local res = httpc:request_uri(
                    "http://127.0.0.1:" .. ngx.var.server_port .. "/ai",
                    {
                        method = "POST",
                        body = [[{
                            "messages": [
                                { "role": "system", "content": "You are a mathematician" },
                                { "role": "user", "content": "What is 1+1?" }
                            ]
                        }]],
                        headers = {
                            ["Content-Type"] = "application/json",
                            ["X-AI-Fixture"] = "openai/chat-model-echo.json",
                        }
                    }
                )
                if res.status ~= case.code then
                    ngx.say( i  .. "th request should return " .. case.code .. ", but got " .. res.status)
                    return
                end
            end

            ngx.say("passed")
        }
    }
--- request
GET /t
--- timeout: 10
--- response_body
passed
--- grep_error_log eval
qr/picked instance: [^,]+/
--- grep_error_log_out
picked instance: deepseek
picked instance: openai
picked instance: openai
picked instance: nil



=== TEST 23: request with custom count/time_window headers
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")

            local test_cases = {
                { count = 20, openai_count = 30, time_window = 2, code = 200 },
                { count = 20, openai_count = 30, time_window = 2, code = 200 },
                { count = 20, openai_count = 30, time_window = 2, code = 200 },
                { count = 20, openai_count = 30, time_window = 2, code = 200 },
                { count = 20, openai_count = 30, time_window = 2, code = 200 },
                { count = 20, openai_count = 30, time_window = 2, code = 503 },
            }

            local run_tests = function()
                local httpc = http.new()
                for i, case in ipairs(test_cases) do
                    local res = httpc:request_uri(
                        "http://127.0.0.1:" .. ngx.var.server_port .. "/ai",
                        {
                            method = "POST",
                            body = [[{
                                "messages": [
                                    { "role": "system", "content": "You are a mathematician" },
                                    { "role": "user", "content": "What is 1+1?" }
                                ]
                            }]],
                            headers = {
                                ["Content-Type"] = "application/json",
                                ["X-AI-Fixture"] = "openai/chat-model-echo.json",
                                ["count"] = tostring(case.count),
                                ["time-window"] = tostring(case.time_window),
                                ["openai-count"] = tostring(case.openai_count),
                            }
                        }
                    )
                    if res.status ~= case.code then
                        ngx.say( i  .. "th request should return " .. case.code .. ", but got " .. res.status)
                        ngx.exit(500)
                    end
                end
            end

            run_tests()
            ngx.sleep(2)
            run_tests()

            ngx.say("passed")
        }
    }
--- request
GET /t
--- timeout: 10
--- response_body
passed
--- grep_error_log eval
qr/picked instance: [^,]+/
--- grep_error_log_out
picked instance: deepseek
picked instance: deepseek
picked instance: openai
picked instance: openai
picked instance: openai
picked instance: nil
picked instance: deepseek
picked instance: deepseek
picked instance: openai
picked instance: openai
picked instance: openai
picked instance: nil



=== TEST 24: configure instances and rules at the same time
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/ai",
                    "plugins": {
                        "ai-rate-limiting": {
                            "limit": "${http_count ?? 10}",
                            "time_window": "${http_time_window ?? 60}",
                            "instances": [
                                {
                                    "name": "openai",
                                    "limit": "${http_openai_count ?? 20}",
                                    "time_window": "${http_time_window ?? 60}"
                                }
                            ],
                            "rules": [
                                {
                                    "count": 1,
                                    "time_window": 10,
                                    "key": "${http_company}"
                                }
                            ]
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "canbeanything.com": 1
                        }
                    }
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
{"error_msg":"failed to check the configuration of plugin ai-rate-limiting err: value should match only one schema, but matches both schemas 1 and 2"}



=== TEST 25: setup route with rules
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/ai",
                    "plugins": {
                        "ai-proxy-multi": {
                            "instances": [
                                {
                                    "name": "deepseek",
                                    "provider": "openai",
                                    "weight": 1,
                                    "auth": {
                                        "header": {
                                            "Authorization": "Bearer token"
                                        }
                                    },
                                    "override": {
                                        "endpoint": "http://127.0.0.1:1980"
                                    }
                                }
                            ],
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {
                            "rejected_code": 429,
                            "rules": [
                                {
                                    "count": 20,
                                    "time_window": 10,
                                    "key": "${http_user}"
                                },
                                {
                                    "count": "${http_count ?? 30}",
                                    "time_window": "${http_window ?? 10}",
                                    "key": "${http_project}"
                                }
                            ]
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "canbeanything.com": 1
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



=== TEST 26: request to confirm rules work
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")

            local run_tests = function(name, test_cases)
                local httpc = http.new()
                for i, case in ipairs(test_cases) do
                    case.headers["Content-Type"] = "application/json"
                    case.headers["X-AI-Fixture"] = "openai/chat-model-echo.json"
                    local res = httpc:request_uri(
                        "http://127.0.0.1:" .. ngx.var.server_port .. "/ai",
                        {
                            method = "POST",
                            body = [[{
                                "messages": [
                                    { "role": "system", "content": "You are a mathematician" },
                                    { "role": "user", "content": "What is 1+1?" }
                                ]
                            }]],
                            headers = case.headers
                        }
                    )
                    if res.status ~= case.code then
                        ngx.say(name .. ": " .. i  .. "th request should return " .. case.code .. ", but got " .. res.status)
                        ngx.exit(500)
                    end
                    -- Add delay to ensure rate limit counters are updated properly
                    ngx.sleep(0.01)
                end
            end

            -- for user rule
            run_tests("user_rule", {
                { headers = { ["user"] = "jack" }, code = 200 },
                { headers = { ["user"] = "jack" }, code = 200 },
                { headers = { ["user"] = "jack" }, code = 429 },
                { headers = { ["user"] = "rose" }, code = 200 },
                { headers = { ["user"] = "rose" }, code = 200 },
                { headers = { ["user"] = "rose" }, code = 429 },
            })

            -- for project rule with default variable value
            run_tests("project_rule_default_value", {
                { headers = { ["project"] = "apisix" }, code = 200 },
                { headers = { ["project"] = "apisix" }, code = 200 },
                { headers = { ["project"] = "apisix" }, code = 200 },
                { headers = { ["project"] = "apisix" }, code = 429 },
            })

            -- for project rule with custom variable value
            run_tests("project_rule_custom_variables", {
                { headers = { ["project"] = "linux", ["count"] = "20", ["window"] = "2" }, code = 200 },
                { headers = { ["project"] = "linux", ["count"] = "20", ["window"] = "2" }, code = 200 },
                { headers = { ["project"] = "linux", ["count"] = "20", ["window"] = "2" }, code = 429 },
            })
            ngx.sleep(2.1)
            run_tests("project_rule_custom_variables2", {
                { headers = { ["project"] = "linux", ["count"] = "20", ["window"] = "2" }, code = 200 },
                { headers = { ["project"] = "linux", ["count"] = "20", ["window"] = "2" }, code = 200 },
                { headers = { ["project"] = "linux", ["count"] = "20", ["window"] = "2" }, code = 429 },
            })

            -- no rule hit
            run_tests("no_rules", {
                { headers = {}, code = 500 },
            })

            ngx.say("passed")
        }
    }
--- request
GET /t
--- timeout: 10
--- response_body
passed
--- error_log
failed to get rate limit rules



=== TEST 27: setup route with rules without header prefix
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/ai",
                    "plugins": {
                        "ai-proxy-multi": {
                            "instances": [
                                {
                                    "name": "deepseek",
                                    "provider": "openai",
                                    "weight": 1,
                                    "auth": {
                                        "header": {
                                            "Authorization": "Bearer token"
                                        }
                                    },
                                    "override": {
                                        "endpoint": "http://127.0.0.1:1980"
                                    }
                                }
                            ],
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {
                            "rejected_code": 429,
                            "rules": [
                                {
                                    "count": 20,
                                    "time_window": 10,
                                    "key": "${http_user}"
                                },
                                {
                                    "count": "${http_count ?? 30}",
                                    "time_window": "${http_window ?? 10}",
                                    "key": "${http_project}"
                                }
                            ]
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "canbeanything.com": 1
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



=== TEST 28: request to confirm headers with rule index are sent - target user
--- request
POST /ai
{"messages":[{"role":"system","content":"Youareamathematician"},{"role":"user","content":"Whatis1+1?"}]}
--- more_headers
user: jack
X-AI-Fixture: openai/chat-model-echo.json
--- response_headers
X-AI-1-RateLimit-Limit: 20
X-AI-1-RateLimit-Remaining: 20
X-AI-1-RateLimit-Reset: 10



=== TEST 29: request to confirm headers with rule index are sent - target project
--- request
POST /ai
{"messages":[{"role":"system","content":"Youareamathematician"},{"role":"user","content":"Whatis1+1?"}]}
--- more_headers
project: apisix
X-AI-Fixture: openai/chat-model-echo.json
--- response_headers
X-AI-2-RateLimit-Limit: 30
X-AI-2-RateLimit-Remaining: 30
X-AI-2-RateLimit-Reset: 10



=== TEST 30: setup route with rules with header prefix
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/ai",
                    "plugins": {
                        "ai-proxy-multi": {
                            "instances": [
                                {
                                    "name": "deepseek",
                                    "provider": "openai",
                                    "weight": 1,
                                    "auth": {
                                        "header": {
                                            "Authorization": "Bearer token"
                                        }
                                    },
                                    "override": {
                                        "endpoint": "http://127.0.0.1:1980"
                                    }
                                }
                            ],
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {
                            "rejected_code": 429,
                            "rules": [
                                {
                                    "count": 20,
                                    "time_window": 10,
                                    "key": "${http_user}",
                                    "header_prefix": "user"
                                },
                                {
                                    "count": "${http_count ?? 30}",
                                    "time_window": "${http_window ?? 10}",
                                    "key": "${http_project}",
                                    "header_prefix": "project"
                                }
                            ]
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "canbeanything.com": 1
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



=== TEST 31: request to confirm headers with rule header prefix are sent - target user
--- request
POST /ai
{"messages":[{"role":"system","content":"Youareamathematician"},{"role":"user","content":"Whatis1+1?"}]}
--- more_headers
user: jack
X-AI-Fixture: openai/chat-model-echo.json
--- response_headers
X-AI-User-RateLimit-Limit: 20
X-AI-User-RateLimit-Remaining: 20
X-AI-User-RateLimit-Reset: 10



=== TEST 32: request to confirm headers with rule header prefix are sent - target project
--- request
POST /ai
{"messages":[{"role":"system","content":"Youareamathematician"},{"role":"user","content":"Whatis1+1?"}]}
--- more_headers
project: apisix
X-AI-Fixture: openai/chat-model-echo.json
--- response_headers
X-AI-Project-RateLimit-Limit: 30
X-AI-Project-RateLimit-Remaining: 30
X-AI-Project-RateLimit-Reset: 10



=== TEST 33: setup route with instance name containing dots
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/ai",
                    "plugins": {
                        "ai-proxy-multi": {
                            "fallback_strategy": "instance_health_and_rate_limiting",
                            "instances": [
                                {
                                    "name": "Qwen3.5-397B-10.249.238.157",
                                    "provider": "openai",
                                    "weight": 1,
                                    "priority": 1,
                                    "auth": {"header": {"Authorization": "Bearer token"}},
                                    "options": {"model": "gpt-4"},
                                    "override": {"endpoint": "http://127.0.0.1:1980"}
                                }
                            ],
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {
                            "instances": [
                                {
                                    "name": "Qwen3.5-397B-10.249.238.157",
                                    "limit": 100,
                                    "time_window": 60
                                }
                            ]
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "canbeanything.com": 1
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



=== TEST 34: instance name with dots should not trigger ctx.var resolution
--- request
POST /ai
{"messages":[{"role":"system","content":"You are a mathematician"},{"role":"user","content":"What is 1+1?"}]}
--- more_headers
Authorization: Bearer token
X-AI-Fixture: openai/chat-model-echo.json
--- error_code: 200
--- no_error_log
[error]



=== TEST 35: schema check, redis policy requires redis_host
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.ai-rate-limiting")
            local ok, err = plugin.check_schema({
                limit = 30,
                time_window = 60,
                policy = "redis",
            })
            if not ok then
                ngx.say(err)
            else
                ngx.say("passed")
            end
        }
    }
--- response_body
then clause did not match



=== TEST 36: flush redis and set route with redis policy
--- config
    location /t {
        content_by_lua_block {
            local redis = require("resty.redis")
            local red = redis:new()
            red:set_timeout(1000)
            local ok, err = red:connect("127.0.0.1", 6379)
            if not ok then
                ngx.say("failed to connect: ", err)
                return
            end
            red:flushall()

            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/ai",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                }
                            },
                            "options": {
                                "model": "gpt-35-turbo-instruct",
                                "max_tokens": 512,
                                "temperature": 1.0
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {
                            "limit": 30,
                            "time_window": 60,
                            "policy": "redis",
                            "redis_host": "127.0.0.1",
                            "redis_port": 6379,
                            "redis_database": 1
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "canbeanything.com": 1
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



=== TEST 37: redis policy shares counter and rejects the 4th request
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local test_redis = require("lib.test_redis")
            local COUNTERS = "plugin-ai-rate-limiting:*"
            local OPTS = {database = 1}

            local httpc = http.new()
            local codes = {}
            for i = 1, 4 do
                local before, before_err = test_redis.sum_counters(COUNTERS, OPTS)
                assert(before, before_err)
                local res = assert(httpc:request_uri(
                    "http://127.0.0.1:" .. ngx.var.server_port .. "/ai",
                    {
                        method = "POST",
                        body = [[{
                            "messages": [
                                { "role": "system", "content": "You are a mathematician" },
                                { "role": "user", "content": "What is 1+1?" }
                            ]
                        }]],
                        headers = {
                            ["Content-Type"] = "application/json",
                            ["Authorization"] = "Bearer token",
                            ["X-AI-Fixture"] = "openai/chat-model-echo.json",
                        }
                    }
                ))
                codes[i] = res.status
                -- only a request that reached the LLM has usage to commit
                if res.status == 200 and i < 4 then
                    assert(test_redis.wait_counters_above(COUNTERS, before, OPTS))
                end
            end
            ngx.say(table.concat(codes, ", "))
        }
    }
--- timeout: 10
--- response_body
200, 200, 200, 503



=== TEST 38: counter is stored in redis, not local memory
--- config
    location /t {
        content_by_lua_block {
            local redis = require("resty.redis")
            local red = redis:new()
            red:set_timeout(1000)
            local ok, err = red:connect("127.0.0.1", 6379)
            if not ok then
                ngx.say("failed to connect: ", err)
                return
            end
            red:select(1)
            local keys, err = red:keys("*ai-rate-limiting*")
            if not keys then
                ngx.say("failed to get keys: ", err)
                return
            end
            ngx.say(#keys > 0 and "counter in redis" or "no counter")
        }
    }
--- response_body
counter in redis



=== TEST 39: schema check, redis-sentinel accepts redis master auth
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.ai-rate-limiting")
            local ok, err = plugin.check_schema({
                limit = 30,
                time_window = 60,
                policy = "redis-sentinel",
                redis_sentinels = {
                    { host = "127.0.0.1", port = 26379 },
                },
                redis_master_name = "mymaster",
                redis_username = "alice",
                redis_password = "somepassword",
                sentinel_username = "bob",
                sentinel_password = "sentinelpass",
            })
            ngx.say(ok and "passed" or err)
        }
    }
--- response_body
passed



=== TEST 40: redis_password is encrypted at rest
--- yaml_config
apisix:
    data_encryption:
        enable_encrypt_fields: true
        keyring:
            - edd1c9f0985e76a2
--- config
    location /t {
        content_by_lua_block {
            local json = require("toolkit.json")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/ai",
                    "plugins": {
                        "ai-rate-limiting": {
                            "limit": 30,
                            "time_window": 60,
                            "policy": "redis",
                            "redis_host": "127.0.0.1",
                            "redis_port": 6379,
                            "redis_password": "somepassword"
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "canbeanything.com": 1
                        }
                    }
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.1)

            -- admin api returns the decrypted password
            local code, _, res = t('/apisix/admin/routes/1', ngx.HTTP_GET)
            res = json.decode(res)
            ngx.say(res.value.plugins["ai-rate-limiting"].redis_password)

            -- etcd stores the encrypted password
            local etcd = require("apisix.core.etcd")
            local res = assert(etcd.get('/routes/1'))
            local stored = res.body.node.value.plugins["ai-rate-limiting"].redis_password
            ngx.say(stored ~= "somepassword" and "encrypted" or "plaintext")
        }
    }
--- response_body
somepassword
encrypted



=== TEST 41: set route for checking the reset time after a request that consumed nothing
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/ai",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer token"
                                }
                            },
                            "options": {
                                "model": "gpt-35-turbo-instruct"
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {
                            "limit": 100,
                            "time_window": 3
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "canbeanything.com": 1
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



=== TEST 42: the window end stays put when a request charges no tokens
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/ai"
            local function send(fixture, status)
                local httpc = http.new()
                return httpc:request_uri(uri, {
                    method = "POST",
                    body = [[{"messages": [{"role": "user", "content": "hi"}]}]],
                    headers = {
                        ["Content-Type"] = "application/json",
                        ["Authorization"] = "Bearer token",
                        ["X-AI-Fixture"] = fixture,
                        ["X-AI-Fixture-Status"] = status,
                    },
                })
            end

            -- the upstream fails, so this request starts the window without
            -- charging any token
            local res, err = send("openai/chat-error.json", "500")
            if not res then
                ngx.say("request failed: ", err)
                return
            end

            ngx.sleep(1.5)
            res, err = send("openai/chat-model-echo.json", "200")
            if not res then
                ngx.say("request failed: ", err)
                return
            end
            local reset = tonumber(res.headers["X-AI-RateLimit-Reset-ai-proxy-openai"])
            if not reset or reset > 2 then
                ngx.say("unexpected reset: ", res.headers["X-AI-RateLimit-Reset-ai-proxy-openai"])
                return
            end
            ngx.say("passed")
        }
    }
--- response_body
passed
--- error_log
failed to get token usage for llm service



=== TEST 43: set route with total_tokens strategy on native Anthropic
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/anthropic/v1/messages",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "anthropic",
                            "auth": {
                                "header": {
                                    "x-api-key": "test-key",
                                    "anthropic-version": "2023-06-01"
                                }
                            },
                            "options": {
                                "model": "claude-sonnet-4-20250514"
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {
                            "limit": 300,
                            "time_window": 60,
                            "limit_strategy": "total_tokens"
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



=== TEST 44: Anthropic total_tokens includes cache tokens - 50 + 200 + 100 + 30 = 380 exceeds limit=300, second rejected
--- more_headers
X-AI-Fixture: anthropic/messages-with-cache.json
--- pipelined_requests eval
[
    "POST /anthropic/v1/messages\n" . '{"model":"claude-sonnet-4-20250514","max_tokens":1024,"messages":[{"role":"user","content":"Hello"}]}',
    "POST /anthropic/v1/messages\n" . '{"model":"claude-sonnet-4-20250514","max_tokens":1024,"messages":[{"role":"user","content":"Hello"}]}',
]
--- error_code eval
[200, 503]
--- no_error_log
[error]



=== TEST 45: set route for OpenAI Responses API with total_tokens limit
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/openai/v1/responses",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer test-key"
                                }
                            },
                            "options": {
                                "model": "gpt-4o-mini"
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {
                            "limit": 200,
                            "time_window": 60,
                            "limit_strategy": "total_tokens"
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



=== TEST 46: usage on response.incomplete is counted - 201 exceeds limit=200, second rejected
--- more_headers
X-AI-Fixture: openai/responses-streaming-incomplete.sse
--- pipelined_requests eval
[
    "POST /openai/v1/responses\n" . '{"model":"gpt-4o-mini","stream":true,"max_output_tokens":1,"input":"Hello"}',
    "POST /openai/v1/responses\n" . '{"model":"gpt-4o-mini","stream":true,"max_output_tokens":1,"input":"Hello"}',
]
--- error_code eval
[200, 503]
--- no_error_log
[error]



=== TEST 47: set route for OpenAI Responses API with total_tokens limit (reset counter)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "uri": "/openai/v1/responses",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {
                                "header": {
                                    "Authorization": "Bearer test-key"
                                }
                            },
                            "options": {
                                "model": "gpt-4o-mini"
                            },
                            "override": {
                                "endpoint": "http://127.0.0.1:1980"
                            },
                            "ssl_verify": false
                        },
                        "ai-rate-limiting": {
                            "limit": 200,
                            "time_window": 30,
                            "limit_strategy": "total_tokens"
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



=== TEST 48: usage on response.failed is counted - 201 exceeds limit=200, second rejected
--- more_headers
X-AI-Fixture: openai/responses-streaming-failed.sse
--- pipelined_requests eval
[
    "POST /openai/v1/responses\n" . '{"model":"gpt-4o-mini","stream":true,"input":"Hello"}',
    "POST /openai/v1/responses\n" . '{"model":"gpt-4o-mini","stream":true,"input":"Hello"}',
]
--- error_code eval
[200, 503]
--- no_error_log
[error]
