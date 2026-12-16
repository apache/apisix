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
local consumer = require("apisix.consumer")
local require = require
local ipairs = ipairs
local pairs = pairs
local type = type
local plugin = require("apisix.plugin")
local str_lower = string.lower

local schema = {
    type = "object",
    title = "work with route or service object",
    properties = {
        auth_plugins = { type = "array", minItems = 2 }
    },
    required = { "auth_plugins" },
}


local plugin_name = "multi-auth"

local _M = {
    version = 0.1,
    priority = 2600,
    type = 'auth',
    name = plugin_name,
    schema = schema
}

function _M.check_schema(conf)
    local ok, err = core.schema.check(schema, conf)
    if not ok then
        return false, err
    end

    local auth_plugins = conf.auth_plugins
    for k, auth_plugin in pairs(auth_plugins) do
        for auth_plugin_name, auth_plugin_conf in pairs(auth_plugin) do
            local auth = plugin.get(auth_plugin_name)
            if auth == nil then
                return false, auth_plugin_name .. " plugin did not found"
            else
                if auth.type ~= 'auth' then
                    return false, auth_plugin_name .. " plugin is not supported"
                end
                local ok, err = auth.check_schema(auth_plugin_conf, auth.schema)
                if not ok then
                    return false, "plugin " .. auth_plugin_name .. " check schema failed: " .. err
                end
            end
        end
    end

    return true
end


-- match set_header: case folds, separators stay distinct
local function header_key(name)
    return str_lower(name)
end


-- request headers the child plugins set for the upstream
function _M.auth_headers(conf)
    local names = {}
    for _, auth_plugin in ipairs(conf.auth_plugins) do
        for auth_plugin_name, auth_plugin_conf in pairs(auth_plugin) do
            local auth = plugin.get(auth_plugin_name)
            if auth and auth.auth_headers then
                for _, name in ipairs(auth.auth_headers(auth_plugin_conf)) do
                    core.table.insert(names, name)
                end
            end
        end
    end
    return names
end


function _M.rewrite(conf, ctx)
    local auth_plugins = conf.auth_plugins
    local status_code
    local errors = {}
    local ran = {}
    local winner, winner_name, winner_conf

    for k, auth_plugin in pairs(auth_plugins) do
        for auth_plugin_name, auth_plugin_conf in pairs(auth_plugin) do
            local auth = plugin.get(auth_plugin_name)
            ran[auth_plugin_conf] = true
            -- returns 401 HTTP status code if authentication failed, otherwise returns nothing.
            local auth_code, err = auth.rewrite(auth_plugin_conf, ctx)
            if type(err) == "table" then
                err = err.message  -- compat
            end

            status_code = auth_code
            if auth_code == nil then
                core.log.debug(auth_plugin_name .. " succeed to authenticate the request")
                winner, winner_name, winner_conf = auth, auth_plugin_name, auth_plugin_conf
                goto authenticated
            else
                core.table.insert(errors, auth_plugin_name ..
                        " failed to authenticate the request, code: "
                        .. auth_code .. ". error: " .. (err or ""))
            end
        end
    end

    :: authenticated ::
    if status_code ~= nil then
        for _, error in pairs(errors) do
            core.log.warn(error)
        end
        return 401, { message = "Authorization Failed" }
    end

    -- the winner already replaced any client copy of the headers it owns
    local keep = {}
    if winner_name == plugin_name then
        -- a nested multi-auth recorded what its own winner wrote
        for name in pairs(ctx.multi_auth_keep_headers or {}) do
            keep[name] = true
        end
    elseif winner and winner.auth_headers then
        for _, name in ipairs(winner.auth_headers(winner_conf)) do
            keep[header_key(name)] = true
        end
    end
    for _, name in ipairs(consumer.attach_headers) do
        if ctx.consumer then
            keep[header_key(name)] = true
        elseif not keep[header_key(name)] then
            -- no consumer was attached, so any value came from the client
            core.request.set_header(ctx, name, nil)
        end
    end

    -- an outer multi-auth reads this when this one is its winner
    ctx.multi_auth_keep_headers = keep

    -- drop client copies of headers owned by the skipped plugins
    for _, auth_plugin in pairs(auth_plugins) do
        for auth_plugin_name, auth_plugin_conf in pairs(auth_plugin) do
            local auth = plugin.get(auth_plugin_name)
            if not ran[auth_plugin_conf] and auth.auth_headers then
                for _, name in ipairs(auth.auth_headers(auth_plugin_conf)) do
                    if not keep[header_key(name)] then
                        core.request.set_header(ctx, name, nil)
                    end
                end
            end
        end
    end
end

return _M
