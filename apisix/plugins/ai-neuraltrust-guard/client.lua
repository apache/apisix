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
local http = require("resty.http")

local type = type
local ipairs = ipairs
local sub = string.sub
local find = string.find
local lower = string.lower

local _M = {}

local MAX_LOG_TEXT = 256


-- Drop control characters and cap length before a value is sent or logged.
local function clean_id(value)
    if type(value) ~= "string" or value == "" then
        return nil
    end
    if find(value, "%c") then
        return nil
    end
    if #value > MAX_LOG_TEXT then
        return sub(value, 1, MAX_LOG_TEXT)
    end
    return value
end


local function header_value(headers, name)
    if type(headers) ~= "table" then
        return nil
    end
    local value = headers[name] or headers[lower(name)]
    if type(value) == "table" then
        value = value[1]
    end
    if type(value) ~= "string" or value == "" then
        return nil
    end
    return value
end


local function nonempty(tab)
    return next(tab) ~= nil
end


-- Documented attribute keys only. Unknown top-level fields are HTTP 400.
local function build_attributes(ctx)
    local attributes = {
        source = { application = "apache-apisix" },
    }
    local model = {}
    local name = ctx.var and ctx.var.request_llm_model or nil
    if type(name) == "string" and name ~= "" then
        model.name = name
    end
    local instance = ctx.picked_ai_instance
    if type(instance) == "table" and type(instance.provider) == "string"
        and instance.provider ~= ""
    then
        model.provider = instance.provider
    end
    if nonempty(model) then
        attributes.model = model
    end
    return attributes
end


local function clip(text)
    if type(text) ~= "string" or text == "" then
        return nil
    end
    if #text > MAX_LOG_TEXT then
        return sub(text, 1, MAX_LOG_TEXT)
    end
    return text
end


-- TrustGuard error bodies are {error, trace_id, request_id}. 429 also sets
-- X-RateLimit-Reason. The prompt is not copied into the log.
local function summarize_http_error(res)
    local err_text, trace_id, request_id
    if type(res.body) == "string" and res.body ~= "" then
        local data = core.json.decode(res.body, { null_as_nil = true })
        if type(data) == "table" then
            err_text = clip(data.error)
            trace_id = type(data.trace_id) == "string" and data.trace_id or nil
            request_id = type(data.request_id) == "string"
                and data.request_id or nil
        end
    end
    local msg = "TrustGuard returned status " .. res.status
    if err_text then
        msg = msg .. ", error: " .. err_text
    end
    if trace_id then
        msg = msg .. ", trace_id: " .. trace_id
    end
    if request_id then
        msg = msg .. ", request_id: " .. request_id
    end
    local reason = header_value(res.headers, "X-RateLimit-Reason")
    if reason then
        msg = msg .. ", rate_limit_reason: " .. reason
    end
    return msg
end


-- Findings can carry evidence (PII, secrets). Keep only the audit fields.
function _M.summarize_findings(findings)
    local summary = {}
    for _, finding in ipairs(findings or {}) do
        if type(finding) == "table" then
            local source = type(finding.source) == "table" and finding.source
                or {}
            local signal = type(finding.signal) == "table" and finding.signal
                or {}
            local outcome = type(finding.outcome) == "table" and finding.outcome
                or {}
            core.table.insert(summary, {
                plugin = source.plugin,
                detector_name = source.detector_name,
                signal_type = signal.type,
                confidence = signal.confidence,
                action = outcome.action,
                not_executed = finding.not_executed == true,
            })
        end
    end
    return setmetatable(summary, core.json.array_mt)
end


-- POST {endpoint} with Authorization: Bearer <collector key>.
-- `payload` is the provider body or {messages=...}; it is always nested
-- under `payload`. A bare top-level `messages` array is HTTP 400.
--
-- On success returns {status, findings, trace_id, request_id,
-- transformed_payload}. A completed evaluation is HTTP 200 even when status
-- is block. Timeout, connection failure, non-200, invalid JSON or a missing
-- status return nil + an error string. No retries.
function _M.evaluate(conf, ctx, payload, direction)
    local body = {
        payload = payload,
        direction = direction,
        protocol = "llm",
        attributes = build_attributes(ctx),
    }
    if conf.send_consumer_id ~= false then
        local consumer_id = clean_id(ctx.consumer_name)
        if consumer_id then
            body.consumer_id = consumer_id
        end
    end
    if type(conf.session_id_header) == "string" and conf.session_id_header ~= ""
    then
        local session_id = clean_id(core.request.header(ctx,
                                                        conf.session_id_header))
        if session_id then
            body.session_id = session_id
        end
    end

    local headers = {
        ["Content-Type"] = "application/json",
        ["Authorization"] = "Bearer " .. conf.api_key,
    }

    local httpc = http.new()
    httpc:set_timeout(conf.timeout)

    local res, err = httpc:request_uri(conf.endpoint, {
        method = "POST",
        body = core.json.encode(body),
        headers = headers,
        ssl_verify = conf.ssl_verify,
    })
    if not res then
        return nil, "failed to request TrustGuard: " .. (err or "unknown error")
    end
    if res.status ~= 200 then
        return nil, summarize_http_error(res)
    end

    local data, decode_err = core.json.decode(res.body, { null_as_nil = true })
    if type(data) ~= "table" then
        return nil, "failed to decode TrustGuard response: "
            .. (decode_err or "expected a JSON object")
    end
    if type(data.status) ~= "string" or data.status == "" then
        local msg = "TrustGuard response missing status"
        if type(data.trace_id) == "string" then
            msg = msg .. ", trace_id: " .. data.trace_id
        end
        if type(data.request_id) == "string" then
            msg = msg .. ", request_id: " .. data.request_id
        end
        return nil, msg
    end

    return {
        status = data.status,
        findings = type(data.findings) == "table" and data.findings or nil,
        trace_id = type(data.trace_id) == "string" and data.trace_id or nil,
        request_id = type(data.request_id) == "string" and data.request_id
            or nil,
        -- Parsed for a future phase. This plugin does not apply it.
        transformed_payload = data.transformed_payload,
    }
end


return _M
