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
            location / {
                content_by_lua_block {
                    local json = require("cjson.safe")
                    ngx.req.read_body()
                    local data = json.decode(ngx.req.get_body_data() or "")
                    local m = data and data.models
                    local suffix
                    if type(m) == "table" then
                        suffix = "|models=" .. table.concat(m, ",")
                    elseif m ~= nil then
                        suffix = "|models_raw=" .. tostring(m)
                    else
                        suffix = "|has_models=false"
                    end
                    ngx.status = 200
                    ngx.print("claude|model=", tostring(data and data.model), suffix)
                }
            }
        }
        server {
            server_name openai_mock;
            default_type 'application/json';
            listen 127.0.0.1:16742;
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



=== TEST 2: feature disabled by default ignores preference and preserves models for upstream
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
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
            }]])
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 3: disabled route keeps server priority and forwards models untouched without validating it
--- config
    location /t {
        content_by_lua_block {
            local test_admin = require("lib.test_admin")
            local t = test_admin.test
            local payloads = {
                '{"model":"client-model","models":["gpt-4o","deepseek-chat"],"messages":[{"role":"user","content":"hi"}]}',
                '{"model":"client-model","models":["deepseek-chat","gpt-4o"],"messages":[{"role":"user","content":"hi"}]}',
                '{"model":"client-model","models":"custom-non-array","messages":[{"role":"user","content":"hi"}]}',
            }
            for i, p in ipairs(payloads) do
                local code, _, body = t('/anything', ngx.HTTP_POST, p, nil,
                                        { ["Content-Type"] = "application/json" })
                ngx.say("omitted_", i, ": ", code, " ", body)
            end

            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
                "uri": "/anything",
                "plugins": {
                    "ai-proxy-multi": {
                        "allow_client_model_preference": false,
                        "instances": [
                            {"name":"claude-inst","provider":"anthropic","priority":10,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"override":{"endpoint":"http://127.0.0.1:16741/v1/chat/completions"}},
                            {"name":"openai-inst","provider":"openai","priority":1,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16742/v1/chat/completions"}}
                        ],
                        "ssl_verify": false
                    }
                }
            }]])
            assert(code < 300, body)
            test_admin.wait_config_sync("/routes")

            for i, p in ipairs(payloads) do
                local rcode, _, rbody = t('/anything', ngx.HTTP_POST, p, nil,
                                          { ["Content-Type"] = "application/json" })
                ngx.say("explicit_false_", i, ": ", rcode, " ", rbody)
            end
        }
    }
--- response_body
omitted_1: 200 claude|model=client-model|models=gpt-4o,deepseek-chat
omitted_2: 200 claude|model=client-model|models=deepseek-chat,gpt-4o
omitted_3: 200 claude|model=client-model|models_raw=custom-non-array
explicit_false_1: 200 claude|model=client-model|models=gpt-4o,deepseek-chat
explicit_false_2: 200 claude|model=client-model|models=deepseek-chat,gpt-4o
explicit_false_3: 200 claude|model=client-model|models_raw=custom-non-array



=== TEST 4: configure route with allow_client_model_preference enabled
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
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
            }]])
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 5: models array overrides server priority and strips models when enabled
--- request
POST /anything
{"models":["deepseek-chat","claude-sonnet-4"],"messages":[{"role":"user","content":"hi"}]}
--- response_body chomp
deepseek|model=deepseek-chat|has_models=false



=== TEST 6: model takes precedence over non-empty models while model-only keeps server priority
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local payloads = {
                '{"model":"deepseek-chat","messages":[{"role":"user","content":"hi"}]}',
                '{"model":"deepseek-chat","models":[],"messages":[{"role":"user","content":"hi"}]}',
                '{"model":"deepseek-chat","models":null,"messages":[{"role":"user","content":"hi"}]}',
                '{"model":"deepseek-chat","models":["claude-sonnet-4"],"messages":[{"role":"user","content":"hi"}]}',
                '{"model":"auto","models":["deepseek-chat"],"messages":[{"role":"user","content":"hi"}]}',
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
4: 200 deepseek|model=deepseek-chat|has_models=false
5: 200 deepseek|model=deepseek-chat|has_models=false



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



=== TEST 8: non-array, non-string, oversized, or models-only requests return 400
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
                '{"models":[{"model":"gpt-4o"}],"messages":[{"role":"user","content":"hi"}]}',
                '{"models":[{"provider":"openai","model":"gpt-4o"}],"messages":[{"role":"user","content":"hi"}]}',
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



=== TEST 9: single-instance route still strips valid models and validates malformed models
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
                            {"name":"openai-only","provider":"openai","priority":1,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16742/v1/chat/completions"}}
                        ],
                        "ssl_verify": false
                    }
                }
            }]])
            assert(code < 300, body)
            test_admin.wait_config_sync("/routes")

            local c1, _, b1 = t('/anything', ngx.HTTP_POST,
                '{"models":["gpt-4o"],"messages":[{"role":"user","content":"hi"}]}',
                nil, { ["Content-Type"] = "application/json" })
            ngx.say("valid: ", c1, " ", b1)

            local c2 = t('/anything', ngx.HTTP_POST,
                '{"models":123,"messages":[{"role":"user","content":"hi"}]}',
                nil, { ["Content-Type"] = "application/json" })
            ngx.say("invalid: ", c2)
        }
    }
--- response_body
valid: 200 openai|model=gpt-4o|has_models=false
invalid: 400



=== TEST 10: shared request-body reader preserves 400 and 413 responses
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
                        "max_req_body_size": 32,
                        "instances": [
                            {"name":"openai-only","provider":"openai","priority":1,"weight":1,"auth":{"header":{"Authorization":"Bearer token"}},"options":{"model":"gpt-4o"},"override":{"endpoint":"http://127.0.0.1:16742/v1/chat/completions"}}
                        ],
                        "ssl_verify": false
                    }
                }
            }]])
            assert(code < 300, body)
            test_admin.wait_config_sync("/routes")

            local c1 = t('/anything', ngx.HTTP_POST, '{}', nil,
                         { ["Content-Type"] = "text/plain" })
            local c2 = t('/anything', ngx.HTTP_POST, '{"messages":', nil,
                         { ["Content-Type"] = "application/json" })
            local c3 = t('/anything', ngx.HTTP_POST,
                         '{"models":["gpt-4o"],"messages":[{"role":"user","content":"oversized payload"}]}',
                         nil, { ["Content-Type"] = "application/json" })
            ngx.say("bad_ct: ", c1)
            ngx.say("bad_json: ", c2)
            ngx.say("oversized: ", c3)
        }
    }
--- response_body
bad_ct: 400
bad_json: 400
oversized: 413
--- error_log
failed to read request body: request size 80 is greater than the maximum size 32 allowed
