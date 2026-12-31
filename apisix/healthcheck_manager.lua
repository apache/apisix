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
local require = require
local ipairs = ipairs
local pcall = pcall
local ngx = ngx
local exiting = ngx.worker.exiting
local ngx_now = ngx.now
local ngx_sleep = ngx.sleep
local pairs = pairs
local tostring = tostring
local core = require("apisix.core")
local config_local = require("apisix.core.config_local")
local resource = require("apisix.resource")
local upstream_utils = require("apisix.utils.upstream")
local healthcheck
local tab_clone = core.table.clone
local deepcopy = core.table.deepcopy
local timer_every = ngx.timer.every
local jp = require("jsonpath")
local config_util = require("apisix.core.config_util")

local _M = {}
-- resource_path -> {version = ver, checker = checker, checks = checks}
local working_pool = {}
-- Level-triggered dirty set: resource_path -> true. Reconciliation always
-- converges on the latest configuration loaded for resource_path rather than
-- binding to the version observed when the hint was enqueued.
local waiting_pool = {}

local DELAYED_CLEAR_TIMEOUT = 10
local DELAYED_CLEAR_ANCHOR_TIMEOUT = DELAYED_CLEAR_TIMEOUT + 6
local YIELD_BATCH = 32
local RETRY_ERR_LOG_INTERVAL = 60
local healthcheck_shdict_name = "upstream-healthcheck"
-- checker -> expiry timestamp so weak `hcs` in resty.healthcheck retains
-- stopped checkers until delayed_clear() sweeps their shm entries.
local releasing_pool = {}
local is_http = ngx.config and ngx.config.subsystem == "http"
local scheme_to_port = {
    http = 80,
    https = 443,
    grpc = 80,
    grpcs = 443,
    ws = 80,
    wss = 443,
}

-- Per-resource error rate limiter so sustained shm/lock pressure remains
-- immediately observable on the first failure without flooding error logs.
local retry_err_reports = {}


local function report_retry_error(resource_path, ...)
    local now = ngx_now()
    local report = retry_err_reports[resource_path]
    if report then
        local since = now - report.last
        if since >= 0 and since < RETRY_ERR_LOG_INTERVAL then
            report.skipped = report.skipped + 1
            return
        end
        local skipped = report.skipped
        report.last = now
        report.skipped = 0
        if skipped > 0 then
            core.log.error(..., " (", skipped,
                           " similar failure(s) suppressed since last report)")
            return
        end
    else
        retry_err_reports[resource_path] = { last = now, skipped = 0 }
    end
    core.log.error(...)
end


local function clear_retry_error(resource_path)
    retry_err_reports[resource_path] = nil
end


local function get_healthchecker_name(value)
    return "upstream#" .. (value.resource_key or value.upstream.resource_key)
end
_M.get_healthchecker_name = get_healthchecker_name


-- Compute the desired declarative target list for `checker:set_targets()`.
-- Preserves `up_conf.nodes` order so target-list comparison in shm is
-- content-idempotent across workers.
local function compute_targets(up_conf)
    local host = up_conf.checks and up_conf.checks.active and up_conf.checks.active.host
    if host == "" then
        host = nil
    end
    local port = up_conf.checks and up_conf.checks.active and up_conf.checks.active.port
    local default_port = is_http and scheme_to_port[up_conf.scheme or "http"] or nil
    local up_hdr = up_conf.pass_host == "rewrite" and up_conf.upstream_host ~= ""
                   and up_conf.upstream_host or nil

    local targets = core.table.new(#up_conf.nodes, 0)
    for _, node in ipairs(up_conf.nodes) do
        local node_host = node.host
        if node.port and core.utils and core.utils.parse_ipv6(node_host)
           and node_host:byte(1) ~= 91
        then
            node_host = "[" .. node_host .. "]"
        end
        local domain = node.domain ~= "" and node.domain or nil
        -- A health check has no client; probe domain nodes with `node.domain`
        -- as Host/SNI unless `pass_host == "rewrite"` pins `upstream_host`.
        targets[#targets + 1] = {
            ip = node_host,
            port = port or node.port or default_port,
            hostname = host,
            is_healthy = true,
            hostheader = up_hdr or domain,
        }
    end
    return targets
end


local function has_unresolved_nodes(res_conf, upstream, is_plugin)
    if is_plugin then
        return false
    end
    if upstream.service_name and upstream.nodes == nil then
        return true
    end
    if res_conf.has_domain and upstream.dns_nodes ~= nil
       and upstream.dns_nodes == upstream.nodes
    then
        return true
    end
    return false
end


local function create_checker(up_conf, resource_path)
    if not up_conf.checks then
        return nil, false, false
    end
    local local_conf = config_local.local_conf()
    if local_conf and local_conf.apisix and local_conf.apisix.disable_upstream_healthcheck then
        core.log.info("healthchecker won't be created: disabled upstream healthcheck")
        return nil, false, false
    end
    core.log.info("creating healthchecker for upstream: ", up_conf.resource_key)
    if not healthcheck then
        healthcheck = require("resty.healthcheck")
    end

    local new_ok, checker, err = pcall(healthcheck.new, {
        name = get_healthchecker_name(up_conf),
        shm_name = healthcheck_shdict_name,
        checks = up_conf.checks,
        events_module = "resty.events",
    })
    if not new_ok then
        report_retry_error(resource_path, "failed to create healthcheck: ", checker)
        return nil, false, false
    end
    if not checker then
        report_retry_error(resource_path, "failed to create healthcheck: ", err)
        return nil, false, true
    end

    local call_ok, sync_ok, sync_err = pcall(checker.set_targets, checker,
                                             compute_targets(up_conf))
    if not call_ok then
        report_retry_error(resource_path, "failed to sync healthcheck targets for ",
                           resource_path, ": ", sync_ok)
        checker.dead = true
        checker:stop()
        return nil, false, false
    end
    if not sync_ok then
        report_retry_error(resource_path, "failed to sync healthcheck targets for ",
                           resource_path, ": ", sync_err)
        return checker, false, true
    end

    return checker, true, false
end


function _M.fetch_checker(resource_path, resource_ver)
    local working_item = working_pool[resource_path]
    if working_item and working_item.version == resource_ver then
        return working_item.checker
    end

    -- Enqueue a path-level reconciliation hint while keeping any existing live
    -- checker active during the transition so known unhealthy nodes remain
    -- filtered (apache/apisix#13282).
    if not waiting_pool[resource_path] then
        core.log.info("adding ", resource_path, " to waiting pool with version: ", resource_ver)
        waiting_pool[resource_path] = true
    end

    if working_item and working_item.checker and not working_item.checker.dead then
        return working_item.checker
    end

    return nil
end


function _M.fetch_node_status(checker, ip, port, hostname)
    if not checker or checker.dead then
        return true
    end

    local ok, err = checker:get_target_status(ip, port, hostname)
    if err == "target not found" then
        core.log.warn("health check target status not available yet, treat as unknown",
                      ", addr: ", ip, ":", port, ", host: ", hostname)
        return true
    end

    return ok, err
end


-- Cold-start readiness gate support (PS-12691): checker creation is
-- otherwise entirely lazy -- waiting_pool is only ever seeded by
-- fetch_checker(), which is only called from the live request path. An
-- upstream that receives zero traffic before a readiness probe fires would
-- never get a checker built at all, so a "has this been probed" gate would
-- hang forever for an idle-but-critical upstream on a fresh pod. This lets a
-- caller (the readiness plugin) force that seeding proactively.
--
-- Scoped to plain, non-plugin-constructed resource paths (e.g.
-- "/upstreams/<id>", "/routes/<id>") -- unlike timer_create_checker, this
-- does not resolve the get_plugin_name()/construct_upstream branch used by
-- plugins like ai-proxy-multi. Critical upstreams for readiness gating are
-- configured as standalone apisixUpstreams entries, not inline plugin
-- config, so this scope is sufficient.
function _M.ensure_checker(resource_path)
    if working_pool[resource_path] then
        -- already created, by traffic or a previous ensure_checker call
        return true
    end

    local res_conf = resource.fetch_latest_conf(resource_path)
    if not res_conf then
        core.log.error("ensure_checker: resource not found: ", resource_path)
        return false, "resource not found"
    end

    local upstream = res_conf.value.upstream or res_conf.value
    if not upstream.checks then
        core.log.warn("ensure_checker: resource has no checks configured: ", resource_path)
        return false, "no checks configured"
    end

    -- Domain-name nodes are otherwise only resolved by apisix.upstream's
    -- get_by_id -> parse_domain_in_up, which runs exclusively on the live
    -- request path (apisix/init.lua). Without this, a checker seeded here
    -- would start probing under the unresolved domain-string identity, then
    -- get rebuilt -- wiping its accumulated shm state, including the probe
    -- count is_resource_probed relies on -- the moment real traffic first
    -- resolves the domain and bumps _nodes_ver. res_conf is the same shared
    -- config object get_by_id operates on (both come from
    -- core.config.fetch_created_obj), so has_domain/dns_nodes are already
    -- populated by the config watcher's filter callback regardless of
    -- traffic; resolve here so the checker is built once, under its final
    -- identity, from the start.
    if res_conf.has_domain then
        local resolved, err = upstream_utils.parse_domain_in_up(res_conf)
        if not resolved then
            core.log.error("ensure_checker: failed to resolve domain nodes for ",
                          resource_path, ": ", err)
            -- fall through with the unresolved config -- a subsequent real
            -- request or ensure_checker call will retry the resolution
        else
            res_conf = resolved
            upstream = res_conf.value.upstream or res_conf.value
        end
    end

    if not upstream.nodes or #upstream.nodes == 0 then
        return false, "no nodes"
    end

    local new_version = upstream_utils.version(res_conf.modifiedIndex, upstream._nodes_ver)
    if waiting_pool[resource_path] ~= new_version then
        core.log.info("ensure_checker: seeding waiting pool for ", resource_path,
                      " with version: ", new_version)
        waiting_pool[resource_path] = new_version
    end
    return true
end


-- A single active-check attempt does not guarantee a target's real state is
-- known: with e.g. unhealthy.http_failures = 2 configured, internal_health
-- only converges after two consecutive failed attempts. Returns the
-- worst-case number of consecutive attempts needed to guarantee the real
-- state has been reached in either direction (healthy or unhealthy), or nil
-- if the resource has no active check configured at all -- in which case
-- there is nothing for a readiness gate to wait on.
local function required_probe_attempts(checks)
    local active = checks and checks.active
    if not active then
        return nil
    end
    local unhealthy = active.unhealthy or {}
    local healthy = active.healthy or {}
    local max_attempts = 1
    for _, threshold in ipairs({
        unhealthy.http_failures,
        unhealthy.tcp_failures,
        unhealthy.timeouts,
        healthy.successes,
    }) do
        if threshold and threshold > max_attempts then
            max_attempts = threshold
        end
    end
    return max_attempts
end


-- Cold-start readiness gate support (PS-12691): true only once every target
-- of the resource's checker has had enough real active-check attempts for
-- its state to have actually converged (see resty.healthcheck's
-- all_targets_probed -- "probed" means attempted, not "healthy", and one
-- attempt is not always enough, see required_probe_attempts above). false
-- if there is no live checker yet (ensure_checker not called, or
-- timer_create_checker hasn't run its next tick yet).
function _M.is_resource_probed(resource_path)
    local item = working_pool[resource_path]
    if not item or not item.checker or item.checker.dead then
        return false
    end

    local min_attempts = required_probe_attempts(item.checks)
    if min_attempts == nil then
        -- no active check configured: nothing for this gate to wait on.
        return true
    end

    if not healthcheck then
        healthcheck = require("resty.healthcheck")
    end
    local ok, err = healthcheck.all_targets_probed(item.checker.name, healthcheck_shdict_name, min_attempts)
    if ok == nil then
        core.log.error("is_resource_probed: ", err)
        return false
    end
    return ok
end


local function add_working_pool(resource_path, resource_ver, checker, checks)
    working_pool[resource_path] = {
        version = resource_ver,
        checker = checker,
        checks = checks,
    }
end


local function find_in_working_pool(resource_path, resource_ver)
    local checker = working_pool[resource_path]
    if not checker then
        return nil
    end

    if checker.version ~= resource_ver then
        core.log.info("version mismatch for resource: ", resource_path,
                      " current version: ", checker.version,
                      " requested version: ", resource_ver)
        return nil
    end
    return checker
end


local function get_plugin_name(path)
    local json_path = path:match("#(.+)$") or path
    return json_path:match("^plugins%['([^']+)'%]")
        or json_path:match('^plugins%["([^"]+)"%]')
        or json_path:match("^plugins%.([^%.]+)")
end


local function timer_create_checker()
    if core.table.nkeys(waiting_pool) == 0 then
        return
    end

    local waiting_snapshot = tab_clone(waiting_pool)
    local processed = 0
    for resource_path in pairs(waiting_snapshot) do
        if exiting() then
            return
        end

        do
            if not waiting_pool[resource_path] then
                goto continue
            end
            -- Clear before reading latest config so any concurrent hint raised
            -- while yielding on locks or batch boundaries stays queued.
            waiting_pool[resource_path] = nil

            local res_conf = resource.fetch_latest_conf(resource_path)
            if not res_conf or not res_conf.value then
                clear_retry_error(resource_path)
                goto continue
            end

            local ok, upstream, err
            local plugin_name = get_plugin_name(resource_path)
            if plugin_name and plugin_name ~= "" then
                local _, sub_path = config_util.parse_path(resource_path)
                local json_path = "$." .. sub_path
                local upstream_constructor_config = jp.value(res_conf.value, json_path)
                local plugin = require("apisix.plugins." .. plugin_name)
                ok, upstream, err = pcall(plugin.construct_upstream, upstream_constructor_config)
                if not ok or not upstream then
                    err = err or upstream
                    core.log.error("[creating checker] unable to construct upstream",
                                   " for plugin: ", plugin_name, ", resource path: ", resource_path,
                                   ", json path: ", json_path, ", error: ", err)
                    goto continue
                end
                upstream.resource_key = resource_path
            else
                upstream = res_conf.value.upstream or res_conf.value
            end

            local latest_ver = upstream_utils.version(res_conf.modifiedIndex,
                                                      upstream._nodes_ver)
            if find_in_working_pool(resource_path, latest_ver) then
                core.log.info("resource: ", resource_path,
                              " already in working pool with version: ", latest_ver)
                clear_retry_error(resource_path)
                goto continue
            end

            if not upstream.checks then
                clear_retry_error(resource_path)
                goto continue
            end

            local is_plugin = plugin_name and plugin_name ~= ""
            local existing_checker = working_pool[resource_path]
            if has_unresolved_nodes(res_conf, upstream, is_plugin) then
                if existing_checker and existing_checker.checker
                   and not existing_checker.checker.dead
                   and not core.table.deep_eq(existing_checker.checks, upstream.checks)
                then
                    local upd_ok, upd_err = pcall(existing_checker.checker.update_checks,
                                                  existing_checker.checker, upstream.checks)
                    if not upd_ok then
                        report_retry_error(resource_path,
                                           "failed to update healthcheck config for ",
                                           resource_path, ": ", upd_err)
                    else
                        existing_checker.checks = deepcopy(upstream.checks)
                        clear_retry_error(resource_path)
                    end
                end
                goto continue
            end

            if not upstream.nodes or #upstream.nodes == 0 then
                clear_retry_error(resource_path)
                goto continue
            end

            if existing_checker and existing_checker.checker
               and not existing_checker.checker.dead
            then
                if not core.table.deep_eq(existing_checker.checks, upstream.checks) then
                    local upd_ok, upd_err = pcall(existing_checker.checker.update_checks,
                                                  existing_checker.checker, upstream.checks)
                    if not upd_ok then
                        report_retry_error(resource_path,
                                           "failed to update healthcheck config for ",
                                           resource_path, ": ", upd_err)
                        goto continue
                    end
                    existing_checker.checks = deepcopy(upstream.checks)
                end

                local call_ok, sync_ok, sync_err = pcall(existing_checker.checker.set_targets,
                                                         existing_checker.checker,
                                                         compute_targets(upstream))
                if not call_ok or not sync_ok then
                    report_retry_error(resource_path,
                                       "failed to sync healthcheck targets for ",
                                       resource_path, ": ",
                                       call_ok and sync_err or sync_ok)
                    if call_ok then
                        waiting_pool[resource_path] = true
                    end
                    goto continue
                end

                clear_retry_error(resource_path)
                add_working_pool(resource_path, latest_ver, existing_checker.checker,
                                 existing_checker.checks)
                core.log.info("reused checker with incremental targets: ",
                              tostring(existing_checker.checker), " for resource: ",
                              resource_path, " and version: ", latest_ver)
                goto continue
            end

            local checker, targets_complete, retryable = create_checker(upstream, resource_path)
            if not checker then
                if retryable then
                    waiting_pool[resource_path] = true
                end
                goto continue
            end

            core.log.info("create new checker: ", tostring(checker), " for resource: ",
                          resource_path, " and version: ", latest_ver)
            local reconciled_ver = targets_complete and latest_ver or nil
            if targets_complete then
                clear_retry_error(resource_path)
            else
                waiting_pool[resource_path] = true
            end
            add_working_pool(resource_path, reconciled_ver, checker, deepcopy(upstream.checks))
        end

        ::continue::
        processed = processed + 1
        if processed % YIELD_BATCH == 0 then
            ngx_sleep(0)
        end
    end
end


local function sweep_releasing_pool()
    if core.table.nkeys(releasing_pool) == 0 then
        return
    end

    local now = ngx_now()
    for checker, expire_at in pairs(releasing_pool) do
        if expire_at <= now then
            releasing_pool[checker] = nil
        end
    end
end


local function timer_working_pool_check()
    sweep_releasing_pool()
    if core.table.nkeys(working_pool) == 0 then
        return
    end

    local working_snapshot = tab_clone(working_pool)
    local processed = 0
    for resource_path, item in pairs(working_snapshot) do
        if exiting() then
            return
        end

        if working_pool[resource_path] == item then
            local res_conf = resource.fetch_latest_conf(resource_path)
            local need_destroy = true
            if res_conf and res_conf.value then
                local ok, upstream, err
                local plugin_name = get_plugin_name(resource_path)
                local is_plugin = plugin_name and plugin_name ~= ""
                if is_plugin then
                    local _, sub_path = config_util.parse_path(resource_path)
                    local json_path = "$." .. sub_path
                    local upstream_constructor_config = jp.value(res_conf.value, json_path)
                    local plugin = require("apisix.plugins." .. plugin_name)
                    ok, upstream, err = pcall(plugin.construct_upstream,
                                              upstream_constructor_config)
                    if not ok or not upstream then
                        if upstream_constructor_config ~= nil then
                            need_destroy = false
                        end
                        err = err or upstream or "unknown error"
                        upstream = nil
                        local err_msg = "[checking checker] unable to construct upstream"
                                    .. " for plugin: " .. plugin_name
                                    .. ", resource path: " .. resource_path
                                    .. ", json path: " .. json_path .. ", error: " .. err
                        if not ok then
                            core.log.error(err_msg)
                        else
                            core.log.warn(err_msg)
                        end
                    else
                        upstream.resource_key = resource_path
                    end
                else
                    upstream = res_conf.value.upstream or res_conf.value
                end

                if upstream then
                    local current_ver = upstream_utils.version(res_conf.modifiedIndex,
                                                               upstream._nodes_ver)
                    core.log.info("checking working pool for resource: ", resource_path,
                                  " current version: ", current_ver,
                                  " item version: ", item.version)
                    if item.version == current_ver then
                        need_destroy = false
                    elseif upstream.checks
                           and has_unresolved_nodes(res_conf, upstream, is_plugin)
                    then
                        need_destroy = false
                        if not core.table.deep_eq(item.checks, upstream.checks) then
                            waiting_pool[resource_path] = true
                        end
                    elseif upstream.checks and upstream.nodes and #upstream.nodes > 0 then
                        need_destroy = false
                        waiting_pool[resource_path] = true
                    end
                end
            end

            if need_destroy and working_pool[resource_path] == item then
                working_pool[resource_path] = nil
                waiting_pool[resource_path] = nil
                clear_retry_error(resource_path)
                item.checker.dead = true
                local ok, err = item.checker:delayed_clear(DELAYED_CLEAR_TIMEOUT)
                if not ok then
                    core.log.error("failed to delayed_clear checker for resource: ",
                                   resource_path, ", error: ", err)
                end
                item.checker:stop()
                releasing_pool[item.checker] = ngx_now() + DELAYED_CLEAR_ANCHOR_TIMEOUT
                core.log.info("try to release checker: ", tostring(item.checker),
                              " for resource: ", resource_path,
                              " and version : ", item.version)
            end
        end

        processed = processed + 1
        if processed % YIELD_BATCH == 0 then
            ngx_sleep(0)
        end
    end
end


function _M.init_worker()
    local timer_running = false
    timer_every(1, function()
        if exiting() then
            return
        end
        if timer_running then
            core.log.warn("healthcheck manager timer is already running, skipping iteration")
            return
        end
        timer_running = true
        local ok, err = pcall(timer_working_pool_check)
        if not ok then
            core.log.error("failed to run timer_working_pool_check: ", err)
        end
        if not exiting() then
            ok, err = pcall(timer_create_checker)
            if not ok then
                core.log.error("failed to run timer_create_checker: ", err)
            end
        end
        timer_running = false
    end)
end


return _M
