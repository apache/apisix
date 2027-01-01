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
-- sent as payload.messages. A status of `transform` is applied to the
-- request or response when apply_transform is true (the default).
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
-- get_messages flattens text parts and skips Anthropic tool_result blocks
-- (type ~= "text"). For provider format we still forward the original body
-- when it has messages, a system prompt, or tools, so those blocks reach
-- TrustGuard.
local function provider_body_has_content(body)
    if type(body) ~= "table" then
        return false
    end
    if type(body.messages) == "table" and #body.messages > 0 then
        return true
    end
    if type(body.system) == "string" and body.system ~= "" then
        return true
    end
    if type(body.system) == "table" and #body.system > 0 then
        return true
    end
    if type(body.tools) == "table" and #body.tools > 0 then
        return true
    end
    return false
end


local function build_input_payload(conf, ctx, proto, body)
    if conf.payload_format == "provider"
        and PROVIDER_PROTOCOLS[ctx.ai_client_protocol]
    then
        if provider_body_has_content(body) then
            return body
        end
        return nil
    end
    local messages = messages_from_body(proto, body)
    if #messages == 0 then
        return nil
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


-- Live TrustGuard returns transformed_payload in the same shape as the
-- request `payload` (messages, model, tools, stream, ...), with matched
-- values replaced by tokens such as [MASKED_CC], [MASKED_IBAN],
-- [MASKED_EMAIL]. A {input: "..."} payload is returned as {input: "..."}.
local function usable_input_transform(tp)
    return type(tp) == "table" and type(tp.messages) == "table"
end


local function text_from_transformed_payload(tp)
    if type(tp) ~= "table" then
        return nil
    end
    if type(tp.messages) == "table" then
        local fallback
        for _, message in ipairs(tp.messages) do
            if type(message) == "table"
                and type(message.content) == "string"
            then
                if message.role == "assistant" then
                    return message.content
                end
                fallback = message.content
            end
        end
        if fallback then
            return fallback
        end
    end
    if type(tp.input) == "string" and tp.input ~= "" then
        return tp.input
    end
    return nil
end


local function merge_transform(original, tp)
    local new_body = {}
    for key, value in pairs(original) do
        new_body[key] = value
    end
    for key, value in pairs(tp) do
        new_body[key] = value
    end
    return new_body
end


local function apply_request_transform(body, tp)
    if not usable_input_transform(tp) then
        return nil, "transformed_payload is missing messages"
    end
    local encoded, err = core.json.encode(merge_transform(body, tp))
    if not encoded then
        return nil, err or "failed to encode transformed request"
    end
    ngx.req.set_body_data(encoded)
    return true
end


local function rewrite_response_json(raw_body, old_text, new_text)
    local tab = core.json.decode(raw_body, { null_as_nil = true })
    if type(tab) ~= "table" then
        return nil
    end
    local replaced = false
    if type(tab.choices) == "table" then
        for _, choice in ipairs(tab.choices) do
            if type(choice) == "table"
                and type(choice.message) == "table"
                and choice.message.content == old_text
            then
                choice.message.content = new_text
                replaced = true
            end
        end
    end
    if not replaced and type(tab.content) == "table" then
        for _, block in ipairs(tab.content) do
            if type(block) == "table" and block.type == "text"
                and block.text == old_text
            then
                block.text = new_text
                replaced = true
            end
        end
    end
    if not replaced then
        return nil
    end
    return core.json.encode(tab)
end


local function completion_body(ctx, text)
    local proto = protocols.get(ctx.ai_client_protocol)
    if not proto or not proto.build_deny_response then
        return nil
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


local function transform_apply_failed(ctx, conf, label, err, failure_message)
    if conf.fail_open then
        core.log.warn("ai-neuraltrust-guard: cannot apply transform on ",
                      label, ": ", err,
                      "; fail_open=true, forwarding original")
        return
    end
    core.log.error("ai-neuraltrust-guard: cannot apply transform on ",
                   label, ": ", err,
                   "; fail_open=false, blocking ", label)
    return conf.deny_code, deny_message(ctx, conf, failure_message)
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

    if result.status == "transform" and not blocking
        and conf.action ~= "alert"
    then
        if conf.apply_transform ~= false then
            ctx.neuraltrust_transform = result.transformed_payload
            ctx.neuraltrust_transform_label = label
        else
            core.log.info("ai-neuraltrust-guard: transform verdict is not ",
                          "applied; apply_transform=false")
        end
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

    local tp = ctx.neuraltrust_transform
    if tp then
        ctx.neuraltrust_transform = nil
        local ok, err = apply_request_transform(request_tab, tp)
        if not ok then
            return transform_apply_failed(ctx, conf, "request", err,
                                          conf.request_failure_message)
        end
        core.log.info("ai-neuraltrust-guard: applied input transform")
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
        local code, message = moderate_response(ctx, conf, text)
        if code then
            return code, message
        end
        local tp = ctx.neuraltrust_transform
        if not tp then
            return
        end
        ctx.neuraltrust_transform = nil
        local new_text = text_from_transformed_payload(tp)
        if not new_text then
            return transform_apply_failed(ctx, conf, "response",
                "transformed_payload has no assistant text",
                conf.response_failure_message)
        end
        local rewritten = rewrite_response_json(body, text, new_text)
        if not rewritten then
            rewritten = completion_body(ctx, new_text)
        end
        if not rewritten then
            return transform_apply_failed(ctx, conf, "response",
                "failed to encode transformed response",
                conf.response_failure_message)
        end
        core.log.info("ai-neuraltrust-guard: applied output transform")
        return nil, rewritten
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

    local tp = ctx.neuraltrust_transform
    if tp then
        ctx.neuraltrust_transform = nil
        local new_text = text_from_transformed_payload(tp)
        if not new_text then
            local fail_code, fail_body = transform_apply_failed(ctx, conf,
                "response", "transformed_payload has no assistant text",
                conf.response_failure_message)
            if fail_code then
                ctx.neuraltrust_response_decided = "blocked"
                return ngx.OK, fail_body
            end
            ctx.neuraltrust_response_decided = "clean"
            return nil, concat(buffer)
        end
        local rewritten = completion_body(ctx, new_text)
        if not rewritten then
            local fail_code, fail_body = transform_apply_failed(ctx, conf,
                "response", "failed to encode transformed response",
                conf.response_failure_message)
            if fail_code then
                ctx.neuraltrust_response_decided = "blocked"
                return ngx.OK, fail_body
            end
            ctx.neuraltrust_response_decided = "clean"
            return nil, concat(buffer)
        end
        core.log.info("ai-neuraltrust-guard: applied output transform")
        ctx.neuraltrust_response_decided = "transformed"
        return ngx.OK, rewritten
    end

    ctx.neuraltrust_response_decided = "clean"
    return nil, concat(buffer)
end


return _M
