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

-- Coraza WAF with the OWASP CRS, in detection-only mode. The rules run in the
-- Coraza library (lua-resty-coraza-waf), called synchronously through LuaJIT FFI
-- in the rewrite phase. A match is only recorded in the $coraza_waf_*
-- variables; it never changes the response.
--
-- plugin_attr.coraza-waf.build selects how a worker builds rule sets: "sync"
-- on the worker thread, which blocks it for the build, or "async" on a
-- goroutine, while the requests of a configuration whose rule set is being
-- built follow on_build_pending.
local core = require("apisix.core")
local plugin = require("apisix.plugin")
local process = require("ngx.process")
local directives = require("apisix.plugins.coraza-waf.directives")
local request = require("apisix.plugins.coraza-waf.request")
local secret = require("apisix.secret")
local ngx = ngx
local package = package
local type = type
local ngx_now = ngx.now
local get_phase = ngx.get_phase
local require = require
local pcall = pcall
local ipairs = ipairs
local pairs = pairs
local tonumber = tonumber
local setmetatable = setmetatable
local tostring = tostring
local collectgarbage = collectgarbage
local concat = table.concat
local str_match = string.match

local ASYNC_OPTS = { async = true }

local plugin_name = "coraza-waf"

local DEFAULT_MAX_HEADERS = 100
local LOG_INTERVAL = 60
-- seconds before a configuration whose build did not start builds again
local RETRY_INTERVAL = 60
-- seconds between two full collections run when the live rule sets go
-- over rule_sets_warning
local COLLECT_INTERVAL = 60

-- resty.coraza new() reasons -> $coraza_waf_error
local REASONS = {
    invalid = "configure_failed",
}

-- Kept in package.loaded, so that a plugin reload, which loads this module
-- again, keeps the library and the rule sets:
--   coraza, load_err  resty.coraza once required, or why it is unavailable
--   prepared          configuration table -> directives, body media type
--                     matcher, rule set or the failure to build it; the
--                     configuration keeps its rule set alive
--   rule_sets         directives -> the live rule set, ready or building;
--                     resty.coraza does not share rule sets between calls,
--                     so configurations with the same directives (merged
--                     copies of a service or plugin_config included) share
--                     one here
local STATE_KEY = "apisix.plugins.coraza-waf.state"
local state = package.loaded[STATE_KEY]
if not state then
    state = {
        prepared = setmetatable({}, { __mode = "k" }),
        rule_sets = setmetatable({}, { __mode = "v" }),
    }
    package.loaded[STATE_KEY] = state
end
local prepared, rule_sets = state.prepared, state.rule_sets
-- a reload retries a library that failed to load: a failed require leaves
-- a sentinel in package.loaded, which would fail every later require
state.load_err = nil
if type(package.loaded["resty.coraza"]) ~= "table" then
    package.loaded["resty.coraza"] = nil
end

local rule_id_pattern = [[^[0-9]{1,7}(-[0-9]{1,7})?$]]

local schema = {
    type = "object",
    properties = {
        mode = {
            type = "string",
            enum = { "DetectionOnly" },
            default = "DetectionOnly",
        },
        crs = {
            type = "object",
            properties = {
                enable = { type = "boolean", default = true },
                paranoia_level = {
                    type = "integer", minimum = 1, maximum = 4, default = 1,
                },
                detection_paranoia_level = {
                    type = "integer", minimum = 1, maximum = 4,
                },
                inbound_anomaly_score_threshold = {
                    type = "integer", minimum = 1, maximum = 10000, default = 5,
                },
                disabled_rule_ids = {
                    type = "array", maxItems = 500, uniqueItems = true,
                    items = { type = "string", pattern = rule_id_pattern },
                },
                disabled_rule_tags = {
                    type = "array", maxItems = 100, uniqueItems = true,
                    items = {
                        type = "string",
                        pattern = [[^[A-Za-z0-9_./:-]{1,128}$]],
                    },
                },
                target_exclusions = {
                    type = "array", maxItems = 500,
                    items = {
                        type = "object",
                        properties = {
                            rule_ids = {
                                type = "array", minItems = 1, maxItems = 100,
                                items = { type = "string", pattern = rule_id_pattern },
                            },
                            target = {
                                type = "string",
                                pattern = [=[^(ARGS|ARGS_GET|ARGS_POST|ARGS_NAMES|]=]
                                    .. [=[ARGS_GET_NAMES|ARGS_POST_NAMES|REQUEST_COOKIES|]=]
                                    .. [=[REQUEST_COOKIES_NAMES|REQUEST_HEADERS|]=]
                                    .. [=[REQUEST_HEADERS_NAMES|FILES|FILES_NAMES|XML)]=]
                                    .. [=[(:[A-Za-z0-9_.\[\]-]{1,256}|:/[^/"\\\s]{1,256}/)?$]=],
                            },
                        },
                        required = { "rule_ids", "target" },
                        additionalProperties = false,
                    },
                },
            },
            additionalProperties = false,
        },
        custom_rules = {
            type = "array", maxItems = 200,
            items = { type = "string", minLength = 1, maxLength = 8192 },
        },
        request_body = {
            type = "object",
            properties = {
                inspect = { type = "boolean", default = true },
                max_size = {
                    type = "integer", minimum = 1, maximum = 10485760,
                    default = directives.DEFAULT_MAX_SIZE,
                },
                content_types = {
                    type = "array", minItems = 1, maxItems = 32, uniqueItems = true,
                    items = {
                        type = "string",
                        pattern = [[^[a-z0-9!#$&^_.+*-]+/[a-z0-9!#$&^_.+*-]+$]],
                    },
                    default = {
                        "application/x-www-form-urlencoded",
                        "multipart/form-data",
                        "application/json",
                        "application/*+json",
                        "application/xml",
                        "text/xml",
                        "application/soap+xml",
                    },
                },
            },
            additionalProperties = false,
        },
        max_args = {
            type = "integer", minimum = 1, maximum = 10000,
            default = directives.DEFAULT_MAX_ARGS,
        },
        max_json_depth = {
            type = "integer", minimum = 1, maximum = 10000,
            default = directives.DEFAULT_MAX_JSON_DEPTH,
        },
        -- milliseconds for the request phases of one inspection; once spent,
        -- the remaining rules are skipped and the inspection is incomplete
        inspection_budget_ms = { type = "integer", minimum = 1, maximum = 60000 },
        log_matched_data = { type = "boolean", default = false },
        -- with plugin_attr.coraza-waf.build "async": what a request does
        -- while the rule set of its configuration is being built
        on_build_pending = {
            type = "string",
            enum = { "wait", "pass", "deny" },
            default = "wait",
        },
        build_wait_timeout = {
            type = "number", exclusiveMinimum = 0, maximum = 600, default = 5,
        },
        on_inspection_error = {
            type = "string",
            enum = { "pass", "reject" },
            default = "pass",
        },
    },
    additionalProperties = false,
}

local attr_schema = {
    type = "object",
    properties = {
        build = { type = "string", enum = { "sync", "async" }, default = "sync" },
    },
}

local _M = {
    version = 0.1,
    priority = 12005,
    name = plugin_name,
    schema = schema,
    attr_schema = attr_schema,
    run_policy = "prefer_route",
    -- live rule sets per worker over which a build logs a warning
    rule_sets_warning = 16,
}


-- read once per worker: a change of plugin_attr needs a reload
local async = false
function _M.init()
    local attr = plugin.plugin_attr(plugin_name)
    attr = attr and core.table.clone(attr) or {}
    local ok, err = core.schema.check(attr_schema, attr)
    if not ok then
        core.log.error("failed to check the plugin_attr[", plugin_name, "]: ", err)
        return
    end
    async = attr.build == "async"
end


local last_log = {}
local function log_limited(level, reason, msg)
    local now = ngx_now()
    local last = last_log[reason]
    if last and now - last < LOG_INTERVAL then
        return
    end
    last_log[reason] = now
    core.log[level]("coraza-waf: ", reason, ": ", msg)
end


local function log_error(reason, err)
    log_limited("error", reason, err)
end


-- The Go runtime does not survive fork, so the library is only loaded in
-- HTTP workers, never in the master, the privileged agent or the cache
-- processes. resty.coraza is required here, so that the plugin and its
-- schema do not need it. A load error is kept and not retried.
local function load()
    if state.coraza then
        return state.coraza
    end
    if state.load_err then
        return nil, state.load_err
    end
    if get_phase() == "init" or process.type() ~= "worker" then
        return nil, "the library is only loaded in HTTP workers"
    end

    local ok, err = pcall(require, "resty.coraza")
    local coraza
    if ok then
        coraza = err
        ok, err = coraza.load()
    end
    if not ok then
        state.load_err = err
        core.log.error("coraza-waf: ", err)
        return nil, err
    end
    state.coraza = coraza
    core.log.info("coraza-waf: loaded the library in worker ", ngx.worker.pid())
    return coraza
end


-- $conf_type#$conf_id, for the logs
local function conf_name(ctx)
    return tostring(ctx.conf_type) .. "#" .. tostring(ctx.conf_id)
end


-- Dead rule sets are freed once Lua collects their objects, which takes
-- long on a worker with little garbage: over rule_sets_warning, collect
-- first (twice, as the weak-keyed table of prepared configurations keeps a
-- rule set one cycle longer than its configuration), then warn.
local last_collect = 0
local function check_rule_sets(coraza)
    local limit = _M.rule_sets_warning
    local held = coraza.stats().held
    if held <= limit then
        return
    end
    local now = ngx_now()
    if now - last_collect >= COLLECT_INTERVAL then
        last_collect = now
        collectgarbage("collect")
        collectgarbage("collect")
        held = coraza.stats().held
        if held <= limit then
            return
        end
    end
    log_limited("warn", "rule_sets", held .. " rule sets are alive in this worker;"
                .. " their memory is heap_bytes of /v1/plugin/coraza-waf/stats")
end


local function build(p)
    local coraza, err = load()
    if not coraza then
        p.failure = { reason = "module_unavailable", err = err }
        return
    end

    local rs = rule_sets[p.directives]
    -- A sync build must know whether the rules compile. After a reload from
    -- async, a rule set of the same directives may still be building: build
    -- another one instead of waiting, as waiting would yield in the middle
    -- of a configuration sync, and move the configurations holding the one
    -- in flight to it, so that one handle stays.
    if not rs or (not async and rs.state == "building") then
        local in_flight = rs
        local reason
        rs, reason, err = coraza.new(p.directives, async and ASYNC_OPTS or nil)
        if not rs then
            p.failure = {
                reason = REASONS[reason] or "runtime_error",
                err = err,
                -- invalid directives stay invalid, a build that did not
                -- start may start later
                retry_at = reason ~= "invalid" and ngx_now() + RETRY_INTERVAL or nil,
            }
            return
        end
        rule_sets[p.directives] = rs
        if in_flight then
            for _, q in pairs(prepared) do
                if q.rule_set == in_flight then
                    q.rule_set = rs
                end
            end
        end
        check_rule_sets(coraza)
    end

    if rs.state == "failed" then
        p.failure = { reason = "configure_failed", err = rs.err }
        return
    end
    p.rule_set, p.failure = rs, nil
end


local check_conf


-- checked is true when check_schema() has just checked conf
local function prepare(conf, checked)
    local p = prepared[conf]
    if not p then
        -- A configuration can reach a request unchecked: one loaded while the
        -- plugin was disabled, then enabled by a plugin reload, or a copy
        -- with resolved $secret:// and $env:// references. The check fills
        -- its defaults as well.
        local err
        if not checked then
            -- a reference left in a resolved copy failed to resolve
            if secret.has_secret_ref(conf) then
                err = "unresolved $secret:// or $env:// reference"
            else
                err = check_conf(conf)
            end
        end
        if err then
            p = { failure = { reason = "configure_failed",
                              err = "invalid configuration: " .. err } }
        else
            p = {
                directives = directives.build(conf),
                media_type_allowed = request.media_type_matcher(conf.request_body.content_types),
            }
        end
        prepared[conf] = p
    end

    local f = p.failure
    -- a missing library is retried after a plugin reload clears load_err
    if not p.rule_set and (not f or (f.retry_at and ngx_now() >= f.retry_at)
                           or (f.reason == "module_unavailable" and not state.load_err)) then
        build(p)
    end
    return p
end


-- phases in which configurations reach a worker: the initial load and the
-- sync timers. The Admin API checks configurations in content.
local BUILD_PHASES = { init_worker = true, timer = true }


local function check_ranges(ids, field)
    for _, id in ipairs(ids or {}) do
        -- the schema skips a reference, which is checked once resolved
        if not secret.is_secret_ref(id) then
            local lo, hi = directives.parse_range(id)
            if lo > hi then
                return "invalid range " .. id .. " in " .. field
            end
        end
    end
end


-- Checks conf and fills its defaults. Returns nil, or the error.
function check_conf(conf)
    -- the validator fills nested defaults only into objects that exist
    if conf.crs == nil then
        conf.crs = {}
    end
    if conf.request_body == nil then
        conf.request_body = {}
    end

    local ok, err = core.schema.check(schema, conf)
    if not ok then
        return err
    end

    local crs = conf.crs
    if crs.detection_paranoia_level
       and crs.detection_paranoia_level < crs.paranoia_level then
        return "crs.detection_paranoia_level must not be lower than crs.paranoia_level"
    end

    err = check_ranges(crs.disabled_rule_ids, "crs.disabled_rule_ids")
    if err then
        return err
    end
    for i, excl in ipairs(crs.target_exclusions or {}) do
        err = check_ranges(excl.rule_ids, "crs.target_exclusions[" .. i .. "].rule_ids")
        if err then
            return err
        end
    end

    for i, rule in ipairs(conf.custom_rules or {}) do
        if not secret.is_secret_ref(rule) then
            err = directives.check_custom_rule(rule)
            if err then
                return "custom_rules[" .. i .. "] " .. err
            end
        end
    end
end


function _M.check_schema(conf, schema_type)
    if schema_type == core.schema.TYPE_CONSUMER then
        return false, "coraza-waf is not supported on consumers"
    end

    local err = check_conf(conf)
    if err then
        return false, err
    end

    -- A configuration that reaches an HTTP worker gets its rule set, or
    -- starts building it, before it serves requests. In sync mode rules that
    -- do not compile fail the check, so an update is not applied and the
    -- previous version keeps serving. In async mode such rules fail the
    -- build, and the requests get configure_failed. A missing library or a
    -- build that does not start does not fail the check either: the requests
    -- get the inspection error. A configuration with references builds its
    -- resolved copy, at its first request.
    if BUILD_PHASES[get_phase()] and process.type() == "worker"
       and not secret.has_secret_ref(conf) then
        local f = prepare(conf, true).failure
        if f then
            if f.reason == "configure_failed" and not async then
                return false, "failed to build the rule set: " .. f.err
            end
            log_error(f.reason, f.err)
        end
    end

    return true
end


local max_headers
local function get_max_headers()
    if not max_headers then
        max_headers = core.table.try_read_attr(core.config.local_conf(), "apisix",
                                               "max_request_headers_readable")
                      or DEFAULT_MAX_HEADERS
    end
    return max_headers
end


local function inspection_error(conf, ctx, reason, err)
    ctx.var.coraza_waf_status = "error"
    ctx.var.coraza_waf_error = reason
    log_error(reason, err)
    if conf.on_inspection_error == "reject" then
        return 503
    end
end


-- Returns the body to inspect (or nil), the $coraza_waf_body value and, for
-- "error", the error.
local function get_body(conf, p)
    local rb = conf.request_body
    if not rb.inspect then
        return nil, "none"
    end
    return request.read_body({
        max_size = rb.max_size,
        media_type_allowed = p.media_type_allowed,
        max_headers = get_max_headers(),
    })
end


-- request-id keeps every value of a repeated header: one transaction ID
local function tx_id(var)
    local id = var.apisix_request_id or var.request_id
    if type(id) == "table" then
        id = id[1]
    end
    if id == nil then
        return ""
    end
    return tostring(id)
end


-- the FFI request takes strings only
local function str(v)
    if type(v) == "string" then
        return v
    end
    if v == nil then
        return ""
    end
    return tostring(v)
end


-- For a configuration whose rule set is not ready: returns the rule set to
-- inspect with, or nil and the status to return.
local function unready(conf, ctx, p)
    local rs = p.rule_set
    if rs and rs.state == "failed" then
        p.rule_set = nil
        p.failure = { reason = "configure_failed", err = rs.err }
    end

    local f = p.failure
    if f then
        return nil, inspection_error(conf, ctx, f.reason, f.err)
    end

    -- The rule set is being built: in async mode, or in sync mode for a
    -- build started in async mode before a plugin reload.
    local pending = conf.on_build_pending
    if pending == "wait" then
        local ready, reason, err = state.coraza.wait(rs, conf.build_wait_timeout)
        if ready then
            return ready
        end
        if reason == "invalid" then
            p.rule_set = nil
            p.failure = { reason = "configure_failed", err = err }
            return nil, inspection_error(conf, ctx, "configure_failed", err)
        end
        return nil, inspection_error(conf, ctx, "not_ready", err)
    end

    ctx.var.coraza_waf_status = "error"
    ctx.var.coraza_waf_error = "not_ready"
    log_error("not_ready", "the rule set of " .. conf_name(ctx) .. " is being built")
    if pending == "deny" then
        return nil, 503
    end
end


local CONSUMER_RESOURCES = { consumers = true, credentials = true, consumer_groups = true }

-- The plugins of consumers and consumer groups run after authentication. A
-- copy with resolved secrets keeps the parent of the configuration.
local function on_consumer(conf)
    local meta = conf._meta
    local parent = meta and meta._parent
    local key = parent and parent.resource_key
    return key ~= nil and CONSUMER_RESOURCES[str_match(key, "/([^/]+)/[^/]+$")] ~= nil
end


function _M.rewrite(conf, ctx)
    -- before prepare(): a consumer loaded while the plugin was disabled has
    -- a configuration that was never checked
    if on_consumer(conf) then
        return inspection_error(conf, ctx, "consumer_scope",
                                "coraza-waf is not supported on consumers or consumer groups")
    end

    local p = prepare(conf)
    local rs = p.rule_set
    if not rs or rs.state ~= "ready" then
        local code
        rs, code = unready(conf, ctx, p)
        if not rs then
            return code
        end
    end

    local headers, headers_truncated = request.get_headers(get_max_headers())
    local body, body_state, body_err = get_body(conf, p)
    local var = ctx.var
    var.coraza_waf_body = body_state
    if body_state == "error" then
        return inspection_error(conf, ctx, "runtime_error", body_err)
    end

    local id = tx_id(var)
    local res, err = state.coraza.eval(rs, {
        method = str(ngx.req.get_method()),
        uri = str(var.request_uri),
        protocol = str(var.server_protocol or "HTTP/1.1"),
        client_ip = str(core.request.get_remote_client_ip(ctx)),
        client_port = tonumber(core.request.get_remote_client_port(ctx)) or 0,
        server_ip = str(var.server_addr),
        server_port = tonumber(var.server_port) or 0,
        server_name = str(var.host),
        tx_id = id,
        headers = headers,
        body = body,
        log_matched_data = conf.log_matched_data,
        budget = conf.inspection_budget_ms and conf.inspection_budget_ms / 1000,
    })
    if not res then
        return inspection_error(conf, ctx, "runtime_error", err)
    end

    var.coraza_waf_tx_id = id

    local limits = {}
    if headers_truncated then
        limits[#limits + 1] = "headers"
    end
    if res.args_limit_reached then
        limits[#limits + 1] = "args"
    end
    if res.status == "budget" then
        limits[#limits + 1] = "budget"
    end
    if #limits > 0 then
        var.coraza_waf_limits = concat(limits, ",")
    end

    if res.matched > 0 then
        var.coraza_waf_status = "detected"
        var.coraza_waf_rule_ids = res.rule_ids
        var.coraza_waf_matches = res.matches
        local crs = conf.crs
        if crs.enable and res.anomaly_score >= crs.inbound_anomaly_score_threshold then
            var.coraza_waf_anomaly_score = res.anomaly_score
        end
    else
        var.coraza_waf_status = "pass"
    end

    -- detection only: a rule that would interrupt the request (a deny in
    -- custom_rules, or the CRS anomaly score) is recorded, never enforced
    if res.interrupted or res.would_interrupt_rule_id > 0 then
        var.coraza_waf_error = "interruption_suppressed"
    end

    -- the rules after the checkpoint where the budget ran out were skipped:
    -- the matches above are kept, the inspection is incomplete
    if res.status == "budget" then
        var.coraza_waf_error = "budget_exhausted"
        log_error("budget_exhausted", "inspection_budget_ms ran out in phase "
                  .. res.budget_phase .. " after " .. res.elapsed .. "s")
        if conf.on_inspection_error == "reject" then
            var.coraza_waf_status = "error"
            return 503
        end
    end
end


function _M.control_api()
    return {
        {
            methods = { "GET" },
            uris = { "/v1/plugin/coraza-waf/stats" },
            handler = function()
                local s
                local coraza = state.coraza
                if coraza and coraza.loaded() then
                    s = coraza.stats()
                    s.loaded = true
                else
                    s = { loaded = false, rule_sets = 0 }
                end
                s.pid = ngx.worker.pid()
                s.build = async and "async" or "sync"
                return 200, s
            end,
        },
    }
end


return _M
