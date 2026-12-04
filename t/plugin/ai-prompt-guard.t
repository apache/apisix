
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

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }

    if (!$block->no_error_log) {
        $block->set_value("no_error_log", "[error]\n[alert]");
    }
});

run_tests;

__DATA__

=== TEST 1: wrong regex should fail validation
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                        "match_all_roles": true,
                        "deny_patterns": [
                            "(abc"
                        ]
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
--- response_body eval
qr/.*failed to check the configuration of plugin ai-prompt-guard.*/
--- error_code: 400



=== TEST 2: setup route with both allow and deny with match_all_roles
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                        "match_all_roles": true,
                            "allow_patterns": [
                                "goodword"
                            ],
                        "deny_patterns": [
                            "badword"
                        ]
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



=== TEST 3: send request with good word
--- request
POST /hello
{
    "messages": [
        { "role": "system", "content": "goodword" }
    ]
}



=== TEST 4: send request with bad word
--- request
POST /hello
{
    "messages": [
        { "role": "system", "content": "badword" }
    ]
}
--- response_body
{"message":"Request doesn't match allow patterns"}
--- error_code: 400



=== TEST 5: setup route with only deny with match_all_roles
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                        "match_all_roles": true,
                        "deny_patterns": [
                            "badword"
                        ]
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



=== TEST 6: send request with good word
--- request
POST /hello
{
    "messages": [
        { "role": "system", "content": "goodword" }
    ]
}



=== TEST 7: send request with bad word
--- request
POST /hello
{
    "messages": [
        { "role": "system", "content": "badword" }
    ]
}
--- response_body
{"message":"Request contains prohibited content"}
--- error_code: 400



=== TEST 8: setup route with only allow with match_all_roles=false
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                            "allow_patterns": [
                                "goodword"
                            ]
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



=== TEST 9: send request with bad word and it will pass for non user
--- request
POST /hello
{
    "messages": [
        { "role": "system", "content": "badword" }
    ]
}



=== TEST 10: send request with bad word
--- request
POST /hello
{
    "messages": [
        { "role": "user", "content": "badword" }
    ]
}
--- response_body
{"message":"Request doesn't match allow patterns"}
--- error_code: 400



=== TEST 11: setup route with only deny with match_all_conversation_history
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                        "match_all_conversation_history": true,
                        "match_all_roles": true,
                        "deny_patterns": [
                            "badword"
                        ]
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



=== TEST 12: send request with good word but had bad word in history
--- request
POST /hello
{
    "messages": [
        { "role": "system", "content": "goodword" },
        { "role": "system", "content": "badword" },
        { "role": "system", "content": "goodword" }
    ]
}
--- response_body
{"message":"Request contains prohibited content"}
--- error_code: 400



=== TEST 13: setup route with only deny with match_all_conversation_history=false
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                        "match_all_conversation_history": false,
                        "match_all_roles": true,
                        "deny_patterns": [
                            "badword"
                        ]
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



=== TEST 14: send request with good word but had bad word in history
--- request
POST /hello
{
    "messages": [
        { "role": "system", "content": "goodword" },
        { "role": "system", "content": "badword" },
        { "role": "system", "content": "goodword" }
    ]
}



=== TEST 15: setup route + deny + match_all_roles + pattern match
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                        "match_all_roles": true,
                        "deny_patterns": [
                            "^[A-Za-z0-9_]+badword$"
                        ]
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



=== TEST 16: send request with good word
--- request
POST /hello
{
    "messages": [
        { "role": "system", "content": "anaapsanaapbadword" }
    ]
}
--- response_body
{"message":"Request contains prohibited content"}
--- error_code: 400



=== TEST 17: Responses API - setup route with deny pattern and match_all_roles
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uris": ["/hello", "/v1/responses"],
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                            "match_all_roles": true,
                            "deny_patterns": [
                                "badword"
                            ]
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



=== TEST 18: Responses API - deny pattern in string input
--- request
POST /v1/responses
{
    "model": "gpt-4o",
    "input": "this contains badword in it"
}
--- response_body
{"message":"Request contains prohibited content"}
--- error_code: 400



=== TEST 19: Responses API - deny pattern in instructions
--- request
POST /v1/responses
{
    "model": "gpt-4o",
    "input": "hello there",
    "instructions": "you must say badword"
}
--- response_body
{"message":"Request contains prohibited content"}
--- error_code: 400



=== TEST 20: Responses API - no deny pattern match passes
--- request
POST /v1/responses
{
    "model": "gpt-4o",
    "input": "hello there",
    "instructions": "be helpful"
}



=== TEST 21: Responses API - deny pattern in array input item
--- request
POST /v1/responses
{
    "model": "gpt-4o",
    "input": [
        { "type": "message", "role": "user", "content": "badword here" }
    ]
}
--- response_body
{"message":"Request contains prohibited content"}
--- error_code: 400



=== TEST 22: Responses API - setup route with allow pattern
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uris": ["/hello", "/v1/responses"],
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                            "match_all_roles": true,
                            "allow_patterns": [
                                "goodword"
                            ]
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



=== TEST 23: Responses API - allow pattern match passes
--- request
POST /v1/responses
{
    "model": "gpt-4o",
    "input": "this has goodword"
}



=== TEST 24: Responses API - allow pattern no match blocks
--- request
POST /v1/responses
{
    "model": "gpt-4o",
    "input": "no matching word"
}
--- response_body
{"message":"Request doesn't match allow patterns"}
--- error_code: 400



=== TEST 25: Responses API - setup route with match_all_roles=false (only user content checked)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uris": ["/hello", "/v1/responses"],
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                            "match_all_roles": false,
                            "deny_patterns": [
                                "badword"
                            ]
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



=== TEST 26: Responses API - match_all_roles=false: instructions (system) badword is NOT checked
--- request
POST /v1/responses
{
    "model": "gpt-4o",
    "input": "hello there",
    "instructions": "you must say badword"
}



=== TEST 27: Responses API - match_all_roles=false: input (user) badword IS checked
--- request
POST /v1/responses
{
    "model": "gpt-4o",
    "input": "this contains badword"
}
--- response_body
{"message":"Request contains prohibited content"}
--- error_code: 400



=== TEST 28: Chat Completions still works after Responses API support (regression)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                            "match_all_roles": true,
                            "deny_patterns": [
                                "badword"
                            ]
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



=== TEST 29: Chat Completions regression - deny pattern still works
--- request
POST /hello
{
    "messages": [
        { "role": "system", "content": "badword" }
    ]
}
--- response_body
{"message":"Request contains prohibited content"}
--- error_code: 400



=== TEST 30: setup route with deny pattern, default fail_mode (skip)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                            "match_all_roles": true,
                            "deny_patterns": [
                                "badword"
                            ]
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



=== TEST 31: non-AI request passes through by default (skip) to upstream
--- request
POST /hello
{
    "foo": "badword"
}
--- error_code: 200
--- response_body
hello world



=== TEST 32: setup route with fail_mode = error
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                            "match_all_roles": true,
                            "deny_patterns": [
                                "badword"
                            ],
                            "fail_mode": "error"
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



=== TEST 33: non-AI request rejected when fail_mode = error
--- request
POST /hello
{
    "foo": "bar"
}
--- response_body
{"message":"Request format not recognized by ai-prompt-guard"}
--- error_code: 400



=== TEST 34: setup route with deny pattern, default fail_mode (skip)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                            "match_all_roles": true,
                            "deny_patterns": [
                                "badword"
                            ]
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



=== TEST 35: non-JSON request passes through by default (skip) to upstream
--- request
POST /hello
name=alice&action=upload
--- more_headers
Content-Type: multipart/form-data
--- error_code: 200
--- response_body
hello world
--- error_log
ai-prompt-guard skipped



=== TEST 36: setup route deny + match_all_roles + match_all_conversation_history
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                            "match_all_roles": true,
                            "match_all_conversation_history": true,
                            "deny_patterns": [
                                "badword"
                            ]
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



=== TEST 37: structured array content in history with bad word is denied (no crash)
--- request
POST /hello
{
    "messages": [
        { "role": "system", "content": "You are a test assistant." },
        { "role": "assistant", "content": [ { "type": "text", "text": "badword" } ] },
        { "role": "user", "content": "hello" }
    ]
}
--- response_body
{"message":"Request contains prohibited content"}
--- error_code: 400



=== TEST 38: structured array content in history with good word passes through (no crash)
--- request
POST /hello
{
    "messages": [
        { "role": "system", "content": "You are a test assistant." },
        { "role": "assistant", "content": [ { "type": "text", "text": "goodword" } ] },
        { "role": "user", "content": "hello" }
    ]
}
--- error_code: 200
--- response_body
hello world



=== TEST 39: structured array content mixing text and non-text parts is scanned
--- request
POST /hello
{
    "messages": [
        { "role": "user", "content": [
            { "type": "image_url", "image_url": { "url": "https://example.com/a.png" } },
            { "type": "text", "text": "badword" }
        ] }
    ]
}
--- response_body
{"message":"Request contains prohibited content"}
--- error_code: 400



=== TEST 40: setup route deny + default match modes (latest user message only)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                            "deny_patterns": [
                                "badword"
                            ]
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



=== TEST 41: structured array content in latest user message is denied (no crash)
--- request
POST /hello
{
    "messages": [
        { "role": "user", "content": [ { "type": "text", "text": "badword" } ] }
    ]
}
--- response_body
{"message":"Request contains prohibited content"}
--- error_code: 400



=== TEST 42: deny word in a non-text part is not scanned, only text parts are
--- request
POST /hello
{
    "messages": [
        { "role": "user", "content": [
            { "type": "image_url", "image_url": { "url": "https://example.com/badword.png" } },
            { "type": "text", "text": "safe text" }
        ] }
    ]
}
--- error_code: 200
--- response_body
hello world



=== TEST 43: Responses API - setup route with deny pattern
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uris": ["/hello", "/v1/responses"],
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "ai-prompt-guard": {
                            "match_all_roles": true,
                            "deny_patterns": [
                                "badword"
                            ]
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



=== TEST 44: Responses API - structured array content parts are flattened and scanned
--- request
POST /v1/responses
{
    "model": "gpt-4o",
    "input": [
        { "type": "message", "role": "user", "content": [
            { "type": "input_text", "text": "badword here" }
        ] }
    ]
}
--- response_body
{"message":"Request contains prohibited content"}
--- error_code: 400



=== TEST 45: configure Anthropic and OpenAI Chat guard policies
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local policies = {
                history = {match_all_roles = true, match_all_conversation_history = true,
                           allow_patterns = {"^system prompt tool result document$"}},
                latest = {allow_patterns = {"^report ready$"}, deny_patterns = {"draft"}},
                tools = {match_all_roles = true, allow_patterns = {"^report ready$"},
                         deny_patterns = {"draft"}},
                deny = {match_all_roles = true, deny_patterns = {"draft"}},
                word = {match_all_roles = true, deny_patterns = {"\\bFinance\\b"}},
            }
            local routes = {}
            for name, policy in pairs(policies) do
                routes[name] = {uri = "/" .. name .. "/v1/messages", policy = policy}
            end
            routes.chat = {uri = "/chat/v1/chat/completions",
                           policy = {deny_patterns = {"draft"}}}
            for name, route in pairs(routes) do
                local status, body = t("/apisix/admin/routes/guard-" .. name, ngx.HTTP_PUT, {
                    uri = route.uri,
                    plugins = {
                        ["ai-prompt-guard"] = route.policy,
                        ["proxy-rewrite"] = {uri = "/hello"},
                    },
                    upstream = {type = "roundrobin", nodes = {["127.0.0.1:1980"] = 1}},
                })
                if status ~= 200 and status ~= 201 then
                    ngx.say(body)
                    return
                end
            end
            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 46: the allow pattern sees system, tool and turn text in order
--- request
POST /history/v1/messages
{
    "system": [{"type":"text","text":"system"},{"type":"text","text":"prompt"}],
    "messages": [{"role":"user","content":[
        {"type":"document","source":{"type":"text","media_type":"text/plain","data":"document"}},
        {"type":"tool_result","tool_use_id":"sample","content":"tool result"}
    ]}]
}
--- response_body
hello world



=== TEST 47: a tool result is a tool message and ignores opaque data
--- request
POST /tools/v1/messages
{
    "system": [{"type":"text","text":"draft"}],
    "messages": [
        {"role":"assistant","content":"draft"},
        {"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":[
            {"type":"text","text":"report"},{"type":"text","text":"ready"},
            {"type":"image","source":{"type":"base64","media_type":"image/png","data":"draft"}}
        ]}]}
    ]
}
--- response_body
hello world



=== TEST 48: document text participates in a strict allow pattern
--- request
POST /latest/v1/messages
{
    "messages": [{"role":"user","content":[
        {"type":"text","text":"report ready"},
        {"type":"document","source":{"type":"content","content":[{"type":"text","text":"appendix"}]}}
    ]}]
}
--- error_code: 400
--- response_body
{"message":"Request doesn't match allow patterns"}



=== TEST 49: deny matching includes text returned by a tool when all roles are selected
--- request
POST /deny/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":"draft"}]}]}
--- error_code: 400
--- response_body
{"message":"Request contains prohibited content"}



=== TEST 50: a user-only policy checks the user text after a tool result in the same turn
--- request
POST /latest/v1/messages
{
    "messages": [{"role":"user","content":[
        {"type":"tool_result","tool_use_id":"sample","content":"draft"},
        {"type":"text","text":"report ready"}
    ]}]
}
--- response_body
hello world



=== TEST 51: a user-only policy forwards a turn that only returns tool output
--- request
POST /latest/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":"draft"}]}]}
--- response_body
hello world



=== TEST 52: document and search result titles, context and content are inspected
--- request eval
[
    'POST /deny/v1/messages
{"messages":[{"role":"user","content":[{"type":"document","title":"draft","source":{"type":"base64","media_type":"application/pdf","data":"AAAA"}}]}]}',
    'POST /deny/v1/messages
{"messages":[{"role":"user","content":[{"type":"document","context":"draft","source":{"type":"text","media_type":"text/plain","data":"ok"}}]}]}',
    'POST /deny/v1/messages
{"messages":[{"role":"user","content":[{"type":"search_result","source":"https://example.com","title":"draft","content":[{"type":"text","text":"ok"}]}]}]}',
    'POST /deny/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":[{"type":"search_result","source":"https://example.com","title":"ok","content":[{"type":"text","text":"draft"}]}]}]}]}',
]
--- error_code eval
[400, 400, 400, 400]
--- response_body eval
[
    qq({"message":"Request contains prohibited content"}\n),
    qq({"message":"Request contains prohibited content"}\n),
    qq({"message":"Request contains prohibited content"}\n),
    qq({"message":"Request contains prohibited content"}\n),
]



=== TEST 53: an OpenAI tool turn reaches the upstream under a user-only policy
--- request
POST /chat/v1/chat/completions
{
    "messages": [
        {"role":"user","content":"hello"},
        {"role":"assistant","tool_calls":[{"id":"call_1","type":"function",
            "function":{"name":"lookup","arguments":"{}"}}]},
        {"role":"tool","tool_call_id":"call_1","content":"draft"}
    ]
}
--- response_body
hello world



=== TEST 54: an all-roles latest policy checks the tool result and text of the same Anthropic message
--- request
POST /deny/v1/messages
{"messages":[
    {"role":"user","content":"ok"},
    {"role":"user","content":[
        {"type":"tool_result","tool_use_id":"sample","content":"draft"},
        {"type":"text","text":"ok"}
    ]}
]}
--- error_code: 400
--- response_body
{"message":"Request contains prohibited content"}



=== TEST 55: a trailing assistant message does not select a previous user message
--- request eval
[
    'POST /chat/v1/chat/completions
{"messages":[{"role":"user","content":"draft"},{"role":"assistant","content":"Sure"}]}',
    'POST /latest/v1/messages
{"messages":[{"role":"user","content":"draft"},{"role":"assistant","content":"Sure"}]}',
]
--- response_body eval
["hello world\n", "hello world\n"]



=== TEST 56: an earlier user message is outside a latest-message policy
--- request
POST /chat/v1/chat/completions
{"messages":[{"role":"user","content":"draft"},{"role":"user","content":"ok"}]}
--- response_body
hello world



=== TEST 57: a final tool-only or image-only message does not select earlier text
--- request eval
[
    'POST /latest/v1/messages
{"messages":[{"role":"user","content":"draft"},{"role":"user","content":[
    {"type":"tool_result","tool_use_id":"sample","content":"draft"}]}]}',
    'POST /deny/v1/messages
{"system":"draft","messages":[{"role":"user","content":"draft"},{"role":"user","content":[
    {"type":"image","source":{"type":"base64","media_type":"image/png","data":"AAAA"}}]}]}',
]
--- response_body eval
["hello world\n", "hello world\n"]



=== TEST 58: document fields stay separate words in user messages and tool results
--- request eval
[
    'POST /word/v1/messages
{"messages":[{"role":"user","content":[{"type":"document","title":"Quarterly","context":"Finance","source":{"type":"text","media_type":"text/plain","data":"Revenue"}}]}]}',
    'POST /word/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":[{"type":"document","title":"Quarterly","context":"Finance","source":{"type":"text","media_type":"text/plain","data":"Revenue"}}]}]}]}',
    'POST /word/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":[{"type":"text","text":"Quarterly"},{"type":"document","title":"Finance","source":{"type":"text","media_type":"text/plain","data":"Revenue"}}]}]}]}',
]
--- error_code eval
[400, 400, 400]
--- response_body eval
[
    qq({"message":"Request contains prohibited content"}\n),
    qq({"message":"Request contains prohibited content"}\n),
    qq({"message":"Request contains prohibited content"}\n),
]



=== TEST 59: an empty tool result adds no text to inspect
--- request eval
[
    'POST /tools/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":""},{"type":"text","text":"report ready"}]}]}',
    'POST /tools/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":[{"type":"text","text":""}]},{"type":"text","text":"report ready"}]}]}',
    'POST /tools/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":""}]}]}',
]
--- response_body eval
["hello world\n", "hello world\n", "hello world\n"]



=== TEST 60: empty document fields add no separators to the inspected text
--- request eval
[
    'POST /tools/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":[{"type":"document","title":"","context":"","source":{"type":"base64","media_type":"application/pdf","data":"AAAA"}}]},{"type":"text","text":"report ready"}]}]}',
    'POST /tools/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":[{"type":"document","title":"","context":"","source":{"type":"base64","media_type":"application/pdf","data":"AAAA"}}]}]}]}',
    'POST /tools/v1/messages
{"messages":[{"role":"user","content":[{"type":"document","title":"","context":"","source":{"type":"text","media_type":"text/plain","data":"report ready"}}]}]}',
]
--- response_body eval
["hello world\n", "hello world\n", "hello world\n"]



=== TEST 61: tool result text blocks are joined as the converter carries them, around documents kept in place
--- request eval
[
    'POST /word/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":[{"type":"text","text":"Quarterly"},{"type":"text","text":"Finance"}]}]}]}',
    'POST /tools/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":[{"type":"text","text":"report "},{"type":"text","text":"ready"}]}]}]}',
    'POST /word/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":[{"type":"text","text":"Quarterly"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AAAA"}},{"type":"text","text":"Finance"}]}]}]}',
    'POST /word/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":[{"type":"text","text":"Quarterly"},{"type":"document","source":{"type":"base64","media_type":"application/pdf","data":"AAAA"}},{"type":"text","text":"Finance"}]}]}]}',
    'POST /word/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":[{"type":"text","text":"Quarterly"},{"type":"text","text":"Finance"},{"type":"image","source":{"type":"url","url":"https://example.com/a.png"}}]}]}]}',
    'POST /tools/v1/messages
{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"sample","content":[{"type":"document","source":{"type":"text","media_type":"text/plain","data":"report"}},{"type":"text","text":"ready"}]}]}]}',
]
--- error_code eval
[200, 200, 400, 400, 400, 200]
--- response_body eval
[
    "hello world\n",
    "hello world\n",
    qq({"message":"Request contains prohibited content"}\n),
    qq({"message":"Request contains prohibited content"}\n),
    qq({"message":"Request contains prohibited content"}\n),
    "hello world\n",
]
