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

--- AWS Tools.
require("resty.aws.config") -- to read env vars before initing aws module

local core = require("apisix.core")
local http = require("resty.http")
local aws = require("resty.aws")
local read_cache = require("apisix.utils.secret-read-cache")
local aws_instance

local sub = core.string.sub
local find = core.string.find
local rfind_char = core.string.rfind_char
local env = core.env
local type = type
local unpack = unpack

-- the default timeout of lua-resty-aws
local REQUEST_TIMEOUT = 60

local schema = {
    type = "object",
    properties = {
        access_key_id = {
            type = "string",
        },
        secret_access_key = {
            type = "string",
        },
        session_token = {
            type = "string",
        },
        region = {
            type = "string",
            default = "us-east-1",
        },
        endpoint_url = core.schema.uri_def,
    },
    required = {"access_key_id", "secret_access_key"},
}

local _M = {
    schema = schema
}

local function make_request_to_aws(conf, key)
    if not aws_instance then
        aws_instance = aws()
    end

    local region = conf.region

    local access_key_id = env.fetch_by_uri(conf.access_key_id) or conf.access_key_id

    local secret_access_key = env.fetch_by_uri(conf.secret_access_key) or conf.secret_access_key

    local session_token = env.fetch_by_uri(conf.session_token) or conf.session_token

    local credentials = aws_instance:Credentials({
        accessKeyId = access_key_id,
        secretAccessKey = secret_access_key,
        sessionToken = session_token,
    })

    local default_endpoint = "https://secretsmanager." .. region .. ".amazonaws.com"
    local scheme, host, port, _, _ = unpack(http:parse_uri(conf.endpoint_url or default_endpoint))
    local endpoint = scheme .. "://" .. host

    local sm = aws_instance:SecretsManager({
        credentials = credentials,
        endpoint = endpoint,
        region = region,
        port = port,
    })

    local res, err = sm:getSecretValue({
        SecretId = key,
        VersionStage = "AWSCURRENT",
    })

    if not res then
        return nil, err
    end

    if res.status ~= 200 then
        local err_type = type(res.body) == "table" and res.body.__type
        local not_found = type(err_type) == "string"
                          and find(err_type, "ResourceNotFoundException") ~= nil

        local data = core.json.encode(res.body)
        if data then
            return nil, "invalid status code " .. res.status .. ", " .. data, not_found
        end

        return nil, "invalid status code " .. res.status, not_found
    end

    return res.body.SecretString, nil, true
end


-- returns the secret, or nil, the error and whether the secret does not exist
local function read_secret(conf, reads, secret_id)
    return read_cache.read(reads, conf, secret_id, REQUEST_TIMEOUT,
                           make_request_to_aws, conf, secret_id)
end

-- key is the aws secretId, optionally followed by a JSON field name.
-- As AWS secret names may contain slashes, the boundary between the secret
-- name and the field name is ambiguous. A field of a secret named by a prefix
-- of the key is tried first, moving the boundary leftwards, e.g. for "a/b/c":
-- ("a/b", "c"), ("a", "b/c"). If none of these secrets holds its field, the
-- whole key is read as the secret name. So the fields of one secret share its
-- reads, and a secret "a/b" is shadowed by a field "b" of a secret "a".
function _M.get(conf, key, reads)
    core.log.info("fetching data from aws for key: ", key)

    if key == "" or find(key, '/') == 1 then
        return nil, "can't find main key, key: " .. key
    end

    -- why a secret named by a prefix of the key does not hold its field
    local field_err
    local found = false
    local main_key = key
    while true do
        local idx = rfind_char(main_key, '/')
        if not idx then
            break
        end

        main_key = sub(key, 1, idx - 1)
        local sub_key = sub(key, idx + 1)
        core.log.info("main: ", main_key, ", sub: ", sub_key)

        local res, err, not_found = read_secret(conf, reads, main_key)
        if res then
            local data, err = core.json.decode(res)
            if type(data) == "table" and data[sub_key] ~= nil then
                return data[sub_key]
            end

            if not found then
                found = true
                if not data then
                    field_err = "failed to decode result, secret: " .. main_key
                                .. ", field: " .. sub_key .. ", err: " .. err
                end
            end
        elseif not not_found then
            return nil, "failed to retrieve data from aws secret manager: " .. err
        end
    end

    core.log.info("main: ", key)
    local res, err, not_found = read_secret(conf, reads, key)
    if res then
        return res
    end

    if found and not_found then
        return nil, field_err
    end
    return nil, err and "failed to retrieve data from aws secret manager: " .. err
end


return _M
