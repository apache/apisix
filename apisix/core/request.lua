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

--- Get or set the information of the client request.
--
-- @module core.request

local lfs = require("lfs")
local log = require("apisix.core.log")
local json = require("apisix.core.json")
local io = require("apisix.core.io")
local multipart = require("apisix.utils.multipart")
local core_str = require("apisix.core.string")
local config_local = require("apisix.core.config_local")
local try_read_attr = require("apisix.core.table").try_read_attr
local req_add_header
if ngx.config.subsystem == "http" then
    local ngx_req = require "ngx.req"
    req_add_header = ngx_req.add_header
end
local is_apisix_or, a6_request = pcall(require, "resty.apisix.request")
local ngx = ngx
local get_headers = ngx.req.get_headers
local clear_header = ngx.req.clear_header
local tonumber  = tonumber
local error     = error
local type      = type
local pairs     = pairs
local ipairs    = ipairs
local str_find  = string.find
local str_gsub  = string.gsub
local str_fmt   = string.format
local str_lower = string.lower
local req_read_body = ngx.req.read_body
local req_get_body_data = ngx.req.get_body_data
local req_get_body_file = ngx.req.get_body_file
local req_get_post_args = ngx.req.get_post_args
local req_get_uri_args = ngx.req.get_uri_args
local req_set_uri_args = ngx.req.set_uri_args
local table_insert = table.insert
local req_set_header = ngx.req.set_header

local CONTENT_TYPE_JSON = "application/json"
local CONTENT_TYPE_FORM_URLENCODED = "application/x-www-form-urlencoded"
local CONTENT_TYPE_MULTIPART_FORM = "multipart/form-data"
local DEFAULT_MAX_HEADERS = 100


local _M = {}


local max_headers
local function get_max_headers()
    if max_headers then
        return max_headers
    end

    local local_conf, err = config_local.local_conf()
    if not local_conf then
        log.error("failed to get local conf: ", err)
        return DEFAULT_MAX_HEADERS
    end

    max_headers = try_read_attr(local_conf, "apisix", "max_request_headers_readable")
                  or DEFAULT_MAX_HEADERS
    return max_headers
end


local function _headers(ctx)
    if not ctx then
        ctx = ngx.ctx.api_ctx
    end

    if not is_apisix_or then
        return get_headers(get_max_headers())
    end

    if a6_request.is_request_header_set() then
        a6_request.clear_request_header()
        ctx.headers = get_headers(get_max_headers())
    end

    local headers = ctx.headers
    if not headers then
        headers = get_headers(get_max_headers())
        ctx.headers = headers
    end

    return headers
end

local function _validate_header_name(name)
    local tname = type(name)
    if tname ~= "string" then
        return nil, str_fmt("invalid header name %q: got %s, " ..
                "expected string", name, tname)
    end

    return name
end

---
-- Returns all headers of the current request.
-- The name and value of the header in return table is in lower case.
--
-- @function core.request.headers
-- @tparam table ctx The context of the current request.
-- @treturn table all headers
-- @usage
-- local headers = core.request.headers(ctx)
_M.headers = _headers

---
-- Returns the value of the header with the specified name.
--
-- @function core.request.header
-- @tparam table ctx The context of the current request.
-- @tparam string name The header name, example: "Content-Type".
-- @treturn string|nil the value of the header, or nil if not found.
-- @usage
-- -- You can use upper case for header "Content-Type" here to get the value.
-- local content_type = core.request.header(ctx, "Content-Type") -- "application/json"
function _M.header(ctx, name)
    if not ctx then
        ctx = ngx.ctx.api_ctx
    end

    local value = _headers(ctx)[name]
    return type(value) == "table" and value[1] or value
end

local function modify_header(ctx, header_name, header_value, override)
    if type(ctx) == "string" then
        -- It would be simpler to keep compatibility if we put 'ctx'
        -- after 'header_value', but the style is too ugly!
        header_value = header_name
        header_name = ctx
        ctx = ngx.ctx.api_ctx

        if override then
            log.warn("DEPRECATED: use set_header(ctx, header_name, header_value) instead")
        else
            log.warn("DEPRECATED: use add_header(ctx, header_name, header_value) instead")
        end
    end

    local err
    header_name, err = _validate_header_name(header_name)
    if err then
        error(err)
    end

    local changed = false
    if is_apisix_or then
        changed = a6_request.is_request_header_set()
    end

    if override then
        req_set_header(header_name, header_value)
    else
        req_add_header(header_name, header_value)
    end

    if ctx and ctx.var then
        -- when the header is updated, clear cache of ctx.var
        ctx.var["http_" .. str_lower(header_name)] = nil
    end

    if ctx and header_value and str_find(header_name, "_", 1, true) then
        ctx.underscore_headers = nil
    end

    if is_apisix_or and not changed then
        -- if the headers are not changed before,
        -- we can only update part of the cache instead of invalidating the whole
        a6_request.clear_request_header()
        if ctx and ctx.headers then
            -- the cached table from ngx.req.get_headers() stores keys in
            -- lower case, so normalize the key to avoid leaving a stale
            -- entry when the passed name uses a different case
            local cache_key = str_lower(header_name)
            if override or not ctx.headers[cache_key] then
                ctx.headers[cache_key] = header_value
            else
                local values = ctx.headers[cache_key]
                if type(values) == "table" then
                    table_insert(values, header_value)
                else
                    ctx.headers[cache_key] = {values, header_value}
                end
            end
        end
    end
end

function _M.set_header(ctx, header_name, header_value)
    modify_header(ctx, header_name, header_value, true)
end

function _M.add_header(ctx, header_name, header_value)
    modify_header(ctx, header_name, header_value, false)
end

-- names of the request headers that contain "_", scanned once per request
local function get_underscore_headers(ctx)
    local names = ctx.underscore_headers
    if not names then
        names = {}
        -- read every header, the readable limit must not hide a spelling
        for name in pairs(get_headers(0)) do
            if str_find(name, "_", 1, true) then
                table_insert(names, name)
            end
        end
        ctx.underscore_headers = names
    end

    return names
end

---
-- Removes the header in every spelling that differs only in letter case
-- or in "-" versus "_", as many upstream servers read those as one header.
--
-- @function core.request.clear_header
-- @tparam table ctx The context of the current request.
-- @tparam string header_name The header name, example: "X-User-ID".
-- @tparam[opt] table keep Lower-cased exact names to leave in place.
-- @usage
-- core.request.clear_header(ctx, "X-User-ID") -- also removes "x_user_id"
function _M.clear_header(ctx, header_name, keep)
    local target = str_gsub(str_lower(header_name), "_", "-")
    if not (keep and keep[target]) then
        modify_header(ctx, target, nil, true)
    end
    for _, name in ipairs(get_underscore_headers(ctx)) do
        if str_gsub(name, "_", "-") == target and not (keep and keep[name]) then
            modify_header(ctx, name, nil, true)
        end
    end
end

-- return the remote address of client which directly connecting to APISIX.
-- so if there is a load balancer between downstream client and APISIX,
-- this function will return the ip of load balancer.
function _M.get_ip(ctx)
    if not ctx then
        ctx = ngx.ctx.api_ctx
    end
    return ctx.var.realip_remote_addr or ctx.var.remote_addr or ''
end


-- get remote address of downstream client,
-- in cases there is a load balancer between downstream client and APISIX.
function _M.get_remote_client_ip(ctx)
    if not ctx then
        ctx = ngx.ctx.api_ctx
    end
    return ctx.var.remote_addr or ''
end


function _M.get_remote_client_port(ctx)
    if not ctx then
        ctx = ngx.ctx.api_ctx
    end
    return tonumber(ctx.var.remote_port)
end


function _M.get_uri_args(ctx)
    if not ctx then
        ctx = ngx.ctx.api_ctx
    end

    if not ctx.req_uri_args then
        -- use 0 to avoid truncated result and keep the behavior as the
        -- same as other platforms
        local args = req_get_uri_args(0)
        ctx.req_uri_args = args
    end

    return ctx.req_uri_args
end


function _M.set_uri_args(ctx, args)
    if not ctx then
        ctx = ngx.ctx.api_ctx
    end

    ctx.req_uri_args = nil
    return req_set_uri_args(args)
end


function _M.get_post_args(ctx)
    if not ctx then
        ctx = ngx.ctx.api_ctx
    end

    if not ctx.req_post_args then
        req_read_body()

        -- use 0 to avoid truncated result and keep the behavior as the
        -- same as other platforms
        local args, err = req_get_post_args(0)
        if not args then
            -- do we need a way to handle huge post forms?
            log.error("the post form is too large: ", err)
            args = {}
        end
        ctx.req_post_args = args
    end

    return ctx.req_post_args
end


local function check_size(size, max_size)
    if max_size and size > max_size then
        return nil, "request size " .. size .. " is greater than the "
                    .. "maximum size " .. max_size .. " allowed"
    end

    return true
end


local function test_expect(var)
    local expect = var.http_expect
    return expect and str_lower(expect) == "100-continue"
end


--- Read the request body.
--
-- On a body larger than `max_size` the third return value is `too_large`, so a
-- caller can answer 413 rather than 500. A read failure is left unclassified.
function _M.get_body(max_size, ctx)
    if max_size then
        local var = ctx and ctx.var or ngx.var
        local content_length = tonumber(var.http_content_length)
        if content_length then
            local ok, err = check_size(content_length, max_size)
            if not ok then
                -- When client_max_body_size is exceeded, Nginx will set r->expect_tested = 1 to
                -- avoid sending the 100 CONTINUE.
                -- We use trick below to imitate this behavior.
                if test_expect(var) then
                    clear_header("expect")
                end

                return nil, err, "too_large"
            end
        end
    end

    req_read_body()

    local req_body = req_get_body_data()
    if req_body then
        local ok, err = check_size(#req_body, max_size)
        if not ok then
            return nil, err, "too_large"
        end

        return req_body
    end

    local file_name = req_get_body_file()
    if not file_name then
        return nil
    end

    log.info("attempt to read body from file: ", file_name)

    if max_size then
        local size, err = lfs.attributes (file_name, "size")
        if not size then
            return nil, err
        end

        local ok, err = check_size(size, max_size)
        if not ok then
            return nil, err, "too_large"
        end
    end

    local req_body, err = io.get_file(file_name)
    return req_body, err
end


-- get_request_body_table parses the request body according to its Content-Type
-- and caches the result in ctx._request_body_table for the lifetime of the request.
-- Supported types: application/json, application/x-www-form-urlencoded,
-- multipart/form-data.
--
-- When content_type is given (e.g. CONTENT_TYPE_JSON), it takes precedence over
-- the request Content-Type header. A cache hit is only reused when
-- ctx._request_body_type matches, preventing type confusion between callers.
local function get_request_body_table(ctx, content_type, max_size)
    if not ctx then
        ctx = ngx.ctx.api_ctx
    end
    if ctx._request_body_table ~= nil then
        if content_type and ctx._request_body_type ~= content_type then
            return nil, "request body type mismatch: cached type is " ..
                        (ctx._request_body_type or "unknown") ..
                        ", expected " .. content_type
        end
        log.debug("reuse parsed request body from ctx cache")
        return ctx._request_body_table
    end

    local ct = content_type or _M.header(ctx, "Content-Type") or ""
    local result, err, detected_type

    if core_str.find(ct, CONTENT_TYPE_JSON) then
        local body, body_err = _M.get_body(max_size, ctx)
        if not body then
            return nil, "could not get body: " .. (body_err or "request body is empty")
        end
        result, err = json.decode(body)
        if not result then
            return nil, "could not parse JSON request body: " .. (err or "invalid JSON")
        end
        detected_type = CONTENT_TYPE_JSON

    elseif core_str.find(ct, CONTENT_TYPE_FORM_URLENCODED) then
        result, err = _M.get_post_args()
        if not result then
            return nil, "failed to parse form data: " .. (err or "unknown error")
        end
        detected_type = CONTENT_TYPE_FORM_URLENCODED

    elseif core_str.find(ct, CONTENT_TYPE_MULTIPART_FORM) then
        local body, body_err = _M.get_body(max_size, ctx)
        if not body then
            return nil, "could not get body: " .. (body_err or "request body is empty")
        end

        local res, parse_err = multipart.parse(body, ct)
        if not res then
            return nil, "failed to parse multipart form data: " .. parse_err
        end
        result = res:get_all()
        detected_type = CONTENT_TYPE_MULTIPART_FORM

    else
        return nil, "unsupported content-type: " .. ct ..
                    ", supported types are: " ..
                    CONTENT_TYPE_JSON .. ", " ..
                    CONTENT_TYPE_FORM_URLENCODED .. ", " ..
                    CONTENT_TYPE_MULTIPART_FORM
    end

    ctx._request_body_table = result
    ctx._request_body_type = detected_type
    return result
end
_M.get_request_body_table = get_request_body_table


function _M.get_json_request_body_table(max_size)
    local ctx = ngx.ctx.api_ctx
    local body_tab, err = get_request_body_table(ctx, CONTENT_TYPE_JSON, max_size)
    if not body_tab then
        return nil, { message = err }
    end
    return body_tab
end


function _M.get_scheme(ctx)
    if not ctx then
        ctx = ngx.ctx.api_ctx
    end
    return ctx.var.scheme or ''
end


function _M.get_host(ctx)
    if not ctx then
        ctx = ngx.ctx.api_ctx
    end
    return ctx.var.host or ''
end


function _M.get_port(ctx)
    if not ctx then
        ctx = ngx.ctx.api_ctx
    end
    return tonumber(ctx.var.server_port)
end


_M.get_http_version = ngx.req.http_version


_M.get_method = ngx.req.get_method

return _M
