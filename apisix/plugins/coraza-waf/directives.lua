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

-- Translates a coraza-waf plugin configuration into SecLang directives. The
-- text is deterministic for a given configuration, so it is also the key of
-- the per-worker rule set cache.
local re_find = ngx.re.find
local ipairs = ipairs
local tonumber = tonumber
local str_find = string.find
local str_lower = string.lower
local str_match = string.match
local str_gmatch = string.gmatch
local concat = table.concat

local DEFAULT_MAX_SIZE = 131072
local DEFAULT_MAX_ARGS = 1000
-- Coraza's default
local DEFAULT_MAX_JSON_DEPTH = 1024
-- IDs of the budget checkpoints of lua-resty-coraza-waf
local RESERVED_ID_MIN = 2147483000

local _M = {
    DEFAULT_MAX_SIZE = DEFAULT_MAX_SIZE,
    DEFAULT_MAX_ARGS = DEFAULT_MAX_ARGS,
    DEFAULT_MAX_JSON_DEPTH = DEFAULT_MAX_JSON_DEPTH,
}


local function parse_range(s)
    local lo, hi = str_match(s, "^(%d+)%-(%d+)$")
    if lo then
        return tonumber(lo), tonumber(hi)
    end
    local id = tonumber(s)
    return id, id
end
_M.parse_range = parse_range


-- Returns nil when the rule is allowed, or the reason it is rejected.
function _M.check_custom_rule(rule)
    if str_find(rule, "[\r\n]") then
        return "must not contain line breaks"
    end

    local lower = str_lower(rule)
    local directive = str_match(lower, "^%s*(%S+)")
    if directive ~= "secrule" and directive ~= "secaction"
       and directive ~= "secmarker" then
        return "must start with SecRule, SecAction or SecMarker"
    end

    if re_find(rule, [[ctl\s*:\s*(ruleengine|requestbody)]], "joi") then
        return "must not change the rule engine or the request body handling"
    end

    -- no file, network or process access, nor audit or debug logs, while
    -- requests are inspected
    local op = re_find(rule, [[@(rbl|inspectFile|pmFromFile|pmf|ipMatchFromFile|]]
                             .. [[ipMatchF|validateDTD|validateSchema|geoLookup)\b]], "joi")
    if op then
        return "must not use operators that read files or the network"
    end
    if re_find(rule, [[ctl\s*:\s*(audit|debugLog)]], "joi") then
        return "must not change the audit or debug log"
    end

    if str_find(rule, "CORAZA_WAF_BUDGET", 1, true) then
        return "must not use the reserved name CORAZA_WAF_BUDGET"
    end

    for id in str_gmatch(lower, "%f[%w]id%s*:%s*['\"]?(%d+)") do
        local n = tonumber(id)
        if n >= 900000 and n <= 999999 then
            return "rule id " .. id .. " is reserved for the OWASP CRS"
        end
        if n >= RESERVED_ID_MIN then
            return "rule id " .. id .. " is reserved"
        end
    end

    return nil
end


local function get(t, key, default)
    if t and t[key] ~= nil then
        return t[key]
    end
    return default
end


function _M.build(conf)
    local crs = conf.crs or {}
    local body = conf.request_body or {}
    local crs_enabled = get(crs, "enable", true)
    local max_size = get(body, "max_size", DEFAULT_MAX_SIZE)

    local d = {
        "Include @coraza.conf-recommended",
        get(body, "inspect", true) and "SecRequestBodyAccess On"
                                    or "SecRequestBodyAccess Off",
        -- the plugin cuts the body to max_size, so Coraza never hits its own limit
        "SecRequestBodyLimit " .. (max_size + 1),
        "SecRequestBodyInMemoryLimit " .. (max_size + 1),
        "SecRequestBodyLimitAction ProcessPartial",
        "SecResponseBodyAccess Off",
        "SecAuditEngine Off",
        "SecArgumentsLimit " .. get(conf, "max_args", DEFAULT_MAX_ARGS),
        "SecRequestBodyJsonDepthLimit "
            .. get(conf, "max_json_depth", DEFAULT_MAX_JSON_DEPTH),
    }

    if crs_enabled then
        local pl = get(crs, "paranoia_level", 1)
        local dpl = get(crs, "detection_paranoia_level", pl)
        local threshold = get(crs, "inbound_anomaly_score_threshold", 5)
        d[#d + 1] = "Include @crs-setup.conf.example"
        d[#d + 1] = 'SecAction "id:900000,phase:1,pass,nolog,t:none,'
                    .. 'setvar:tx.blocking_paranoia_level=' .. pl .. '"'
        d[#d + 1] = 'SecAction "id:900001,phase:1,pass,nolog,t:none,'
                    .. 'setvar:tx.detection_paranoia_level=' .. dpl .. '"'
        d[#d + 1] = 'SecAction "id:900110,phase:1,pass,nolog,t:none,'
                    .. 'setvar:tx.inbound_anomaly_score_threshold=' .. threshold .. '"'
    end

    -- before the CRS, so that runtime exclusions (ctl:ruleRemoveById) apply
    -- to the CRS rules of the same transaction
    for _, rule in ipairs(conf.custom_rules or {}) do
        d[#d + 1] = rule
    end

    if crs_enabled then
        d[#d + 1] = "Include @owasp_crs/*.conf"

        local ids = crs.disabled_rule_ids
        if ids and #ids > 0 then
            d[#d + 1] = "SecRuleRemoveById " .. concat(ids, " ")
        end

        for _, tag in ipairs(crs.disabled_rule_tags or {}) do
            d[#d + 1] = "SecRuleRemoveByTag " .. tag
        end

        -- Coraza (up to 3.8.1 at least) stops at the first single ID of a
        -- SecRuleUpdateTargetById line, so every ID or range gets its own line
        for _, excl in ipairs(crs.target_exclusions or {}) do
            for _, id in ipairs(excl.rule_ids) do
                local lo, hi = parse_range(id)
                if lo == hi then
                    id = lo
                end
                d[#d + 1] = "SecRuleUpdateTargetById " .. id
                            .. ' "!' .. excl.target .. '"'
            end
        end
    end

    -- last, so that nothing above can change the configured engine mode
    d[#d + 1] = "SecRuleEngine DetectionOnly"

    return concat(d, "\n")
end


return _M
