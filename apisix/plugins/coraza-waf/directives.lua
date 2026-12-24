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

-- Checks the directives of a coraza-waf plugin configuration and appends the
-- settings the plugin owns. The text is deterministic for a given
-- configuration, so it is also the key of the per-worker rule set cache.
local re_find = ngx.re.find
local re_gmatch = ngx.re.gmatch
local ipairs = ipairs
local tonumber = tonumber
local str_find = string.find
local str_lower = string.lower
local str_match = string.match
local str_gmatch = string.gmatch
local concat = table.concat
local math_huge = math.huge

local DEFAULT_MAX_SIZE = 131072
-- IDs and name of the budget checkpoints of lua-resty-coraza-waf
local RESERVED_ID_MIN = 2147483000
local RESERVED_NAME = "coraza_waf_budget"

local DEFAULT_DIRECTIVES = {
    "Include @coraza.conf-recommended",
    "Include @crs-setup.conf.example",
    "Include @owasp_crs/*.conf",
}

local _M = {
    DEFAULT_MAX_SIZE = DEFAULT_MAX_SIZE,
    DEFAULT_DIRECTIVES = DEFAULT_DIRECTIVES,
}

-- directives that load rules
local LOADS_RULES = { secrule = true, secaction = true, include = true }

local ALLOWED = {
    secrule = true,
    secaction = true,
    secmarker = true,
    secdefaultaction = true,
    secruleremovebyid = true,
    secruleremovebytag = true,
    secruleremovebymsg = true,
    secruleupdatetargetbyid = true,
    secruleupdatetargetbytag = true,
    secruleupdatetargetbymsg = true,
    secruleupdateactionbyid = true,
    secargumentslimit = true,
    secrequestbodyjsondepthlimit = true,
    seccomponentsignature = true,
    include = true,
}

-- the files embedded in the library
local INCLUDES = {
    "^@coraza%.conf%-recommended$",
    "^@crs%-setup%.conf%.example$",
    "^@owasp_crs/[%w_.*-]+%.conf$",
}


local function check_include(path)
    for _, pattern in ipairs(INCLUDES) do
        if str_match(path, pattern) then
            return true
        end
    end
end


-- whether IDs and ID ranges, such as "1 942000-942999", overlap [min, max]
local function names_ids(args, min, max)
    for lo, hi in str_gmatch(args, "(%d+)%-?(%d*)") do
        lo = tonumber(lo)
        hi = tonumber(hi) or lo
        if lo <= max and hi >= min then
            return true
        end
    end
end


local function names_reserved_id(directive, args, line)
    if directive == "secruleremovebyid" then
        if names_ids(args, RESERVED_ID_MIN, math_huge) then
            return true
        end
    elseif directive == "secruleupdatetargetbyid" or directive == "secruleupdateactionbyid" then
        if names_ids(str_match(args, "^%S*"), RESERVED_ID_MIN, math_huge) then
            return true
        end
    end
    local it = re_gmatch(line, [[ctl\s*:\s*['"]?\s*ruleRemove(?:Target)?ById\s*=\s*([0-9-]+)]],
                         "joi")
    if it then
        for m in it do
            if names_ids(m[1], RESERVED_ID_MIN, math_huge) then
                return true
            end
        end
    end
    for id in str_gmatch(str_lower(line), "%f[%w]id%s*:%s*['\"]?%+?(%d+)") do
        if tonumber(id) >= RESERVED_ID_MIN then
            return true
        end
    end
end


-- Returns nil when the directive is allowed, or the reason it is rejected.
-- crs is "after" when a later directive includes CRS rules, "before" when
-- only earlier ones do.
local function check_directive(line, crs)
    if str_find(line, "[\r\n]") then
        return "must not contain line breaks"
    end

    local name, args = str_match(line, "^%s*(%S+)%s*(.-)%s*$")
    local directive = name and str_lower(name)
    if not directive then
        return "must not be empty"
    end
    if str_find(directive, "^#") then
        return nil
    end

    if directive == "secruleengine" then
        return "must not set the rule engine, see mode"
    end
    if str_find(directive, "^secrequestbody") and directive ~= "secrequestbodyjsondepthlimit" then
        return "must not set the request body handling, see max_body_size"
    end
    if not ALLOWED[directive] then
        return name .. " is not allowed"
    end

    if directive == "include" then
        if not check_include(args) then
            return "must include @coraza.conf-recommended, "
                   .. "@crs-setup.conf.example or @owasp_crs/<file>.conf"
        end
        return nil
    end

    -- a removal applies to the rules loaded before it only
    if crs == "after" and (directive == "secruleremovebyid" and names_ids(args, 900000, 999999)
                           or directive == "secruleremovebytag"
                           or directive == "secruleremovebymsg") then
        return "must follow the last Include @owasp_crs/..., the CRS rules it removes"
               .. " are not loaded before it"
    end

    -- Coraza strips the quotes around a ctl value
    if re_find(line, [[ctl\s*:\s*['"]?\s*(ruleEngine\s*=\s*['"]?\s*on\b|requestBodyAccess|]]
                     .. [[requestBodyLimit)]], "joi") then
        return "must not turn on the rule engine nor change the request body handling"
    end

    -- no file, network or process access, nor audit or debug logs, while
    -- requests are inspected
    local op = re_find(line, [[@(rbl|inspectFile|pmFromFile|pmf|ipMatchFromFile|]]
                             .. [[ipMatchF|validateDTD|validateSchema|geoLookup)\b]], "joi")
    if op then
        return "must not use operators that read files or the network"
    end
    if re_find(line, [[ctl\s*:\s*['"]?\s*(audit|debugLog)]], "joi") then
        return "must not change the audit or debug log"
    end

    if str_find(str_lower(line), RESERVED_NAME, 1, true) then
        return "must not use the reserved name CORAZA_WAF_BUDGET"
    end
    if names_reserved_id(directive, args, line) then
        return "must not use the rule IDs from " .. RESERVED_ID_MIN .. ", reserved"
    end

    return nil
end


-- Returns nil when the directives are allowed, or the reason they are
-- rejected. skip(line) tells to leave out a line that is checked later, such
-- as a $secret:// reference.
function _M.check(lines, skip)
    local crs_at, loads_rules
    for i, line in ipairs(lines) do
        if re_find(line, [[^\s*include\s+@owasp_crs/]], "joi") then
            crs_at = i
        end
    end

    for i, line in ipairs(lines) do
        if skip and skip(line) then
            -- a reference may load rules
            loads_rules = true
        else
            local crs = crs_at and (i > crs_at and "before" or "after")
            local err = check_directive(line, crs)
            if err then
                return "directives[" .. i .. "] " .. err
            end
            local directive = str_match(line, "^%s*(%S+)")
            if LOADS_RULES[str_lower(directive)] then
                loads_rules = true
            end
        end
    end
    if not loads_rules then
        return "directives load no rules: add SecRule, SecAction or Include"
    end
end


function _M.build(conf)
    local d = {}
    for i, line in ipairs(conf.directives or DEFAULT_DIRECTIVES) do
        -- the library adds its budget checkpoints to the exact line
        -- "Include @owasp_crs/*.conf", and Coraza takes the text after the
        -- first space as the path
        local name, path = str_match(line, "^%s*(%S+)%s+(.-)%s*$")
        if name and str_lower(name) == "include" then
            line = "Include " .. path
        end
        d[i] = line
    end

    -- after the directives of the configuration, so that they cannot change
    -- what the plugin owns; the plugin cuts the body to max_body_size, so
    -- Coraza never hits its own limit
    local max_size = conf.max_body_size or DEFAULT_MAX_SIZE
    d[#d + 1] = max_size > 0 and "SecRequestBodyAccess On" or "SecRequestBodyAccess Off"
    d[#d + 1] = "SecRequestBodyLimit " .. (max_size + 1)
    d[#d + 1] = "SecRequestBodyInMemoryLimit " .. (max_size + 1)
    d[#d + 1] = "SecRequestBodyLimitAction ProcessPartial"
    d[#d + 1] = "SecResponseBodyAccess Off"
    d[#d + 1] = "SecAuditEngine Off"
    d[#d + 1] = conf.mode == "block" and "SecRuleEngine On" or "SecRuleEngine DetectionOnly"

    return concat(d, "\n")
end


return _M
