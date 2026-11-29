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
local pcall   = pcall
local require = require
local core    = require("apisix.core")
local resource = require("apisix.admin.resource")
local plugin = require("apisix.plugin")
local registry = require("apisix.plugin_registry")
local schema_i18n = require("apisix.admin.plugin_schema_i18n")

local injected_mark = "injected metadata_schema"


local function validate_plugin(name)
    local loaded = plugin.get(name)
    if loaded then
        return true, loaded
    end

    local files_enabled = registry.ready() and registry.file_plugins_enabled()
    if files_enabled and not registry.status("http~" .. name) then
        local ok, plugin_object = pcall(require, "apisix.plugins." .. name)
        if ok then
            return true, plugin_object
        end
    end

    loaded = plugin.get_stream(name)
    if loaded then
        return true, loaded
    end
    if files_enabled and not registry.status("stream~" .. name) then
        return pcall(require, "apisix.stream.plugins." .. name)
    end
    return false
end


local function inject_metadata_schema(plugin_object)
    if not plugin_object.metadata_schema then
        plugin_object.metadata_schema = {
            type = "object",
            ['$comment'] = injected_mark,
            properties = {},
        }
    end
end


local function check_conf(plugin_name, conf)
    if not plugin_name then
        return nil, {error_msg = "missing plugin name"}
    end

    local ok, plugin_object = validate_plugin(plugin_name)
    if not ok then
        return nil, {error_msg = "invalid plugin name"}
    end

    inject_metadata_schema(plugin_object)

    local schema = plugin_object.metadata_schema

    local ok, err
    if schema['$comment'] == injected_mark
      -- check_schema is not required. If missing, fallback to check schema directly
      or not plugin_object.check_schema
    then
        ok, err = core.schema.check(schema, conf)
    else
        ok, err = plugin_object.check_schema(conf, core.schema.TYPE_METADATA)
    end

    if not ok then
        return nil, {error_msg = "invalid configuration: " .. err}
    end

    return plugin_name
end

local function encrypt_conf(plugin_name, conf)
    if not plugin_name then
        -- This situation shouldn't happen according to the execution order.
        core.log.info("missing plugin name")
        return
    end

    local ok, plugin_object = validate_plugin(plugin_name)
    if not ok then
        -- This situation shouldn't happen according to the execution order.
        core.log.info("invalid plugin name")
        return
    end

    inject_metadata_schema(plugin_object)

    local schema = plugin_object.metadata_schema
    -- encrypt whenever the plugin has a real metadata schema; do not gate on
    -- check_schema, or a plugin that validates via core.schema.check would leak
    -- its metadata encrypt_fields in plaintext
    if schema['$comment'] ~= injected_mark then
        plugin.encrypt_conf(plugin_name, conf, core.schema.TYPE_METADATA)
    end
end


local _M = resource.new({
    name = "plugin_metadata",
    kind = "plugin_metadata",
    schema = core.schema.plugin_metadata,
    checker = check_conf,
    encrypt_conf = encrypt_conf,
    unsupported_methods = {"post", "patch"}
})

local get_metadata = _M.get


function _M:get(id, conf, sub_path, args)
    local status, body = get_metadata(self, id, conf, sub_path)
    if id and args and args.include_schema == "true" then
        local loaded = plugin.get(id) or plugin.get_stream(id)
        local schema = loaded and loaded.metadata_schema
        if schema and schema['$comment'] == injected_mark then
            schema = nil
        end
        if status == 200 and body.node then
            if args.include_unconfigured == "true" then
                body.node.metadata_schema = schema_i18n.localize(schema, args.schema_i18n)
                body.node.configured = true
            elseif loaded then
                body.node.metadata_schema = schema_i18n.localize(loaded.metadata_schema,
                                                                 args.schema_i18n)
            end
        elseif status == 404 and args.include_unconfigured == "true" then
            return 200, {
                value = {},
                configured = false,
                available = not not loaded,
                metadata_schema = schema_i18n.localize(schema, args.schema_i18n),
            }
        end
    end

    return status, body
end


return _M
