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
local error         = error
local pcall         = pcall
local ngx           = ngx
local ngx_get_phase = ngx and ngx.get_phase
local is_http       = ngx and ngx.config and ngx.config.subsystem == "http"

local admin_ctx_key = {}

local _M = {}


local function enter_http_admin()
    if is_http and ngx_get_phase() == "content" then
        ngx.ctx[admin_ctx_key] = true
    end
end


local function finish_admin_sync(ctx, prev, ok, ...)
    ctx[admin_ctx_key] = prev
    if not ok then
        error((...), 0)
    end

    return ...
end


local function run_with_admin_sync(fn, ...)
    if not is_http then
        return fn(...)
    end

    local phase = ngx_get_phase()
    if phase ~= "timer" and phase ~= "content" then
        return fn(...)
    end

    local ctx = ngx.ctx
    local prev = ctx[admin_ctx_key]
    ctx[admin_ctx_key] = true
    return finish_admin_sync(ctx, prev, pcall(fn, ...))
end


function _M.claim_http_admin()
    _M.claim_http_admin = nil
    return enter_http_admin
end


function _M.claim_admin_sync()
    _M.claim_admin_sync = nil
    return run_with_admin_sync
end


function _M.is_admin_context()
    if not is_http then
        return false
    end

    local phase = ngx_get_phase()
    if phase ~= "content" and phase ~= "timer" then
        return false
    end

    return ngx.ctx[admin_ctx_key] == true
end


return _M
