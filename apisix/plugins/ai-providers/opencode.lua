--
-- Licensed to the Apache Software Foundation (ASF) under one or more
-- contributor license agreements.  See the NOTICE file distributed with
-- this work for additional information regarding copyright ownership.
-- The ASF licenses this file to You under the Apache License, Version 2.0
-- (the "License"); you may not use this file except in compliance with
-- the License.  You may obtain a copy of the License at
--
--     http://www.apache.org/licenses/LICENSE-2.0
--
-- Unless required by applicable law or agreed to in writing, software
-- distributed under the License is distributed on an "AS IS" BASIS,
-- WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
-- See the License for the specific language governing permissions and
-- limitations under the License.
--

local function rewrite_chat_request_body(body, override, force)
    if override.max_tokens then
        if force or body.max_tokens == nil then
            body.max_tokens = override.max_tokens
        end
    end
end


local function rewrite_responses_request_body(body, override, force)
    if override.max_tokens then
        if force or body.max_output_tokens == nil then
            body.max_output_tokens = override.max_tokens
        end
    end
end


local function rewrite_messages_request_body(body, override, force)
    if override.max_tokens then
        if force or body.max_tokens == nil then
            body.max_tokens = override.max_tokens
        end
    end
end


return require("apisix.plugins.ai-providers.base").new(
    {
        host = "opencode.ai",
        port = 443,
        capabilities = {
            ["openai-chat"] = {
                path = "/inference/openai/v1/chat/completions",
                rewrite_request_body = rewrite_chat_request_body,
            },
            ["openai-responses"] = {
                path = "/inference/openai/v1/responses",
                rewrite_request_body = rewrite_responses_request_body,
            },
            ["openai-embeddings"] = {
                path = "/inference/openai/v1/embeddings",
            },
            ["anthropic-messages"] = {
                path = "/inference/anthropic/v1/messages",
                rewrite_request_body = rewrite_messages_request_body,
            },
        },
    }
)
