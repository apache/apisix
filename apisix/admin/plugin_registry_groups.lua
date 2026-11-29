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
local registry = require("apisix.plugin_registry")
local getmetatable = getmetatable
local setmetatable = setmetatable
local ipairs = ipairs
local tostring = tostring

local path = "/plugin_registry_groups"
local decoder = require("cjson.safe").new()
decoder.decode_array_with_array_mt(true)
local _M = {decode_body = decoder.decode}
local schema = {
    type = "object",
    properties = {
        revision = {type = "string", pattern = "^[0-9]+$", maxLength = 20},
        groups = {
            type = "array",
            items = {
                type = "object",
                properties = {
                    id = {type = "string", pattern = "^[a-zA-Z0-9_-]+$", maxLength = 64},
                    name = {type = "string", minLength = 1, maxLength = 64},
                    plugins = {type = "array", items = {type = "string", maxLength = 72}},
                },
                required = {"id", "name", "plugins"},
                additionalProperties = false,
            },
        },
    },
    required = {"revision", "groups"},
    additionalProperties = false,
}


local function failure(status, message)
    return status, {error_msg = message}
end


local function mark_arrays(groups)
    setmetatable(groups, core.json.array_mt)
    for _, group in ipairs(groups) do
        setmetatable(group.plugins, core.json.array_mt)
    end
    return groups
end


function _M:get(id)
    if id or not registry.enabled() then
        return failure(404, "plugin groups endpoint is unavailable")
    end
    local res = core.etcd.get(path)
    if res and res.status == 404 then
        return 200, {revision = "0", groups = mark_arrays({})}
    end
    if not res or res.status ~= 200 then
        return failure(503, "failed to read plugin groups")
    end
    return 200, {
        revision = tostring(res.body.node.modifiedIndex),
        groups = mark_arrays(res.body.node.value.groups),
    }
end


function _M:put(id, body)
    if id or not registry.enabled() then
        return failure(404, "plugin groups endpoint is unavailable")
    end
    local valid, err = core.schema.check(schema, body)
    if not valid then
        return failure(400, "invalid plugin groups: " .. err)
    end
    if getmetatable(body.groups) ~= decoder.array_mt then
        return failure(400, "plugin groups must be an array")
    end

    local ids, names, assigned = {}, {}, {}
    for _, group in ipairs(body.groups) do
        if getmetatable(group.plugins) ~= decoder.array_mt then
            return failure(400, "group plugins must be an array")
        end
        group.name = group.name:match("^%s*(.-)%s*$")
        local name = group.name:lower()
        if name == "" or name:find("%c") then
            return failure(400, "invalid plugin group name")
        end
        if ids[group.id] or names[name] then
            return failure(400, "duplicate plugin group identifier or name")
        end
        ids[group.id], names[name] = true, true
        for _, plugin in ipairs(group.plugins) do
            if not registry.split(plugin) then
                return failure(400, "invalid plugin identifier")
            end
            if assigned[plugin] then
                return failure(400, "a plugin can only belong to one group")
            end
            assigned[plugin] = true
        end
    end

    local groups = mark_arrays(body.groups)
    local res, write_err = core.etcd.atomic_set(path, {groups = groups}, nil, body.revision)
    if not res then
        if write_err == "value changed before overwritten" then
            return failure(409, "plugin groups changed, reload before retrying")
        end
        return failure(503, "failed to save plugin groups")
    end
    return 200, {revision = tostring(res.headers["X-Etcd-Index"]), groups = groups}
end


return _M
