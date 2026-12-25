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

--- Instance id of APISIX
--
-- @module core.id

local fetch_local_conf = require("apisix.core.config_local").local_conf
local try_read_attr    = require("apisix.core.table").try_read_attr
local profile          = require("apisix.core.profile")
local log              = require("apisix.core.log")
local uuid             = require("resty.jit-uuid")
local lyaml            = require("lyaml")
local openssl_rand     = require("resty.openssl.rand")
local resty_str        = require("resty.string")
local smatch           = string.match
local open             = io.open
local type             = type
local ipairs           = ipairs
local tostring         = tostring
local error            = error
local prefix           = ngx.config.prefix()
local pairs            = pairs
local apisix_uid

local ADMIN_KEY_BYTES  = 16

local _M = {version = 0.1}


local function rtrim(str)
    return smatch(str, "^(.-)%s*$")
end


local function read_file(path)
    local file = open(path, "rb") -- r read mode and b binary mode
    if not file then
        return nil
    end

    local content = file:read("*a")  -- *a or *all reads the whole file
    file:close()
    return rtrim(content)
end


local function write_file(path, data)
    local file, open_err = open(path, "w+")
    if not file then
        return nil, "failed to open file[" .. path .. "] for writing: "
                    .. tostring(open_err)
    end

    local ok, write_err = file:write(data)
    if not ok then
        file:close()
        return nil, "failed to write file[" .. path .. "]: "
                    .. tostring(write_err)
    end

    local close_ok, close_err = file:close()
    if not close_ok then
        return nil, "failed to close file[" .. path .. "]: "
                    .. tostring(close_err)
    end

    return true
end


local function generate_yaml(table)
    -- By default lyaml will parse null values as []
    -- The following logic is a workaround so that null values are parsed as null
    local function replace_null(tbl)
        for k, v in pairs(tbl) do
            if type(v) == "table" then
                replace_null(v)
            elseif v == nil then
                tbl[k] = "<PLACEHOLDER>"
            end
        end
    end

    -- Replace null values with "<PLACEHOLDER>"
    replace_null(table)
    local yaml = lyaml.dump({ table })
    yaml = yaml:gsub("<PLACEHOLDER>", "null"):gsub("%[%s*%]", "null")
    return yaml
end


_M.gen_uuid_v4 = uuid.generate_v4


--- This will autogenerate the admin key if it's passed as an empty string in the configuration.
local function autogenerate_admin_key(default_conf)
    local changed = false
    -- Check if deployment.role is either traditional or control_plane
    local deployment_role = try_read_attr(default_conf, "deployment", "role")
    if deployment_role == "traditional" or deployment_role == "control_plane" then
        -- Check if deployment.admin.admin_key is not nil and it's an empty string
        local admin_keys = try_read_attr(default_conf, "deployment", "admin", "admin_key")
        if type(admin_keys) == "table" then
            local generated_keys
            for i, admin_key in ipairs(admin_keys) do
                if type(admin_key) == "table" and
                   admin_key.role == "admin" and admin_key.key == "" then
                    local random_bytes, err = openssl_rand.bytes(ADMIN_KEY_BYTES, true)
                    if type(random_bytes) ~= "string" or #random_bytes ~= ADMIN_KEY_BYTES then
                        return nil, false, "failed to generate random bytes for admin key: "
                                           .. tostring(err or "unexpected output length")
                    end

                    if not generated_keys then
                        generated_keys = {}
                    end
                    generated_keys[i] = resty_str.to_hex(random_bytes)
                end
            end

            if generated_keys then
                for idx, hex_key in pairs(generated_keys) do
                    admin_keys[idx].key = hex_key
                end
                changed = true
            end
        end
    end
    return default_conf, changed
end


function _M.init()
    local local_conf, err = fetch_local_conf()
    if not local_conf then
        log.error("failed to fetch local configuration: ", err)
        error("failed to fetch local configuration: " .. tostring(err))
    end

    local changed
    local_conf, changed, err = autogenerate_admin_key(local_conf)
    if not local_conf then
        log.error("failed to auto-generate admin key: ", err)
        error("failed to auto-generate admin key: " .. tostring(err))
    end

    if changed then
        local yaml_conf = generate_yaml(local_conf)
        local local_conf_path = profile:yaml_path("config")
        local ok, write_err = write_file(local_conf_path, yaml_conf)
        if not ok then
            log.error("failed to write updated local configuration: ", write_err)
            error("failed to write updated local configuration: " .. tostring(write_err))
        end
    end

    --allow user to specify a meaningful id as apisix instance id
    local uid_file_path = prefix .. "/conf/apisix.uid"
    apisix_uid = read_file(uid_file_path)
    if apisix_uid then
        return
    end

    local id = try_read_attr(local_conf, "apisix", "id")
    if id then
        apisix_uid = local_conf.apisix.id
    else
        uuid.seed()
        apisix_uid = uuid.generate_v4()
        log.notice("not found apisix uid, generate a new one: ", apisix_uid)
    end

    local ok, err = write_file(uid_file_path, apisix_uid)
    if not ok then
        log.error(err)
    end
end


---
-- Returns the instance id of the running APISIX
--
-- @function core.id.get
-- @treturn string the instance id
-- @usage
-- local apisix_id = core.id.get()
function _M.get()
    return apisix_uid
end

return _M
