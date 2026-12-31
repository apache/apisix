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

=== TEST 1: assistant text blocks are joined in order, whatever surrounds them
--- config
    location /t {
        content_by_lua_block {
            local converter = require("apisix.plugins.ai-protocols.converters.anthropic-messages-to-openai-chat")

            local function text(s)
                return { type = "text", text = s }
            end
            local tool_use = { type = "tool_use", id = "call_1", name = "do_it", input = {} }
            local image = { type = "image", source = {
                type = "url", url = "https://example.com/a.png",
            }}

            local cases = {
                { "no block", {}, "" },
                { "one empty text", { text("") }, "" },
                { "only empty texts", { text(""), text("") }, "" },
                { "empty texts in between", { text(""), text("a"), text(""), text("b") }, "ab" },
                { "whitespace kept", { text(" a\n"), text("\n b ") }, " a\n\n b " },
                { "blocks without usable text", { text("a"), { type = "text" }, text(1),
                                                  { type = "thinking", thinking = "t" },
                                                  text("b") }, "ab" },
                { "image", { text("a"), image, text("b") }, "ab" },
                { "only an image", { image }, "" },
                { "tool_use", { text("a"), tool_use, text("b") }, "ab" },
                { "tool_use and image", { text("a"), image, tool_use, text("b") }, "ab" },
                -- with tool_calls, content is left out when there is no text
                { "tool_use and empty text", { text(""), tool_use }, nil },
                { "only tool_use", { tool_use }, nil },
            }
            for _, case in ipairs(cases) do
                local name, content, expected = case[1], case[2], case[3]
                local r = converter.convert_request({
                    model = "m", max_tokens = 100,
                    messages = {{ role = "assistant", content = content }},
                }, { var = {} })
                assert(#r.messages == 1, name .. ": one message")
                assert(r.messages[1].content == expected,
                       name .. ": " .. tostring(r.messages[1].content))
            end
            ngx.say("OK")
        }
    }
--- response_body
OK
--- no_error_log
[error]
unexpected non-table content block



=== TEST 2: joining assistant text blocks allocates in proportion to the text
--- config
    location /t {
        content_by_lua_block {
            local converter = require("apisix.plugins.ai-protocols.converters.anthropic-messages-to-openai-chat")

            local count = 1000
            local piece = string.rep("a", 100)
            local expected = string.rep(piece, count)

            local function run(name, extra_block)
                local content = {}
                for i = 1, count do
                    content[i] = { type = "text", text = piece }
                end
                table.insert(content, extra_block)
                local request = {
                    model = "m", max_tokens = 100,
                    messages = {{ role = "assistant", content = content }},
                }

                -- nothing is freed while the collector is stopped, so the growth
                -- is everything the conversion allocated
                collectgarbage()
                collectgarbage("stop")
                local before = collectgarbage("count")
                local r = converter.convert_request(request, { var = {} })
                local allocated = collectgarbage("count") - before
                collectgarbage("restart")

                assert(r.messages[1].content == expected, name .. ": content")
                -- the text is 100 KB; copying it again for every block takes 50 MB
                ngx.say(name, ": ", allocated < 5 * 1024 and "OK" or allocated .. " KB allocated")
            end

            run("text only", nil)
            run("text and tool_use", { type = "tool_use", id = "call_1", name = "do_it", input = {} })
        }
    }
--- response_body
text only: OK
text and tool_use: OK
--- no_error_log
[error]



=== TEST 3: skipped non-table content blocks are logged once, with their number
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local converter = require("apisix.plugins.ai-protocols.converters.anthropic-messages-to-openai-chat")

            local r = converter.convert_request(core.json.decode([[{
                "model": "m",
                "max_tokens": 100,
                "messages": [
                    {"role": "user", "content": ["foo", {"type": "text", "text": "a"}, 1]},
                    {"role": "assistant", "content": [{"type": "text", "text": "b"}, null, false,
                                                      {"type": "text", "text": "c"}]},
                    {"role": "user", "content": [2, 3]}
                ]
            }]]), { var = {} })

            assert(#r.messages == 3, "messages: " .. #r.messages)
            assert(#r.messages[1].content == 1, "one part left")
            assert(r.messages[1].content[1].text == "a", "first message")
            assert(r.messages[2].content == "bc", "second message")
            assert(r.messages[3].content == "", "third message")
            ngx.say("OK")
        }
    }
--- response_body
OK
--- grep_error_log eval
qr/(?:skipped \d+ )?unexpected non-table content block[^,]*, [^,]*/
--- grep_error_log_out
skipped 6 unexpected non-table content block(s) in Anthropic request, first: foo



=== TEST 4: tool_call arguments that fall back to empty input are logged once, with their number
--- config
    location /t {
        content_by_lua_block {
            local converter = require("apisix.plugins.ai-protocols.converters.anthropic-messages-to-openai-chat")

            local tool_calls = {}
            for i, arguments in ipairs({ "123", [[{"a":1}]], "{not valid json", "true" }) do
                tool_calls[i] = {
                    id = "call_" .. i,
                    type = "function",
                    ["function"] = { name = "do_it", arguments = arguments },
                }
            end
            local res = converter.convert_response({
                id = "msg_1",
                choices = {{
                    message = { content = "answer", tool_calls = tool_calls },
                    finish_reason = "tool_calls",
                }},
                usage = { prompt_tokens = 10, completion_tokens = 5 },
            }, { var = { llm_model = "gpt-4o" } })

            assert(#res.content == 5, "text and every call kept: " .. #res.content)
            for i = 1, 4 do
                local block = res.content[i + 1]
                assert(block.type == "tool_use" and block.id == "call_" .. i, "call " .. i)
                assert(block.input.a == (i == 2 and 1 or nil), "input " .. i)
            end
            ngx.say("OK")
        }
    }
--- response_body
OK
--- grep_error_log eval
qr/failed to decode tool_call arguments, using empty input[^,]*(?:, first error: [^,]*)?/
--- grep_error_log_out
failed to decode tool_call arguments, using empty input for 3 tool call(s), first error: not a JSON object
