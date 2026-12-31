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

log_level("debug");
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
  - ai-proxy-multi
  - prometheus
_EOC_
    $block->set_value("extra_yaml_config", $user_yaml_config);

    my $extra_init_worker_by_lua = <<_EOC_;
    local gcp_accesstoken = require "apisix.utils.google-cloud-oauth"
    local ttl = 0
    gcp_accesstoken.refresh_access_token = function(self)
        ngx.log(ngx.NOTICE, "[test] mocked gcp_accesstoken called")
        ttl = ttl + 5
        self.access_token_ttl = ttl
        self.access_token = "ya29.c.Kp8B..."
    end
_EOC_

    $block->set_value("extra_init_worker_by_lua", $extra_init_worker_by_lua);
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
                                    "name": "vertex-ai",
                                    "provider": "vertex-ai",
                                    "weight": 1,
                                    "auth": {
                                        "header": {
                                            "Authorization": "Bearer token"
                                        }
                                    },
                                    "options": {
                                        "model": "gemini-2.0-flash",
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
qr/"content"\s*:\s*"1 \+ 1 = 2\."/



=== TEST 3: request embeddings, check values field in response
--- request
POST /anything
{"input": "Your text string goes here"}
--- more_headers
Authorization: Bearer token
X-AI-Fixture: vertex-ai/predictions-embeddings.json
test-type: vertex-embeddings
--- error_code: 200
--- response_body eval
qr/"embedding":\[0.0123,-0.0456,0.0789,0.0012\]/



=== TEST 4: request embeddings, check token_count field in response
--- request
POST /anything
{"input": "Your text string goes here"}
--- more_headers
Authorization: Bearer token
X-AI-Fixture: vertex-ai/predictions-embeddings.json
test-type: vertex-embeddings
--- error_code: 200
--- response_body eval
qr/"total_tokens":7/



=== TEST 5: set route with right auth gcp service account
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
                                    "name": "vertex-ai",
                                    "provider": "vertex-ai",
                                    "weight": 1,
                                    "auth": {
                                        "gcp": { "max_ttl": 8 }
                                    },
                                    "options": {
                                        "model": "gemini-2.0-flash",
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



=== TEST 6: send request
--- request
POST /anything
{ "messages": [ { "role": "system", "content": "You are a mathematician" }, { "role": "user", "content": "What is 1+1?"} ] }
--- more_headers
test-type: header_forwarding
--- error_code: 200
--- response_body eval
qr/ya29\.c\.Kp8B/



=== TEST 7: check gcp access token caching works
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local core = require("apisix.core")
            local send_request = function()
                local code, _, body = t("/anything",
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
                        ["X-AI-Fixture"] = "openai/chat-basic.json",
                    }
                )
                assert(code == 200, "request should be successful")
                return body
            end
            for i = 1, 6 do
                send_request()
            end

            ngx.sleep(5.5)
            send_request()

            ngx.say("passed")
        }
    }
--- timeout: 7
--- response_body
passed
--- error_log
[test] mocked gcp_accesstoken called
[test] mocked gcp_accesstoken called
set gcp access token in cache with ttl: 5
set gcp access token in cache with ttl: 8



=== TEST 8: set route with multiple instances and gcp service account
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
                                    "name": "vertex-ai-one",
                                    "provider": "vertex-ai",
                                    "weight": 1,
                                    "auth": {
                                        "gcp": {}
                                    },
                                    "options": {
                                        "model": "gemini-2.0-flash",
                                        "max_tokens": 512,
                                        "temperature": 1.0
                                    },
                                    "override": {
                                        "endpoint": "http://127.0.0.1:1980/v1/chat/completions"
                                    }
                                },
                                {
                                    "name": "vertex-ai-multi",
                                    "provider": "vertex-ai",
                                    "weight": 1,
                                    "auth": {
                                        "gcp": {}
                                    },
                                    "options": {
                                        "model": "gemini-2.0-flash",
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



=== TEST 9: check gcp access token caching works
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local core = require("apisix.core")
            local send_request = function()
                local code, _, body = t("/anything",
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
                        ["X-AI-Fixture"] = "openai/chat-basic.json",
                    }
                )
                assert(code == 200, "request should be successful")
                return body
            end
            for i = 1, 12 do
                send_request()
            end

            ngx.say("passed")
        }
    }
--- timeout: 7
--- response_body
passed
--- error_log
#vertex-ai-one
#vertex-ai-multi



=== TEST 10: set ai-proxy-multi with health checks
--- config
    location /t {
        content_by_lua_block {
            local checks = [[
            "checks": {
                "active": {
                    "timeout": 5,
                    "http_path": "/status/gpt4",
                    "host": "foo.com",
                    "healthy": {
                        "interval": 1,
                        "successes": 1
                    },
                    "unhealthy": {
                        "interval": 1,
                        "http_failures": 1
                    },
                    "req_headers": ["User-Agent: curl/7.29.0"]
                }
            }]]
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 string.format([[{
                    "uri": "/anything",
                    "plugins": {
                        "ai-proxy-multi": {
                            "instances": [
                                {
                                    "name": "vertex-ai",
                                    "provider": "vertex-ai",
                                    "weight": 1,
                                    "priority": 2,
                                    "auth": {
                                        "header": {
                                            "Authorization": "Bearer token"
                                        }
                                    },
                                    "options": {
                                        "model": "gemini-2.0-flash",
                                        "max_tokens": 512,
                                        "temperature": 1.0
                                    },
                                    "override": {
                                        "endpoint": "http://127.0.0.1:1980/v1/chat/completions"
                                    },
                                    %s
                                },
                                {
                                    "name": "openai-gpt3",
                                    "provider": "openai",
                                    "weight": 1,
                                    "priority": 1,
                                    "auth": {
                                        "header": {
                                            "Authorization": "Bearer token"
                                        }
                                    },
                                    "options": {
                                        "model": "gpt-3"
                                    },
                                    "override": {
                                        "endpoint": "http://127.0.0.1:1980"
                                    }
                                }
                            ],
                            "ssl_verify": false
                        }
                    }
                }]], checks)
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 11: check health check works
--- wait: 5
--- request
POST /anything
{ "messages": [ { "role": "system", "content": "You are a mathematician" }, { "role": "user", "content": "What is 1+1?"} ] }
--- more_headers
Authorization: Bearer token
X-AI-Fixture: openai/chat-basic.json
--- error_code: 200
--- response_body eval
qr/"content"\s*:\s*"1 \+ 1 = 2\."/
--- error_log
creating healthchecker for upstream
request: GET /status/gpt4



=== TEST 12: vertex-predict path function uses ctx.var.llm_model
--- config
    location /t {
        content_by_lua_block {
            local vertex = require("apisix.plugins.ai-providers.vertex-ai")
            local cap = vertex.capabilities["vertex-predict"]

            -- ctx.var.llm_model is set
            local ctx1 = {var = {llm_model = "text-embedding-004"}}
            local path1 = cap.path(
                {project_id = "my-project", region = "us-central1"},
                ctx1
            )

            -- ctx.var.llm_model is set to a different model
            local ctx2 = {var = {llm_model = "textembedding-gecko"}}
            local path2 = cap.path(
                {project_id = "my-project", region = "us-central1"},
                ctx2
            )

            -- A model name remains one path segment.
            local ctx3 = {var = {llm_model = "../../custom-model"}}
            local path3 = cap.path(
                {project_id = "my-project", region = "us-central1"},
                ctx3
            )

            -- ctx is nil (no model)
            local path4 = cap.path(
                {project_id = "my-project", region = "us-central1"},
                nil
            )

            ngx.say(path1)
            ngx.say(path2)
            ngx.say(path3)
            ngx.say(path4)
        }
    }
--- response_body
/v1/projects/my-project/locations/us-central1/publishers/google/models/text-embedding-004:predict
/v1/projects/my-project/locations/us-central1/publishers/google/models/textembedding-gecko:predict
/v1/projects/my-project/locations/us-central1/publishers/google/models/..%2F..%2Fcustom-model:predict
nil



=== TEST 13: same credentials under different TTL policies do not share a token
--- config
    location /t {
        content_by_lua_block {
            local auth = require("apisix.plugins.ai-transport.auth")
            local google_oauth = require("apisix.utils.google-cloud-oauth")
            local calls = 0
            local orig_new = google_oauth.new
            google_oauth.new = function(conf)
                return {
                    access_token_ttl = 3600,
                    generate_access_token = function()
                        calls = calls + 1
                        return "token-" .. calls
                    end,
                }
            end

            local sa = '{"type":"service_account","project_id":"p"}'
            -- same instance name and credentials, different max_ttl policy:
            -- must not alias onto one cache entry
            local t1 = auth.fetch_gcp_access_token("inst", {service_account_json = sa, max_ttl = 100})
            local t2 = auth.fetch_gcp_access_token("inst", {service_account_json = sa, max_ttl = 200})
            -- repeating the first policy must hit the cache, no new token
            local t3 = auth.fetch_gcp_access_token("inst", {service_account_json = sa, max_ttl = 100})

            google_oauth.new = orig_new
            ngx.say("calls=", calls, " distinct=", tostring(t1 ~= t2),
                    " cachehit=", tostring(t1 == t3))
        }
    }
--- response_body
calls=2 distinct=true cachehit=true



=== TEST 14: region global uses the regionless aiplatform host
--- config
    location /t {
        content_by_lua_block {
            local vertex = require("apisix.plugins.ai-providers.vertex-ai")
            local caps = vertex.capabilities

            for _, region in ipairs({"global", "us-central1"}) do
                local conf = {project_id = "my-project", region = region}
                local ctx = {var = {llm_model = "text-embedding-005"}}
                ngx.say(caps["openai-chat"].host(conf), " ",
                        caps["openai-chat"].path(conf))
                ngx.say(caps["vertex-predict"].host(conf), " ",
                        caps["vertex-predict"].path(conf, ctx))
                ngx.say(vertex.get_node({provider_conf = conf}).host)
            end

            ngx.say(vertex.get_node({}).host)
        }
    }
--- response_body
aiplatform.googleapis.com /v1beta1/projects/my-project/locations/global/endpoints/openapi/chat/completions
aiplatform.googleapis.com /v1/projects/my-project/locations/global/publishers/google/models/text-embedding-005:predict
aiplatform.googleapis.com
us-central1-aiplatform.googleapis.com /v1beta1/projects/my-project/locations/us-central1/endpoints/openapi/chat/completions
us-central1-aiplatform.googleapis.com /v1/projects/my-project/locations/us-central1/publishers/google/models/text-embedding-005:predict
us-central1-aiplatform.googleapis.com
aiplatform.googleapis.com



=== TEST 15: options go into :predict parameters, vertex errors reach the client
--- config
    location /predict {
        content_by_lua_block {
            local core = require("apisix.core")
            ngx.req.read_body()
            local body = core.json.decode(ngx.req.get_body_data())
            local params = body.parameters or {}
            if (params.outputDimensionality or 0) > 768 then
                ngx.status = 400
                ngx.say([[{"error":{"code":400,"status":"INVALID_ARGUMENT",]]
                        .. [["message":"outputDimensionality value is not supported"}}]])
                return
            end
            ngx.log(ngx.WARN, "predict body: model=", tostring(body.model),
                    " dims=", tostring(params.outputDimensionality),
                    " autoTruncate=", tostring(params.autoTruncate),
                    " task_type=", tostring(body.instances[1].task_type))
            local values = {}
            for i = 1, params.outputDimensionality or 3 do
                values[i] = 0.1
            end
            ngx.say(core.json.encode({predictions = {
                {embeddings = {values = values, statistics = {token_count = 2}}}
            }}))
        }
    }
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local http = require("resty.http")
            local core = require("apisix.core")

            local function call(options)
                local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, {
                    uri = "/embeddings",
                    plugins = {["ai-proxy-multi"] = {instances = {{
                        name = "vertex-embed",
                        provider = "vertex-ai",
                        weight = 1,
                        auth = {header = {Authorization = "Bearer token"}},
                        options = options,
                        override = {endpoint = "http://127.0.0.1:" .. ngx.var.server_port
                                               .. "/predict"},
                    }}}},
                })
                if code >= 300 then
                    ngx.say(body)
                    return
                end
                ngx.sleep(0.5)

                local res = http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                                   .. "/embeddings", {
                    method = "POST",
                    headers = {["Content-Type"] = "application/json"},
                    body = [[{"input": "red shirt"}]],
                })
                local data = core.json.decode(res.body)
                if res.status == 200 then
                    ngx.say(res.status, " dims=", #data.data[1].embedding)
                else
                    ngx.say(res.status, " ", data.error.type, ": ", data.error.message)
                end
            end

            call({model = "text-embedding-005"})
            call({model = "text-embedding-005", dimensions = 4, autoTruncate = false,
                  task_type = "RETRIEVAL_QUERY"})
            call({model = "text-embedding-005", dimensions = 5000})
        }
    }
--- response_body
200 dims=3
200 dims=4
400 INVALID_ARGUMENT: outputDimensionality value is not supported
--- error_log
predict body: model=nil dims=nil autoTruncate=nil task_type=nil
predict body: model=nil dims=4 autoTruncate=false task_type=RETRIEVAL_QUERY



=== TEST 16: options.parameters keeps its shape, dimensions wins on conflict
--- config
    location /predict {
        content_by_lua_block {
            local core = require("apisix.core")
            ngx.req.read_body()
            local body = core.json.decode(ngx.req.get_body_data())
            local params = body.parameters or {}
            ngx.log(ngx.WARN, "predict params: dims=", tostring(params.outputDimensionality),
                    " autoTruncate=", tostring(params.autoTruncate),
                    " nested=", tostring(params.parameters))
            local values = {}
            for i = 1, params.outputDimensionality or 3 do
                values[i] = 0.1
            end
            ngx.say(core.json.encode({predictions = {
                {embeddings = {values = values, statistics = {token_count = 2}}}
            }}))
        }
    }
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local http = require("resty.http")
            local core = require("apisix.core")

            local function call(options)
                local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, {
                    uri = "/embeddings",
                    plugins = {["ai-proxy-multi"] = {instances = {{
                        name = "vertex-embed",
                        provider = "vertex-ai",
                        weight = 1,
                        auth = {header = {Authorization = "Bearer token"}},
                        options = options,
                        override = {endpoint = "http://127.0.0.1:" .. ngx.var.server_port
                                               .. "/predict"},
                    }}}},
                })
                if code >= 300 then
                    ngx.say(body)
                    return
                end
                ngx.sleep(0.5)

                local res = http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                                   .. "/embeddings", {
                    method = "POST",
                    headers = {["Content-Type"] = "application/json"},
                    body = [[{"model": "text-embedding-005", "input": "red shirt"}]],
                })
                local data = core.json.decode(res.body)
                ngx.say(res.status, " dims=", #data.data[1].embedding)
            end

            call({parameters = {outputDimensionality = 5, autoTruncate = false}})
            call({parameters = {outputDimensionality = 5, autoTruncate = false},
                  dimensions = 4})
            call({outputDimensionality = 6, dimensions = 4})
        }
    }
--- response_body
200 dims=5
200 dims=4
200 dims=4
--- error_log
predict params: dims=5 autoTruncate=false nested=nil
predict params: dims=4 autoTruncate=false nested=nil
predict params: dims=4 autoTruncate=nil nested=nil



=== TEST 17: openai embeddings `dimensions` maps to vertex parameters.outputDimensionality
--- config
    location /t {
        content_by_lua_block {
            local converter = require("apisix.plugins.ai-protocols.converters."
                                      .. "openai-embeddings-to-vertex-predict")

            local req = converter.convert_request({
                model = "gemini-embedding-001",
                input = "red shirt",
                dimensions = 768,
            })
            ngx.say(req.parameters and req.parameters.outputDimensionality)
            ngx.say(req.instances[1].content)

            req = converter.convert_request({input = "red shirt"})
            ngx.say(req.parameters == nil)
        }
    }
--- response_body
768
red shirt
true



=== TEST 18: client `dimensions` reaches :predict, route dimensions overrides it
--- config
    location /predict {
        content_by_lua_block {
            local core = require("apisix.core")
            ngx.req.read_body()
            local body = core.json.decode(ngx.req.get_body_data())
            local params = body.parameters or {}
            ngx.log(ngx.WARN, "predict body: dims=", tostring(params.outputDimensionality))
            local values = {}
            for i = 1, params.outputDimensionality or 3 do
                values[i] = 0.1
            end
            ngx.say(core.json.encode({predictions = {
                {embeddings = {values = values, statistics = {token_count = 2}}}
            }}))
        }
    }
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local http = require("resty.http")
            local core = require("apisix.core")

            local function call(options)
                local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, {
                    uri = "/embeddings",
                    plugins = {["ai-proxy-multi"] = {instances = {{
                        name = "vertex-embed",
                        provider = "vertex-ai",
                        weight = 1,
                        auth = {header = {Authorization = "Bearer token"}},
                        options = options,
                        override = {endpoint = "http://127.0.0.1:" .. ngx.var.server_port
                                               .. "/predict"},
                    }}}},
                })
                if code >= 300 then
                    ngx.say(body)
                    return
                end
                ngx.sleep(0.5)

                local res = http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                                   .. "/embeddings", {
                    method = "POST",
                    headers = {["Content-Type"] = "application/json"},
                    body = [[{"input": "red shirt", "dimensions": 4}]],
                })
                local data = core.json.decode(res.body)
                ngx.say(res.status, " dims=", #data.data[1].embedding)
            end

            call({model = "text-embedding-005"})
            call({model = "text-embedding-005", dimensions = 5})
        }
    }
--- response_body
200 dims=4
200 dims=5
--- error_log
predict body: dims=4
predict body: dims=5
