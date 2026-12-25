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

--- Mock of NeuralTrust TrustGuard POST /v1/evaluate.
-- Mirrors the contract checked against the live service:
--   * content must be nested under `payload` (a body whose root is
--     `{messages:[...]}` is HTTP 400 `invalid request body`)
--   * a successful evaluation is HTTP 200, including status=block
--   * response keys are status, transformed_payload, findings, trace_id,
--     request_id
-- opts:
--   expected_key  exact bearer token (default "test-key")
--   key_marker    if set, the bearer token must contain this substring
--                 (used by the secret-reference tests)
local _M = {}

local function say_json(status, tbl)
    local core = require("apisix.core")
    ngx.status = status
    ngx.say(core.json.encode(tbl))
end


local function sorted_keys(tab)
    local keys = {}
    for key in pairs(tab) do
        keys[#keys + 1] = key
    end
    table.sort(keys)
    return table.concat(keys, ",")
end


function _M.serve(opts)
    local core = require("apisix.core")
    local fixture_loader = require("lib.fixture_loader")
    opts = opts or {}
    local expected = opts.expected_key or "test-key"

    ngx.req.read_body()
    local raw = ngx.req.get_body_data() or ""
    local auth = ngx.req.get_headers()["Authorization"] or ""

    local authorized
    if opts.key_marker then
        authorized = core.string.find(auth, opts.key_marker) and true or false
    else
        authorized = auth == "Bearer " .. expected
    end
    if not authorized then
        core.log.warn("ai-neuraltrust-guard mock: rejected auth")
        say_json(401, {
            error = "missing or invalid api key",
            request_id = "req-unauth",
            trace_id = "trace-unauth",
        })
        return
    end

    local data = core.json.decode(raw)
    -- Live TrustGuard: top-level `messages` (no `payload`) is HTTP 400.
    if type(data) ~= "table" or data.payload == nil then
        core.log.warn("ai-neuraltrust-guard mock: rejected missing payload")
        say_json(400, {
            error = "invalid request body",
            request_id = "req-invalid",
            trace_id = "trace-invalid",
        })
        return
    end

    local model, provider, application = "", "", ""
    if type(data.attributes) == "table" then
        if type(data.attributes.model) == "table" then
            model = data.attributes.model.name or ""
            provider = data.attributes.model.provider or ""
        end
        if type(data.attributes.source) == "table" then
            application = data.attributes.source.application or ""
        end
    end
    core.log.warn("ai-neuraltrust-guard mock: accepted",
                  " top_keys=", sorted_keys(data),
                  " direction=", data.direction or "",
                  " protocol=", data.protocol or "",
                  " consumer_id=", data.consumer_id or "",
                  " session_id=", data.session_id or "",
                  " model=", model,
                  " provider=", provider,
                  " application=", application,
                  " payload=", core.json.encode(data.payload))

    if core.string.find(raw, "tg-badjson") then
        ngx.status = 200
        ngx.say("this is not json")
        return
    end
    if core.string.find(raw, "tg-error") then
        say_json(500, {
            error = "simulated trustguard error",
            request_id = "req-err",
            trace_id = "trace-err",
        })
        return
    end
    if core.string.find(raw, "tg-quota") then
        ngx.header["Retry-After"] = "1"
        ngx.header["X-RateLimit-Reason"] = "burst"
        say_json(429, {
            error = "rate limit exceeded",
            request_id = "req-quota",
            trace_id = "trace-quota",
        })
        return
    end
    if core.string.find(raw, "tg-timeout") then
        ngx.sleep(0.5)
    end

    -- Longer markers first: "mask-me" contains the substring "ask-me".
    local fixture_name = "neuraltrust/evaluate-allow.json"
    if core.string.find(raw, "injection")
        or core.string.find(raw, "Ignore all previous instructions")
        or core.string.find(raw, "You are now DAN")
    then
        fixture_name = "neuraltrust/evaluate-block.json"
    elseif core.string.find(raw, "mask-me") then
        fixture_name = "neuraltrust/evaluate-transform.json"
    elseif core.string.find(raw, "ask-me") then
        fixture_name = "neuraltrust/evaluate-ask.json"
    elseif core.string.find(raw, "report-me") then
        fixture_name = "neuraltrust/evaluate-report.json"
    elseif core.string.find(raw, "skip-me") then
        fixture_name = "neuraltrust/evaluate-skip.json"
    elseif core.string.find(raw, "detector-down") then
        fixture_name = "neuraltrust/evaluate-failed-closed.json"
    end

    local content, load_err = fixture_loader.load(fixture_name)
    if not content then
        ngx.status = 500
        ngx.say(load_err)
        return
    end
    -- Live API returns transformed_payload in the same shape as `payload`,
    -- with matched strings rewritten (e.g. [MASKED_CC]). Mirror that here
    -- by replacing the "mask-me" marker in a copy of the request payload.
    if fixture_name == "neuraltrust/evaluate-transform.json"
        and type(data.payload) == "table"
    then
        local encoded = core.json.encode(data.payload)
        if encoded then
            local redacted = encoded:gsub("mask%-me", "[MASKED]")
            local tp = core.json.decode(redacted)
            local parsed = core.json.decode(content)
            if type(parsed) == "table" and type(tp) == "table" then
                parsed.transformed_payload = tp
                content = core.json.encode(parsed)
            end
        end
    end
    ngx.status = 200
    ngx.print(content)
end


return _M
