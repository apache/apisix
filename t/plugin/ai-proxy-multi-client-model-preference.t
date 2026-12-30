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

=== TEST 1: schema validation accepts boolean and rejects invalid type or semantic combination
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.ai-proxy-multi")

            local base_inst = {
                name = "openai-1",
                provider = "openai",
                weight = 1,
                auth = { header = { Authorization = "Bearer token" } },
                options = { model = "gpt-4o" },
            }

            local ok, err = plugin.check_schema({
                instances = { base_inst },
            })
            ngx.say("default: ", ok, " ", err)

            ok, err = plugin.check_schema({
                allow_client_model_preference = true,
                instances = { base_inst },
            })
            ngx.say("explicit_true: ", ok, " ", err)

            ok, err = plugin.check_schema({
                allow_client_model_preference = "yes",
                instances = { base_inst },
            })
            ngx.say("invalid_type: ", ok)

            ok, err = plugin.check_schema({
                allow_client_model_preference = true,
                balancer = { algorithm = "semantic" },
                semantic_opts = {
                    embeddings = {
                        provider = "openai",
                        model = "text-embedding-3-small",
                        auth = { header = { Authorization = "Bearer token" } },
                    },
                },
                instances = {
                    {
                        name = "openai-1",
                        provider = "openai",
                        weight = 1,
                        auth = { header = { Authorization = "Bearer token" } },
                        options = { model = "gpt-4o" },
                        examples = { "hello" },
                    },
                },
            })
            ngx.say("semantic_conflict: ", ok, " ", err)
        }
    }
--- response_body
default: true nil
explicit_true: true nil
invalid_type: false
semantic_conflict: false cannot enable `allow_client_model_preference` when balancer algorithm is semantic



=== TEST 2: feature disabled by default ignores preference but unconditionally strips models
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
                                {"name":"claude-inst","provider":"anthropic","priority":10,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"override":{"endpoint":"http://127.0.0.1:16741/v1/chat/completions"}},
                                {"name":"openai-inst","provider":"openai","priority":1,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16742/v1/chat/completions"}}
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



=== TEST 3: disabled route keeps server priority and strips models even without options
--- request
POST /anything
{"model":"client-model","models":["gpt-4o"],"messages":[{"role":"user","content":"hi"}]}
--- response_body chomp
claude|model=client-model|has_models=false



=== TEST 4: configure route with allow_client_model_preference enabled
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
                            "allow_client_model_preference": true,
                            "instances": [
                                {"name":"claude-inst","provider":"anthropic","priority":10,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"claude-sonnet-4"},"override":{"endpoint":"http://127.0.0.1:16741/v1/chat/completions"}},
                                {"name":"openai-inst","provider":"openai","priority":5,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16742/v1/chat/completions"}},
                                {"name":"compat-inst","provider":"openai-compatible","priority":5,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16744/v1/chat/completions"}},
                                {"name":"deepseek-inst","provider":"deepseek","priority":1,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"deepseek-chat"},"override":{"endpoint":"http://127.0.0.1:16743/v1/chat/completions"}}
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



=== TEST 5: string shorthand overrides server priority and strips models
--- request
POST /anything
{"models":["deepseek-chat","claude-sonnet-4"],"messages":[{"role":"user","content":"hi"}]}
--- response_body chomp
deepseek|model=deepseek-chat|has_models=false



=== TEST 6: object form disambiguates provider for same model name
--- request
POST /anything
{"models":[{"provider":"openai-compatible","model":"gpt-4o"},"claude-sonnet-4"],"messages":[{"role":"user","content":"hi"}]}
--- response_body chomp
compat|model=gpt-4o|has_models=false



=== TEST 7: unrecognized models, null, empty array/object, and absent models fall back to server priority
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            -- Note: core.table.isempty ignores metatables (matching core.schema),
            -- so empty `{}` and `[]` both act as no preference.
            local payloads = {
                '{"models":["unknown-model"],"messages":[{"role":"user","content":"hi"}]}',
                '{"models":[],"messages":[{"role":"user","content":"hi"}]}',
                '{"models":{},"messages":[{"role":"user","content":"hi"}]}',
                '{"models":null,"messages":[{"role":"user","content":"hi"}]}',
                '{"messages":[{"role":"user","content":"hi"}]}',
            }
            for i, p in ipairs(payloads) do
                local code, _, body = t('/anything', ngx.HTTP_POST, p, nil,
                                        { ["Content-Type"] = "application/json" })
                ngx.say(i, ": ", code, " ", body)
            end
        }
    }
--- response_body
1: 200 claude|model=claude-sonnet-4|has_models=false
2: 200 claude|model=claude-sonnet-4|has_models=false
3: 200 claude|model=claude-sonnet-4|has_models=false
4: 200 claude|model=claude-sonnet-4|has_models=false
5: 200 claude|model=claude-sonnet-4|has_models=false



=== TEST 8: malformed, oversized, unknown-field, or models-only requests return 400
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local json = require("cjson.safe")
            local too_many = {}
            for i = 1, 65 do
                too_many[i] = "gpt-4o"
            end
            local payloads = {
                '{"models":"gpt-4o","messages":[{"role":"user","content":"hi"}]}',
                '{"models":123,"messages":[{"role":"user","content":"hi"}]}',
                '{"models":{"model":"gpt-4o"},"messages":[{"role":"user","content":"hi"}]}',
                '{"models":[123],"messages":[{"role":"user","content":"hi"}]}',
                '{"models":[""],"messages":[{"role":"user","content":"hi"}]}',
                '{"models":[{}],"messages":[{"role":"user","content":"hi"}]}',
                '{"models":[{"model":"gpt-4o","provider":123}],"messages":[{"role":"user","content":"hi"}]}',
                '{"models":[{"providers":"openai","model":"gpt-4o"}],"messages":[{"role":"user","content":"hi"}]}',
                json.encode({ models = too_many, messages = { { role = "user", content = "hi" } } }),
                '{"models":["gpt-4o"]}',
            }
            for i, p in ipairs(payloads) do
                local code = t('/anything', ngx.HTTP_POST, p, nil,
                               { ["Content-Type"] = "application/json" })
                ngx.say(i, ": ", code)
            end
        }
    }
--- response_body
1: 400
2: 400
3: 400
4: 400
5: 400
6: 400
7: 400
8: 400
9: 400
10: 400



=== TEST 9: configure route for fallback retry and server priority preservation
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
                            "allow_client_model_preference": true,
                            "fallback_strategy": ["http_429", "http_5xx"],
                            "instances": [
                                {"name":"low-prio","provider":"deepseek","priority":1,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"deepseek-chat"},"override":{"endpoint":"http://127.0.0.1:16743/v1/chat/completions"}},
                                {"name":"err-500","provider":"openai","priority":2,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"model-500"},"override":{"endpoint":"http://127.0.0.1:16745/v1/chat/completions"}},
                                {"name":"err-429","provider":"openai-compatible","priority":2,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"model-429"},"override":{"endpoint":"http://127.0.0.1:16746/v1/chat/completions"}},
                                {"name":"high-prio","provider":"anthropic","priority":8,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"claude-sonnet-4"},"override":{"endpoint":"http://127.0.0.1:16741/v1/chat/completions"}}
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



=== TEST 10: 500 on first preferred model retries second preferred model
--- request
POST /anything
{"models":["model-500","deepseek-chat"],"messages":[{"role":"user","content":"hi"}]}
--- response_body chomp
deepseek|model=deepseek-chat|has_models=false



=== TEST 11: unmatched fallback preserves server priority rather than raw array order
--- request
POST /anything
{"models":["model-500","model-429"],"messages":[{"role":"user","content":"hi"}]}
--- response_body chomp
claude|model=claude-sonnet-4|has_models=false



=== TEST 12: active health check skips unhealthy preferred instance
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local json = require("cjson.safe")

            local checks = {
                active = {
                    type = "http",
                    timeout = 1,
                    http_path = "/status",
                    healthy = {
                        interval = 30,
                        successes = 1,
                    },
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
                            {
                                name = "dead-claude",
                                provider = "anthropic",
                                priority = 10,
                                weight = 1,
                                auth = { header = { Authorization = "Bearer token" } },
                                options = { model = "claude-sonnet-4" },
                                override = { endpoint = "http://127.0.0.1:16749/v1/chat/completions" },
                                checks = checks,
                            },
                            {
                                name = "healthy-openai",
                                provider = "openai",
                                priority = 1,
                                weight = 1,
                                auth = { header = { Authorization = "Bearer token" } },
                                options = { model = "gpt-4o" },
                                override = { endpoint = "http://127.0.0.1:16742/v1/chat/completions" },
                                checks = checks,
                            },
                        },
                        ssl_verify = false,
                    },
                },
            }

            local code, body = t('/apisix/admin/routes/2', ngx.HTTP_PUT, json.encode(route))
            assert(code < 300, body)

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



=== TEST 13: chash balancer respects client preference over hash selection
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
                            "allow_client_model_preference": true,
                            "balancer": {
                                "algorithm": "chash",
                                "hash_on": "header",
                                "key": "X-User"
                            },
                            "instances": [
                                {"name":"claude-inst","provider":"anthropic","priority":1,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"claude-sonnet-4"},"override":{"endpoint":"http://127.0.0.1:16741/v1/chat/completions"}},
                                {"name":"openai-inst","provider":"openai","priority":1,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16742/v1/chat/completions"}},
                                {"name":"deepseek-inst","provider":"deepseek","priority":1,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"deepseek-chat"},"override":{"endpoint":"http://127.0.0.1:16743/v1/chat/completions"}}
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



=== TEST 14: different chash keys still route to client-preferred model
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local payload = '{"models":["deepseek-chat"],"messages":[{"role":"user","content":"hi"}]}'
            for _, user in ipairs({ "user-a", "user-b", "user-c", "user-d" }) do
                local code, _, body = t('/anything', ngx.HTTP_POST, payload, nil, {
                    ["Content-Type"] = "application/json",
                    ["X-User"] = user,
                })
                ngx.say(user, ": ", code, " ", body)
            end
        }
    }
--- response_body
user-a: 200 deepseek|model=deepseek-chat|has_models=false
user-b: 200 deepseek|model=deepseek-chat|has_models=false
user-c: 200 deepseek|model=deepseek-chat|has_models=false
user-d: 200 deepseek|model=deepseek-chat|has_models=false



=== TEST 15: configure multi-instance same model with weights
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
                            "allow_client_model_preference": true,
                            "instances": [
                                {"name":"claude-inst","provider":"anthropic","priority":10,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"claude-sonnet-4"},"override":{"endpoint":"http://127.0.0.1:16741/v1/chat/completions"}},
                                {"name":"gpt4o-primary","provider":"openai","priority":5,"weight":3,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16742/v1/chat/completions"}},
                                {"name":"gpt4o-secondary","provider":"openai-compatible","priority":5,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16744/v1/chat/completions"}}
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



=== TEST 16: same-entry multi-instance shares tier and balances by weight
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local payload = '{"models":["gpt-4o"],"messages":[{"role":"user","content":"hi"}]}'
            local counts = { openai = 0, compat = 0 }
            for _ = 1, 4 do
                local code, _, body = t('/anything', ngx.HTTP_POST, payload, nil, {
                    ["Content-Type"] = "application/json",
                })
                assert(code == 200, "unexpected status: " .. code)
                local tag = body:match("^([^|]+)")
                counts[tag] = (counts[tag] or 0) + 1
            end
            ngx.say("openai=", counts.openai, " compat=", counts.compat)
        }
    }
--- response_body
openai=3 compat=1



=== TEST 17: configure multi-instance same model with different server priorities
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



=== TEST 18: intra-group priority falls back to backup instance of same model before next client choice
--- request
POST /anything
{"models":["gpt-4o","deepseek-chat"],"messages":[{"role":"user","content":"hi"}]}
--- response_body chomp
compat|model=gpt-4o|has_models=false
