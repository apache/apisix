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

--- IP addresses and networks with the interface of lua-resty-ipmatcher:
-- `parse_ipv4(ip)` and `parse_ipv6(ip)` parse an address, and `new(ips)`
-- builds a matcher of addresses and networks, whose `match(ip)` and
-- `match_bin(bin_ip)` match an address.
--
-- `apisix.enable_rust_module` chooses the engine, as for `apisix.native.expr`.
-- When it is true, the default, apisix-ip, the Rust library in
-- ngx_http_apisix_rs_module, parses and matches the addresses through the
-- LuaJIT FFI, and the Rust code of APISIX, apisix-expr included, matches
-- addresses with it too. When it is false, lua-resty-ipmatcher 0.6.1, the
-- library of APISIX 3.x, does.
--
-- apisix-ip takes standard addresses and networks: a prefix length is a
-- decimal integer without leading zeros, from 0 to 32 for IPv4 and to 128 for
-- IPv6, and text with a NUL byte is not an address. For them, it gives the
-- results of lua-resty-ipmatcher. `new()` refuses any other network with an
-- error, where lua-resty-ipmatcher reads its prefix length with `tonumber()`.
--
-- `new_with_value()` of lua-resty-ipmatcher, which APISIX does not use, is not
-- provided.
--
-- This module is below `apisix.core`, which uses it, so it must not require
-- `apisix.core`.
local require   = require
local ffi       = require("ffi")
local ipmatcher = require("resty.ipmatcher")
local config_local = require("apisix.core.config_local")
local new_tab   = require("table.new")
local ngx       = ngx
local C         = ffi.C
local ffi_new   = ffi.new
local ffi_gc    = ffi.gc
local ffi_string = ffi.string
local ipairs    = ipairs
local type      = type
local error     = error
local pcall     = pcall
local setmetatable = setmetatable

local _M = {}

ffi.cdef[[
int apisix_rs_ip_parse_v4(const char *ip, size_t len, uint32_t *out);
int apisix_rs_ip_parse_v6(const char *ip, size_t len, uint32_t *out);
void *apisix_rs_ip_matcher_new(const char **entries, const size_t *lens, size_t n);
void apisix_rs_ip_matcher_free(void *matcher);
int apisix_rs_ip_matcher_match(const void *matcher, const char *ip, size_t len);
int apisix_rs_ip_matcher_match_bin(const void *matcher, const char *ip, size_t len);
const char *apisix_rs_ip_errmsg(size_t *len);
]]

local MATCH_TRUE, MATCH_FALSE = 1, 0
-- what match() of lua-resty-ipmatcher returns with false for a string that is
-- not an address
local NOT_AN_ADDRESS = "invalid ip address, not ipv4 and ipv6"

local entries_t = ffi.typeof("const char *[?]")
local lens_t = ffi.typeof("size_t[?]")
local v4_buf = ffi_new("uint32_t[1]")
local v6_buf = ffi_new("uint32_t[4]")
local len_buf = ffi_new("size_t[1]")

local has_rust = pcall(function () return C.apisix_rs_ip_matcher_new end)


-- The engine is chosen once, when this file is loaded. apisix.core loads it,
-- through apisix.core.utils, before it reads the local configuration itself,
-- and stops with its own error if the configuration cannot be read: then the
-- engine does not matter, and this file raises no error of its own.
local use_rust = has_rust
do
    local local_conf = config_local.local_conf()
    if local_conf then
        use_rust = not (local_conf.apisix and local_conf.apisix.enable_rust_module == false)
        if use_rust and not has_rust then
            error("apisix.enable_rust_module is true, but ngx_http_apisix_rs_module is not loaded")
        end
    end
end

-- Looked up once: in LuaJIT's interpreter, each lookup in ffi.C costs.
local rs_parse_v4 = use_rust and C.apisix_rs_ip_parse_v4
local rs_parse_v6 = use_rust and C.apisix_rs_ip_parse_v6
local rs_match = use_rust and C.apisix_rs_ip_matcher_match
local rs_match_bin = use_rust and C.apisix_rs_ip_matcher_match_bin


local function rust_errmsg()
    local ptr = C.apisix_rs_ip_errmsg(len_buf)
    return ffi_string(ptr, len_buf[0])
end


-- Like lua-resty-ipmatcher, the parse functions return false for nil and
-- false, and raise an error for a value that is not a string.
local function rust_parse_ipv4(ip)
    if not ip then
        return false
    end

    if rs_parse_v4(ip, #ip, v4_buf) ~= 1 then
        return false
    end
    return v4_buf[0]
end


local function rust_parse_ipv6(ip)
    if not ip then
        return false
    end

    if rs_parse_v6(ip, #ip, v6_buf) ~= 1 then
        return false
    end
    local words = new_tab(4, 0)
    for i = 1, 4 do
        words[i] = v6_buf[i - 1]
    end
    return words
end


local function match_result(rc)
    if rc == MATCH_TRUE then
        return true
    end
    if rc == MATCH_FALSE then
        return false
    end
    return false, NOT_AN_ADDRESS
end


local rust_mt = {}
rust_mt.__index = rust_mt


function rust_mt.match(self, ip)
    if not ip then
        return false, NOT_AN_ADDRESS
    end

    local rc = rs_match(self.handle, ip, #ip)
    return match_result(rc)
end


function rust_mt.match_bin(self, bin_ip)
    if not bin_ip then
        return false, NOT_AN_ADDRESS
    end

    local rc = rs_match_bin(self.handle, bin_ip, #bin_ip)
    return match_result(rc)
end


local function rust_new(ips)
    if not ips or type(ips) ~= "table" then
        error("missing valid ip argument", 2)
    end

    -- lua-resty-ipmatcher reads the entries in order, and raises an error at
    -- the first one that is not a string, unless an entry before it is
    -- invalid.
    local n = 0
    for _, entry in ipairs(ips) do
        if type(entry) ~= "string" then
            break
        end
        n = n + 1
    end

    local entries, lens
    if n > 0 then
        entries, lens = ffi_new(entries_t, n), ffi_new(lens_t, n)
        for i = 1, n do
            -- ips keeps the strings alive during the call
            local entry = ips[i]
            entries[i - 1] = entry
            lens[i - 1] = #entry
        end
    end

    local handle = C.apisix_rs_ip_matcher_new(entries, lens, n)
    if handle == nil then
        return nil, rust_errmsg()
    end
    handle = ffi_gc(handle, C.apisix_rs_ip_matcher_free)

    local bad = ips[n + 1]
    if bad ~= nil then
        error("bad ip address: string expected, got " .. type(bad), 2)
    end

    return setmetatable({handle = handle}, rust_mt)
end


if use_rust then
    --- Parses an IPv4 address.
    -- @return the address as a number in host order, or false
    _M.parse_ipv4 = rust_parse_ipv4
    --- Parses an IPv6 address, which may be enclosed in brackets.
    -- @return an array of the four 32-bit words of the address, each a
    -- number in host order, or false
    _M.parse_ipv6 = rust_parse_ipv6
    --- Builds a matcher of addresses and networks, such as `127.0.0.1`,
    -- `192.168.0.0/16` or `fe80::/10`.
    -- @return a matcher with `match(ip)` and `match_bin(bin_ip)`, which return
    -- true or false, and false with an error message for a string that is
    -- not an address; or nil and an error message for an invalid address or
    -- prefix length
    _M.new = rust_new
else
    _M.parse_ipv4 = ipmatcher.parse_ipv4
    _M.parse_ipv6 = ipmatcher.parse_ipv6
    _M.new = ipmatcher.new
end


--- Whether addresses are parsed and matched by apisix-ip.
function _M.active()
    return use_rust
end


--- A filter_fun for lua-resty-radixtree that matches the `remote_addr` of
-- the request against `remote_addrs`, then calls `filter_fun`, as radixtree
-- does when it is given `remote_addrs` itself: before `vars` and filter_fun.
-- The caller then passes no `remote_addrs` to radixtree.
--
-- Radixtree checks `remote_addrs` before the hosts of a route, and this
-- filter runs after them, which gives the same routes. When the hosts of a
-- route match and its `remote_addrs` do not, the host is left in
-- `opts.matched._host`, as when its `vars` do not match.
-- @return the filter_fun, or nil and an error message for an invalid address
function _M.radixtree_filter(remote_addrs, filter_fun)
    if type(remote_addrs) == "string" then
        remote_addrs = {remote_addrs}
    end

    local matcher, err = _M.new(remote_addrs)
    if not matcher then
        return nil, err
    end

    return function (ngx_vars, opts, ...)
        local ok, match_err = matcher:match(opts.remote_addr)
        if not ok then
            if match_err then
                ngx.log(ngx.INFO, "failed to match ip: ", match_err)
            end
            return false
        end

        if filter_fun then
            return filter_fun(ngx_vars, opts, ...)
        end
        return true
    end
end


return _M
