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
local core       = require("apisix.core")
local schema_mod = require("apisix.plugins.ai-neuraltrust-guard.schema")
local client     = require("apisix.plugins.ai-neuraltrust-guard.client")
local protocols  = require("apisix.plugins.ai-protocols")
local binding    = require("apisix.plugins.ai-protocols.binding")

local ngx    = ngx
local ipairs = ipairs
local type   = type
local concat = table.concat

-- TrustGuard reads a full OpenAI Chat / Responses / Anthropic body from
-- `payload`. Other protocols have no verified provider mapping, so they are
-- sent as payload.messages. `transform` is logged and not applied.
local PROVIDER_PROTOCOLS = {
    ["openai-chat"] = true,
    ["openai-responses"] = true,
    ["anthropic-messages"] = true,
}

local KNOWN_STATUS = {
    allow = true,
    report = true,
    transform = true,
    ask = true,
    block = true,
    skip = true,
}


local _M = {
    version  = 0.1,
    priority = 1027,
    name     = "ai-neuraltrust-guard",
    schema   = schema_mod.schema,
}


function _M.check_schema(conf)
    return schema_mod.check_schema(conf)
end


local function blocks(conf, status)
    local list = conf.block_on
    if type(list) ~= "table" then
        return status == "block" or status == "ask"
    end
    for _, item in ipairs(list) do
        if item == status then
            return true
        end
    end
    return false
end


-- Client-facing categories: signal.type of findings that asked to block or
-- ask. evidence is never copied.
local function flagged_signals(findings)
    local parts = {}
    local seen = {}
    for _, finding in ipairs(findings or {}) do
        if type(finding) == "table" then
            local outcome = type(finding.outcome) == "table"
                and finding.outcome.action or nil
            local signal = type(finding.signal) == "table"
                and finding.signal.type or nil
            if type(signal) == "string" and signal ~= ""
                and (outcome == "block" or outcome == "ask")
                and not seen[signal]
            then
                seen[signal] = true
                core.table.insert(parts, signal)
            end
        end
    end
    return parts
end


local function deny_message(ctx, conf, message, findings)
    local proto = protocols.get(ctx.ai_client_protocol)
    if not proto or not proto.build_deny_response then
        core.log.error("ai-neuraltrust-guard: unsupported protocol: ",
                       ctx.ai_client_protocol or "unknown")
        return message
    end
    local text = message
    if conf.reveal_failure_categories then
        local parts = flagged_signals(findings)
        if #parts > 0 then
            text = text .. ". Flagged categories: " .. concat(parts, ", ")
        end
    end
    local usage = ctx.llm_raw_usage
        or (proto.empty_usage and proto.empty_usage())
        or { prompt_tokens = 0, completion_tokens = 0, total_tokens = 0 }
    return proto.build_deny_response({
        text = text,
        model = ctx.var.request_llm_model,
        usage = usage,
        stream = ctx.var.request_type == "ai_stream",
    })
end


local function normalize_messages(messages)
    local out = {}
    for _, message in ipairs(messages or {}) do
        if type(message) == "table" and type(message.role) == "string"
            and message.content ~= ""
        then
            core.table.insert(out, {
                role = message.role,
                content = message.content,
            })
        end
    end
    return setmetatable(out, core.json.array_mt)
end


local function messages_from_body(proto, body)
    local messages = normalize_messages(proto.get_messages(body))
    if #messages == 0 and proto.extract_request_content then
        local text = concat(proto.extract_request_content(body), " ")
        if text ~= "" then
            messages = setmetatable({ { role = "user", content = text } },
                                    core.json.array_mt)
        end
    end
    return messages
end


-- nil means there is nothing to evaluate and TrustGuard must not be called.
local function build_input_payload(conf, ctx, proto, body)
    local messages = messages_from_body(proto, body)
    if #messages == 0 then
        return nil
    end
    if conf.payload_format == "provider"
        and PROVIDER_PROTOCOLS[ctx.ai_client_protocol]
    then
        return body
    end
    return { messages = messages }
end


local function build_output_payload(text)
    return {
        messages = setmetatable({
            { role = "assistant", content = text },
        }, core.json.array_mt),
    }
end


local function log_verdict(label, result, blocking)
    local summary = client.summarize_findings(result.findings)
    local log_fn = core.log.info
    if blocking or result.status ~= "allow" then
        log_fn = core.log.warn
    end
    log_fn("ai-neuraltrust-guard: ", label,
           " verdict status=", result.status,
           " trace_id=", result.trace_id or "",
           " request_id=", result.request_id or "",
           " findings=", core.json.encode(summary))
end


-- Returns (deny_code, deny_body) when the traffic must be blocked.
local function moderate(ctx, conf, payload, direction, label, failure_message)
    if not payload then
        return
    end

    local result, err = client.evaluate(conf, ctx, payload, direction)
    if err then
        if conf.fail_open then
            core.log.warn("ai-neuraltrust-guard: ", err,
                          "; fail_open=true, allowing ", label)
            return
        end
        core.log.error("ai-neuraltrust-guard: ", err,
                       "; fail_open=false, blocking ", label)
        return conf.deny_code, deny_message(ctx, conf, failure_message)
    end

    if not KNOWN_STATUS[result.status] then
        local unexpected = "unexpected TrustGuard status: " .. result.status
        if conf.fail_open then
            core.log.warn("ai-neuraltrust-guard: ", unexpected,
                          "; fail_open=true, allowing ", label)
            return
        end
        core.log.error("ai-neuraltrust-guard: ", unexpected,
                       "; fail_open=false, blocking ", label)
        return conf.deny_code, deny_message(ctx, conf, failure_message)
    end

    local blocking = blocks(conf, result.status)
    log_verdict(label, result, blocking)

    if result.status == "transform" and not blocking then
        core.log.info("ai-neuraltrust-guard: transform verdict is not ",
                      "applied; transformed_payload ignored")
    end

    if not blocking or conf.action == "alert" then
        return
    end

    return conf.deny_code,
           deny_message(ctx, conf, failure_message, result.findings)
end


local function moderate_response(ctx, conf, text)
    return moderate(ctx, conf, build_output_payload(text), "output",
                    "response", conf.response_failure_message)
end


local function unsupported(conf, ctx, reason, body)
    local handled, code, err_body = binding.on_unsupported(
        conf.fail_mode, _M.name, ctx, reason, 500, body)
    if handled then
        return code, err_body
    end
end


function _M.access(conf, ctx)
    if not ctx.picked_ai_instance then
        return unsupported(conf, ctx,
            "no ai instance picked (request did not pass through "
            .. "ai-proxy/ai-proxy-multi)",
            "no ai instance picked, ai-neuraltrust-guard plugin must be "
            .. "used with ai-proxy or ai-proxy-multi plugin")
    end

    if conf.direction == "output" then
        return
    end

    local request_tab, err = core.request.get_json_request_body_table()
    if not request_tab then
        local reason = err
        if type(err) == "table" then
            reason = err.message or "unknown error"
        end
        reason = "failed to read request body: " .. (reason or "unknown error")
        return unsupported(conf, ctx, reason, reason)
    end

    local proto = protocols.get(ctx.ai_client_protocol)
    if not proto or not proto.get_messages then
        return unsupported(conf, ctx,
            "unsupported protocol: " .. (ctx.ai_client_protocol or "unknown"),
            "unsupported protocol: " .. (ctx.ai_client_protocol or "unknown"))
    end

    local payload = build_input_payload(conf, ctx, proto, request_tab)
    local code, message = moderate(ctx, conf, payload, "input", "request",
                                   conf.request_failure_message)
    if code then
        if ctx.var.request_type == "ai_stream" then
            core.response.set_header("Content-Type", "text/event-stream")
        else
            core.response.set_header("Content-Type", "application/json")
        end
        return code, message
    end
end


function _M.lua_body_filter(conf, ctx, headers, body)
    if conf.direction ~= "output" and conf.direction ~= "both" then
        return
    end

    if ngx.status >= 400 then
        return
    end

    if ctx.var.request_type == "ai_chat" then
        local text = ctx.var.llm_response_text
        if not text or text == "" then
            return
        end
        return moderate_response(ctx, conf, text)
    end

    if ctx.var.request_type ~= "ai_stream" then
        return
    end

    -- alert + fail_open lets tokens through live; a flagged verdict is logged.
    -- alert + fail-closed still buffers, so an error can deny the stream.
    if conf.action == "alert" and conf.fail_open then
        if ctx.var.llm_request_done and not ctx.neuraltrust_response_decided then
            ctx.neuraltrust_response_decided = "clean"
            local text = ctx.var.llm_response_text
            if text and text ~= "" then
                moderate_response(ctx, conf, text)
            else
                core.log.info("ai-neuraltrust-guard: alert mode could not ",
                              "scan the streamed response (no assembled ",
                              "completion)")
            end
        end
        return
    end

    local buffer = ctx.neuraltrust_response_buffer
    if not buffer then
        buffer = {}
        ctx.neuraltrust_response_buffer = buffer
    end

    if ctx.neuraltrust_response_decided then
        if ctx.neuraltrust_response_decided == "blocked" then
            return nil, ":\n\n"
        end
        return
    end

    buffer[#buffer + 1] = body or ""

    if not ctx.var.llm_request_done then
        -- Hold the chunk. "" is not flushed; nil would forward the original.
        return nil, ":\n\n"
    end

    local text = ctx.var.llm_response_text
    if text == "" then
        ctx.neuraltrust_response_decided = "clean"
        return nil, concat(buffer)
    end
    if not text then
        if conf.fail_open then
            core.log.warn("ai-neuraltrust-guard: streamed response ended ",
                          "without an assembled completion; ",
                          "fail_open=true, releasing unscanned")
            ctx.neuraltrust_response_decided = "clean"
            return nil, concat(buffer)
        end
        core.log.error("ai-neuraltrust-guard: streamed response ended ",
                       "without an assembled completion; ",
                       "fail_open=false, blocking response")
        ctx.neuraltrust_response_decided = "blocked"
        return ngx.OK, deny_message(ctx, conf, conf.response_failure_message)
    end

    local code, message = moderate_response(ctx, conf, text)
    if code then
        ctx.neuraltrust_response_decided = "blocked"
        return ngx.OK, message
    end

    ctx.neuraltrust_response_decided = "clean"
    return nil, concat(buffer)
end


return _M
