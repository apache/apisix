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
local core = require("apisix.core")
local binding = require("apisix.plugins.ai-protocols.binding")

-- Field names match the NeuralTrust console snippet (api_key, endpoint,
-- direction, action, block_on, fail_open, fail_mode, timeout, ssl_verify,
-- payload_format, send_consumer_id, apply_transform). The default endpoint is
-- the public SaaS URL verified against a live collector. A transform verdict
-- is applied when apply_transform is true (the default).
local schema = {
    type = "object",
    properties = {
        api_key = {
            type = "string",
            minLength = 1,
            description = "NeuralTrust collector API key, sent as "
                          .. "'Authorization: Bearer'.",
        },
        endpoint = {
            type = "string",
            pattern = [[^https?://]],
            default = "https://trustguard.neuraltrust.ai/v1/evaluate",
            description = "Full TrustGuard evaluate URL. Override for a "
                          .. "regional or self-hosted data plane.",
        },
        direction = {
            type = "string",
            enum = { "input", "output", "both" },
            default = "input",
            description = "Which traffic to evaluate: input (request), "
                          .. "output (response), or both.",
        },
        action = {
            type = "string",
            enum = { "block", "alert" },
            default = "block",
            description = "How a verdict listed in block_on is handled: "
                          .. "block = deny the traffic; alert = log-only "
                          .. "shadow mode. Affects those verdicts only; "
                          .. "TrustGuard errors and timeouts stay governed "
                          .. "by fail_open even in alert mode.",
        },
        block_on = {
            type = "array",
            minItems = 1,
            uniqueItems = true,
            items = {
                type = "string",
                enum = { "block", "ask", "transform" },
            },
            default = { "block", "ask" },
            description = "TrustGuard statuses that deny the traffic. "
                          .. "allow, report and skip always pass. transform "
                          .. "is applied to the body when apply_transform is "
                          .. "true, unless listed here (then it is denied). "
                          .. "ask cannot prompt the caller, so the default "
                          .. "treats it as a block.",
        },
        apply_transform = {
            type = "boolean",
            default = true,
            description = "When TrustGuard returns status=transform and it "
                          .. "is not listed in block_on, rewrite the request "
                          .. "or response with transformed_payload. false = "
                          .. "log the verdict and forward the original body.",
        },
        fail_open = {
            type = "boolean",
            default = false,
            description = "On TrustGuard error/timeout: false = fail-closed "
                          .. "(deny), true = allow. A status of block caused "
                          .. "by guard_failed_closed is a verdict, not an "
                          .. "error, and follows block_on.",
        },
        fail_mode = binding.schema_property("skip"),
        timeout = {
            type = "integer",
            minimum = 1,
            default = 5000,
            description = "TrustGuard request timeout in milliseconds. "
                          .. "Live evaluate calls observed at 0.25-0.53s "
                          .. "fit the default.",
        },
        ssl_verify = {
            type = "boolean",
            default = true,
            description = "Verify the TLS certificate of the TrustGuard "
                          .. "endpoint.",
        },
        payload_format = {
            type = "string",
            enum = { "provider", "messages" },
            default = "provider",
            description = "provider: forward the client body as payload for "
                          .. "OpenAI Chat, OpenAI Responses and Anthropic "
                          .. "Messages (verified for a full OpenAI Chat "
                          .. "body). messages: forward {messages:[{role,"
                          .. "content}]} under payload. Other protocols "
                          .. "always use messages. A top-level messages "
                          .. "array is rejected by TrustGuard with HTTP 400.",
        },
        send_consumer_id = {
            type = "boolean",
            default = true,
            description = "Send consumer_id = the authenticated APISIX "
                          .. "consumer name, when one is present.",
        },
        session_id_header = {
            type = "string",
            minLength = 1,
            description = "If set, copy this request header into session_id. "
                          .. "The client can spoof the value.",
        },
        reveal_failure_categories = {
            type = "boolean",
            default = false,
            description = "Append signal.type of findings whose outcome is "
                          .. "block or ask to the deny message. Findings are "
                          .. "always summarized in the gateway log, without "
                          .. "evidence.",
        },
        deny_code = {
            type = "integer",
            minimum = 200,
            maximum = 599,
            default = 200,
            description = "HTTP status returned on a block. Defaults to 200 "
                          .. "so the refusal parses as a normal completion "
                          .. "in client SDKs.",
        },
        request_failure_message = {
            type = "string",
            default = "Request blocked by NeuralTrust TrustGuard",
            description = "Message returned when a request is blocked.",
        },
        response_failure_message = {
            type = "string",
            default = "Response blocked by NeuralTrust TrustGuard",
            description = "Message returned when an LLM response is blocked.",
        },
    },
    encrypt_fields = { "api_key" },
    required = { "api_key" },
}


local _M = {}


_M.schema = schema


function _M.check_schema(conf)
    return core.schema.check(schema, conf)
end


return _M
