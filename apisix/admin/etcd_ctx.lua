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
local debug         = debug
local error         = error
local pcall         = pcall
local setmetatable  = setmetatable
local tostring      = tostring
local ngx           = ngx
local ngx_get_phase = ngx and ngx.get_phase
local is_http       = ngx and ngx.config and ngx.config.subsystem == "http"

local REGISTRY_KEY = "apisix.admin.etcd_ctx"
local registry = debug and debug.getregistry and debug.getregistry()
if registry and registry[REGISTRY_KEY] then
    return registry[REGISTRY_KEY]
end

local http_admin_scopes = setmetatable({}, { __mode = "k" })
local admin_ctxs = setmetatable({}, { __mode = "k" })


local function finish_http_admin(ctx, prev_scope, prev_admin, ok, ...)
    http_admin_scopes[ctx] = prev_scope
    admin_ctxs[ctx] = prev_admin
    if not ok then
        error((...), 0)
    end

    return ...
end


local function run_with_http_admin(fn, ...)
    if not is_http or ngx_get_phase() ~= "content" then
        return fn(...)
    end

    local ctx = ngx.ctx
    local prev_scope = http_admin_scopes[ctx]
    local prev_admin = admin_ctxs[ctx]
    http_admin_scopes[ctx] = true
    return finish_http_admin(ctx, prev_scope, prev_admin, pcall(fn, ...))
end


local function grant_http_admin()
    if is_http and ngx_get_phase() == "content" then
        local ctx = ngx.ctx
        if http_admin_scopes[ctx] == true then
            admin_ctxs[ctx] = "content"
        end
    end
end


local function finish_admin_sync(ctx, prev, ok, ...)
    admin_ctxs[ctx] = prev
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
    local prev = admin_ctxs[ctx]
    admin_ctxs[ctx] = phase
    return finish_admin_sync(ctx, prev, pcall(fn, ...))
end


local claims = {}


function claims.claim_http_admin()
    claims.claim_http_admin = nil
    return run_with_http_admin
end


function claims.claim_http_admin_grant()
    claims.claim_http_admin_grant = nil
    return grant_http_admin
end


function claims.claim_admin_sync()
    claims.claim_admin_sync = nil
    return run_with_admin_sync
end


local function is_admin_context()
    if not is_http then
        return false
    end

    local phase = ngx_get_phase()
    if phase ~= "content" and phase ~= "timer" then
        return false
    end

    return admin_ctxs[ngx.ctx] == phase
end


local _M = setmetatable({}, {
    __metatable = false,
    __index = function(_, k)
        if k == "is_admin_context" then
            return is_admin_context
        end

        return claims[k]
    end,
    __newindex = function(_, k)
        error("cannot modify protected etcd_ctx field: " .. tostring(k), 2)
    end,
})


if registry then
    registry[REGISTRY_KEY] = _M
end

return _M
