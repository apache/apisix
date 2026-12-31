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
local core = require("apisix.core")
local plugin = require("apisix.plugin")
local get_routes = require("apisix.router").http_routes
local get_stream_routes = require("apisix.router").stream_routes
local get_service_mod = require("apisix.http.service")
local get_services = get_service_mod.services
local upstream_mod = require("apisix.upstream")
local healthcheck_manager = require("apisix.healthcheck_manager")
local ticket_record = require("apisix.plugins.ssl-session-ticket.record")
local session_ticket_status = require("apisix.session_ticket.status")
local get_upstreams = upstream_mod.upstreams
local collectgarbage = collectgarbage
local ipairs = ipairs
local pairs = pairs
local pcall = pcall
local setmetatable = setmetatable
local str_format = string.format
local ngx = ngx
local ngx_var = ngx.var
local events = require("apisix.events")
-- Shared with apisix/admin/init.lua: the admin reload path bumps this version and
-- runs a periodic reconciliation timer that reloads any worker whose applied
-- version is behind. Keep the dict name and key in sync with admin/init.lua.
local plugins_conf_ver_dict = ngx.shared["internal-status"]
local PLUGINS_CONF_VERSION_KEY = "plugins_conf_version"


local _M = {}

_M.RELOAD_EVENT = 'control-api-plugin-reload'

function _M.schema()
    local http_plugins, stream_plugins = plugin.get_all({
        version = true,
        priority = true,
        schema = true,
        metadata_schema = true,
        consumer_schema = true,
        type = true,
        scope = true,
    })
    local schema = {
        main = {
            consumer = core.schema.consumer,
            consumer_group = core.schema.consumer_group,
            global_rule = core.schema.global_rule,
            graphql_cost_decoration = core.schema.graphql_cost_decoration,
            plugin_config = core.schema.plugin_config,
            plugins = core.schema.plugins,
            proto = core.schema.proto,
            route = core.schema.route,
            service = core.schema.service,
            ssl = core.schema.ssl,
            stream_route = core.schema.stream_route,
            upstream = core.schema.upstream,
            upstream_hash_header_schema = core.schema.upstream_hash_header_schema,
            upstream_hash_vars_schema = core.schema.upstream_hash_vars_schema,
        },
        plugins = http_plugins,
        stream_plugins = stream_plugins,
    }
    return 200, schema
end

local healthcheck
-- `value` is anything get_healthchecker_name() accepts: a resource config, or a
-- bare {resource_key = ...} for a checker a plugin owns.
local function get_checker_nodes(value)
    if not healthcheck then
        healthcheck = require("resty.healthcheck")
    end

    local name = healthcheck_manager.get_healthchecker_name(value)
    local nodes, err = healthcheck.get_target_list(name, "upstream-healthcheck")
    if err then
        core.log.error("healthcheck.get_target_list failed: ", err)
    end
    if nodes then
        -- the checker has no target registered until the upstream is first used,
        -- so keep the field a JSON array to report `[]` instead of `{}` then
        setmetatable(nodes, core.json.array_mt)
    end
    return nodes
end


local function extra_checker_info(value)
    return {
        name = value.key,
        nodes = get_checker_nodes(value.value),
    }
end


local function get_checker_type(checks)
    if checks.active and checks.active.type then
        return checks.active.type
    elseif checks.passive and checks.passive.type then
        return checks.passive.type
    end
end


-- A plugin can run active health checks of its own on nodes that belong to no
-- upstream -- ai-proxy-multi probes every LLM instance and skips the unhealthy
-- ones when it picks a target. Those checkers are keyed by the resource key plus
-- a JSON path, a layout only the plugin knows, so ask the plugin for them
-- instead of guessing. What a checker stands for is the plugin's business too:
-- it names itself in `meta`, reported verbatim.
local function add_plugin_healthcheck_info(infos, value)
    local plugins = value.value.plugins
    if not plugins then
        return
    end

    for name, plugin_conf in pairs(plugins) do
        -- a disabled plugin never runs, so its checkers never exist; and its
        -- config is kept even when check_schema() rejects it, so it must not be
        -- handed to the plugin either
        if not plugin.check_disable(plugin_conf) then
            local plugin_obj = plugin.get(name)
            if plugin_obj and plugin_obj.list_healthcheck_targets then
                local targets = plugin_obj.list_healthcheck_targets(plugin_conf, value.key)
                for _, target in ipairs(targets or {}) do
                    core.table.insert(infos, {
                        name = target.resource_path,
                        plugin = name,
                        meta = target.meta,
                        type = get_checker_type(target.checks),
                        nodes = get_checker_nodes({resource_key = target.resource_path}),
                    })
                end
            end
        end
    end
end


local function iter_and_add_healthcheck_info(infos, values)
    if not values then
        return
    end

    for _, value in core.config_util.iterate_values(values) do
        local checks = value.value.checks or (value.value.upstream and value.value.upstream.checks)
        if checks then
            local info = extra_checker_info(value)
            info.type = get_checker_type(checks)
            core.table.insert(infos, info)
        end
        add_plugin_healthcheck_info(infos, value)
    end
end


local HTML_TEMPLATE = [[
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
  <title>APISIX upstream check status</title>
</head>
<body>
<h1>APISIX upstream check status</h1>
<table style="background-color:white" cellspacing="0" cellpadding="3" border="1">
  <tr bgcolor="#C0C0C0">
    <th>Index</th>
    <th>Upstream</th>
    <th>Check type</th>
    <th>Host</th>
    <th>Status</th>
    <th>Success counts</th>
    <th>TCP Failures</th>
    <th>HTTP Failures</th>
    <th>TIMEOUT Failures</th>
  </tr>
{% local i = 0 %}
{% for _, stat in ipairs(stats) do %}
{% for _, node in ipairs(stat.nodes) do %}
{% i = i + 1 %}
  {% if node.status == "healthy" or node.status == "mostly_healthy" then %}
  <tr>
  {% else %}
  <tr bgcolor="#FF0000">
  {% end %}
    <td>{* i *}</td>
    <td>{* stat.name *}</td>
    <td>{* stat.type *}</td>
    <td>{* node.ip .. ":" .. node.port *}</td>
    <td>{* node.status *}</td>
    <td>{* node.counter.success *}</td>
    <td>{* node.counter.tcp_failure *}</td>
    <td>{* node.counter.http_failure *}</td>
    <td>{* node.counter.timeout_failure *}</td>
  </tr>
{% end %}
{% end %}
</table>
</body>
</html>
]]

local html_render

local function try_render_html(data)
    if not html_render then
        local template = require("resty.template")
        html_render = template.compile(HTML_TEMPLATE)
    end
    local accept = ngx_var.http_accept
    if accept and accept:find("text/html") then
        local ok, out = pcall(html_render, data)
        if not ok then
            local err = str_format("HTML template rendering: %s", out)
            core.log.error(err)
            return nil, err
        end
        return out
    end
end


local function _get_health_checkers()
    -- same as the nodes field: report `[]` rather than `{}` when nothing is checked
    local infos = setmetatable({}, core.json.array_mt)
    local routes = get_routes()
    iter_and_add_healthcheck_info(infos, routes)
    local stream_routes = get_stream_routes()
    iter_and_add_healthcheck_info(infos, stream_routes)
    local services = get_services()
    iter_and_add_healthcheck_info(infos, services)
    local upstreams = get_upstreams()
    iter_and_add_healthcheck_info(infos, upstreams)
    return infos
end


function _M.get_health_checkers()
    local infos = _get_health_checkers()
    local out, err = try_render_html({stats=infos})
    if out then
        core.response.set_header("Content-Type", "text/html")
        return 200, out
    end
    if err then
        return 503, {error_msg = err}
    end

    return 200, infos
end


local function iter_and_find_healthcheck_info(values, src_type, src_id)
    if not values then
        return nil, str_format("%s[%s] not found", src_type, src_id)
    end

    for _, value in core.config_util.iterate_values(values) do
        if value.value.id == src_id then
            local checks = value.value.checks or
                (value.value.upstream and value.value.upstream.checks)
            if not checks then
                return nil, str_format("no checker for %s[%s]", src_type, src_id)
            end
            local info = extra_checker_info(value)
            info.type = get_checker_type(checks)
            return info
        end
    end

    return nil, str_format("%s[%s] not found", src_type, src_id)
end


-- Every checker a resource owns, in the same entry shape the /v1/healthcheck
-- listing uses. A resource can own more than one -- its upstream plus one per
-- plugin instance -- which the single object returned by
-- /v1/healthcheck/{src_type}/{src_id} cannot express, so this is a sub-resource
-- of its own rather than a new field on that object. A resource with no health
-- check at all is not an error here: it owns an empty set of checkers.
local function iter_and_find_resource_checkers(values, src_type, src_id)
    if not values then
        return nil, str_format("%s[%s] not found", src_type, src_id)
    end

    for _, value in core.config_util.iterate_values(values) do
        if value.value.id == src_id then
            local infos = core.table.new(1, 0)
            local checks = value.value.checks or
                (value.value.upstream and value.value.upstream.checks)
            if checks then
                local info = extra_checker_info(value)
                info.type = get_checker_type(checks)
                core.table.insert(infos, info)
            end
            add_plugin_healthcheck_info(infos, value)
            -- an empty result must still serialize as [], not {}
            return setmetatable(infos, core.json.array_mt)
        end
    end

    return nil, str_format("%s[%s] not found", src_type, src_id)
end


function _M.get_health_checker()
    local uri_segs = core.utils.split_uri(ngx_var.uri)
    core.log.info("healthcheck uri: ", core.json.delay_encode(uri_segs))

    local src_type, src_id, sub_res = uri_segs[4], uri_segs[5], uri_segs[6]
    if not src_id then
        return 404, {error_msg = str_format("missing src id for src type %s", src_type)}
    end

    if sub_res and (sub_res ~= "checkers" or uri_segs[7]) then
        return 400, {error_msg = str_format("invalid sub resource %s", sub_res)}
    end

    local values
    if src_type == "routes" then
        values = get_routes()
    elseif src_type == "services" then
        values = get_services()
    elseif src_type == "upstreams" then
        values = get_upstreams()
    elseif src_type == "stream_routes" then
        values = get_stream_routes()
    else
        return 400, {error_msg = str_format("invalid src type %s", src_type)}
    end

    if sub_res then
        local infos, err = iter_and_find_resource_checkers(values, src_type, src_id)
        if not infos then
            return 404, {error_msg = err}
        end
        local out, err = try_render_html({stats = infos})
        if out then
            core.response.set_header("Content-Type", "text/html")
            return 200, out
        end
        if err then
            return 503, {error_msg = err}
        end
        return 200, infos
    end

    local info, err = iter_and_find_healthcheck_info(values, src_type, src_id)
    if not info then
        return 404, {error_msg = err}
    end
    local out, err = try_render_html({stats={info}})
    if out then
        core.response.set_header("Content-Type", "text/html")
        return 200, out
    end
    if err then
        return 503, {error_msg = err}
    end

    return 200, info
end

local function iter_add_get_routes_info(values, route_id)
    local infos = {}
    for _, route in core.config_util.iterate_values(values) do
        local new_route = core.table.deepcopy(route)
        -- remove healthcheck info
        new_route.checker = nil
        new_route.checker_idx = nil
        new_route.checker_upstream = nil
        core.table.insert(infos, new_route)
        -- check the route id
        if route_id and route.value.id == route_id then
            return new_route
        end
    end
    if not route_id then
        return infos
    end
    return nil
end

function _M.dump_all_routes_info()
    local routes = get_routes()
    local infos = iter_add_get_routes_info(routes, nil)
    return 200, infos
end

function _M.dump_route_info()
    local routes = get_routes()
    local uri_segs = core.utils.split_uri(ngx_var.uri)
    local route_id = uri_segs[4]
    local route = iter_add_get_routes_info(routes, route_id)
    if not route then
        return 404, {error_msg = str_format("route[%s] not found", route_id)}
    end
    return 200, route
end

local function iter_add_get_upstream_info(values, upstream_id)
    if not values then
        return nil
    end

    local infos = {}
    for _, upstream in core.config_util.iterate_values(values) do
        local new_upstream = core.table.deepcopy(upstream)
        core.table.insert(infos, new_upstream)
        -- check the upstream id
        if upstream_id and upstream.value.id == upstream_id then
            return new_upstream
        end
    end
    if not upstream_id then
        return infos
    end
    return nil
end

function _M.dump_all_upstreams_info()
    local upstreams = get_upstreams()
    local infos = iter_add_get_upstream_info(upstreams, nil)
    return 200, infos
end


function _M.dump_upstream_info()
    local upstreams = get_upstreams()
    local uri_segs = core.utils.split_uri(ngx_var.uri)
    local upstream_id = uri_segs[4]
    local upstream = iter_add_get_upstream_info(upstreams, upstream_id)
    if not upstream then
        return 404, {error_msg = str_format("upstream[%s] not found", upstream_id)}
    end
    return 200, upstream
end

function _M.trigger_gc()
    -- TODO: find a way to trigger GC in the stream subsystem
    collectgarbage()
    return 200
end


local function iter_add_get_services_info(values, svc_id)
    local infos = {}
    for _, svc in core.config_util.iterate_values(values) do
        -- the services watcher also carries the graphql cost decorations
        if get_service_mod.is_graphql_cost_decoration_key(svc.key) then
            goto CONTINUE
        end

        local new_svc = core.table.deepcopy(svc)
        -- remove healthcheck info
        new_svc.checker = nil
        new_svc.checker_idx = nil
        new_svc.checker_upstream = nil
        core.table.insert(infos, new_svc)
        -- check the service id
        if svc_id and svc.value.id == svc_id then
            return new_svc
        end

        ::CONTINUE::
    end
    if not svc_id then
        return infos
    end
    return nil
end

function _M.dump_all_services_info()
    local services = get_services()
    local infos = iter_add_get_services_info(services, nil)
    return 200, infos
end

function _M.dump_service_info()
    local services = get_services()
    local uri_segs = core.utils.split_uri(ngx_var.uri)
    local svc_id = uri_segs[4]
    local info = iter_add_get_services_info(services, svc_id)
    if not info then
        return 404, {error_msg = str_format("service[%s] not found", svc_id)}
    end
    return 200, info
end

-- the ssl-session-ticket metadata carries key material, never dump it
local function metadata_value(name, metadata)
    if name == ticket_record.name then
        return ticket_record.redact(metadata.value)
    end

    return metadata.value
end

function _M.dump_all_plugin_metadata()
    local names = core.config.local_conf().plugins
    local metadatas = core.table.new(0, #names)
    for _, name in ipairs(names) do
        local metadata = plugin.plugin_metadata(name)
        if metadata then
            core.table.insert(metadatas, metadata_value(name, metadata))
        end
    end
    return 200, metadatas
end

function _M.dump_plugin_metadata()
    local uri_segs = core.utils.split_uri(ngx_var.uri)
    local name = uri_segs[4]
    local metadata = plugin.plugin_metadata(name)
    if not metadata then
        return 404, {error_msg = str_format("plugin metadata[%s] not found", name)}
    end
    return 200, metadata_value(name, metadata)
end

function _M.get_ssl_session_ticket()
    return session_ticket_status.get()
end

function _M.post_reload_plugins()
    -- Bump the shared version before broadcasting so that a worker which misses the
    -- event (the resty.events broker gives no delivery guarantee while a worker is
    -- reconnecting) still converges through the admin reconciliation timer. This is
    -- the same guard the admin reload path added in #13714; the control path was
    -- left out. When the admin is disabled the timer is absent and this is a no-op.
    if plugins_conf_ver_dict then
        local _, incr_err = plugins_conf_ver_dict:incr(PLUGINS_CONF_VERSION_KEY, 1, 0)
        if incr_err then
            core.log.error("failed to increase plugins conf version: ", incr_err)
            core.response.exit(503, {error_msg = "failed to record plugins reload"})
        end
    end

    local success, err = events:post(_M.RELOAD_EVENT, ngx.req.get_method(), ngx.time())
    if not success then
        core.response.exit(503, err)
    end

    core.response.exit(200, "done")
end

return {
    -- /v1/schema
    {
        methods = {"GET"},
        uris = {"/schema"},
        handler = _M.schema,
    },
    -- /v1/lrucache
    {
        methods = {"GET"},
        uris = {"/lrucache"},
        handler = require("apisix.control.lrucache"),
    },
    -- /v1/healthcheck
    {
        methods = {"GET"},
        uris = {"/healthcheck"},
        handler = _M.get_health_checkers,
    },
    -- /v1/healthcheck/{src_type}/{src_id}
    {
        methods = {"GET"},
        uris = {"/healthcheck/*"},
        handler = _M.get_health_checker,
    },
    -- /v1/gc
    {
        methods = {"POST"},
        uris = {"/gc"},
        handler = _M.trigger_gc,
    },
    -- /v1/routes
    {
        methods = {"GET"},
        uris = {"/routes"},
        handler = _M.dump_all_routes_info,
    },
    -- /v1/route/*
    {
        methods = {"GET"},
        uris = {"/route/*"},
        handler = _M.dump_route_info,
    },
    -- /v1/services
    {
        methods = {"GET"},
        uris = {"/services"},
        handler = _M.dump_all_services_info
    },
    -- /v1/service/*
    {
        methods = {"GET"},
        uris = {"/service/*"},
        handler = _M.dump_service_info
    },
    -- /v1/upstreams
    {
        methods = {"GET"},
        uris = {"/upstreams"},
        handler = _M.dump_all_upstreams_info,
    },
    -- /v1/upstream/*
    {
        methods = {"GET"},
        uris = {"/upstream/*"},
        handler = _M.dump_upstream_info,
    },
    -- /v1/plugin_metadatas
    {
        methods = {"GET"},
        uris = {"/plugin_metadatas"},
        handler = _M.dump_all_plugin_metadata,
    },
    -- /v1/plugin_metadata/*
    {
        methods = {"GET"},
        uris = {"/plugin_metadata/*"},
        handler = _M.dump_plugin_metadata,
    },
    -- /v1/ssl_session_ticket
    {
        methods = {"GET"},
        uris = {"/ssl_session_ticket"},
        handler = _M.get_ssl_session_ticket,
    },
    -- /v1/plugins/reload
    {
        methods = {"PUT"},
        uris = {"/plugins/reload"},
        handler = _M.post_reload_plugins,
    },
    get_health_checkers = _get_health_checkers,
    reload_event = _M.RELOAD_EVENT,
}
