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
local require       = require
local core          = require("apisix.core")
local config_util   = require("apisix.core.config_util")
local enable_debug  = require("apisix.debug").enable_debug
local wasm          = require("apisix.wasm")
local expr          = require("resty.expr.v1")
local secret        = require("apisix.secret")

local ngx           = ngx
local ngx_ok        = ngx.OK
local ngx_print     = ngx.print
local ngx_flush     = ngx.flush
local crc32         = ngx.crc32_short
local ngx_exit      = ngx.exit
local pkg_loaded    = package.loaded
local sort_tab      = table.sort
local pcall         = pcall
local ipairs        = ipairs
local pairs         = pairs
local type          = type
local local_plugins = core.table.new(32, 0)
local tostring      = tostring
local error         = error
local getmetatable  = getmetatable
local setmetatable  = setmetatable
local sub_str       = string.sub
local tracer    = require("apisix.tracer")
local yaml_null = require("lyaml").null
-- make linter happy to avoid error: getting the Lua global "load"
-- luacheck: globals load, ignore lua_load
local lua_load          = load
local is_http       = ngx.config.subsystem == "http"
local local_plugins_hash    = core.table.new(0, 32)
local stream_local_plugins  = core.table.new(32, 0)
local stream_local_plugins_hash = core.table.new(0, 32)


local merged_route = core.lrucache.new({
    ttl = 300, count = 512
})
local merged_stream_route = core.lrucache.new({
    ttl = 300, count = 512
})
local expr_lrucache = core.lrucache.new({
    ttl = 300, count = 512
})
local meta_pre_func_load_lrucache = core.lrucache.new({
    ttl = 300, count = 512
})
local merge_global_rule_lrucache = core.lrucache.new({
    ttl = 300, count = 512
})

-- Cache for resolved plugin confs: original_conf -> {resolved, secret_vals}
-- Weak keys ensure entries are GC'd when original conf is replaced (config reload)
-- Weak-keyed cache: original_conf -> {resolved, secret_vals}.
-- Avoids deepcopy on every request when secret values haven't changed,
-- which preserves plugins' internal caches that use conf table identity
-- as cache key (e.g. ai-rate-limiting's limit_conf_cache).
local _resolved_cache = setmetatable({}, {__mode = "k"})
local _no_secret_ref = setmetatable({}, {__mode = "k"})

local function vals_equal(a, b)
    if a == b then
        return true
    end
    if not a or not b then
        return false
    end
    for k, v in pairs(a) do
        if b[k] ~= v then
            return false
        end
    end
    for k in pairs(b) do
        if a[k] == nil then
            return false
        end
    end
    return true
end

local function resolve_plugin_conf(conf)
    if _no_secret_ref[conf] then
        return conf
    end
    if not secret.has_secret_ref(conf) then
        _no_secret_ref[conf] = true
        return conf
    end

    local current_vals = secret.collect_secret_values(conf, true)

    local cached = _resolved_cache[conf]
    if cached and vals_equal(cached.secret_vals, current_vals) then
        return cached.resolved
    end

    local resolved = secret.fetch_secrets(conf, true)
    _resolved_cache[conf] = {resolved = resolved, secret_vals = current_vals}
    return resolved
end

local local_conf
local check_plugin_metadata

local _M = {
    version         = 0.3,

    load_times      = 0,
    plugins         = local_plugins,
    plugins_hash    = local_plugins_hash,

    stream_load_times= 0,
    stream_plugins  = stream_local_plugins,
    stream_plugins_hash = stream_local_plugins_hash,
}


local function plugin_attr(name)
    -- TODO: get attr from synchronized data
    local local_conf = core.config.local_conf()
    return core.table.try_read_attr(local_conf, "plugin_attr", name)
end
_M.plugin_attr = plugin_attr


local function sort_plugin(l, r)
    return l.priority > r.priority
end

-- the plugin objects of the confs being sorted, set only while filter() sorts
local sorting_plugin_objs

local function effective_priority(plugin_conf)
    local meta = plugin_conf._meta
    return meta and meta.priority or sorting_plugin_objs[plugin_conf].priority
end

local function custom_sort_plugin(l, r)
    return effective_priority(l) > effective_priority(r)
end

local function check_disable(plugin_conf)
    if not plugin_conf then
        return nil
    end

    if not plugin_conf._meta then
       return nil
    end

    if type(plugin_conf._meta) ~= "table" then
        return nil
    end

    return plugin_conf._meta.disable
end


local function warn_unavailable_plugin(name, plugin_conf)
    if check_disable(plugin_conf) ~= true then
        core.log.warn("plugin [", name, "] is not enabled and will be skipped")
    end
end
-- exposed for callers that must not act on a plugin config which never runs,
-- such as the control API reporting the health checkers a plugin owns
_M.check_disable = check_disable

local PLUGIN_TYPE_HTTP = 1
local PLUGIN_TYPE_STREAM = 2
local PLUGIN_TYPE_HTTP_WASM = 3
local function unload_plugin(name, plugin_type)
    if plugin_type == PLUGIN_TYPE_HTTP_WASM then
        return
    end

    -- Don't unload stream plugins in the HTTP subsystem.
    if plugin_type == PLUGIN_TYPE_STREAM and is_http then
        return
    end

    local pkg_name = "apisix.plugins." .. name
    if plugin_type == PLUGIN_TYPE_STREAM then
        pkg_name = "apisix.stream.plugins." .. name
    end

    local old_plugin = pkg_loaded[pkg_name]
    if old_plugin and type(old_plugin.destroy) == "function" then
        old_plugin.destroy()
    end

    pkg_loaded[pkg_name] = nil
end


local function load_plugin(name, plugins_list, plugin_type)
    local ok, plugin
    if plugin_type == PLUGIN_TYPE_HTTP_WASM  then
        -- for wasm plugin, we pass the whole attrs instead of name
        ok, plugin = wasm.require(name)
        name = name.name
    else
        local pkg_name = "apisix.plugins." .. name
        if plugin_type == PLUGIN_TYPE_STREAM then
            pkg_name = "apisix.stream.plugins." .. name
        end

        ok, plugin = pcall(require, pkg_name)
    end

    if not ok then
        core.log.error("failed to load plugin [", name, "] err: ", plugin)
        return
    end

    if not plugin.priority then
        core.log.error("invalid plugin [", name,
                        "], missing field: priority")
        return
    end

    if not plugin.version then
        core.log.error("invalid plugin [", name, "] missing field: version")
        return
    end

    if type(plugin.schema) ~= "table" then
        core.log.error("invalid plugin [", name, "] schema field")
        return
    end

    if not plugin.schema.properties then
        plugin.schema.properties = {}
    end

    local properties = plugin.schema.properties
    local plugin_injected_schema = core.schema.plugin_injected_schema

    if plugin.schema['$comment'] ~= plugin_injected_schema['$comment'] then
        if properties._meta then
            core.log.error("invalid plugin [", name,
                           "]: found forbidden '_meta' field in the schema")
            return
        end

        properties._meta = plugin_injected_schema._meta
        -- new injected fields should be added under `_meta`
        -- 1. so we won't break user's code when adding any new injected fields
        -- 2. the semantics is clear, especially in the doc and in the caller side

        plugin.schema['$comment'] = plugin_injected_schema['$comment']
    end

    plugin.name = name
    plugin.attr = plugin_attr(name)
    core.table.insert(plugins_list, plugin)

    -- Don't initialize stream plugins in the HTTP subsystem.
    -- The modules are loaded for schema validation (admin API),
    -- but init/workflow_handler functions must only run in the stream subsystem.
    if plugin_type == PLUGIN_TYPE_STREAM and is_http then
        return
    end

    if plugin.init then
        plugin.init()
    end

    if plugin.workflow_handler then
        plugin.workflow_handler()
    end

    return
end


local function load(plugin_names, wasm_plugin_names)
    local processed = {}
    for _, name in ipairs(plugin_names) do
        if processed[name] == nil then
            processed[name] = true
        end
    end
    for _, attrs in ipairs(wasm_plugin_names) do
        if processed[attrs.name] == nil then
            processed[attrs.name] = attrs
        end
    end

    core.log.warn("new plugins: ", core.json.delay_encode(processed))

    for name, plugin in pairs(local_plugins_hash) do
        local ty = PLUGIN_TYPE_HTTP
        if plugin.type == "wasm" then
            ty = PLUGIN_TYPE_HTTP_WASM
        end
        unload_plugin(name, ty)
    end

    core.table.clear(local_plugins)
    core.table.clear(local_plugins_hash)

    for name, value in pairs(processed) do
        local ty = PLUGIN_TYPE_HTTP
        if type(value) == "table" then
            ty = PLUGIN_TYPE_HTTP_WASM
            name = value
        end
        load_plugin(name, local_plugins, ty)
    end

    -- sort by plugin's priority
    if #local_plugins > 1 then
        sort_tab(local_plugins, sort_plugin)
    end

    for i, plugin in ipairs(local_plugins) do
        local_plugins_hash[plugin.name] = plugin
        if enable_debug() then
            core.log.warn("loaded plugin and sort by priority:",
                          " ", plugin.priority,
                          " name: ", plugin.name)
        end
    end

    _M.load_times = _M.load_times + 1
    core.log.info("load plugin times: ", _M.load_times)
    return true
end


local function load_stream(plugin_names)
    local processed = {}
    for _, name in ipairs(plugin_names) do
        if processed[name] == nil then
            processed[name] = true
        end
    end

    core.log.warn("new plugins: ", core.json.delay_encode(processed))

    for name in pairs(stream_local_plugins_hash) do
        unload_plugin(name, PLUGIN_TYPE_STREAM)
    end

    core.table.clear(stream_local_plugins)
    core.table.clear(stream_local_plugins_hash)

    for name in pairs(processed) do
        load_plugin(name, stream_local_plugins, PLUGIN_TYPE_STREAM)
    end

    -- sort by plugin's priority
    if #stream_local_plugins > 1 then
        sort_tab(stream_local_plugins, sort_plugin)
    end

    for i, plugin in ipairs(stream_local_plugins) do
        stream_local_plugins_hash[plugin.name] = plugin
        if enable_debug() then
            core.log.warn("loaded stream plugin and sort by priority:",
                          " ", plugin.priority,
                          " name: ", plugin.name)
        end
    end

    _M.stream_load_times = _M.stream_load_times + 1
    core.log.info("stream plugins: ",
                  core.json.delay_encode(stream_local_plugins, true))
    core.log.info("load stream plugin times: ", _M.stream_load_times)
    return true
end


local function get_plugin_names(config)
    local http_plugin_names
    local stream_plugin_names

    if not config then
        -- called during starting or hot reload in admin
        local err
        local_conf, err = core.config.local_conf(true)
        if not local_conf then
            -- the error is unrecoverable, so we need to raise it
            error("failed to load the configuration file: " .. err)
        end

        http_plugin_names = local_conf.plugins
        stream_plugin_names = local_conf.stream_plugins
    else
        -- called during synchronizing plugin data
        http_plugin_names = {}
        stream_plugin_names = {}
        local plugins_conf = config.value
        -- plugins_conf can be nil when another instance writes into etcd key "/apisix/plugins/"
        if not plugins_conf then
            return true
        end

        for _, conf in ipairs(plugins_conf) do
            if conf.stream then
                core.table.insert(stream_plugin_names, conf.name)
            else
                core.table.insert(http_plugin_names, conf.name)
            end
        end
    end

    return false, http_plugin_names, stream_plugin_names
end


function _M.load(config)
    local ignored, http_plugin_names, stream_plugin_names = get_plugin_names(config)
    if ignored then
        return local_plugins
    end

    if ngx.config.subsystem == "http" then
        if not http_plugin_names then
            core.log.error("failed to read plugin list from local file")
        else
            local wasm_plugin_names = {}
            if local_conf.wasm then
                wasm_plugin_names = local_conf.wasm.plugins
            end

            local ok, err = load(http_plugin_names, wasm_plugin_names)
            if not ok then
                core.log.error("failed to load plugins: ", err)
            end
        end
    end

    if not stream_plugin_names then
        core.log.warn("failed to read stream plugin list from local file")
    else
        local ok, err = load_stream(stream_plugin_names)
        if not ok then
            core.log.error("failed to load stream plugins: ", err)
        end
    end

    -- for test
    return local_plugins
end


function _M.exit_worker()
    for name, plugin in pairs(local_plugins_hash) do
        local ty = PLUGIN_TYPE_HTTP
        if plugin.type == "wasm" then
            ty = PLUGIN_TYPE_HTTP_WASM
        end
        unload_plugin(name, ty)
    end

    -- we need to load stream plugin so that we can check their schemas in
    -- Admin API. Maybe we can avoid calling `load` in this case? So that
    -- we don't need to call `destroy` too
    for name in pairs(stream_local_plugins_hash) do
        unload_plugin(name, PLUGIN_TYPE_STREAM)
    end
end


-- Record an executed plugin phase function as "name#phase" in
-- ctx.debug_plugins, keeping the execution order. The entries collected
-- before the response header is sent are reported via the Apisix-Plugins
-- response header, the rest are logged as a warn log instead.
local function trace_plugin_exec_for_debug(ctx, plugin_name, phase)
    if not enable_debug() then
        return
    end

    if not ctx then
        return
    end

    local item = plugin_name .. "#" .. phase
    local debug_plugins = ctx.debug_plugins
    if not debug_plugins then
        debug_plugins = core.table.new(4, 0)
        ctx.debug_plugins = debug_plugins
    else
        -- a phase function may run more than once, e.g. the body_filter
        -- one runs per response chunk, so record it only once
        for i = 1, #debug_plugins do
            if debug_plugins[i] == item then
                return
            end
        end
    end

    core.table.insert(debug_plugins, item)

    if not is_http or ngx.headers_sent then
        core.log.warn("Apisix-Plugins: ", item)
    end
end


local POST_RESP_HEADER_PHASES = {"body_filter", "delayed_body_filter", "log"}
-- The phase functions running after the response header is sent can not be
-- traced at execution time and reported in the Apisix-Plugins response
-- header. Instead, infer them from the filtered plugin list right before
-- the response header is generated: a plugin carrying such a phase function
-- is expected to execute it. The inferred entries may not fully match the
-- real execution, e.g. a plugin skipped at runtime by its `_meta.filter`
-- is still reported.
function _M.trace_expected_plugins_for_debug(api_ctx)
    if not enable_debug() then
        return
    end

    local plugins = api_ctx.plugins
    if not plugins then
        return
    end

    for _, phase in ipairs(POST_RESP_HEADER_PHASES) do
        for i = 1, #plugins, 2 do
            if plugins[i][phase] then
                trace_plugin_exec_for_debug(api_ctx, plugins[i].name, phase)
            end
        end
    end
end


local function meta_filter(ctx, plugin_name, plugin_conf)
    local filter = plugin_conf._meta and plugin_conf._meta.filter
    if not filter then
        return true
    end

    local match_cache_key =
        ctx.conf_type .. "#" .. ctx.conf_id .. "#"
            .. ctx.conf_version .. "#" .. plugin_name .. "#meta_filter_matched"
    if ctx[match_cache_key] ~= nil then
        return ctx[match_cache_key]
    end

    local ex, ok, err
    if ctx then
        ex, err = expr_lrucache(plugin_name .. ctx.conf_type .. ctx.conf_id,
                                 ctx.conf_version, expr.new, filter)
    else
        ex, err = expr.new(filter)
    end
    if not ex then
        core.log.warn("failed to get the 'vars' expression: ", err ,
                         " plugin_name: ", plugin_name)
        return true
    end
    ok, err = ex:eval(ctx.var)
    if err then
        core.log.warn("failed to run the 'vars' expression: ", err,
                         " plugin_name: ", plugin_name)
        return true
    end

    ctx[match_cache_key] = ok
    return ok
end


function _M.filter(ctx, conf, plugins, route_conf)
    local user_plugin_conf = conf.value.plugins
    if user_plugin_conf == nil or
       core.table.nkeys(user_plugin_conf) == 0 then
        -- when 'plugins' is given, always return 'plugins' itself instead
        -- of another one
        return plugins or core.tablepool.fetch("plugins", 0, 0)
    end

    local custom_sort = false
    local route_plugin_conf = route_conf and route_conf.value.plugins
    plugins = plugins or core.tablepool.fetch("plugins", 32, 0)
    for _, plugin_obj in ipairs(local_plugins) do
        local name = plugin_obj.name
        local plugin_conf = user_plugin_conf[name]

        if type(plugin_conf) ~= "table" then
            goto continue
        end

        if check_disable(plugin_conf) then
            goto continue
        end

        if route_plugin_conf ~= nil then
            local plugin_conf_in_route = route_plugin_conf[name]
            local disable_in_route = check_disable(plugin_conf_in_route)
            if plugin_conf_in_route and not disable_in_route then
                if plugin_obj.run_policy == "prefer_route" then
                    goto continue
                end

                -- A global rule that opts in through `_meta.run_policy` gives way
                -- only when the route's instance runs for this request. ctx.conf_*
                -- still describe the route here (see run_global_rules), so the
                -- route's filter result is cached under the route, as it is when
                -- the route's instance runs, and never under the global rule.
                local meta = plugin_conf._meta
                if meta and meta.run_policy == "prefer_route"
                   and meta_filter(ctx, name, plugin_conf_in_route)
                then
                    goto continue
                end
            end
        end

        if plugin_conf._meta and plugin_conf._meta.priority then
            custom_sort = true
        end

        core.table.insert(plugins, plugin_obj)
        core.table.insert(plugins, plugin_conf)

        ::continue::
    end

    if custom_sort then
        local tmp_plugin_objs = core.tablepool.fetch("tmp_plugin_objs", 0, #plugins / 2)
        local tmp_plugin_confs = core.tablepool.fetch("tmp_plugin_confs", #plugins / 2, 0)

        for i = 1, #plugins, 2 do
            local plugin_obj = plugins[i]
            local plugin_conf = plugins[i + 1]

            tmp_plugin_objs[plugin_conf] = plugin_obj
            core.table.insert(tmp_plugin_confs, plugin_conf)
        end

        sorting_plugin_objs = tmp_plugin_objs
        sort_tab(tmp_plugin_confs, custom_sort_plugin)
        sorting_plugin_objs = nil

        local index
        for i = 1, #tmp_plugin_confs do
            index = i * 2 - 1
            local plugin_conf = tmp_plugin_confs[i]
            local plugin_obj = tmp_plugin_objs[plugin_conf]
            plugins[index] = plugin_obj
            plugins[index + 1] = plugin_conf
        end

        core.tablepool.release("tmp_plugin_objs", tmp_plugin_objs)
        core.tablepool.release("tmp_plugin_confs", tmp_plugin_confs)
    end

    -- resolve $secret:// and $env:// references in plugin confs
    for i = 2, #plugins, 2 do
        local resolved = resolve_plugin_conf(plugins[i])
        if resolved ~= plugins[i] then
            plugins[i] = resolved
        end
    end

    return plugins
end


function _M.stream_filter(user_route, plugins)
    plugins = plugins or core.table.new(#stream_local_plugins * 2, 0)
    local user_plugin_conf = user_route.value.plugins
    if user_plugin_conf == nil then
        return plugins
    end

    for _, plugin_obj in ipairs(stream_local_plugins) do
        local name = plugin_obj.name
        local plugin_conf = user_plugin_conf[name]

        local disable = check_disable(plugin_conf)
        if type(plugin_conf) == "table" and not disable then
            core.table.insert(plugins, plugin_obj)
            core.table.insert(plugins, plugin_conf)
        end
    end

    -- resolve $secret:// and $env:// references in stream plugin confs
    for i = 2, #plugins, 2 do
        local resolved = resolve_plugin_conf(plugins[i])
        if resolved ~= plugins[i] then
            plugins[i] = resolved
        end
    end

    return plugins
end


local function merge_service_route(service_conf, route_conf)
    local new_conf = core.table.deepcopy(service_conf)
    new_conf.value.service_id = new_conf.value.id
    new_conf.value.id = route_conf.value.id
    new_conf.modifiedIndex = route_conf.modifiedIndex

    if route_conf.value.plugins then
        for name, conf in pairs(route_conf.value.plugins) do
            if not new_conf.value.plugins then
                new_conf.value.plugins = {}
            end

            new_conf.value.plugins[name] = conf
        end
    end

    local route_upstream = route_conf.value.upstream
    if route_upstream then
        new_conf.value.upstream = route_upstream
        new_conf.value.upstream_id = nil
        new_conf.has_domain = route_conf.has_domain
    end

    if route_conf.value.upstream_id then
        new_conf.value.upstream_id = route_conf.value.upstream_id
        new_conf.has_domain = route_conf.has_domain
    end

    if route_conf.value.script then
        new_conf.value.script = route_conf.value.script
    end

    if route_conf.value.timeout then
        new_conf.value.timeout = route_conf.value.timeout
    end

    if route_conf.value.name then
        new_conf.value.name = route_conf.value.name
    else
        new_conf.value.name = nil
    end

    if route_conf.value.hosts then
        new_conf.value.hosts = route_conf.value.hosts
    end
    if not new_conf.value.hosts and route_conf.value.host then
        new_conf.value.host = route_conf.value.host
    end

    if route_conf.value.labels then
        new_conf.value.labels = route_conf.value.labels
    end

    -- core.log.info("merged conf : ", core.json.delay_encode(new_conf))
    return new_conf
end


function _M.merge_service_route(service_conf, route_conf)
    -- the confs hold decrypted values, so log their ids only
    core.log.info("merge service [", service_conf.value.id, "] into route [",
                  route_conf.value.id, "]")

    local route_service_key = route_conf.value.id .. "#"
        .. route_conf.modifiedIndex .. "#" .. service_conf.modifiedIndex
    return merged_route(route_service_key, service_conf,
                        merge_service_route,
                        service_conf, route_conf)
end


local function merge_service_stream_route(service_conf, route_conf)
    -- because many fields in Service are not supported by stream route,
    -- so we copy the stream route as base object
    local new_conf = core.table.deepcopy(route_conf)
    if service_conf.value.plugins then
        for name, conf in pairs(service_conf.value.plugins) do
            if not new_conf.value.plugins then
                new_conf.value.plugins = {}
            end

            if not new_conf.value.plugins[name] then
                new_conf.value.plugins[name] = conf
            end
        end
    end

    new_conf.value.service_id = nil

    if not new_conf.value.upstream and service_conf.value.upstream then
        new_conf.value.upstream = service_conf.value.upstream
    end

    if not new_conf.value.upstream_id and service_conf.value.upstream_id then
        new_conf.value.upstream_id = service_conf.value.upstream_id
    end

    return new_conf
end


function _M.merge_service_stream_route(service_conf, route_conf)
    core.log.info("merge service [", service_conf.value.id, "] into stream route [",
                  route_conf.value.id, "]")

    local version = route_conf.modifiedIndex .. "#" .. service_conf.modifiedIndex
    local route_service_key = route_conf.value.id .. "#"
            .. version
    return merged_stream_route(route_service_key, version,
            merge_service_stream_route,
            service_conf, route_conf)
end


local function merge_consumer_route(route_conf, consumer_conf, consumer_group_conf)
    local has_consumer_plugins = consumer_conf.plugins and
                                    core.table.nkeys(consumer_conf.plugins) > 0
    local has_group_plugins = consumer_group_conf and
                                consumer_group_conf.value and
                                consumer_group_conf.value.plugins and
                                core.table.nkeys(consumer_group_conf.value.plugins) > 0

    if not has_consumer_plugins and not has_group_plugins then
        core.log.info("consumer and consumer group have no plugins")
        return route_conf
    end

    -- some plugins cache request-time state on their conf object (resolved DNS
    -- nodes, probed backend versions, ...). Deep-copying the plugin confs would
    -- hand every consumer its own copy and drop that state, so keep them shared
    -- by reference, as they already are on the route without consumer auth. The
    -- `plugins` container itself is still a fresh table, so the merge below
    -- overwrites its keys without touching the original route conf.
    local new_route_conf = core.table.deepcopy(route_conf,
        { shallow_prefix = "self.value.plugins" })

    local plugins = new_route_conf.value.plugins or {}
    new_route_conf.value.plugins = plugins

    if has_group_plugins then
        for name, conf in pairs(consumer_group_conf.value.plugins) do
            plugins[name] = conf
        end
    end

    if has_consumer_plugins then
        for name, conf in pairs(consumer_conf.plugins) do
            plugins[name] = conf
        end
    end

    return new_route_conf
end


function _M.merge_consumer_route(route_conf, consumer_conf, consumer_group_conf, api_ctx)
    core.log.info("merge consumer [", consumer_conf.id, "] and consumer group [",
                  consumer_group_conf and consumer_group_conf.value.id, "] into route [",
                  route_conf.value.id, "]")

    local flag = route_conf.value.id .. "#" .. route_conf.modifiedIndex
                 .. "#" .. consumer_conf.id .. "#" .. consumer_conf.modifiedIndex

    if consumer_group_conf then
        flag = flag .. "#" .. consumer_group_conf.value.id
            .. "#" .. consumer_group_conf.modifiedIndex
    end

    local new_conf = merged_route(flag, api_ctx.conf_version,
                        merge_consumer_route, route_conf, consumer_conf, consumer_group_conf)

    api_ctx.conf_type = api_ctx.conf_type .. "&consumer"
    api_ctx.conf_version = api_ctx.conf_version .. "&" ..
                           api_ctx.consumer_ver
    api_ctx.conf_id = api_ctx.conf_id .. "&" .. api_ctx.consumer_name

    if consumer_group_conf then
        api_ctx.conf_type = api_ctx.conf_type .. "&consumer_group"
        api_ctx.conf_version = api_ctx.conf_version .. "&" .. consumer_group_conf.modifiedIndex
        api_ctx.conf_id = api_ctx.conf_id .. "&" .. consumer_group_conf.value.id
    end

    return new_conf, new_conf ~= route_conf
end


local init_plugins_syncer
local get_synced_plugins
do
    local plugins_conf

    function get_synced_plugins()
        if not plugins_conf then
            return nil
        end

        local item = plugins_conf:get(plugins_conf.key)
        if item and item.value then
            return item
        end
    end

    function init_plugins_syncer()
        local err
        plugins_conf, err = core.config.new("/plugins", {
            automatic = true,
            item_schema = core.schema.plugins,
            single_item = true,
            filter = function(item)
                -- we need to pass 'item' instead of plugins_conf because
                -- the latter one is nil at the first run
                _M.load(item)
            end,
        })
        if not plugins_conf then
            error("failed to create etcd instance for fetching /plugins : " .. err)
        end
    end
end


-- Hot reload. Where the /plugins syncer holds a list, that list is what this
-- process runs: rebuilding from the local file would replace it until /plugins
-- changes again. Without a syncer, or before its first value, the local file
-- is the only source.
function _M.reload()
    local synced = get_synced_plugins()
    if not synced then
        return _M.load()
    end

    -- the local file is still re-read: the wasm plugin list comes from it
    local err
    local_conf, err = core.config.local_conf(true)
    if not local_conf then
        error("failed to load the configuration file: " .. err)
    end

    return _M.load(synced)
end


function _M.init_prometheus()
    local _, http_plugin_names, stream_plugin_names = get_plugin_names()
    local enabled_in_http = core.table.array_find(http_plugin_names, "prometheus")
    local enabled_in_stream = core.table.array_find(stream_plugin_names, "prometheus")

    -- For stream-only mode, there are separate calls in ngx_tpl.lua.
    -- And for other modes, whether in stream or http plugins,
    -- the prometheus exporter needs to be initialized.
    if is_http and (enabled_in_http or enabled_in_stream) then
        require("apisix.plugins.prometheus.exporter").init_exporter_timer()
    end
end


function _M.init_worker()
    -- someone's plugin needs to be initialized after prometheus
    -- see https://github.com/apache/apisix/issues/3286
    _M.load()

    if local_conf and not local_conf.apisix.enable_admin then
        init_plugins_syncer()
    end

    local plugin_metadatas, err = core.config.new("/plugin_metadata",
        {
            automatic = true,
            checker = check_plugin_metadata
        }
    )
    if not plugin_metadatas then
        error("failed to create etcd instance for fetching /plugin_metadatas : "
              .. err)
    end

    _M.plugin_metadatas = plugin_metadatas
end


function _M.plugin_metadata(name)
    return _M.plugin_metadatas:get(name)
end


function _M.get(name)
    return local_plugins_hash and local_plugins_hash[name]
end


function _M.get_stream(name)
    return stream_local_plugins_hash and stream_local_plugins_hash[name]
end


function _M.get_all(attrs)
    local http_plugins = {}
    local stream_plugins = {}

    if local_plugins_hash then
        for name, plugin_obj in pairs(local_plugins_hash) do
            http_plugins[name] = core.table.pick(plugin_obj, attrs)
        end
    end

    if stream_local_plugins_hash then
        for name, plugin_obj in pairs(stream_local_plugins_hash) do
            stream_plugins[name] = core.table.pick(plugin_obj, attrs)
        end
    end

    return http_plugins, stream_plugins
end


-- A JSON null in a conf, such as the operand of ["http_x", "==", null] in an
-- expression, is cjson.null, which dkjson does not encode on its own.
local function encode_json_null(_, value, _, defaultmessage)
    if value == core.json.null then
        return "null"
    end
    return nil, defaultmessage
end


-- Request-time state of a conf table: the cached conf_version, merge flags,
-- resolved DNS nodes, ... It is kept in the __index of the table's own metatable,
-- so it reads as tab[key] but stays out of pairs() and so out of conf_version()
-- and of JSON encoding: plugin confs are shared between routes, services,
-- plugin_configs and consumers, and which request writes such state first
-- differs between workers. A deep copy shares the metatable, and so reads the
-- state of the table it was copied from until it writes its own.
function _M.set_runtime_state(tab, key, value)
    if sub_str(key, 1, 1) ~= "_" then
        error("set_runtime_state: the key must start with '_': " .. key, 2)
    end

    local mt = getmetatable(tab)
    -- an empty object of the configuration is decoded as an empty array, which
    -- keeps the array metatable once check_schema has filled in the defaults
    if mt == core.json.array_mt and tab[1] == nil then
        setmetatable(tab, nil)
        mt = nil
    end
    if mt and mt.runtime_state_of == nil then
        error("set_runtime_state: the table has a metatable of its own", 2)
    end

    if not mt or mt.runtime_state_of ~= tab then
        local state = {}
        if mt then
            for k, v in pairs(mt.__index) do
                state[k] = v
            end
        end

        mt = {__index = state, runtime_state_of = tab}
        setmetatable(tab, mt)
    end

    mt.__index[key] = value
end


-- An empty value in a YAML configuration, such as `key-auth:`, is decoded as the
-- null sentinel of lyaml, one table shared by the whole document. It is replaced
-- by a table of its own before anything is written onto it.
function _M.own_empty_yaml_value(parent, key)
    local value = parent[key]
    if value == yaml_null then
        value = {}
        parent[key] = value
    end
    return value
end
local own_empty_yaml_value = _M.own_empty_yaml_value


-- conf_version returns a version which only depends on the value of conf,
-- instead of where this plugin conf belongs to
function _M.conf_version(conf)
    local version = conf._version
    if not version then
        -- a new state on every call: dkjson keeps its buffer in the state when it
        -- raises, and a reused state would then make encode() return true
        local data = core.json.stably_encode(conf, {
            sortkey = true,
            exception = encode_json_null,
        })
        version = tostring(crc32(data))
        _M.set_runtime_state(conf, "_version", version)
        core.log.info("init plugin-level conf version: ", version)
    end

    return version
end



local function check_single_plugin_schema(name, plugin_conf, schema_type, skip_disabled_plugin,
                                          ignore_disabled_plugin)
    if type(plugin_conf) ~= "table" then
        return false, "invalid plugin conf type " .. type(plugin_conf) ..
            " for plugin [" .. tostring(name) .. "]"
    end

    local plugin_obj = local_plugins_hash[name]
    if not plugin_obj then
        if ignore_disabled_plugin then
            return true
        end

        if skip_disabled_plugin then
            warn_unavailable_plugin(name, plugin_conf)
            return true
        else
            return false, "unknown plugin [" .. name .. "]"
        end
    end

    if plugin_obj.check_schema then
        local ok, err = plugin_obj.check_schema(plugin_conf, schema_type)
        if not ok then
            if check_disable(plugin_conf) ~= true then
                return false, "failed to check the configuration of plugin "
                    .. name .. " err: " .. err
            end

            -- the plugin is disabled via _meta.disable so it will never be
            -- executed: an environment dependent failure (e.g. proxy-cache
            -- cache_zone not found on this node) must not invalidate the item
            core.log.warn("failed to check the configuration of disabled plugin ",
                          name, ", accepting it anyway")
        end

        if plugin_conf._meta then
            if plugin_conf._meta.filter then
                ok, err = expr.new(plugin_conf._meta.filter)
                if not ok then
                    return nil, "failed to validate the 'vars' expression: " .. err
                end
            end

            if plugin_conf._meta.pre_function then
                local pre_function, err = meta_pre_func_load_lrucache(plugin_conf._meta.pre_function
                                          , "",
                                          lua_load,
                                          plugin_conf._meta.pre_function, "meta pre_function")
                if not pre_function then
                    return nil, "failed to load _meta.pre_function in plugin " .. name .. ": "
                                 .. err
                end
            end
        end
    end

    return true
end


local enable_data_encryption
local function enable_gde()
    if enable_data_encryption == nil then
        enable_data_encryption =
            core.table.try_read_attr(local_conf, "apisix", "data_encryption",
                    "enable_encrypt_fields") and (core.config.type == "etcd")
        _M.enable_data_encryption = enable_data_encryption
    end

    return enable_data_encryption
end
_M.enable_gde = enable_gde


local function get_plugin_schema_for_gde(name, schema_type)
    local plugin_schema = local_plugins_hash and local_plugins_hash[name]
    if not plugin_schema then
        return nil
    end

    local schema
    if schema_type == core.schema.TYPE_CONSUMER then
        -- when we use a non-auth plugin in the consumer,
        -- where the consumer_schema field does not exist,
        -- we need to fallback to it's schema for encryption and decryption.
        schema = plugin_schema.consumer_schema or plugin_schema.schema
    elseif schema_type == core.schema.TYPE_METADATA then
        schema = plugin_schema.metadata_schema
    else
        schema = plugin_schema.schema
    end

    return schema
end


-- Process a single encrypt_field path on the given config table.
-- Supports:
--   - Arbitrary depth dotted paths (e.g., "a.b.c.d")
--   - Array traversal at intermediate nodes (iterate each element)
--   - Leaf type dispatch: string, array of strings, map of strings
local decrypt_hint = ". This can happen after upgrading if the field was recently "
    .. "added to encrypt_fields; if the value was encrypted, verify the data_encryption "
    .. "keyring. Re-save the configuration via the Admin API to resolve."

local function process_encrypt_field(conf, key_path, operation, plugin_name, op_name)
    local log_func = op_name == "decrypt" and core.log.info or core.log.warn
    local hint = op_name == "decrypt" and decrypt_hint or ""
    local dot_pos = core.string.find(key_path, ".")

    if not dot_pos then
        -- leaf segment
        local val = conf[key_path]
        if val == nil then
            return
        end

        if type(val) == "string" then
            local result, err = operation(val)
            if not result then
                log_func("failed to ", op_name, " the conf of plugin [",
                         plugin_name, "] key [", key_path, "], err: ", err, hint)
            else
                conf[key_path] = result
            end

        elseif type(val) == "table" then
            if core.table.isarray(val) then
                -- array of strings
                for i, item in ipairs(val) do
                    if type(item) == "string" then
                        local result, err = operation(item)
                        if not result then
                            log_func("failed to ", op_name, " the conf of plugin [",
                                     plugin_name, "] key [", key_path,
                                     "] index [", i, "], err: ", err, hint)
                        else
                            val[i] = result
                        end
                    end
                end
            else
                -- map of strings
                for k, v in pairs(val) do
                    if type(v) == "string" then
                        local result, err = operation(v)
                        if not result then
                            log_func("failed to ", op_name, " the conf of plugin [",
                                     plugin_name, "] key [", key_path,
                                     ".", k, "], err: ", err, hint)
                        else
                            val[k] = result
                        end
                    end
                end
            end
        end

    else
        -- intermediate segment: split on first dot and recurse
        local segment = key_path:sub(1, dot_pos - 1)
        local rest = key_path:sub(dot_pos + 1)
        local val = conf[segment]

        if val == nil or type(val) ~= "table" then
            return
        end

        if core.table.isarray(val) then
            -- array: iterate each element and recurse
            for _, item in ipairs(val) do
                if type(item) == "table" then
                    process_encrypt_field(item, rest, operation, plugin_name, op_name)
                end
            end
        else
            -- map: recurse into it
            process_encrypt_field(val, rest, operation, plugin_name, op_name)
        end
    end
end
_M.process_encrypt_field = process_encrypt_field


-- marked values are left to `decrypt_marked_conf`
local function decrypt_unmarked(value)
    if core.data_encryption.has_marker(value) then
        return value
    end

    return core.data_encryption.decrypt(value)
end


local function decrypt_conf(name, conf, schema_type, decrypt)
    if not enable_gde() then
        return
    end
    local schema = get_plugin_schema_for_gde(name, schema_type)
    if not schema then
        core.log.warn("failed to get schema for plugin: ", name)
        return
    end

    if schema.encrypt_fields and not core.table.isempty(schema.encrypt_fields) then
        for _, key in ipairs(schema.encrypt_fields) do
            process_encrypt_field(conf, key, decrypt or decrypt_unmarked, name, "decrypt")
        end
    end
end
_M.decrypt_conf = decrypt_conf


local function decrypt_field(value)
    if core.data_encryption.has_marker(value) then
        return core.data_encryption.decrypt_marked(value)
    end
    return core.data_encryption.decrypt(value)
end


-- PATCH only decrypts fields that encrypt_conf will encrypt again on write.
-- Keep marked values outside encrypt_fields in their original stored form.
function _M.decrypt_conf_for_patch(name, conf, schema_type)
    decrypt_conf(name, conf, schema_type, decrypt_field)
end


-- marked values decrypted in place, by the table holding them, for a plugin
-- loaded later that decrypts them itself
local marked_origins = setmetatable({}, {__mode = "k"})


-- Decrypt in place every string under `conf` that carries the encryption
-- marker, whatever the `encrypt_fields` of the plugin. A value that fails to
-- decrypt is logged and kept as it is. With `keep_origin`, the marked values
-- stay available through marked_origin.
local function decrypt_marked_conf(name, conf, path, keep_origin)
    if type(conf) ~= "table" then
        return
    end

    for k, v in pairs(conf) do
        local tv = type(v)
        if tv == "string" then
            if core.data_encryption.has_marker(v) then
                local plain, err = core.data_encryption.decrypt_marked(v)
                if plain then
                    if keep_origin then
                        local origins = marked_origins[conf]
                        if not origins then
                            origins = {}
                            marked_origins[conf] = origins
                        end
                        origins[k] = v
                    end
                    conf[k] = plain
                else
                    core.log.warn("failed to decrypt the value of plugin [", name, "] key [",
                                  path and path .. "." .. tostring(k) or tostring(k), "]: ", err)
                end
            end

        elseif tv == "table" then
            decrypt_marked_conf(name, v, path and path .. "." .. tostring(k) or tostring(k),
                                keep_origin)
        end
    end
end
_M.decrypt_marked_conf = decrypt_marked_conf


-- the marked value that `conf[key]` held before decrypt_marked_conf decrypted
-- it in place with `keep_origin`
function _M.marked_origin(conf, key)
    local origins = marked_origins[conf]
    return origins and origins[key]
end


-- Decrypt a stored plugin conf for the Admin API: the `encrypt_fields`, then
-- the marked values, when data encryption is enabled.
function _M.decrypt_stored_conf(name, conf, schema_type)
    if enable_gde() then
        decrypt_conf(name, conf, schema_type)
        decrypt_marked_conf(name, conf)
    end
end


local function encrypt_conf(name, conf, schema_type)
    if not enable_gde() then
        return
    end
    local schema = get_plugin_schema_for_gde(name, schema_type)
    if not schema then
        core.log.warn("failed to get schema for plugin: ", name)
        return
    end

    if schema.encrypt_fields and not core.table.isempty(schema.encrypt_fields) then
        for _, key in ipairs(schema.encrypt_fields) do
            process_encrypt_field(conf, key, core.data_encryption.encrypt_with_marker, name,
                                  "encrypt")
        end
    end
end
_M.encrypt_conf = encrypt_conf


check_plugin_metadata = function(item)
    -- A plugin_metadata entry takes no effect until its plugin is enabled,
    -- so entries of disabled or unknown plugins are ignored silently. This
    -- also covers the entries of the other subsystem's plugins: the
    -- plugin_metadata directory is watched by both the http and the stream
    -- subsystems, while each of them only loads its own plugins.
    local ok, err = check_single_plugin_schema(item.id, item,
                                               core.schema.TYPE_METADATA, false, true)
    if ok and enable_gde() then
        -- the schema of an unloaded plugin is unavailable, so decrypting its
        -- metadata would only produce a "failed to get schema" warning
        if local_plugins_hash[item.id] then
            decrypt_conf(item.id, item, core.schema.TYPE_METADATA)
        end

        local p = local_plugins_hash[item.id] or stream_local_plugins_hash[item.id]
        -- a plugin that validates what it decrypts keeps the marked values
        if not (p and p.keep_marked_metadata) then
            -- a plugin loaded later may decrypt them itself
            decrypt_marked_conf(item.id, item, nil, not p)
        end
    end

    return ok, err
end


local function own_empty_yaml_plugin_conf(plugins_conf, name)
    local plugin_conf = own_empty_yaml_value(plugins_conf, name)
    if type(plugin_conf) == "table" then
        own_empty_yaml_value(plugin_conf, "_meta")
    end
    return plugin_conf
end


-- `_meta.run_policy` lets a global rule give way to the route, so anywhere else
-- it is rejected instead of being accepted and doing nothing
local function check_run_policy_scope(name, plugin_conf)
    if plugin_conf._meta and plugin_conf._meta.run_policy ~= nil then
        return false, "failed to check the configuration of plugin " .. name
                      .. " err: _meta.run_policy is only supported in global rules"
    end

    return true
end


local function check_schema(plugins_conf, schema_type, skip_disabled_plugin, is_global_rule)
    for name in pairs(plugins_conf) do
        local plugin_conf = own_empty_yaml_plugin_conf(plugins_conf, name)
        local ok, err = check_single_plugin_schema(name, plugin_conf,
            schema_type, skip_disabled_plugin)
        if not ok then
            return false, err
        end

        if not is_global_rule then
            ok, err = check_run_policy_scope(name, plugin_conf)
            if not ok then
                return false, err
            end
        end
    end

    return true
end
_M.check_schema = check_schema


local function stream_check_schema(plugins_conf, schema_type, skip_disabled_plugin)
    for name in pairs(plugins_conf) do
        local plugin_conf = own_empty_yaml_plugin_conf(plugins_conf, name)
        core.log.info("check stream plugin schema, name: ", name)
        if type(plugin_conf) ~= "table" then
            return false, "invalid plugin conf type " .. type(plugin_conf) ..
                " for plugin [" .. name .. "]"
        end

        local ok, err = check_run_policy_scope(name, plugin_conf)
        if not ok then
            return false, err
        end

        local plugin_obj = stream_local_plugins_hash[name]
        if not plugin_obj then
            if skip_disabled_plugin then
                warn_unavailable_plugin(name, plugin_conf)
                goto CONTINUE
            else
                return false, "unknown plugin [" .. name .. "]"
            end
        end

        if plugin_obj.check_schema then
            local ok, err = plugin_obj.check_schema(plugin_conf, schema_type)
            if not ok then
                if check_disable(plugin_conf) ~= true then
                    return false, "failed to check the configuration of "
                                  .. "stream plugin [" .. name .. "]: " .. err
                end

                core.log.warn("failed to check the configuration of disabled ",
                              "stream plugin [", name, "], accepting it anyway")
            end
        end

        ::CONTINUE::
    end

    return true
end
_M.stream_check_schema = stream_check_schema


local function check_item_plugins(item, schema_type, is_global_rule)
    if item.plugins then
        if enable_gde() then
            -- decrypt conf before validation so that content-level checks
            -- (e.g. ai-proxy service_account_json JSON parsing) see plaintext
            for name, conf in pairs(item.plugins) do
                decrypt_conf(name, conf, schema_type)
                decrypt_marked_conf(name, conf)
            end
        end

        local skip_disabled_plugins = not (core.config.type == "yaml" or core.config.type == "json")
        return check_schema(item.plugins, schema_type, skip_disabled_plugins, is_global_rule)
    end

    return true
end


function _M.plugin_checker(item, schema_type)
    return check_item_plugins(item, schema_type, false)
end


function _M.global_rule_plugin_checker(item)
    return check_item_plugins(item, nil, true)
end


function _M.stream_plugin_checker(item, in_cp)
    if item.plugins then
        -- config_etcd passes the key as the second checker argument, so only
        -- an explicit boolean marks validation on the control plane.
        local skip_disabled_plugins = in_cp ~= true
        if core.config.type == "yaml" or core.config.type == "json" then
            skip_disabled_plugins = false
        end

        if enable_gde() then
            for name, conf in pairs(item.plugins) do
                decrypt_marked_conf(name, conf)
            end
        end
        return stream_check_schema(item.plugins, nil, skip_disabled_plugins)
    end

    return true
end

local function run_meta_pre_function(conf, api_ctx, name)
    if conf._meta and conf._meta.pre_function then
        local _, pre_function = pcall(meta_pre_func_load_lrucache(conf._meta.pre_function, "",
                                lua_load,
                                conf._meta.pre_function, "meta pre_function"))
        local ok, err = pcall(pre_function, conf, api_ctx)
        if not ok then
            core.log.error("pre_function execution for plugin ", name, " failed: ", err)
        end
    end
end

-- mark a plugin to be skipped for the rest of the request, so a plugin run as
-- a workflow action does not run again in the normal plugin chain
function _M.skip_plugin(ctx, plugin_name)
    if not ctx._skip_plugins then
        ctx._skip_plugins = {}
    end
    ctx._skip_plugins[plugin_name] = true
end


function _M.run_plugin(phase, plugins, api_ctx)
    local plugin_run = false
    api_ctx = api_ctx or ngx.ctx.api_ctx
    if not api_ctx then
        return
    end

    plugins = plugins or api_ctx.plugins
    if not plugins or #plugins == 0 then
        return api_ctx
    end

    if phase ~= "log"
        and phase ~= "header_filter"
        and phase ~= "body_filter"
        and phase ~= "delayed_body_filter"
    then
        -- in the "rewrite_in_consumer" phase, the executed functions
        -- are the "rewrite" ones
        local consumer_rewrite = phase == "rewrite_in_consumer"
        local exec_phase = consumer_rewrite and "rewrite" or phase
        local route_plugins = api_ctx.plugins_before_consumer_merge
        for i = 1, #plugins, 2 do
            -- Only run rewrite for non-auth plugins added by the Consumer or its group.
            if consumer_rewrite and (plugins[i].type == "auth"
                    or (route_plugins and route_plugins[plugins[i].name])) then
                goto CONTINUE
            end

            local phase_func = plugins[i][exec_phase]
            if phase_func then
                local conf = plugins[i + 1]
                if not meta_filter(api_ctx, plugins[i]["name"], conf)then
                    goto CONTINUE
                end

                -- skip a plugin already run as a workflow action, before any meta hooks
                if api_ctx._skip_plugins and api_ctx._skip_plugins[plugins[i]["name"]] then
                    goto CONTINUE
                end

                run_meta_pre_function(conf, api_ctx, plugins[i]["name"])
                plugin_run = true
                api_ctx._plugin_name = plugins[i]["name"]
                trace_plugin_exec_for_debug(api_ctx, plugins[i]["name"], exec_phase)
                local code, body = phase_func(conf, api_ctx)
                api_ctx._plugin_name = nil
                if code or body then
                    if is_http then
                        if code >= 400 then
                            core.log.warn(plugins[i].name, " exits with http status code ", code)

                            if conf._meta and conf._meta.error_response then
                                -- Whether or not the original error message is output,
                                -- always return the configured message
                                -- so the caller can't guess the real error
                                body = conf._meta.error_response
                            end
                        end

                        core.response.exit(code, body)
                    else
                        if code >= 400 then
                            core.log.warn(plugins[i].name, " exits with status code ", code)
                        end

                        -- a stream session is rejected by closing it, so the
                        -- code never reaches $status; keep it for the log
                        -- phase, which still runs after ngx_exit
                        api_ctx.stream_rejected_code = code

                        ngx_exit(1)
                    end
                end
            end

            ::CONTINUE::
        end
        return api_ctx, plugin_run
    end

    for i = 1, #plugins, 2 do
        local phase_func = plugins[i][phase]
        local conf = plugins[i + 1]
        if phase_func and meta_filter(api_ctx, plugins[i]["name"], conf) then
            -- skip a plugin already run as a workflow action, before any meta hooks
            if api_ctx._skip_plugins and api_ctx._skip_plugins[plugins[i]["name"]] then
                goto CONTINUE
            end
            plugin_run = true
            run_meta_pre_function(conf, api_ctx, plugins[i]["name"])
            api_ctx._plugin_name = plugins[i]["name"]
            trace_plugin_exec_for_debug(api_ctx, plugins[i]["name"], phase)
            local span = tracer.start(api_ctx.ngx_ctx, "apisix.phase." .. phase
                                        .. ".plugins." .. api_ctx._plugin_name)
            phase_func(conf, api_ctx)
            span:finish(api_ctx.ngx_ctx)
            api_ctx._plugin_name = nil
        end

        ::CONTINUE::
    end

    return api_ctx, plugin_run
end

local function set_meta_parent(plugin_conf, parent)
    local meta = own_empty_yaml_value(plugin_conf, "_meta")
    if not meta then
        meta = {}
        _M.set_runtime_state(plugin_conf, "_meta", meta)
    end
    if not meta._parent then
        _M.set_runtime_state(meta, "_parent", {
            resource_key = parent.key,
            resource_version = tostring(parent.modifiedIndex)
        })
    end
end


function _M.set_plugins_meta_parent(plugins, parent)
    if not plugins then
        return
    end
    for name, plugin_conf in pairs(plugins) do
        set_meta_parent(plugin_conf, parent)

        -- the actions of workflow run as plugins of the same parent
        if name == "workflow" and type(plugin_conf.rules) == "table" then
            for _, rule in ipairs(plugin_conf.rules) do
                for _, action in ipairs(rule.actions or {}) do
                    if type(action[2]) == "table" then
                        set_meta_parent(action[2], parent)
                    end
                end
            end
        end
    end
end


local function merge_global_rules(global_rules, conf_version)
    -- First pass: identify duplicate plugins across all global rules
    local plugins_hash = {}
    local seen_plugin = {}
    local values = global_rules
    for _, global_rule in config_util.iterate_values(values) do
        if global_rule.value and global_rule.value.plugins then
            for plugin_name, plugin_conf in pairs(global_rule.value.plugins) do
                if seen_plugin[plugin_name] then
                    core.log.error("Found ", plugin_name,
                                  " configured across different global rules.",
                                  " Removing it from execution list")
                    plugins_hash[plugin_name] = nil
                else
                    plugins_hash[plugin_name] = plugin_conf
                    seen_plugin[plugin_name] = true
                end
            end
        end
    end

    local dummy_global_rule = {
        key = "/apisix/global_rules/dummy",
        value = {
            updated_time = ngx.time(),
            plugins = plugins_hash,
            created_time = ngx.time(),
            id = 1,
        },
        createdIndex = conf_version,
        modifiedIndex = conf_version,
    }

    return dummy_global_rule
end


function _M.run_global_rules(api_ctx, global_rules, conf_version, phase_name)
    if global_rules and #global_rules > 0 then
        local span_name = "run_global_rules." .. phase_name
        local span = tracer.start(api_ctx.ngx_ctx, span_name, tracer.kind.internal)
        local orig_conf_type = api_ctx.conf_type
        local orig_conf_version = api_ctx.conf_version
        local orig_conf_id = api_ctx.conf_id

        if phase_name == "rewrite" then
            api_ctx.global_rules = global_rules
        end

        local dummy_global_rule = merge_global_rule_lrucache(conf_version,
                                                             global_rules,
                                                             merge_global_rules,
                                                             global_rules,
                                                             conf_version)

        local route = api_ctx.matched_route

        -- The filtered set depends only on the merged global rule (itself cached
        -- per conf_version) and on the matched route, so it does not need
        -- recomputing in every phase. This matters most for body_filter, which
        -- runs once per response buffer. Route plugins are already reused this
        -- way through api_ctx.plugins; global rules were not.
        -- The route is part of the key because plugins with
        -- run_policy == "prefer_route" are skipped when the route configures the
        -- same plugin, and api_ctx.matched_route is replaced when a consumer's
        -- configuration is merged in -- which happens after the rewrite phase
        -- has run but before access.
        -- It is filtered before ctx.conf_* are switched to the global rule below:
        -- a global rule's `_meta.run_policy` evaluates the route's `_meta.filter`,
        -- whose per-request result is cached under ctx.conf_*.
        -- The table is returned to the pool in http_log_phase.
        local plugins = api_ctx.global_plugins
        if not (plugins
                and api_ctx.global_plugins_route == route
                and api_ctx.global_plugins_version == dummy_global_rule.modifiedIndex)
        then
            plugins = plugins or core.tablepool.fetch("global_plugins", 32, 0)
            core.table.clear(plugins)
            plugins = _M.filter(api_ctx, dummy_global_rule, plugins, route)

            api_ctx.global_plugins = plugins
            api_ctx.global_plugins_route = route
            api_ctx.global_plugins_version = dummy_global_rule.modifiedIndex
        end

        api_ctx.conf_type = "global_rule"
        api_ctx.conf_version = dummy_global_rule.modifiedIndex
        api_ctx.conf_id = dummy_global_rule.value.id

        _M.run_plugin(phase_name, plugins, api_ctx)

        api_ctx.conf_type = orig_conf_type
        api_ctx.conf_version = orig_conf_version
        api_ctx.conf_id = orig_conf_id
        span:finish(api_ctx.ngx_ctx)
    end
end

-- @param wait boolean When true, use synchronous flush (ngx.flush(true)) so callers
--   can detect client disconnection. Defaults to false (async flush).
-- @return boolean, string|nil Always returns (ok, err). On success returns true.
--   On flush failure or print failure returns false, err.
function _M.lua_response_filter(api_ctx, headers, body, no_flush, wait)
    local plugins = api_ctx.plugins
    if plugins and #plugins > 0 then
        for i = 1, #plugins, 2 do
            local phase_func = plugins[i]["lua_body_filter"]
            if phase_func then
                local conf = plugins[i + 1]
                if not meta_filter(api_ctx, plugins[i]["name"], conf)then
                    goto CONTINUE
                end

                run_meta_pre_function(conf, api_ctx, plugins[i]["name"])
                trace_plugin_exec_for_debug(api_ctx, plugins[i]["name"], "lua_body_filter")
                local code, new_body = phase_func(conf, api_ctx, headers, body)
                if code then
                    if code ~= ngx_ok then
                        ngx.status = code
                    end

                    ngx_print(new_body)
                    ngx_exit(ngx_ok)
                end
                if new_body then
                    body = new_body
                end
            end

            ::CONTINUE::
        end
    end
    local ok, err = ngx_print(body)
    if not ok then
        return false, err
    end
    if not no_flush then
        core.log.debug("lua_response_filter: flushing chunk to client")
        ok, err = ngx_flush(wait == true)
        if not ok then
            return false, err
        end
    end
    return true
end


return _M
