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

--- HTTP transport helpers.
-- Provides HTTP client lifecycle management for AI provider requests.

local core = require("apisix.core")
local http_client = require("apisix.utils.http")
local ngx = ngx
local ngx_now = ngx.now
local error = error
local ipairs = ipairs
local math_floor = math.floor
local pairs = pairs
local pcall = pcall
local rawget = rawget
local str_lower = string.lower
local str_sub = string.sub
local table_concat = table.concat
local tonumber = tonumber
local tostring = tostring
local type = type

-- Interim (1xx) responses consumed before giving up on the final response.
-- Aligned with NGX_HTTP_FFI_CLIENT_MAX_INTERIM (8) in ngx_http_ffi_client.
local MAX_INTERIM_RESPONSES = 8
local MAX_TRAILER_LINES = 64
local MAX_CHUNK_LINE_LEN = 8192

-- Client hop-by-hop, proxy-hop, connection-upgrade, and expectation headers
-- that apply only to the downstream client-to-gateway leg. Stripped solely
-- from `client_headers` so operator-configured `auth.header` and upstream
-- `Host` overrides remain intact. Arbitrary header names listed in
-- `Connection` are intentionally NOT stripped dynamically because earlier
-- auth/rewrite plugins may have injected trusted headers
-- (e.g. X-Consumer-Username).
local skipped_client_headers = {
    ["host"] = true,
    ["connection"] = true,
    ["keep-alive"] = true,
    ["proxy-connection"] = true,
    ["proxy-authorization"] = true,
    ["proxy-authenticate"] = true,
    ["te"] = true,
    ["trailer"] = true,
    ["upgrade"] = true,
    ["http2-settings"] = true,
    ["expect"] = true,
}

-- Transport-owned framing and content-negotiation headers that cannot be set
-- by either the client or `auth.header`: the outbound body is always sent as
-- an unchunked buffer framed with Content-Length, and the response parser does
-- not decode compressed transfer payloads.
local framing_blacklist = {
    "content-length",
    "transfer-encoding",
    "accept-encoding",
}

local attr_schema = {
    type = "object",
    properties = {
        http_client = http_client.client_schema,
    },
}

local _M = {}

local client_name
local resty_http


local function now_ms()
    return math_floor(ngx_now() * 1000 + 0.5)
end


--- Which client this transport should use.
-- `plugin_attr.ai-proxy.http_client` names it; the shared module owns the
-- names, validation and loading. Read on first request, because local_conf is
-- not readable while this module is still loading.
local function resolve_client_name()
    if client_name then
        return client_name
    end

    local local_conf = core.config.local_conf()
    local attr = core.table.try_read_attr(local_conf, "plugin_attr", "ai-proxy") or {}

    local ok, err = core.schema.check(attr_schema, attr)
    if not ok then
        core.log.error("invalid plugin_attr.ai-proxy: ", err)
        return nil, "invalid plugin_attr.ai-proxy: " .. err
    end

    client_name = attr.http_client or http_client.DEFAULT_CLIENT

    return client_name
end


--- Map network and upstream HTTP protocol errors to HTTP status codes.
-- Deterministic protocol/status-line framing failures are checked before
-- timeout substrings so an invalid status line whose reason phrase contains
-- "Timeout" (e.g. "HTTP/1.1 9 Timeout") still maps to 502 Bad Gateway.
-- Cosocket timers report "timeout"; OS errno (ETIMEDOUT) and the resolver
-- report "... timed out", so both spellings must be matched.
function _M.handle_error(err)
    local lower_err = type(err) == "string" and str_lower(err) or ""
    if core.string.find(lower_err, "protocol switch is not supported")
       or core.string.find(lower_err, "too many interim responses")
       or core.string.find(lower_err, "invalid response status")
       or core.string.find(lower_err, "invalid status code")
       or core.string.find(lower_err, "couldn't parse status code")
       or core.string.find(lower_err, "couldn't parse http version")
       or core.string.find(lower_err, "unexpected second response") then
        return 502
    end
    if core.string.find(lower_err, "timeout")
       or core.string.find(lower_err, "timed out") then
        return 504
    end
    return 500
end


--- Build forwarded headers from client request + extra headers.
-- Copies `client_headers` while dropping downstream connection-level and
-- expectation headers, merges `ext_opts_headers` (lowercased), forces
-- Content-Type to application/json, and removes transport-owned framing
-- headers (content-length, transfer-encoding, accept-encoding).
-- `client_headers` is the downstream request's headers to forward (proxy path),
-- or nil for a self-contained internal request (e.g. ai-request-rewrite calling
-- an LLM to rewrite the body), which must not leak the client's Authorization,
-- Cookie or other headers to a third-party endpoint.
function _M.construct_forward_headers(ext_opts_headers, client_headers)
    local headers = {}
    for k, v in pairs(client_headers or {}) do
        local lower = str_lower(k)
        if not skipped_client_headers[lower] then
            headers[lower] = v
        end
    end
    for k, v in pairs(ext_opts_headers or {}) do
        headers[str_lower(k)] = v
    end
    headers["content-type"] = "application/json"

    for _, h in ipairs(framing_blacklist) do
        headers[h] = nil
    end

    return headers
end


local function encode_body(body)
    local ok, encoded = pcall(core.json.canonical_encode, body)
    if ok and encoded then
        return encoded
    end

    core.log.error("failed to encode AI request body with rapidjson: ",
                  ok and "unknown" or tostring(encoded),
                  ", fallback to cjson; LLM cache hit rate may decrease")

    return core.json.encode(body)
end


local function value_has_close_token(val)
    if type(val) == "string" then
        return ("," .. str_lower(val) .. ","):find("[,%s]close[,%s]") ~= nil
    end
    if type(val) == "table" then
        for _, item in ipairs(val) do
            if type(item) == "string"
               and ("," .. str_lower(item) .. ","):find("[,%s]close[,%s]") ~= nil then
                return true
            end
        end
    end
    return false
end


local function has_connection_close(headers)
    if type(headers) ~= "table" then
        return false
    end
    for k, v in pairs(headers) do
        if type(k) == "string" and str_lower(k) == "connection"
           and value_has_close_token(v) then
            return true
        end
    end
    return false
end


-- Clone `params` for `resty.http:send_request` (which mutates its table in
-- place) and normalize any case-insensitive `Expect: 100-continue` header to
-- exact lowercase so `resty.http:send_request` defers body transmission.
local function prepare_resty_send_params(params)
    local copy = core.table.clone(params)
    local expect_continue = false
    if type(params.headers) == "table" then
        local hdrs = core.table.clone(params.headers)
        for k, v in pairs(hdrs) do
            if type(k) == "string" and str_lower(k) == "expect"
               and type(v) == "string"
               and str_lower(v:match("^%s*(.-)%s*$")) == "100-continue" then
                hdrs[k] = "100-continue"
                expect_continue = true
            end
        end
        copy.headers = hdrs
    end
    return copy, expect_continue
end


local function classify_early_status_line(line)
    if type(line) ~= "string" then
        return nil
    end
    local version = tonumber(str_sub(line, 6, 8))
    local status = version and tonumber(str_sub(line, 10, 12))
    if not status then
        return nil
    end
    if status < 100 then
        return "invalid response status " .. tostring(status)
    end
    if status == 101 then
        return "protocol switch is not supported"
    end
    return nil
end


local function read_response_with_deadline(httpc, read_opts, deadline_ms)
    local sock = httpc.sock
    if not sock then
        if deadline_ms then
            local remaining = deadline_ms - now_ms()
            if remaining <= 0 then
                return nil, "timeout"
            end
            httpc:set_timeout(remaining)
        end
        local res, err = httpc:read_response(read_opts)
        if res and deadline_ms and now_ms() >= deadline_ms then
            return nil, "timeout"
        end
        return res, err
    end

    if deadline_ms and (deadline_ms - now_ms()) <= 0 then
        return nil, "timeout"
    end

    local first_line = true
    local early_status_err
    local raw_orig_receive = rawget(sock, "receive")
    local orig_receive = sock.receive
    sock.receive = function(s, pattern, ...)
        if deadline_ms then
            local rem = deadline_ms - now_ms()
            if rem <= 0 then
                return nil, "timeout"
            end
            s:settimeout(rem)
        end
        local data, recv_err, partial = orig_receive(s, pattern, ...)
        if first_line and pattern == "*l" and data then
            first_line = false
            early_status_err = classify_early_status_line(data)
        end
        if not data then
            return nil, recv_err, partial
        end
        if deadline_ms and now_ms() >= deadline_ms then
            return nil, "timeout"
        end
        return data, recv_err, partial
    end

    local ok, res, err = pcall(httpc.read_response, httpc, read_opts)
    sock.receive = raw_orig_receive
    if not ok then
        error(res, 0)
    end
    if not res and early_status_err and err ~= "timeout" then
        return nil, early_status_err
    end
    if res and deadline_ms and now_ms() >= deadline_ms then
        return nil, "timeout"
    end
    return res, err
end


local function read_chunk_crlf(sock)
    local crlf, err = sock:receive(2)
    if crlf ~= "\r\n" then
        return nil, err or "invalid chunk terminator"
    end
    return true
end


-- Read a single RFC 9112 CRLF-terminated line without accepting bare LF or
-- bare CR. Uses OpenResty's C-level `sock:receiveuntil("\r\n")` when available
-- and falls back to bounded byte-by-byte scanning on mock test sockets.
local function read_strict_crlf_line(sock)
    if sock.receiveuntil then
        local reader, uerr = sock:receiveuntil("\r\n")
        if not reader then
            return nil, uerr or "invalid chunk terminator"
        end
        local line, lerr = reader(MAX_CHUNK_LINE_LEN)
        if not line then
            return nil, lerr or "invalid chunk terminator"
        end
        local tail, terr = reader(1)
        if terr then
            return nil, terr
        end
        if tail ~= nil then
            return nil, "chunk line too long"
        end
        if core.string.find(line, "\r") or core.string.find(line, "\n") then
            return nil, "invalid chunk terminator"
        end
        return line
    end

    local buf = {}
    local n = 0
    while n < MAX_CHUNK_LINE_LEN do
        local ch, err = sock:receive(1)
        if not ch then
            return nil, err or "invalid chunk terminator"
        end
        if ch == "\r" then
            local lf, lf_err = sock:receive(1)
            if lf ~= "\n" then
                return nil, lf_err or "invalid chunk terminator"
            end
            return table_concat(buf)
        end
        if ch == "\n" then
            return nil, "invalid chunk terminator"
        end
        n = n + 1
        buf[n] = ch
    end
    return nil, "chunk line too long"
end


-- Strict RFC 9112 section 7.1 chunked body reader for lua-resty-http.
-- Validates exact CRLF on every chunk-size line, chunk data block, last-chunk
-- line, trailer line, and terminating empty line, and marks the connection
-- non-reusable whenever trailer fields are present.
local function make_strict_chunked_reader(sock, res)
    local remaining = 0
    local done = false

    return function(max_chunk_size)
        if done then
            return nil
        end

        local length
        if max_chunk_size and remaining > 0 then
            if remaining > max_chunk_size then
                length = max_chunk_size
                remaining = remaining - max_chunk_size
            else
                length = remaining
                remaining = 0
            end
        else
            local line, err = read_strict_crlf_line(sock)
            if not line then
                done = true
                return nil, err
            end

            local hex = line:match("^([0-9a-fA-F]+)%s*$")
                        or line:match("^([0-9a-fA-F]+)%s*;")
            local chunk_len = hex and tonumber(hex, 16)
            if not chunk_len then
                done = true
                return nil, "unable to read chunksize"
            end

            if chunk_len == 0 then
                done = true
                local tline, terr = read_strict_crlf_line(sock)
                if not tline then
                    return nil, terr or "invalid chunk terminator"
                end
                if tline == "" then
                    return nil
                end

                res._skip_keepalive = true
                if not core.string.find(tline, ":") then
                    return nil, "invalid chunked trailers"
                end

                local lines = 1
                while true do
                    local next_line, next_err = read_strict_crlf_line(sock)
                    if not next_line then
                        return nil, next_err or "invalid chunked trailers"
                    end
                    if next_line == "" then
                        return nil
                    end
                    lines = lines + 1
                    if lines > MAX_TRAILER_LINES
                       or not core.string.find(next_line, ":") then
                        return nil, "invalid chunked trailers"
                    end
                end
            end

            if max_chunk_size and chunk_len > max_chunk_size then
                length = max_chunk_size
                remaining = chunk_len - max_chunk_size
            else
                length = chunk_len
                remaining = 0
            end
        end

        local str, err = sock:receive(length)
        if not str then
            done = true
            return nil, err
        end

        if remaining == 0 then
            local ok, crlf_err = read_chunk_crlf(sock)
            if not ok then
                done = true
                return nil, crlf_err
            end
        end

        return str
    end
end


local function request_with_client(httpc, name, params, timeout, t0)
    httpc:set_timeout(timeout)

    local upstream_addr = (params.host or "") .. ":" .. (params.port or "")
    local upstream_host = params.host or ""
    local upstream_scheme = params.scheme or "http"
    local connect_time

    local function fail_meta()
        return {
            upstream_addr = upstream_addr,
            upstream_host = upstream_host,
            upstream_scheme = upstream_scheme,
            upstream_uri = params.path,
            connect_time = connect_time,
            t0 = t0,
        }
    end

    local ok, err = httpc:connect(params)
    if not ok then
        pcall(httpc.close, httpc)
        return nil, "connect: " .. (err or "unknown"), fail_meta()
    end

    connect_time = (ngx_now() - t0) * 1000

    local req_json
    if type(params.body) == "string" then
        -- Body already serialized (e.g., by SigV4 signing)
        req_json = params.body
    else
        req_json, err = encode_body(params.body)
        if not req_json then
            httpc:close()
            return nil, "encode body: " .. (err or "unknown"), fail_meta()
        end
    end
    params.body = req_json

    local deadline_ms = timeout and (math_floor(t0 * 1000 + 0.5) + timeout)
    local read_opts = {
        method = params.method,
        headers = {},
    }

    local res, pending_body
    local is_resty = name == http_client.LUA_RESTY_HTTP
    if is_resty and httpc.send_request and httpc.read_response then
        local send_params, expect_continue = prepare_resty_send_params(params)
        if expect_continue then
            pending_body = req_json
        end
        local sent
        sent, err = httpc:send_request(send_params)
        if sent then
            res, err = read_response_with_deadline(httpc, read_opts, deadline_ms)
        end
    else
        res, err = httpc:request(params)
    end

    -- ngx_http_ffi_client consumes interim (1xx) responses in C (up to 8) and
    -- rejects 101; lua-resty-http returns the first status line it reads, so
    -- consume ordinary 1xx responses here until the final response arrives.
    local interim_responses = 0
    while res and res.status and res.status < 200 do
        local fail_err
        if res.status < 100 then
            fail_err = "invalid response status " .. tostring(res.status)

        elseif res.status == 101 then
            fail_err = "protocol switch is not supported"

        else
            interim_responses = interim_responses + 1
            if interim_responses > MAX_INTERIM_RESPONSES then
                fail_err = "too many interim responses"
            end
        end

        if fail_err then
            httpc:close()
            return nil, "request: " .. fail_err, fail_meta()
        end

        if pending_body and res.status == 100 then
            if deadline_ms then
                local rem = deadline_ms - now_ms()
                if rem <= 0 then
                    httpc:close()
                    return nil, "request: timeout", fail_meta()
                end
                httpc:set_timeout(rem)
            end

            if #pending_body > 0 then
                local written, send_err = httpc.sock:send(pending_body)
                if not written then
                    httpc:close()
                    return nil, "request: " .. (send_err or "send failed"),
                           fail_meta()
                end
            end
            pending_body = nil
        end

        -- Pass empty headers so resty.http never re-enters 100-continue body
        -- sending while reading the follow-up response.
        res, err = read_response_with_deadline(httpc, read_opts, deadline_ms)
    end

    if not res then
        httpc:close()
        return nil, "request: " .. (err or "unknown"), fail_meta()
    end

    if timeout and (is_resty or interim_responses > 0) then
        httpc:set_timeout(timeout)
    end

    if pending_body ~= nil
       or has_connection_close(params.headers)
       or has_connection_close(res.headers) then
        res._skip_keepalive = true
    end

    if is_resty and res.has_body and httpc.sock and params.version ~= 1.0 then
        resty_http = resty_http or require("resty.http")
        if resty_http.transfer_encoding_is_chunked(res.headers) then
            res.body_reader = make_strict_chunked_reader(httpc.sock, res)
        end
    end

    local header_time = (ngx_now() - t0) * 1000

    -- Attach httpc and upstream metadata to res
    res._httpc = httpc
    res._upstream_addr = upstream_addr
    res._upstream_host = upstream_host
    res._upstream_scheme = upstream_scheme
    res._upstream_uri = params.path
    res._connect_time = connect_time
    res._header_time = header_time
    res._t0 = t0

    return res
end


--- Send an HTTP request to an AI service.
-- Handles the full lifecycle: create client, connect, encode body,
-- send request, and return the response object.
-- @param params table HTTP request parameters:
--   {method, scheme, host, port, path, headers, query, body (table),
--    ssl_verify, ssl_server_name}
-- @param timeout number Request timeout in milliseconds
-- @return table|nil Response object (with body_reader, headers, status,
--   _upstream_addr, _upstream_uri, _connect_time, _header_time, _t0)
-- @return string|nil Error message
-- @return table|nil Upstream metadata on failure (for recording failed attempts)
function _M.request(params, timeout)
    local name, name_err = resolve_client_name()
    if not name then
        return nil, "failed to create http client: " .. name_err
    end

    local httpc, err = http_client.new(name)
    if not httpc then
        return nil, "failed to create http client: " .. (err or "unknown")
    end

    local t0 = ngx_now()
    local ok, res, req_err, meta = pcall(
        request_with_client, httpc, name, params, timeout, t0)
    if not ok then
        pcall(httpc.close, httpc)
        return nil, "request: " .. tostring(res), {
            upstream_addr = (params.host or "") .. ":" .. (params.port or ""),
            upstream_host = params.host or "",
            upstream_scheme = params.scheme or "http",
            upstream_uri = params.path,
            t0 = t0,
        }
    end

    return res, req_err, meta
end


--- Stop and clear any background streaming flush thread attached to a response.
function _M.stop_flush_thread(res)
    local thread = res and res._flush_thread
    if not thread then
        return
    end

    res._flush_thread = nil
    ngx.thread.kill(thread)
end


--- Close the HTTP connection attached to a response and clean up any
-- associated streaming flush thread. Idempotent.
function _M.close(res)
    if not res then
        return
    end
    _M.stop_flush_thread(res)

    local httpc = res._httpc
    if not httpc then
        return
    end
    res._httpc = nil
    pcall(httpc.close, httpc)
end


--- Set keepalive on the HTTP connection attached to a response.
-- @param res table Response object returned by request()
-- @param keepalive_timeout number Keepalive timeout in milliseconds
-- @param keepalive_pool number Keepalive pool size
function _M.set_keepalive(res, keepalive_timeout, keepalive_pool)
    if not res or not res._httpc then
        return
    end
    local httpc = res._httpc
    local called, ok, err = pcall(
        httpc.set_keepalive, httpc, keepalive_timeout, keepalive_pool)
    res._httpc = nil

    if not called or not ok then
        pcall(httpc.close, httpc)
        core.log.warn("failed to keepalive connection: ",
                      called and err or tostring(ok))
    end
end


--- Release the HTTP connection attached to a response.
-- Pools the connection only when keepalive is enabled, a final (>= 200)
-- response was received, the response body was completely consumed to EOF
-- without unread trailers, and the caller did not abort with an error.
-- All other paths (early return, read error, pcall exception, keepalive=false)
-- deterministically close the connection.
function _M.release(res, conf, has_error)
    if not res then
        return
    end
    _M.stop_flush_thread(res)
    if not res._httpc then
        return
    end

    local can_pool = not has_error
        and not res._skip_keepalive
        and conf and conf.keepalive
        and res.status and res.status >= 200
        and res._body_consumed == true
        and not res.trailer_reader

    if not can_pool then
        _M.close(res)
        return
    end

    _M.set_keepalive(res, conf.keepalive_timeout, conf.keepalive_pool)
end


return _M
