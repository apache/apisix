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
local descriptions = require("apisix.admin.plugin_schema_descriptions_zh")
local pairs = pairs
local type = type
local clone = core.table.clone

local schema_maps = {
    properties = true, patternProperties = true, definitions = true, ["$defs"] = true,
    dependencies = true, dependentSchemas = true,
}

local schema_children = {
    items = true, additionalItems = true, additionalProperties = true,
    propertyNames = true, contains = true, allOf = true, anyOf = true, oneOf = true,
    ["not"] = true, ["if"] = true, ["then"] = true, ["else"] = true,
}

local _M = {}
local localize


local function localize_map(nodes)
    if type(nodes) ~= "table" then
        return nodes
    end

    local result = nodes
    for key, node in pairs(nodes) do
        local localized = localize(node)
        if localized ~= node then
            if result == nodes then
                result = clone(nodes)
            end
            result[key] = localized
        end
    end
    return result
end


function localize(schema)
    if type(schema) ~= "table" then
        return schema
    end

    local result = schema
    local translation = descriptions[schema.description]
    local translations = schema["x-i18n"]
    local zh = type(translations) == "table" and translations.zh or nil
    if translation and (type(zh) ~= "table" or zh.description == nil) then
        translations = type(translations) == "table" and clone(translations) or {}
        translations.zh = type(zh) == "table" and clone(zh) or {}
        translations.zh.description = translation
        result = clone(schema)
        result["x-i18n"] = translations
    end

    for key, node in pairs(schema) do
        local localized = node
        if schema_maps[key] then
            localized = localize_map(node)
        elseif schema_children[key] or type(key) == "number" then
            localized = localize(node)
        end
        if localized ~= node then
            if result == schema then
                result = clone(schema)
            end
            result[key] = localized
        end
    end
    return result
end


function _M.localize(schema, language)
    if language == "zh" then
        return localize(schema)
    end
    return schema
end


return _M
