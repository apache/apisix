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
local new_admin_writer, write_plugin_list = core.etcd._take_admin_ops()
local get_uri_args = ngx.req.get_uri_args
local route = require("apisix.utils.router")
local plugin = require("apisix.plugin")
local standalone = require("apisix.admin.standalone")
local config_validate = require("apisix.admin.config_validate")
local v3_adapter = require("apisix.admin.v3_adapter")
local utils = require("apisix.admin.utils")
local ngx = ngx
local get_method = ngx.req.get_method
local ngx_time = ngx.time
local ngx_timer_at = ngx.timer.at
local ngx_timer_every = ngx.timer.every
local ngx_worker_id = ngx.worker.id
local tonumber = tonumber
local tostring = tostring
local str_lower = string.lower
local reload_event = "/apisix/admin/plugins/reload"
local is_http = ngx.config.subsystem == "http"
-- declared unconditionally for the http subsystem in ngx_tpl.lua, and already a
-- hard dependency of the server-info plugin; absent in the stream subsystem
local plugins_conf_ver_dict = is_http and ngx.shared["internal-status"]
local PLUGINS_CONF_VERSION_KEY = "plugins_conf_version"
-- plugins conf version this process has applied, compared against the shared
-- dict by the reconciliation timer registered in init_worker()
local applied_plugins_conf_version = 0
local ipairs = ipairs
local error = error
local type = type


local events
local MAX_REQ_BODY = 1024 * 1024 * 1.5      -- 1.5 MiB


local viewer_methods = {
    get = true,
}

local admin_write_methods = {
    put = true,
    post = true,
    delete = true,
    patch = true,
}


local resources = {
    routes          = require("apisix.admin.routes"),
    services        = require("apisix.admin.services"),
    upstreams       = require("apisix.admin.upstreams"),
    consumers       = require("apisix.admin.consumers"),
    credentials     = require("apisix.admin.credentials"),
    schema          = require("apisix.admin.schema"),
    ssls            = require("apisix.admin.ssl"),
    plugins         = require("apisix.admin.plugins"),
    protos          = require("apisix.admin.proto"),
    global_rules    = require("apisix.admin.global_rules"),
    stream_routes   = require("apisix.admin.stream_routes"),
    plugin_metadata = require("apisix.admin.plugin_metadata"),
    plugin_configs  = require("apisix.admin.plugin_config"),
    consumer_groups = require("apisix.admin.consumer_group"),
    secrets         = require("apisix.admin.secrets"),
    graphql_cost_decorations = require("apisix.admin.graphql_cost_decorations"),
}


local _M = {version = 0.4}
local router


local function check_token(ctx)
    local local_conf, err = core.config.local_conf()
    if not local_conf then
        core.log.error("failed to fetch local admin configuration: ", err)
        return false, "admin configuration unavailable"
    end

    -- check if admin_key is required; `admin:` written as YAML null makes
    -- merge_conf drop the default table, so it cannot be indexed blindly
    if core.table.try_read_attr(local_conf, "deployment", "admin",
                                "admin_key_required") == false then
        return true, nil, "admin"
    end

    local admin_key = core.table.try_read_attr(local_conf, "deployment", "admin", "admin_key")
    if not admin_key then
        return true, nil, "admin"
    end

    local req_token = ctx.var.arg_api_key or ctx.var.http_x_api_key
                      or ctx.var.cookie_x_api_key
    -- an empty token, such as `?api_key=` or an empty X-API-KEY header, is no token
    if not req_token or req_token == "" then
        return false, "missing apikey"
    end

    local admin
    for i, row in ipairs(admin_key) do
        if req_token == row.key then
            admin = row
            break
        end
    end

    if not admin then
        return false, "wrong apikey"
    end

    if admin.role == "viewer" and
       not viewer_methods[str_lower(get_method())] then
        return false, "invalid method for role viewer"
    end

    return true, nil, admin.role
end

-- Set the `apictx` variable and check admin api token, if the check fails, the current
-- request will be interrupted and an error response will be returned.
--
-- NOTE: This is a higher wrapper for `check_token` function.
local function set_ctx_and_check_token()
    local api_ctx = {}
    core.ctx.set_vars_meta(api_ctx)
    ngx.ctx.api_ctx = api_ctx

    local ok, err, role = check_token(api_ctx)
    if not ok then
        core.log.warn("failed to check token: ", err)
        core.response.exit(401, { error_msg = "failed to check token", description = err })
    end

    return role
end


local function strip_etcd_resp(data)
    if type(data) == "table"
        and data.header ~= nil
        and data.header.revision ~= nil
        and data.header.raft_term ~= nil
    then
        -- strip etcd data
        data.header = nil
        data.responses = nil
        data.succeeded = nil

        if data.node then
            data.node.createdIndex = nil
            data.node.modifiedIndex = nil
        end

        data.count = nil
        data.more = nil
        data.prev_kvs = nil

        if data.deleted then
            -- We used to treat the type incorrectly. But for compatibility we follow
            -- the existing type.
            data.deleted = tostring(data.deleted)
        end
    end

    return data
end


local function head()
    core.response.exit(200)
end


local function run()
    local role = set_ctx_and_check_token()

    local uri_segs = core.utils.split_uri(ngx.var.uri)
    core.log.info("uri: ", core.json.delay_encode(uri_segs))

    -- /apisix/admin/schema/route
    local seg_res, seg_id = uri_segs[4], uri_segs[5]
    local seg_sub_path = core.table.concat(uri_segs, "/", 6)
    if seg_res == "schema" and seg_id == "plugins" then
        -- /apisix/admin/schema/plugins/limit-count
        seg_res, seg_id = uri_segs[5], uri_segs[6]
        seg_sub_path = core.table.concat(uri_segs, "/", 7)
    end

    if seg_res == "stream_routes" then
        local local_conf = core.config.local_conf()
        if local_conf.apisix.proxy_mode ~= "stream" and
           local_conf.apisix.proxy_mode ~= "http&stream" then
            core.log.warn("stream mode is disabled, can not add any stream ",
                          "routes")
            core.response.exit(400, {error_msg = "stream mode is disabled, " ..
                               "can not add stream routes"})
        end
    end

    if seg_res == "consumers" and #uri_segs >= 6 and uri_segs[6] == "credentials" then
        seg_sub_path = seg_id .. "/" .. seg_sub_path
        seg_res = uri_segs[6]
        seg_id = uri_segs[7]
    end

    if seg_res == "services" and #uri_segs >= 6
       and uri_segs[6] == "graphql_cost_decorations" then
        seg_sub_path = seg_id .. "/" .. seg_sub_path
        seg_res = uri_segs[6]
        seg_id = uri_segs[7]
    end

    local resource = resources[seg_res]
    if not resource then
        core.response.exit(404, {error_msg = "Unsupported resource type: ".. seg_res})
    end

    local method = str_lower(get_method())
    if not resource[method] then
        core.response.exit(404, {error_msg = "not found"})
    end

    local req_body, err = core.request.get_body(MAX_REQ_BODY)
    if err then
        core.log.error("failed to read request body: ", err)
        core.response.exit(400, {error_msg = "invalid request body: " .. err})
    end

    if req_body then
        local data, err = core.json.decode(req_body)
        if err then
            if resource.sensitive_body and resource.sensitive_body(seg_id) then
                core.log.error("invalid request body of ", seg_res, "/", seg_id, ", err: ", err)
                core.response.exit(400, {error_msg = "invalid request body: " .. err})
            end

            core.log.error("invalid request body: ", req_body, " err: ", err)
            core.response.exit(400, {error_msg = "invalid request body: " .. err,
                                     req_body = req_body})
        end

        req_body = data
    end

    local uri_args = ngx.req.get_uri_args() or {}
    if uri_args.ttl then
        if not tonumber(uri_args.ttl) then
            core.response.exit(400, {error_msg = "invalid argument ttl: "
                                                 .. "should be a number"})
        end
    end

    local code, data
    if seg_res == "schema" or seg_res == "plugins" then
        code, data = resource[method](seg_id, req_body, seg_sub_path, uri_args)
    else
        local writer
        if admin_write_methods[method] then
            if role ~= "admin" or not new_admin_writer then
                return core.response.exit(403, {error_msg = "admin write access is required"})
            end
            writer, err = new_admin_writer()
            if not writer then
                return core.response.exit(503, {error_msg = err})
            end
        end
        code, data = resource[method](resource, seg_id, req_body, seg_sub_path, uri_args, writer)
    end

    if code then
        if code == 200 and method == "get" and plugin.enable_gde() then
            if seg_res == "consumers" or seg_res == "credentials" then
                utils.decrypt_params(plugin.decrypt_stored_conf, data, core.schema.TYPE_CONSUMER)
            elseif seg_res == "plugin_metadata" then
                utils.decrypt_params(plugin.decrypt_stored_conf, data, core.schema.TYPE_METADATA)
            else
                utils.decrypt_params(plugin.decrypt_stored_conf, data)
            end
        end

        if v3_adapter.enable_v3() then
            core.response.set_header("X-API-VERSION", "v3")
        else
            core.response.set_header("X-API-VERSION", "v2")
        end

        data = v3_adapter.filter(data, resource)
        data = strip_etcd_resp(data)

        core.response.exit(code, data)
    end
end


local function get_plugins_list()
    set_ctx_and_check_token()
    local args = get_uri_args()
    local subsystem = args["subsystem"]
    -- If subsystem is passed then it should be either http or stream.
    -- If it is not passed/nil then http will be default.
    subsystem = subsystem or "http"
    if subsystem == "http" or subsystem == "stream" then
        local plugins = resources.plugins.get_plugins_list(subsystem)
        core.response.exit(200, plugins)
    end
    core.response.exit(400,"invalid subsystem passed")
end

-- Handle unsupported request methods for the virtual "reload" plugin
local function unsupported_methods_reload_plugin()
    set_ctx_and_check_token()

    core.response.exit(405, {
        error_msg = "please use PUT method to reload the plugins, "
                    .. get_method() .. " method is not allowed."
    })
end


local function post_reload_plugins()
    set_ctx_and_check_token()

    if plugins_conf_ver_dict then
        -- bump the version before broadcasting, so that a process which never
        -- receives the event (e.g. the privileged agent while it is
        -- reconnecting to the events broker) still converges through the
        -- periodic reconciliation below
        local _, err = plugins_conf_ver_dict:incr(PLUGINS_CONF_VERSION_KEY, 1, 0)
        if err then
            -- if the version cannot be bumped the reconciliation timer will
            -- never notice a change, so a worker that misses the broadcast
            -- would stay stale forever; fail loud instead of pretending success
            core.log.error("failed to increase plugins conf version: ", err)
            core.response.exit(503, {error_msg = "failed to record plugins reload"})
        end
    end

    local success, err = events:post(reload_event, get_method(), ngx_time())
    if not success then
        core.response.exit(503, err)
    end

    core.response.exit(200, "done")
end


local function plugin_set(plugins)
    local set = {}
    for _, p in ipairs(plugins) do
        set[(p.stream and "stream/" or "http/") .. p.name] = true
    end
    return set
end


local function sync_local_conf_to_etcd(reset)
    local local_conf = core.config.local_conf()
    if not local_conf or not local_conf.apisix or not local_conf.apisix.enable_admin then
        return
    end

    if local_conf.deployment.config_provider == "yaml" then
        -- standalone keeps its configuration in the shared dict, there is no
        -- etcd to sync to. Guarded here rather than at the call sites so a new
        -- caller cannot reintroduce the write.
        return
    end

    -- In a mixed deployment the HTTP worker owns the shared plugin list.
    -- A stream-only deployment has its own startup/reload synchronizer.
    if not is_http and local_conf.apisix.proxy_mode ~= "stream" then
        return
    end

    local plugins = {}
    for _, name in ipairs(local_conf.plugins) do
        core.table.insert(plugins, {
            name = name,
        })
    end

    for _, name in ipairs(local_conf.stream_plugins) do
        core.table.insert(plugins, {
            name = name,
            stream = true,
        })
    end

    if reset then
        local res, err = core.etcd.get("/plugins")
        if not res then
            core.log.error("failed to get current plugins: ", err)
            return
        end

        if res.status == 404 then
            -- nothing need to be reset
            return
        end

        if res.status ~= 200 then
            core.log.error("failed to get current plugins, status: ", res.status)
            return
        end

        local stored_plugins = res.body.node.value
        local revision = res.body.node.modifiedIndex
        if core.table.set_eq(plugin_set(stored_plugins), plugin_set(plugins)) then
            core.log.info("plugins not changed, don't need to reset")
            return
        end

        core.log.warn("sync local conf to etcd")

        local res, err = write_plugin_list(plugins, revision)
        if not res then
            core.log.error("failed to set plugins: ", err)
        end

        return
    end

    core.log.warn("sync local conf to etcd")

    -- need to store all plugins name into one key so that it can be updated atomically
    local res, err = write_plugin_list(plugins)
    if not res then
        core.log.error("failed to set plugins: ", err)
    end
    return res
end


-- /v1/plugins/reload bumps the shared version and control/router.lua loads the
-- plugins in its own handler for that event. Record the version it applied, or
-- the reconciliation timer below sees a mismatch and loads them a second time.
local function ack_plugins_reload()
    if plugins_conf_ver_dict then
        applied_plugins_conf_version = plugins_conf_ver_dict:get(PLUGINS_CONF_VERSION_KEY)
    end
end


local published_plugins_version


local function reload_plugins()
    -- Sample before loading so the timer can catch a concurrent reload.
    local ver = plugins_conf_ver_dict and plugins_conf_ver_dict:get(PLUGINS_CONF_VERSION_KEY)
    if not ver or ver ~= applied_plugins_conf_version then
        core.log.info("start to hot reload plugins")
        plugin.load()
        if ver then
            applied_plugins_conf_version = ver
        end
    end

    -- A Control API acknowledgement also advances the applied version, but
    -- only this path publishes. The timer and a late broadcast can both run.
    if ngx_worker_id() == 0 and (not ver or ver ~= published_plugins_version) then
        -- Reserve the version before yielding to etcd. Release it on failure.
        published_plugins_version = ver
        local res = sync_local_conf_to_etcd()
        if not res and published_plugins_version == ver then
            published_plugins_version = nil
        end
    end
end


local function schema_validate()
    set_ctx_and_check_token()

    local uri_segs = core.utils.split_uri(ngx.var.uri)
    core.log.info("uri: ", core.json.delay_encode(uri_segs))

    local seg_res = uri_segs[6]
    local resource = resources[seg_res]
    if not resource then
        core.response.exit(404, {error_msg = "Unsupported resource type: ".. seg_res})
    end

    local req_body, err = core.request.get_body(MAX_REQ_BODY)
    if err then
        core.log.error("failed to read request body: ", err)
        core.response.exit(400, {error_msg = "invalid request body: " .. err})
    end

    if req_body then
        local data, err = core.json.decode(req_body)
        if err then
            core.log.error("invalid request body: ", req_body, " err: ", err)
            core.response.exit(400, {error_msg = "invalid request body: " .. err,
                                     req_body = req_body})
        end

        req_body = data
    end

    local ok, err = core.schema.check(resource.schema, req_body)
    if ok then
        core.response.exit(200)
    end
    core.response.exit(400, {error_msg = err})
end


local function standalone_run()
    set_ctx_and_check_token()
    return standalone.run()
end


local function validate_configs()
    set_ctx_and_check_token()
    return config_validate.validate()
end


local http_head_route = {
    paths = [[/apisix/admin]],
    methods = {"HEAD"},
    handler = head,
}


local uri_route = {
    http_head_route,
    {
        paths = [[/apisix/admin/configs/validate]],
        methods = {"POST"},
        handler = validate_configs,
    },
    {
        paths = [[/apisix/admin/*]],
        methods = {"GET", "PUT", "POST", "DELETE", "PATCH"},
        handler = run,
    },
    {
        paths = [[/apisix/admin/plugins/list]],
        methods = {"GET"},
        handler = get_plugins_list,
    },
    {
        paths = [[/apisix/admin/schema/validate/*]],
        methods = {"POST"},
        handler = schema_validate,
    },
    {
        paths = reload_event,
        methods = {"PUT"},
        handler = post_reload_plugins,
    },
    -- Handle methods other than "PUT" on "/plugin/reload" to inform user
    {
        paths = reload_event,
        methods = { "GET", "POST", "DELETE", "PATCH" },
        handler = unsupported_methods_reload_plugin,
    },
}


local standalone_uri_route = {
    http_head_route,
    {
        paths = [[/apisix/admin/configs]],
        methods = {"GET", "PUT", "HEAD"},
        handler = standalone_run,
    },
    {
        paths = [[/apisix/admin/configs/validate]],
        methods = {"POST"},
        handler = standalone_run,
    },
}


function _M.init_worker()
    local local_conf = core.config.local_conf()
    if not local_conf.apisix or not local_conf.apisix.enable_admin then
        return
    end

    local is_yaml_config_provider = local_conf.deployment.config_provider == "yaml"

    if is_yaml_config_provider then
        router = route.new(standalone_uri_route)
        standalone.init_worker()
    else
        router = route.new(uri_route)
    end

    -- register reload plugin handler
    events = require("apisix.events")
    events:register(reload_plugins, reload_event, "PUT")
    events:register(ack_plugins_reload, require("apisix.control.v1").RELOAD_EVENT, "PUT")

    if plugins_conf_ver_dict then
        -- The events broadcast has no delivery guarantee: a process that is
        -- (re)connecting to the events broker loses the event for good, which
        -- leaves it running e.g. the timers of plugins that were removed.
        -- Reconcile against the version in the shared dict, the same pattern
        -- admin/standalone.lua uses for the same reason.
        --
        -- This is not gated on the config provider: /v1/plugins/reload bumps
        -- the same version and stays reachable in standalone mode, so a worker
        -- that missed its broadcast has to be able to converge there too.
        applied_plugins_conf_version =
            plugins_conf_ver_dict:get(PLUGINS_CONF_VERSION_KEY) or 0

        local ok, err = ngx_timer_every(1, function (premature)
            if premature then
                return
            end

            local ver = plugins_conf_ver_dict:get(PLUGINS_CONF_VERSION_KEY) or 0
            if ver ~= applied_plugins_conf_version then
                reload_plugins()
            end
        end)
        if not ok then
            core.log.error("failed to create plugins reconciliation timer: ", err)
        end
    end

    if ngx_worker_id() == 0 then
        -- see check_token for why this is not indexed blindly
        if core.table.try_read_attr(local_conf, "deployment", "admin",
                                    "admin_key_required") == false then
            core.log.warn("Admin key is bypassed! ",
                "If you are deploying APISIX in a production environment, ",
                "please enable `admin_key_required` and set a secure admin key!")
        end

        if is_yaml_config_provider then -- standalone mode does not need sync to etcd
            return
        end

        local ok, err = ngx_timer_at(0, function(premature)
            if premature then
                return
            end

            -- try to reset the /plugins to the current configuration in the admin
            sync_local_conf_to_etcd(true)
        end)

        if not ok then
            error("failed to sync local configure to etcd: " .. err)
        end
    end
end


function _M.get()
    return router
end


return _M
