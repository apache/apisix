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
no_shuffle();
no_root_location();


add_block_preprocessor(sub {
    my ($block) = @_;

    if (!defined $block->request) {
        $block->set_value("request", "GET /t");
    }

    my $user_yaml_config = <<_EOC_;
plugins:
  - ai-proxy-multi
_EOC_
    $block->set_value("extra_yaml_config", $user_yaml_config);

    my $http_config = $block->http_config // <<_EOC_;
        server {
            server_name claude_mock;
            default_type 'application/json';
            listen 127.0.0.1:16741;
            location = /status {
                content_by_lua_block {
                    ngx.say("ok")
                }
            }
            location / {
                content_by_lua_block {
                    local json = require("cjson.safe")
                    ngx.req.read_body()
                    local data = json.decode(ngx.req.get_body_data() or "")
                    ngx.status = 200
                    ngx.print("claude|model=", tostring(data and data.model),
                              "|has_models=", tostring(data and data.models ~= nil))
                }
            }
        }
        server {
            server_name openai_mock;
            default_type 'application/json';
            listen 127.0.0.1:16742;
            location = /status {
                content_by_lua_block {
                    ngx.say("ok")
                }
            }
            location / {
                content_by_lua_block {
                    local json = require("cjson.safe")
                    ngx.req.read_body()
                    local data = json.decode(ngx.req.get_body_data() or "")
                    ngx.status = 200
                    ngx.print("openai|model=", tostring(data and data.model),
                              "|has_models=", tostring(data and data.models ~= nil))
                }
            }
        }
        server {
            server_name deepseek_mock;
            default_type 'application/json';
            listen 127.0.0.1:16743;
            location = /status {
                content_by_lua_block {
                    ngx.say("ok")
                }
            }
            location / {
                content_by_lua_block {
                    local json = require("cjson.safe")
                    ngx.req.read_body()
                    local data = json.decode(ngx.req.get_body_data() or "")
                    ngx.status = 200
                    ngx.print("deepseek|model=", tostring(data and data.model),
                              "|has_models=", tostring(data and data.models ~= nil))
                }
            }
        }
        server {
            server_name compat_mock;
            default_type 'application/json';
            listen 127.0.0.1:16744;
            location = /status {
                content_by_lua_block {
                    ngx.say("ok")
                }
            }
            location / {
                content_by_lua_block {
                    local json = require("cjson.safe")
                    ngx.req.read_body()
                    local data = json.decode(ngx.req.get_body_data() or "")
                    ngx.status = 200
                    ngx.print("compat|model=", tostring(data and data.model),
                              "|has_models=", tostring(data and data.models ~= nil))
                }
            }
        }
        server {
            server_name err_500_mock;
            default_type 'application/json';
            listen 127.0.0.1:16745;
            location / {
                content_by_lua_block {
                    ngx.status = 500
                    ngx.say([[{ "error": {"message":"upstream 500"}}]])
                }
            }
        }
        server {
            server_name err_429_mock;
            default_type 'application/json';
            listen 127.0.0.1:16746;
            location / {
                content_by_lua_block {
                    ngx.status = 429
                    ngx.say([[{ "error": {"message":"rate limit exceeded"}}]])
                }
            }
        }
_EOC_

    $block->set_value("http_config", $http_config);
});

run_tests();

__DATA__

=== TEST 1: configure route for fallback retry and server priority preservation
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
                "uri": "/anything",
                "plugins": {
                    "ai-proxy-multi": {
                        "allow_client_model_preference": true,
                        "fallback_strategy": ["http_429", "http_5xx"],
                        "instances": [
                            {"name":"low-prio","provider":"deepseek","priority":3,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"deepseek-chat"},"override":{"endpoint":"http://127.0.0.1:16743/v1/chat/completions"}},
                            {"name":"err-500","provider":"openai","priority":1,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"model-500"},"override":{"endpoint":"http://127.0.0.1:16745/v1/chat/completions"}},
                            {"name":"err-429","provider":"openai-compatible","priority":2,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"model-429"},"override":{"endpoint":"http://127.0.0.1:16746/v1/chat/completions"}},
                            {"name":"high-prio","provider":"anthropic","priority":8,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"claude-sonnet-4"},"override":{"endpoint":"http://127.0.0.1:16741/v1/chat/completions"}}
                        ],
                        "ssl_verify": false
                    }
                }
            }]])
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 2: primary model with duplicate models retries A -> B -> C and unmatched alias falls through
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local payloads = {
                '{"model":"model-500","models":["model-429","model-500","model-429","deepseek-chat"],"messages":[{"role":"user","content":"hi"}]}',
                '{"model":"unmatched-alias","models":["model-500","deepseek-chat"],"messages":[{"role":"user","content":"hi"}]}',
            }
            for i, p in ipairs(payloads) do
                local code, _, body = t('/anything', ngx.HTTP_POST, p, nil,
                                        { ["Content-Type"] = "application/json" })
                ngx.say(i, ": ", code, " ", body)
            end
        }
    }
--- response_body
1: 200 deepseek|model=deepseek-chat|has_models=false
2: 200 deepseek|model=deepseek-chat|has_models=false
--- error_log
ai instance err-500 returned status 500, falling back to err-429
ai instance err-429 returned status 429, falling back to low-prio



=== TEST 3: unmatched fallback preserves server priority rather than raw array order
--- request
POST /anything
{"models":["model-500","model-429"],"messages":[{"role":"user","content":"hi"}]}
--- response_body chomp
claude|model=claude-sonnet-4|has_models=false



=== TEST 4: active health check skips unhealthy preferred instance
--- config
    location /t {
        content_by_lua_block {
            local test_admin = require("lib.test_admin")
            local t = test_admin.test
            local json = require("cjson.safe")

            local checks = {
                active = {
                    type = "http",
                    timeout = 1,
                    http_path = "/status",
                    healthy = { interval = 30, successes = 1 },
                    unhealthy = {
                        interval = 30,
                        http_failures = 2,
                        tcp_failures = 2,
                        timeouts = 2,
                    },
                },
            }

            local route = {
                uri = "/ai-hc",
                plugins = {
                    ["ai-proxy-multi"] = {
                        allow_client_model_preference = true,
                        fallback_strategy = "instance_health_and_rate_limiting",
                        instances = {
                            { name = "dead-claude", provider = "anthropic", priority = 10, weight = 1,
                              auth = { header = { Authorization = "Bearer token" } },
                              options = { model = "claude-sonnet-4" },
                              override = { endpoint = "http://127.0.0.1:16749/v1/chat/completions" },
                              checks = checks },
                            { name = "healthy-openai", provider = "openai", priority = 1, weight = 1,
                              auth = { header = { Authorization = "Bearer token" } },
                              options = { model = "gpt-4o" },
                              override = { endpoint = "http://127.0.0.1:16742/v1/chat/completions" },
                              checks = checks },
                        },
                        ssl_verify = false,
                    },
                },
            }

            local code, body = t('/apisix/admin/routes/2', ngx.HTTP_PUT, json.encode(route))
            assert(code < 300, body)
            test_admin.wait_config_sync("/routes")

            local healthcheck = require("resty.healthcheck")
            local targets = {
                {0, 16749, false},
                {1, 16742, true},
            }
            for _, target in ipairs(targets) do
                local shadow = healthcheck.new({
                    name = "upstream#/apisix/routes/2#plugins['ai-proxy-multi'].instances["
                           .. target[1] .. "]",
                    shm_name = "upstream-healthcheck",
                    events_module = "resty.events",
                    checks = checks,
                })
                assert(shadow:add_target("127.0.0.1", target[2], nil, target[3]))
                shadow:stop()
            end

            local payload = json.encode({
                models = { "claude-sonnet-4", "gpt-4o" },
                messages = { { role = "user", content = "hi" } },
            })

            -- First call triggers checker creation in this worker
            t("/ai-hc", ngx.HTTP_POST, payload, nil, { ["Content-Type"] = "application/json" })
            ngx.sleep(2)

            local rcode, _, rbody = t("/ai-hc", ngx.HTTP_POST, payload, nil,
                                      { ["Content-Type"] = "application/json" })
            ngx.say(rcode, " ", rbody)
        }
    }
--- timeout: 10
--- response_body
200 openai|model=gpt-4o|has_models=false



=== TEST 5: chash balancer respects client preference over hash selection
--- config
    location /t {
        content_by_lua_block {
            local test_admin = require("lib.test_admin")
            local t = test_admin.test
            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
                "uri": "/anything",
                "plugins": {
                    "ai-proxy-multi": {
                        "allow_client_model_preference": true,
                        "balancer": {"algorithm": "chash", "hash_on": "header", "key": "X-User"},
                        "instances": [
                            {"name":"claude-inst","provider":"anthropic","priority":1,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"claude-sonnet-4"},"override":{"endpoint":"http://127.0.0.1:16741/v1/chat/completions"}},
                            {"name":"openai-inst","provider":"openai","priority":1,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16742/v1/chat/completions"}},
                            {"name":"deepseek-inst","provider":"deepseek","priority":1,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"deepseek-chat"},"override":{"endpoint":"http://127.0.0.1:16743/v1/chat/completions"}}
                        ],
                        "ssl_verify": false
                    }
                }
            }]])
            assert(code < 300, body)
            test_admin.wait_config_sync("/routes")

            local payload = '{"models":["deepseek-chat"],"messages":[{"role":"user","content":"hi"}]}'
            for _, user in ipairs({ "user-a", "user-b", "user-c", "user-d" }) do
                local rcode, _, rbody = t('/anything', ngx.HTTP_POST, payload, nil, {
                    ["Content-Type"] = "application/json",
                    ["X-User"] = user,
                })
                ngx.say(user, ": ", rcode, " ", rbody)
            end
        }
    }
--- response_body
user-a: 200 deepseek|model=deepseek-chat|has_models=false
user-b: 200 deepseek|model=deepseek-chat|has_models=false
user-c: 200 deepseek|model=deepseek-chat|has_models=false
user-d: 200 deepseek|model=deepseek-chat|has_models=false



=== TEST 6: same-entry multi-instance shares tier and balances by weight
--- config
    location /t {
        content_by_lua_block {
            local test_admin = require("lib.test_admin")
            local t = test_admin.test
            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
                "uri": "/anything",
                "plugins": {
                    "ai-proxy-multi": {
                        "allow_client_model_preference": true,
                        "instances": [
                            {"name":"claude-inst","provider":"anthropic","priority":10,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"claude-sonnet-4"},"override":{"endpoint":"http://127.0.0.1:16741/v1/chat/completions"}},
                            {"name":"gpt4o-primary","provider":"openai","priority":5,"weight":3,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16742/v1/chat/completions"}},
                            {"name":"gpt4o-secondary","provider":"openai-compatible","priority":5,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16744/v1/chat/completions"}}
                        ],
                        "ssl_verify": false
                    }
                }
            }]])
            assert(code < 300, body)
            test_admin.wait_config_sync("/routes")

            local payload = '{"models":["gpt-4o"],"messages":[{"role":"user","content":"hi"}]}'
            local counts = { openai = 0, compat = 0 }
            for _ = 1, 4 do
                local rcode, _, rbody = t('/anything', ngx.HTTP_POST, payload, nil, {
                    ["Content-Type"] = "application/json",
                })
                assert(rcode == 200, "unexpected status: " .. rcode)
                local tag = rbody:match("^([^|]+)")
                counts[tag] = (counts[tag] or 0) + 1
            end
            ngx.say("openai=", counts.openai, " compat=", counts.compat)
        }
    }
--- response_body
openai=3 compat=1



=== TEST 7: intra-group priority falls back to backup instance of same model before next client choice
--- config
    location /t {
        content_by_lua_block {
            local test_admin = require("lib.test_admin")
            local t = test_admin.test
            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
                "uri": "/anything",
                "plugins": {
                    "ai-proxy-multi": {
                        "allow_client_model_preference": true,
                        "fallback_strategy": ["http_5xx"],
                        "instances": [
                            {"name":"gpt4o-backup","provider":"openai-compatible","priority":2,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16744/v1/chat/completions"}},
                            {"name":"gpt4o-primary-err","provider":"openai","priority":8,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16745/v1/chat/completions"}},
                            {"name":"deepseek-second","provider":"deepseek","priority":10,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"deepseek-chat"},"override":{"endpoint":"http://127.0.0.1:16743/v1/chat/completions"}}
                        ],
                        "ssl_verify": false
                    }
                }
            }]])
            assert(code < 300, body)
            test_admin.wait_config_sync("/routes")

            local rcode, _, rbody = t('/anything', ngx.HTTP_POST,
                '{"models":["gpt-4o","deepseek-chat"],"messages":[{"role":"user","content":"hi"}]}',
                nil, { ["Content-Type"] = "application/json" })
            ngx.say(rcode, " ", rbody)
        }
    }
--- response_body
200 compat|model=gpt-4o|has_models=false



=== TEST 8: chash skips promoted and leftover zero-weight tiers
--- config
    location /t {
        content_by_lua_block {
            local test_admin = require("lib.test_admin")
            local t = test_admin.test
            -- Case 1: client prefers only zero-weight model -> skip empty tier, pick positive-weight instance
            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
                "uri": "/anything",
                "plugins": {
                    "ai-proxy-multi": {
                        "allow_client_model_preference": true,
                        "balancer": {"algorithm": "chash", "hash_on": "header", "key": "X-User"},
                        "instances": [
                            {"name":"zero-inst","provider":"anthropic","priority":0,"weight":0,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"model-zero"},"override":{"endpoint":"http://127.0.0.1:16741/v1/chat/completions"}},
                            {"name":"pos-inst","provider":"openai","priority":0,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"model-pos"},"override":{"endpoint":"http://127.0.0.1:16742/v1/chat/completions"}}
                        ],
                        "ssl_verify": false
                    }
                }
            }]])
            assert(code < 300, body)
            test_admin.wait_config_sync("/routes")
            local c1, _, b1 = t('/anything', ngx.HTTP_POST,
                '{"models":["model-zero"],"messages":[{"role":"user","content":"hi"}]}',
                nil, { ["Content-Type"] = "application/json", ["X-User"] = "u1" })
            ngx.say("promoted_zero: ", c1, " ", b1)

            -- Case 2: positive-weight instance promoted and fails 500 -> leftover zero-weight tier is skipped
            code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
                "uri": "/anything",
                "plugins": {
                    "ai-proxy-multi": {
                        "allow_client_model_preference": true,
                        "fallback_strategy": ["http_5xx"],
                        "balancer": {"algorithm": "chash", "hash_on": "header", "key": "X-User"},
                        "instances": [
                            {"name":"zero-left","provider":"anthropic","priority":0,"weight":0,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"model-zero"},"override":{"endpoint":"http://127.0.0.1:16741/v1/chat/completions"}},
                            {"name":"pos-err","provider":"openai","priority":0,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"model-err"},"override":{"endpoint":"http://127.0.0.1:16745/v1/chat/completions"}}
                        ],
                        "ssl_verify": false
                    }
                }
            }]])
            assert(code < 300, body)
            test_admin.wait_config_sync("/routes")
            local c2 = t('/anything', ngx.HTTP_POST,
                '{"models":["model-err"],"messages":[{"role":"user","content":"hi"}]}',
                nil, { ["Content-Type"] = "application/json", ["X-User"] = "u1" })
            ngx.say("leftover_zero_retry: ", c2)
        }
    }
--- response_body
promoted_zero: 200 openai|model=model-pos|has_models=false
leftover_zero_retry: 502
--- error_log
failed to pick new AI instance: all upstream servers tried



=== TEST 9: Bedrock Converse fallback resets llm_model when next instance has no model
--- config
    location /t {
        content_by_lua_block {
            local test_admin = require("lib.test_admin")
            local t = test_admin.test
            local code, body = t('/apisix/admin/routes/3', ngx.HTTP_PUT, [[{
                "uri": "/converse",
                "plugins": {
                    "ai-proxy-multi": {
                        "allow_client_model_preference": true,
                        "fallback_strategy": ["http_5xx"],
                        "instances": [
                            {"name":"bedrock-err","provider":"bedrock","priority":1,"weight":1,"provider_conf":{"region":"us-east-1"},"auth":{"aws":{"access_key_id":"ak","secret_access_key":"sk"}},"options":{"model":"anthropic.claude-3-haiku"},"override":{"endpoint":"http://127.0.0.1:16745"}},
                            {"name":"bedrock-nomodel","provider":"bedrock","priority":0,"weight":1,"provider_conf":{"region":"us-east-1"},"auth":{"aws":{"access_key_id":"ak","secret_access_key":"sk"}},"override":{"endpoint":"http://127.0.0.1:16743"}}
                        ],
                        "ssl_verify": false
                    }
                }
            }]])
            assert(code < 300, body)
            test_admin.wait_config_sync("/routes")

            -- test_admin.test returns (status, res.body, res.headers) when status >= 300
            local rcode, rbody = t('/converse', ngx.HTTP_POST,
                '{"models":["anthropic.claude-3-haiku"],"messages":[{"role":"user","content":[{"text":"hi"}]}]}',
                nil, { ["Content-Type"] = "application/json" })
            assert(type(rbody) == "string", "expected error body string")
            ngx.say(rcode, " ", rbody:find("could not resolve upstream path", 1, true) ~= nil)
        }
    }
--- response_body
400 true



=== TEST 10: same-worker route hot-reload invalidates client server picker cache
--- config
    location /t {
        content_by_lua_block {
            local test_admin = require("lib.test_admin")
            local t = test_admin.test
            local payload = '{"models":["gpt-4o"],"messages":[{"role":"user","content":"hi"}]}'

            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
                "uri": "/anything",
                "plugins": {
                    "ai-proxy-multi": {
                        "allow_client_model_preference": true,
                        "instances": [
                            {"name":"claude-inst","provider":"anthropic","priority":10,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"claude-sonnet-4"},"override":{"endpoint":"http://127.0.0.1:16741/v1/chat/completions"}},
                            {"name":"gpt4o-inst","provider":"openai","priority":1,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16742/v1/chat/completions"}}
                        ],
                        "ssl_verify": false
                    }
                }
            }]])
            assert(code < 300, body)
            test_admin.wait_config_sync("/routes")
            local c1, _, b1 = t('/anything', ngx.HTTP_POST, payload, nil,
                                { ["Content-Type"] = "application/json" })
            ngx.say("before: ", c1, " ", b1)

            -- Update gpt4o-inst endpoint in the same worker without restarting NGINX
            code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
                "uri": "/anything",
                "plugins": {
                    "ai-proxy-multi": {
                        "allow_client_model_preference": true,
                        "instances": [
                            {"name":"claude-inst","provider":"anthropic","priority":10,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"claude-sonnet-4"},"override":{"endpoint":"http://127.0.0.1:16741/v1/chat/completions"}},
                            {"name":"gpt4o-inst","provider":"openai-compatible","priority":1,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16744/v1/chat/completions"}}
                        ],
                        "ssl_verify": false
                    }
                }
            }]])
            assert(code < 300, body)
            test_admin.wait_config_sync("/routes")
            local c2, _, b2 = t('/anything', ngx.HTTP_POST, payload, nil,
                                { ["Content-Type"] = "application/json" })
            ngx.say("after: ", c2, " ", b2)
        }
    }
--- response_body
before: 200 openai|model=gpt-4o|has_models=false
after: 200 compat|model=gpt-4o|has_models=false
