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
    $ENV{VAULT_TOKEN} = "root";
    $ENV{NEURALTRUST_API_KEY} = "neuraltrust-secret-env";
}

use t::APISIX 'no_plan';

repeat_each(1);
no_long_string();
no_root_location();

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!defined $block->request) {
        $block->set_value("request", "GET /t");
    }

    # The mock returns allow only when the bearer token contains the resolved
    # secret marker. An unresolved "$secret://" or "$env://" reference is 401,
    # which the plugin fail-closes.
    my $http_config = $block->http_config // <<_EOC_;
        server {
            listen 6726;

            default_type 'application/json';

            location /v1/evaluate {
                content_by_lua_block {
                    require("lib.neuraltrust_mock").serve({
                        key_marker = "neuraltrust-secret",
                    })
                }
            }
        }
_EOC_

    $block->set_value("http_config", $http_config);
});

run_tests;

__DATA__

=== TEST 1: store the TrustGuard api_key into vault
--- exec
VAULT_TOKEN='root' VAULT_ADDR='http://0.0.0.0:8200' vault kv put kv/apisix/neuraltrust api_key=neuraltrust-secret-vault
--- response_body
Success! Data written to: kv/apisix/neuraltrust



=== TEST 2: set api_key as a reference to a vault secret
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/secrets/vault/test1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "http://127.0.0.1:8200",
                    "prefix" : "kv/apisix",
                    "token" : "root"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end

            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/anything",
                    "plugins": {
                      "ai-proxy": {
                          "provider": "openai-compatible",
                          "auth": { "header": { "Authorization": "Bearer token" } },
                          "options": { "model": "gpt-4" },
                          "override": { "endpoint": "http://127.0.0.1:1980/v1/chat/completions" },
                          "ssl_verify": false
                      },
                      "ai-neuraltrust-guard": {
                          "api_key": "$secret://vault/test1/neuraltrust/api_key",
                          "endpoint": "http://127.0.0.1:6726/v1/evaluate"
                      }
                    }
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end
            ngx.say("success")
        }
    }
--- response_body
success



=== TEST 3: vault-managed api_key resolves and the request passes
--- request
POST /anything
{ "messages": [ { "role": "user", "content": "What is 1+1?" } ] }
--- more_headers
X-AI-Fixture: openai/chat-basic.json
--- error_code: 200
--- response_body_like eval
qr/1 \+ 1 = 2/



=== TEST 4: set api_key as a reference to an environment variable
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
                          "provider": "openai-compatible",
                          "auth": { "header": { "Authorization": "Bearer token" } },
                          "options": { "model": "gpt-4" },
                          "override": { "endpoint": "http://127.0.0.1:1980/v1/chat/completions" },
                          "ssl_verify": false
                      },
                      "ai-neuraltrust-guard": {
                          "api_key": "$env://NEURALTRUST_API_KEY",
                          "endpoint": "http://127.0.0.1:6726/v1/evaluate"
                      }
                    }
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end
            ngx.say("success")
        }
    }
--- response_body
success



=== TEST 5: env-managed api_key resolves and the request passes
--- request
POST /anything
{ "messages": [ { "role": "user", "content": "What is 1+1?" } ] }
--- more_headers
X-AI-Fixture: openai/chat-basic.json
--- error_code: 200
--- response_body_like eval
qr/1 \+ 1 = 2/
