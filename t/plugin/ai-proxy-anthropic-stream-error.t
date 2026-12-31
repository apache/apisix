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

# The control API v1 mounts a "/v1/" prefix route that would shadow "/v1/messages".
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

    if (!defined $block->extra_yaml_config) {
        $block->set_value("extra_yaml_config", <<_EOC_);
plugins:
  - ai-proxy
_EOC_
    }

    if (defined $block->fixture) {
        my $fixture = $block->fixture;
        chomp $fixture;
        $block->set_value("config", <<_EOC_);
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local httpc = require("resty.http").new()
            local res, err = httpc:request_uri("http://127.0.0.1:" .. ngx.var.server_port .. "/v1/messages", {
                method = "POST",
                headers = {
                    ["Content-Type"] = "application/json",
                    ["X-AI-Fixture"] = "protocol-conversion/$fixture",
                },
                body = [[{"model":"gpt-4o","max_tokens":10,"stream":true,
                          "messages":[{"role":"user","content":"Hi"}]}]],
            })
            if not res then
                ngx.say("request failed: ", err)
                return
            end

            for data in res.body:gmatch("data: ([^\\n]+)") do
                local event = core.json.decode(data)
                if event.type == "error" then
                    ngx.say("error: ", event.error.type, ": ", event.error.message)
                elseif event.type == "message_delta" then
                    ngx.say("message_delta: ", event.delta.stop_reason)
                else
                    ngx.say(event.type)
                end
            end
        }
    }
_EOC_
    }
});

run_tests();

__DATA__

=== TEST 1: set up an Anthropic Messages route to an OpenAI-compatible upstream
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/v1/messages",
                    "plugins": {
                        "ai-proxy": {
                            "provider": "openai",
                            "auth": {"header": {"Authorization": "Bearer token"}},
                            "override": {"endpoint": "http://127.0.0.1:1980"}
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



=== TEST 2: an upstream error after partial text ends the stream with an error event
--- fixture
stream-error.sse
--- response_body
message_start
content_block_start
content_block_delta
error: api_error: test service busy



=== TEST 3: a finish_reason and a usage chunk do not turn the error into a finished turn
--- fixture
stream-error-finish-reason.sse
--- response_body
message_start
content_block_start
content_block_delta
error: api_error: test service busy



=== TEST 4: an upstream error as the first chunk is not an empty finished turn
--- fixture
stream-error-first.sse
--- response_body
error: api_error: test service busy
