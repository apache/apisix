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

--- Anthropic Messages protocol adapter (client-side).
-- Handles detection and response parsing for the Anthropic Messages API
-- format. This adapter is for clients sending Anthropic-format requests.
--
-- Conversion logic (Anthropic↔OpenAI) lives in
-- ai-protocols/converters/anthropic-messages-to-openai-chat.lua.

local core = require("apisix.core")
local string_sub = string.sub
local uuid = require("resty.jit-uuid")
local sse = require("apisix.plugins.ai-transport.sse")
local table = table
local type = type
local ipairs = ipairs
local pairs = pairs

local _M = {}

local JSON_DECODE_OPTS = { null_as_nil = true }
-- Shared across frames; callers must treat SKIP_RESULT as read-only.
local SKIP_RESULT = { type = "skip" }


-- Anthropic reports cache tokens alongside input_tokens rather than inside it,
-- so add them back to get a prompt total with the same meaning as OpenAI's
-- prompt_tokens. Mirrors LiteLLM's AnthropicConfig.calculate_usage.
local function to_usage(raw)
    local cache_read = raw.cache_read_input_tokens or 0
    local cache_creation = raw.cache_creation_input_tokens or 0
    local prompt = (raw.input_tokens or 0) + cache_read + cache_creation
    local completion = raw.output_tokens or 0
    return {
        prompt_tokens = prompt,
        completion_tokens = completion,
        total_tokens = prompt + completion,
        cache_read_input_tokens = cache_read,
        cache_creation_input_tokens = cache_creation,
        reasoning_tokens = 0,
    }
end


-- message_delta usage is cumulative but may omit fields reported at
-- message_start (and some providers only report cache tokens there), so
-- merge the raw fields across events before computing usage. A later event
-- overwrites a field rather than adding to it, because the values are
-- cumulative: summing them would double-count.
local function merge_usage_fields(state, raw)
    if type(state) ~= "table" then
        return raw
    end
    local acc = state.anthropic_usage
    if not acc then
        acc = {}
        state.anthropic_usage = acc
    end
    for k, v in pairs(raw) do
        acc[k] = v
    end
    return acc
end


--- Detect whether the request matches the Anthropic Messages API format.
-- Uses URI suffix (/v1/messages) and body (valid JSON table).
function _M.matches(body, ctx)
    local uri = ctx.var and ctx.var.uri
    return uri and string_sub(uri, -12) == "/v1/messages" and type(body) == "table"
end


--- Check whether the request is a streaming request.
function _M.is_streaming(body)
    return body.stream == true
end



--- Parse a streaming SSE event in native Anthropic format.
-- Used when the provider natively supports Anthropic protocol.
function _M.parse_sse_event(event, ctx, state)
    if event.type == "content_block_delta" then
        local data, err = core.json.decode(event.data, JSON_DECODE_OPTS)
        if not data then
            core.log.warn("failed to decode SSE data: ", err)
            return SKIP_RESULT
        end
        if type(data.delta) == "table" and data.delta.type == "text_delta"
                and type(data.delta.text) == "string" then
            return {
                type = "delta",
                texts = { data.delta.text },
            }
        end
        return SKIP_RESULT

    elseif event.type == "content_block_start" then
        local data = core.json.decode(event.data, JSON_DECODE_OPTS)
        if data and type(data.content_block) == "table"
                and data.content_block.type == "tool_use" then
            return { type = "skip", has_tool_call = true }
        end
        return SKIP_RESULT

    elseif event.type == "message_delta" then
        local data, err = core.json.decode(event.data, JSON_DECODE_OPTS)
        if not data then
            core.log.warn("failed to decode message_delta: ", err)
            return SKIP_RESULT
        end
        if type(data.usage) == "table" then
            return {
                type = "usage",
                usage = to_usage(merge_usage_fields(state, data.usage)),
                raw_usage = data.usage,
            }
        end
        return SKIP_RESULT

    elseif event.type == "message_stop" then
        return { type = "done" }

    elseif event.type == "message_start" then
        local data = core.json.decode(event.data, JSON_DECODE_OPTS)
        if not data then
            return SKIP_RESULT
        end
        if type(data.message) == "table" and type(data.message.usage) == "table" then
            local usage = data.message.usage
            return {
                type = "usage",
                usage = to_usage(merge_usage_fields(state, usage)),
                raw_usage = usage,
            }
        end
        return SKIP_RESULT

    elseif event.type == "error" then
        local err_data = core.json.decode(event.data, JSON_DECODE_OPTS)
        local err_type = err_data and err_data.error and err_data.error.type or "unknown"
        local err_msg = err_data and err_data.error and err_data.error.message or "unknown"
        core.log.warn("Anthropic SSE error: type=", err_type, ", message=", err_msg)
        return { type = "done" }
    end

    return SKIP_RESULT
end


--- Extract response text from a native Anthropic response body.
function _M.extract_response_text(res_body)
    if type(res_body) ~= "table" then
        return nil
    end
    if type(res_body.content) == "table" then
        local contents = {}
        for _, block in ipairs(res_body.content) do
            if type(block) == "table" and block.type == "text"
                    and type(block.text) == "string" then
                core.table.insert(contents, block.text)
            end
        end
        if #contents > 0 then
            return table.concat(contents, " ")
        end
    end
    return nil
end


--- Build a non-streaming request from system prompt and user content.
function _M.build_simple_request(system_prompt, user_content, opts)
    local body = {
        messages = {{role = "user", content = user_content}},
        stream = false,
        max_tokens = (opts and opts.max_tokens) or 4096,
    }
    if system_prompt then
        body.system = system_prompt
    end
    if opts and opts.model then
        body.model = opts.model
    end
    return body
end


function _M.extract_usage(res_body)
    if type(res_body) ~= "table" or type(res_body.usage) ~= "table" then
        return nil, nil
    end
    local raw = res_body.usage
    return to_usage(raw), raw
end


--- Detect whether a non-streaming response contains tool calls.
function _M.has_tool_call(res_body)
    if type(res_body) ~= "table" or type(res_body.content) ~= "table" then
        return false
    end
    for _, block in ipairs(res_body.content) do
        if type(block) == "table" and block.type == "tool_use" then
            return true
        end
    end
    return false
end


--- Extract the end-user identifier from a request body.
function _M.extract_end_user_id(body)
    if type(body) ~= "table" then
        return nil
    end
    local meta = body.metadata
    if type(meta) == "table" and type(meta.user_id) == "string" then
        return meta.user_id
    end
    return nil
end


-- Append a single message's text (string content or text blocks) into `contents`.
local function append_message_text(contents, message)
    if type(message) ~= "table" then
        return
    end
    if type(message.content) == "string" then
        core.table.insert(contents, message.content)
    elseif type(message.content) == "table" then
        for _, block in ipairs(message.content) do
            if type(block) == "table" and block.type == "text"
                    and type(block.text) == "string" then
                core.table.insert(contents, block.text)
            end
        end
    end
end


--- Extract all text content from a request body for moderation.
function _M.extract_request_content(body)
    local contents = {}
    if type(body.messages) == "table" then
        for _, message in ipairs(body.messages) do
            append_message_text(contents, message)
        end
    end
    return contents
end


local function is_turn_role(message, roles)
    return type(message) == "table" and message.role ~= nil and roles[message.role]
end


-- Extract text from turn-role messages (user/tool) for request moderation.
-- `roles` is a set such as {user = true, tool = true} selecting which roles to
-- collect. mode "last" (default): only the last consecutive block of messages
-- whose role is in `roles` (the latest turn); mode "all": every such message.
-- The Anthropic system prompt lives in body.system and is handled separately by
-- extract_system_content.
function _M.extract_turn_content(body, mode, roles)
    local contents = {}
    if type(body.messages) ~= "table" then
        return contents
    end
    local messages = body.messages
    local start_idx = 1
    if mode ~= "all" then
        start_idx = nil
        for i = #messages, 1, -1 do
            if is_turn_role(messages[i], roles) then
                start_idx = i
            else
                break
            end
        end
        if not start_idx then
            return contents
        end
    end
    for i = start_idx, #messages do
        if is_turn_role(messages[i], roles) then
            append_message_text(contents, messages[i])
        end
    end
    return contents
end


-- Extract system-role text for request moderation. Anthropic carries the system
-- prompt in body.system (a string or an array of text blocks), not in messages.
function _M.extract_system_content(body)
    local contents = {}
    if type(body.system) == "string" then
        core.table.insert(contents, body.system)
    elseif type(body.system) == "table" then
        for _, block in ipairs(body.system) do
            if type(block) == "table" and block.type == "text"
                    and type(block.text) == "string" then
                core.table.insert(contents, block.text)
            end
        end
    end
    return contents
end


--- Get messages in canonical {role, content} format.
-- Anthropic content blocks are flattened to plain text.
function _M.get_messages(body)
    local messages = {}
    if type(body.system) == "string" then
        core.table.insert(messages, {role = "system", content = body.system})
    end
    if type(body.messages) == "table" then
        for _, message in ipairs(body.messages) do
            local texts = {}
            append_message_text(texts, message)
            if #texts > 0 then
                core.table.insert(messages, {
                    role = message.role,
                    content = table.concat(texts, " "),
                })
            end
        end
    end
    return messages
end


-- Join the non-empty strings, so empty fields never leave a bare separator.
local function join_texts(texts, sep)
    local non_empty = {}
    for _, text in ipairs(texts) do
        if text ~= "" then
            core.table.insert(non_empty, text)
        end
    end
    if #non_empty > 0 then
        return table.concat(non_empty, sep)
    end
end


-- Return the text of a document or search result block with its fields
-- separated by spaces. Encoded and remote document sources carry no inline text.
local function reference_text(block)
    if block.type ~= "document" and block.type ~= "search_result" then
        return nil
    end
    local parts = {}
    if type(block.title) == "string" then
        core.table.insert(parts, block.title)
    end
    if type(block.context) == "string" then
        core.table.insert(parts, block.context)
    end
    if block.type == "search_result" then
        append_message_text(parts, block)
    elseif type(block.source) == "table" then
        local source = block.source
        if source.type == "text" and type(source.data) == "string" then
            core.table.insert(parts, source.data)
        elseif source.type == "content" then
            append_message_text(parts, source)
        end
    end
    return join_texts(parts, " ")
end


-- Whether the OpenAI Chat converter turns the block into a media part, as
-- convert_media_block in converters/anthropic-messages-to-openai-chat.lua does.
local function is_converted_media(block)
    local source = block.source
    if type(source) ~= "table" then
        return false
    end
    if block.type ~= "image" and block.type ~= "document" then
        return false
    end
    if source.type == "base64" then
        return source.data and source.data ~= ""
    end
    return block.type == "image" and source.type == "url"
        and type(source.url) == "string" and source.url ~= ""
end


-- Adjacent text blocks are joined as the OpenAI Chat converter carries them:
-- directly for a text-only result, with spaces when the result also holds media.
-- Document and search result text, which the converter drops, stays in place as
-- separate words.
local function tool_result_text(block)
    if type(block.content) == "string" then
        return block.content
    end
    if type(block.content) ~= "table" then
        return nil
    end
    local sep = ""
    for _, item in ipairs(block.content) do
        if type(item) == "table" and is_converted_media(item) then
            sep = " "
            break
        end
    end
    local fragments = {}
    local run = {}
    for _, item in ipairs(block.content) do
        if type(item) == "table" then
            if item.type == "text" then
                if type(item.text) == "string" then
                    core.table.insert(run, item.text)
                end
            else
                local text = reference_text(item)
                if text then
                    core.table.insert(fragments, join_texts(run, sep) or "")
                    run = {}
                    core.table.insert(fragments, text)
                end
            end
        end
    end
    core.table.insert(fragments, join_texts(run, sep) or "")
    return join_texts(fragments, " ")
end


--- Get messages for prompt inspection, including tool results, document and
-- search result text, and array-form system prompts.
-- Each tool result becomes a "tool" message placed before the rest of its turn,
-- matching the OpenAI Chat form produced by the Anthropic converter.
function _M.get_guard_messages(body)
    local messages = {}
    local system = _M.extract_system_content(body)
    if #system > 0 then
        core.table.insert(messages, {role = "system", content = table.concat(system, " ")})
    end
    if type(body.messages) ~= "table" then
        return messages
    end

    for _, message in ipairs(body.messages) do
        local texts = {}
        if type(message) == "table" and type(message.content) == "table" then
            for _, block in ipairs(message.content) do
                if type(block) ~= "table" then
                    goto CONTINUE
                end
                if block.type == "tool_result" then
                    local text = tool_result_text(block)
                    if text and text ~= "" then
                        core.table.insert(messages, {role = "tool", content = text})
                    end
                elseif block.type == "text" and type(block.text) == "string" then
                    core.table.insert(texts, block.text)
                else
                    local text = reference_text(block)
                    if text then
                        core.table.insert(texts, text)
                    end
                end
                ::CONTINUE::
            end
        else
            append_message_text(texts, message)
        end
        if #texts > 0 then
            core.table.insert(messages, {
                role = message.role,
                content = table.concat(texts, " "),
            })
        end
    end
    return messages
end


--- Prepend messages to the request body.
function _M.prepend_messages(body, msgs)
    if not msgs or #msgs == 0 then return end
    if not body.messages then
        body.messages = {}
    end
    local new_messages = {}
    for _, msg in ipairs(msgs) do
        core.table.insert(new_messages, {role = msg.role, content = msg.content})
    end
    for _, msg in ipairs(body.messages) do
        core.table.insert(new_messages, msg)
    end
    body.messages = new_messages
end


--- Append messages to the request body.
function _M.append_messages(body, msgs)
    if not msgs or #msgs == 0 then return end
    if not body.messages then
        body.messages = {}
    end
    for _, msg in ipairs(msgs) do
        core.table.insert(body.messages, {role = msg.role, content = msg.content})
    end
end


--- Get raw request content for logging.
function _M.get_request_content(body)
    return body.messages
end
-- opts: {text, model, usage, stream}
function _M.build_deny_response(opts)
    if opts.stream then
        local message_start = {
            type = "message_start",
            message = {
                id = uuid.generate_v4(),
                type = "message",
                role = "assistant",
                model = opts.model,
                content = {},
                usage = opts.usage,
            },
        }
        local content_block_start = {
            type = "content_block_start",
            index = 0,
            content_block = { type = "text", text = "" },
        }
        local content_block_delta = {
            type = "content_block_delta",
            index = 0,
            delta = { type = "text_delta", text = opts.text },
        }
        local content_block_stop = {
            type = "content_block_stop",
            index = 0,
        }
        local message_delta = {
            type = "message_delta",
            delta = { stop_reason = "end_turn" },
            usage = opts.usage,
        }
        return sse.encode({ type = "message_start", data = core.json.encode(message_start) })
            .. sse.encode({ type = "content_block_start",
                            data = core.json.encode(content_block_start) })
            .. sse.encode({ type = "content_block_delta",
                            data = core.json.encode(content_block_delta) })
            .. sse.encode({ type = "content_block_stop",
                            data = core.json.encode(content_block_stop) })
            .. sse.encode({ type = "message_delta",
                            data = core.json.encode(message_delta) })
            .. sse.encode({ type = "message_stop", data = "{}" })
    else
        return core.json.encode({
            id = uuid.generate_v4(),
            type = "message",
            role = "assistant",
            model = opts.model,
            content = {{
                type = "text",
                text = opts.text,
            }},
            stop_reason = "end_turn",
            usage = opts.usage,
        })
    end
end


--- Build an empty usage object.
function _M.empty_usage()
    return { input_tokens = 0, output_tokens = 0 }
end


--- Message metadata can be appended after content blocks have closed.
function _M.build_moderation_event(opts)
    return {
        type = "message_delta",
        data = core.json.encode({
            type = "message_delta",
            delta = opts.delta,
            usage = _M.empty_usage(),
            risk_level = opts.risk_level,
            deny_message = opts.deny_message or "",
        }),
    }
end


--- Check if an SSE event is a data event (contains parseable content).
function _M.is_data_event(event)
    return event.type == "content_block_delta" or event.type == "message_delta"
end


function _M.is_error_event(event)
    return event.type == "error"
end


--- Check if an SSE event is the terminal/done event.
function _M.is_done_event(event)
    return event.type == "message_stop"
end


--- Build a terminal SSE event string.
function _M.build_done_event()
    return sse.encode({ type = "message_stop", data = "{}" })
end


return _M
