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

--- Json schema validation module.
--
-- @module core.schema

local jsonschema = require("apisix.native.jsonschema")
local lrucache = require("apisix.core.lrucache")
local schema_def = require("apisix.schema_def")
local cached_validator = lrucache.new({count = 1000, ttl = 0})
local cached_data_validator = lrucache.new({count = 1000, ttl = 0})
local pcall = pcall
local error = error

local _M = {
    version = 0.3,

    TYPE_CONSUMER = 1,
    TYPE_METADATA = 2,
}


-- Secret references, `$secret://` and `$env://`, are resolved after the
-- configuration is validated, so the checks of a string field that holds
-- one are skipped.
local validator_opts = {secret_refs = true}

local function create_validator(schema)
    local ok, res = pcall(jsonschema.generate_validator, schema, validator_opts)
    if ok then
        return res
    end

    return nil, res -- error message
end


local function create_data_validator(schema)
    local ok, res = pcall(jsonschema.generate_validator, schema)
    if ok then
        return res
    end

    return nil, res -- error message
end

local function get_validator(schema)
    local validator, err = cached_validator(schema, nil,
                                create_validator, schema)

    if not validator then
        return nil, err
    end

    return validator, nil
end


function _M.check(schema, json)
    local validator, err = get_validator(schema)

    if not validator then
        return false, err
    end

    return validator(json)
end


---
-- Validate runtime data such as a request body, headers or token claims.
-- Values that look like secret references get no special treatment.
--
-- @function core.schema.check_data
-- @tparam table schema The JSON schema.
-- @param data The data to validate.
-- @treturn boolean true if valid.
-- @treturn string|nil The error message if invalid.
function _M.check_data(schema, data)
    local validator, err = cached_data_validator(schema, nil,
                                create_data_validator, schema)
    if not validator then
        return false, err
    end

    return validator(data)
end

_M.valid = get_validator

setmetatable(_M, {
    __index = schema_def,
    __newindex = function() error("no modification allowed") end,
})

return _M
