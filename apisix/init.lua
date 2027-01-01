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
local require         = require
-- set the JIT options before any code, to prevent error "changing jit stack size is not
-- allowed when some regexs have already been compiled and cached"
if require("ffi").os == "Linux" then
    require("ngx.re").opt("jit_stack_size", 200 * 1024)
end

require("jit.opt").start("minstitch=2", "maxtrace=4000",
                         "maxrecord=8000", "sizemcode=64",
                         "maxmcode=4000", "maxirconst=1000")

require("apisix.patch").patch()
local ws_proxy        = require("resty.websocket.proxy")
local core            = require("apisix.core")
local plugin          = require("apisix.plugin")
local plugin_config   = require("apisix.plugin_config")
local consumer_group  = require("apisix.consumer_group")
local script          = require("apisix.script")
local service_fetch   = require("apisix.http.service").get
local admin_init      = require("apisix.admin.init")
local get_var         = require("resty.ngxvar").fetch
local router          = require("apisix.router")
local apisix_upstream = require("apisix.upstream")
local apisix_secret   = require("apisix.secret")
local set_upstream    = apisix_upstream.set_by_route
local apisix_ssl      = require("apisix.ssl")
local apisix_global_rules    = require("apisix.global_rules")
local upstream_util   = require("apisix.utils.upstream")
local xrpc            = require("apisix.stream.xrpc")
local ctxdump         = require("resty.ctxdump")
local debug           = require("apisix.debug")
local pubsub_kafka    = require("apisix.pubsub.kafka")
local resource        = require("apisix.resource")
local trusted_addresses_util = require("apisix.utils.trusted-addresses")
local session_ticket_state = require("apisix.session_ticket.state")
local session_ticket_consumer = require("apisix.ssl.session_ticket")
local tracer          = require("apisix.tracer")

local discovery = require("apisix.discovery.init").discovery
local ngx             = ngx
local get_method      = ngx.req.get_method
local ngx_exit        = ngx.exit
local math            = math
local ipairs          = ipairs
local ngx_now         = ngx.now
local ngx_var         = ngx.var
local re_split        = require("ngx.re").split
local re_gsub         = ngx.re.gsub
local str_byte        = string.byte
local str_sub         = string.sub
local str_char        = string.char
local str_format      = string.format
local str_find        = string.find
local str_lower       = string.lower
local tonumber        = tonumber
local type            = type
local pairs           = pairs
local tostring        = tostring
local pcall           = pcall
local ngx_re_match    = ngx.re.match
local control_api_router

local is_http = false
if ngx.config.subsystem == "http" then
    is_http = true
    control_api_router = require("apisix.control.router")
end
local supports_upstream_http2 = is_http and ngx.config.nginx_version >= 1029004
                               and str_find(ngx.config.nginx_configure(),
                                            "--with-http_v2_module", 1, true)

local ok, apisix_base_flags = pcall(require, "resty.apisix.patch")
if not ok then
    apisix_base_flags = {}
end

local load_balancer
local local_conf
local ver_header = "APISIX/" .. core.version.VERSION

local has_mod, apisix_ngx_client = pcall(require, "resty.apisix.client")

local _M = {version = 0.4}


function _M.http_init(args)
    core.resolver.init_resolver(args)
    core.id.init()
    core.env.init()
    require("apisix.slow_start").init()

    local process = require("ngx.process")
    local ok, err = process.enable_privileged_agent()
    if not ok then
        core.log.error("failed to enable privileged_agent: ", err)
    end

    if core.config.init then
        local ok, err = core.config.init()
        if not ok then
            core.log.error("failed to load the configuration: ", err)
        end
    end

    -- best effort, init_worker retries and reports a failure
    session_ticket_state.init()

    xrpc.init()
end


function _M.http_init_worker()
    local seed, err = core.utils.get_seed_from_urandom()
    if not seed then
        core.log.warn('failed to get seed from urandom: ', err)
        seed = ngx_now() * 1000 + ngx.worker.pid()
    end
    math.randomseed(seed)
    -- for testing only
    core.log.info("random test in [1, 10000]: ", math.random(1, 10000))

    -- Re-read the environment in the worker phase: nginx applies
    -- `env NAME=VALUE;` directives to `environ` at worker start (in
    -- ngx_set_environment), after the init phase. This rebuild ensures
    -- directive-assigned values are captured with exact keys. See #13055.
    core.env.init()

    require("apisix.events").init_worker()

    core.lrucache.init_worker()

    if discovery and discovery.init_worker then
        discovery.init_worker()
    end
    require("apisix.balancer").init_worker()
    load_balancer = require("apisix.balancer")
    require("apisix.admin.init").init_worker()

    require("apisix.timers").init_worker()

    require("apisix.debug").init_worker()

    session_ticket_state.init_worker()

    if core.config.init_worker then
        local ok, err = core.config.init_worker()
        if not ok then
            core.log.error("failed to init worker process of ", core.config.type,
                           " config center, err: ", err)
        end
    end

    plugin.init_worker()
    session_ticket_consumer.init_worker()
    router.http_init_worker()
    require("apisix.http.service").init_worker()
    plugin_config.init_worker()
    require("apisix.consumer").init_worker()
    consumer_group.init_worker()
    apisix_secret.init_worker()

    apisix_global_rules.init_worker()

    apisix_upstream.init_worker()
    require("apisix.plugins.ext-plugin.init").init_worker()

    control_api_router.init_worker()
    local_conf = core.config.local_conf()

    if local_conf.apisix and local_conf.apisix.enable_server_tokens == false then
        ver_header = "APISIX"
    end

    -- To ensure that all workers related to Prometheus metrics are initialized,
    -- we need to put the initialization of the Prometheus plugin here.
    plugin.init_prometheus()

    trusted_addresses_util.init_worker()

    local process = require("ngx.process")
    if process.type() == "privileged agent" then
        -- start the redis cluster node health checker timer
        require("resty.rediscluster").init()
    end
end


function _M.http_exit_worker()
    session_ticket_consumer.exit_worker()
    -- TODO: we can support stream plugin later - currently there is not `destroy` method
    -- in stream plugins
    plugin.exit_worker()
    require("apisix.plugins.ext-plugin.init").exit_worker()
end


function _M.ssl_phase()
    local ok, err = router.router_ssl.set(ngx.ctx.matched_ssl)
    if not ok then
        if err then
            core.log.error("failed to fetch ssl config: ", err)
        end
        ngx_exit(-1)
    end
end


function _M.ssl_client_hello_phase()
    -- the session ticket keys of this connection follow its context
    session_ticket_consumer.client_hello()

    local sni, err = apisix_ssl.server_name(true)
    if not sni or type(sni) ~= "string" then
        local advise = "please check if the client requests via IP or uses an outdated " ..
        "protocol. If you need to report an issue, " ..
        "provide a packet capture file of the TLS handshake."
        core.log.error("failed to find SNI: " .. (err or advise))
        ngx_exit(-1)
    end
    local tls_ext_status_req = apisix_ssl.get_status_request_ext()

    local ngx_ctx = ngx.ctx
    local api_ctx = core.tablepool.fetch("api_ctx", 0, 32)
    ngx_ctx.api_ctx = api_ctx
    api_ctx.ngx_ctx = ngx_ctx

    local span = tracer.start(ngx_ctx, "ssl_client_hello_phase", tracer.kind.server)

    local ok, err = router.router_ssl.match_and_set(api_ctx, true, sni)

    ngx_ctx.matched_ssl = api_ctx.matched_ssl
    core.tablepool.release("api_ctx", api_ctx)
    ngx_ctx.api_ctx = nil
    ngx_ctx.tls_ext_status_req = tls_ext_status_req

    if not ok then
        if err then
            core.log.error("failed to fetch ssl config: ", err)
        end
        core.log.error("failed to match any SSL certificate by SNI: ", sni)
        span:set_status(tracer.status.ERROR, "no matched SSL")
        span:finish(ngx_ctx)
        tracer.release(ngx_ctx)
        ngx_exit(-1)
    end

    ok, err = apisix_ssl.set_protocols_by_clienthello(ngx_ctx.matched_ssl.value.ssl_protocols)
    if not ok then
        core.log.error("failed to set ssl protocols: ", err)
        span:set_status(tracer.status.ERROR, "failed set protocols")
        span:finish(ngx_ctx)
        tracer.release(ngx_ctx)
        ngx_exit(-1)
    end

    -- in stream subsystem, ngx.ssl.server_name() return hostname of ssl session in preread phase,
    -- so that we can't get real SNI without recording it in ngx.ctx during client_hello phase
    ngx.ctx.client_hello_sni = sni
    span:finish(ngx_ctx)
    tracer.release(ngx_ctx)
end


local function stash_ngx_ctx()
    local ref = ctxdump.stash_ngx_ctx()
    core.log.info("stash ngx ctx: ", ref)
    ngx_var.ctx_ref = ref
end


local function fetch_ctx()
    local ref = ngx_var.ctx_ref
    core.log.info("fetch ngx ctx: ", ref)
    local ctx = ctxdump.apply_ngx_ctx(ref)
    ngx_var.ctx_ref = ''
    return ctx
end

local function parse_domain_in_route(route)
    local nodes = route.value.upstream.dns_nodes
    local new_nodes, err = upstream_util.parse_domain_for_nodes(nodes)
    if not new_nodes then
        return nil, err
    end

    local up_conf = route.value.upstream
    local ok = upstream_util.compare_upstream_node(up_conf, new_nodes)
    if ok then
        return route
    end

    local nodes_ver = resource.get_nodes_ver(route.value.upstream.resource_key)
    if not nodes_ver then
        nodes_ver = 0
    end
    nodes_ver = nodes_ver + 1
    route.value._nodes_ver = nodes_ver
    route.value.upstream.nodes = new_nodes
    resource.set_nodes_ver_and_nodes(route.value.upstream.resource_key,
                                                    nodes_ver, new_nodes)
    -- remove plugin before logging to avoid logging sensitive info
    local route_log = core.table.deepcopy(route)
    route_log.value.plugins = nil
    route_log.value.auth_conf = nil
    core.log.info("parse route which contain domain: ",
                core.json.delay_encode(route_log, true))
    return route
end


-- host per upstream.pass_host: pass = client's Host, rewrite = configured
-- upstream_host, node = picked node's host[:port].
local function compute_upstream_host(api_ctx, picked_server)
    local pass_host = api_ctx.pass_host or "pass"
    if pass_host == "rewrite" then
        return api_ctx.upstream_host
    end

    if pass_host == "node" then
        return picked_server.upstream_host
    end

    return api_ctx.var.http_host
end


local function set_upstream_host(api_ctx, picked_server)
    local up_conf = api_ctx.upstream_conf
    if up_conf.pass_host then
        api_ctx.pass_host = up_conf.pass_host
        api_ctx.upstream_host = up_conf.upstream_host
    end

    local pass_host = api_ctx.pass_host or "pass"
    if pass_host == "pass" then
        return
    end

    api_ctx.var.upstream_host = compute_upstream_host(api_ctx, picked_server)
end


local function set_upstream_headers(api_ctx, picked_server)
    set_upstream_host(api_ctx, picked_server)
end


-- "example.com:443" -> "example.com", "[::1]:443" -> "::1": the name a TLS
-- handshake sends as SNI and verifies the certificate against, which must not
-- carry the port an upstream Host header may have. Same as nginx does for
-- proxy_ssl_name.
local function host_without_port(host)
    local m = ngx_re_match(host, [=[^(?:\[([^\]]+)\]|([^:]+))]=], "jo")
    return m and (m[1] or m[2]) or host
end


-- hop-by-hop headers, plus handshake headers connect() already sets itself
-- (host/protocols/origin opts, or generated Sec-WebSocket-Key/-Version).
local ws_skip_forward_headers = {
    ["host"] = true,
    ["connection"] = true,
    ["upgrade"] = true,
    ["keep-alive"] = true,
    ["te"] = true,
    ["trailers"] = true,
    ["proxy-authenticate"] = true,
    ["proxy-authorization"] = true,
    ["content-length"] = true,
    ["transfer-encoding"] = true,
    ["sec-websocket-key"] = true,
    ["sec-websocket-version"] = true,
    ["sec-websocket-extensions"] = true,
    ["sec-websocket-protocol"] = true,
    ["origin"] = true,
}


-- forwards the client's other headers (Cookie, Authorization, ...) upstream.
local function build_ws_forward_headers(api_ctx)
    local headers = {}
    for name, value in pairs(core.request.headers(api_ctx)) do
        if not ws_skip_forward_headers[str_lower(name)] then
            if type(value) == "table" then
                for _, v in ipairs(value) do
                    headers[#headers + 1] = name .. ": " .. v
                end
            else
                headers[#headers + 1] = name .. ": " .. value
            end
        end
    end

    return headers
end


-- verify the TLS session resumption by checking if the SNI in the client hello
-- matches the hostname of the SSL session, this is to prevent the mTLS bypass security issue.
local function verify_tls_session_resumption()
    local session_hostname, err = apisix_ssl.session_hostname()
    if err then
        core.log.error("failed to get session hostname: ", err)
        return false
    end
    if session_hostname and session_hostname ~= ngx.ctx.client_hello_sni then
        core.log.error("sni in client hello mismatch hostname of ssl session, ",
                         "sni: ", ngx.ctx.client_hello_sni, ", hostname: ", session_hostname)
        return false
    end

    return true
end


local function verify_tls_client(ctx)
    local matched = router.router_ssl.match_and_set(ctx, true)
    if not matched then
        return true
    end

    local matched_ssl = ctx.matched_ssl
    if matched_ssl.value.client and apisix_ssl.support_client_verification() then
        local res = ngx_var.ssl_client_verify
        if res ~= "SUCCESS" then
            if res == "NONE" then
                core.log.error("client certificate was not present")
            else
                core.log.error("client certificate verification is not passed: ", res)
            end

            return false
        end

        if not verify_tls_session_resumption() then
            return false
        end
    end

    return true
end


-- Percent-decode every %XX in the path. When keep_slash is true, an encoded
-- slash (%2F/%2f) is left as the literal text "%2F" instead of being turned
-- into a real path separator -- Nginx decodes it into '/' in $uri, which makes
-- it indistinguishable from a real separator and breaks path parameter
-- matching (see issue #11810). The kept slash is always emitted upper-case so
-- an exact route written with %2F matches regardless of the client's casing.
local function percent_decode(path, keep_slash)
    local decoded = re_gsub(path, [[%([0-9a-fA-F][0-9a-fA-F])]], function(m)
        local hex = m[1]
        if keep_slash and (hex == "2f" or hex == "2F") then
            return "%2F"
        end
        return str_char(tonumber(hex, 16))
    end, "jo")
    return decoded
end


-- Build the route matching uri that keeps the encoded slash (%2F) encoded,
-- using Nginx's already normalized $uri as an oracle instead of re-doing its
-- normalization in Lua. If a plain full decode of the raw path reproduces
-- current_uri ($uri) exactly, Nginx only decoded the request -- it applied no
-- dot-segment resolution, no slash merging, no fragment stripping and it was
-- not an absolute-form request line. Only then is it safe to keep %2F encoded,
-- and the result provably differs from $uri solely by showing some '/' as
-- "%2F". Anything else (path traversal, consecutive slashes, %00, exotic
-- request lines) fails the equivalence check and returns nil so the caller
-- keeps matching on $uri -- no bypass is possible even if the decode is wrong.
local function build_match_uri_keep_encoded_slash(path, current_uri)
    if percent_decode(path, false) ~= current_uri then
        return nil
    end
    return percent_decode(path, true)
end


-- route match uri that keeps %2F, or nil when it does not apply
local function encoded_slash_match_uri(request_uri, uri)
    if not (local_conf.apisix and local_conf.apisix.match_uri_encoded_slash) then
        return nil
    end

    local path = request_uri
    local args_pos = core.string.find(path, "?")
    if args_pos then
        path = str_sub(path, 1, args_pos - 1)
    end
    if not (core.string.find(path, "%2f") or core.string.find(path, "%2F")) then
        return nil
    end

    return build_match_uri_keep_encoded_slash(path, uri)
end


local function uri_matches_skip_mtls_route_patterns(ssl, uri)
    for _, pat in ipairs(ssl.value.client.skip_mtls_uri_regex) do
        if ngx_re_match(uri, pat,  "jo") then
            return true
        end
    end
end


local function normalize_uri_like_servlet(uri)
    local found = core.string.find(uri, ';')
    if not found then
        return uri
    end

    local segs, err = re_split(uri, "/", "jo")
    if not segs then
        return nil, err
    end

    local len = #segs
    for i = 1, len do
        local seg = segs[i]
        local pos = core.string.find(seg, ';')
        if pos then
            seg = seg:sub(1, pos - 1)
            -- reject bad uri which bypasses with ';'
            if seg == "." or seg == ".." then
                return nil, "dot segment with parameter"
            end
            if seg == "" and i < len then
                return nil, "empty segment with parameters"
            end

            segs[i] = seg

            seg = seg:lower()
            if seg == "%2e" or seg == "%2e%2e" then
                return nil, "encoded dot segment"
            end
        end
    end

    return core.table.concat(segs, '/')
end


-- the uri routes are matched on, before the encoded slash handling
local function route_uri(uri)
    local conf = local_conf.apisix
    if not conf then
        return uri
    end

    if conf.normalize_uri_like_servlet then
        return normalize_uri_like_servlet(uri)
    end

    if conf.delete_uri_tail_slash and str_byte(uri, #uri) == str_byte("/") then
        return str_sub(uri, 1, #uri - 1)
    end

    return uri
end


local function skip_mtls(ssl, ctx)
    local uri = ngx.var.uri
    if not uri_matches_skip_mtls_route_patterns(ssl, uri) then
        return false
    end

    -- the router may see another form of the uri, check that form too
    local routed_uri = route_uri(uri)
    if not routed_uri then
        return false
    end
    routed_uri = encoded_slash_match_uri(ctx.var.request_uri, routed_uri) or routed_uri
    if routed_uri ~= uri and not uri_matches_skip_mtls_route_patterns(ssl, routed_uri) then
        return false
    end

    return true
end


local function verify_https_client(ctx)
    local scheme = ctx.var.scheme
    if scheme ~= "https" then
        return true
    end

    local matched_ssl = ngx.ctx.matched_ssl
    if matched_ssl.value.client
        and matched_ssl.value.client.skip_mtls_uri_regex
        and apisix_ssl.support_client_verification()
        and (not skip_mtls(matched_ssl, ctx)) then
        local res = ctx.var.ssl_client_verify
        if res ~= "SUCCESS" then
            if res == "NONE" then
                core.log.error("client certificate was not present")
            else
                core.log.error("client certificate verification is not passed: ", res)
            end

            return false
        end
    end

    local host = ctx.var.host
    local matched = router.router_ssl.match_and_set(ctx, true, host)
    if not matched then
        return true
    end

    local matched_ssl = ctx.matched_ssl
    if matched_ssl.value.client and apisix_ssl.support_client_verification() then
        local sni = apisix_ssl.server_name()
        if sni ~= host then
            -- A reused connection cannot negotiate the target host's client certificate.
            -- Reject it before checking the certificate so clients can retry with its SNI.
            core.log.error("request SNI ", sni, " does not match host ", host,
                           " for an mTLS-enabled SSL configuration")
            return false, 421
        end

        -- a resumed session does not go through the handshake verification
        local verified = apisix_base_flags.client_cert_verified_in_handshake
                         and ctx.var.ssl_session_reused ~= "r"
        if not verified and matched_ssl.value.client.skip_mtls_uri_regex then
            -- exempt URIs need no client certificate
            verified = skip_mtls(matched_ssl, ctx)
        end
        if not verified then
            -- vanilla OpenResty requires to check the verification result
            local res = ctx.var.ssl_client_verify
            if res ~= "SUCCESS" then
                if res == "NONE" then
                    core.log.error("client certificate was not present")
                else
                    core.log.error("client certificate verification is not passed: ", res)
                end

                return false
            end
        end

        if not verify_tls_session_resumption() then
            return false
        end
    end

    return true
end


-- Forward the original path so servlet upstreams can consume params after ';'.
-- URI-encode it before proxying to keep delimiters as path data.
--
-- We set api_ctx.var.upstream_uri early so early plugins (like ext-plugin,
-- graphql-limit-count) observe the servlet path parameters.
-- The initial value keeps the original query, so that a plugin that writes
-- ngx.var.upstream_uri directly, which ctx.var cannot track, still differs from
-- it when it drops the query. After the rewrite and access phases, an unchanged
-- value is rebuilt with the current query arguments.
local function set_servlet_upstream_uri(api_ctx, uri)
    local servlet_uri = core.utils.uri_safe_encode(uri)
    local initial_uri = servlet_uri .. (api_ctx.var.is_args or "")
                        .. (api_ctx.var.args or "")
    api_ctx.var.upstream_uri = initial_uri
    api_ctx.servlet_upstream_uri = servlet_uri
    api_ctx.servlet_upstream_uri_initial = initial_uri
    api_ctx.servlet_upstream_uri_overridden = false
end


-- whether nginx did more than decode the path or merge slashes in $uri,
-- e.g. resolved a dot segment or cut the path at "#"
local function uri_normalized_by_nginx(request_uri, uri)
    if request_uri == uri then
        return false
    end
    if core.string.has_prefix(request_uri, uri)
       and str_byte(request_uri, #uri + 1) == str_byte("?") then
        return false
    end

    local path = request_uri
    local args_pos = core.string.find(path, "?")
    if args_pos then
        path = str_sub(path, 1, args_pos - 1)
    end
    local decoded = percent_decode(path, false)
    if decoded == uri then
        return false
    end
    return re_gsub(decoded, [[//+]], "/", "jo") ~= uri
end


local function common_phase(phase_name)
    local api_ctx = ngx.ctx.api_ctx
    if not api_ctx then
        return
    end

    local global_rules, conf_version = apisix_global_rules.global_rules()
    plugin.run_global_rules(api_ctx, global_rules, conf_version, phase_name)

    if api_ctx.script_obj then
        script.run(phase_name, api_ctx)
        return api_ctx, true
    end

    return plugin.run_plugin(phase_name, nil, api_ctx)
end


-- The upstream schemes whose connection presents `api_ctx.upstream_ssl`: in
-- http, https and grpcs in set_http_upstream_tls (apisix/upstream.lua) and wss
-- in websocket_content_phase below; in stream, tls in
-- set_stream_upstream_client_cert (apisix/upstream.lua).
local CLIENT_CERT_SCHEMES = is_http and {https = true, grpcs = true, wss = true}
                            or {tls = true}

-- Resolve the upstream client certificate referenced by `tls.client_cert_id`
-- into `api_ctx.upstream_ssl`. Shared by the http and stream subsystems.
-- Returns false on error (invalid/missing referenced ssl object).
local function resolve_upstream_client_cert(api_ctx)
    -- upstream_conf is already set here only when traffic-split picked an inline upstream
    local up_conf = api_ctx.upstream_conf or api_ctx.matched_upstream
    if not (up_conf and up_conf.tls and up_conf.tls.client_cert_id) then
        return true
    end

    local cert_id = up_conf.tls.client_cert_id
    local upstream_ssl = router.router_ssl.get_by_id(cert_id)
    if not upstream_ssl or upstream_ssl.type ~= "client" then
        local err = upstream_ssl and
            "ssl type should be 'client'" or
            "ssl id [" .. cert_id .. "] not exits"
        core.log.error("failed to get ssl cert: ", err)
        return false
    end

    core.log.info("matched upstream client ssl object, id: ", cert_id,
                  ", type: ", upstream_ssl.type)

    if not CLIENT_CERT_SCHEMES[up_conf.scheme] then
        return true
    end

    local err
    upstream_ssl, err = apisix_secret.fetch_ssl_secrets(upstream_ssl)
    if not upstream_ssl then
        core.log.error("failed to get ssl cert: ", err)
        return false
    end

    api_ctx.upstream_ssl = upstream_ssl
    return true
end


function _M.handle_upstream(api_ctx, route, enable_websocket)
    -- some plugins(ai-proxy...) request upstream by http client directly
    if api_ctx.bypass_nginx_upstream then
        common_phase("before_proxy")
        return
    end

    local up_id = route.value.upstream_id

    -- used for the traffic-split plugin
    if api_ctx.upstream_id then
        up_id = api_ctx.upstream_id
    end

    if up_id then
        local upstream = apisix_upstream.get_by_id(up_id)
        if not upstream then
            if is_http then
                return core.response.exit(502)
            end

            return ngx_exit(1)
        end

        api_ctx.matched_upstream = upstream

    else
        if route.has_domain then
            local err
            route, err = parse_domain_in_route(route)
            if err then
                core.log.error("failed to get resolved route: ", err)
                return core.response.exit(500)
            end

            api_ctx.conf_version = route.modifiedIndex
            api_ctx.matched_route = route
        end

        local route_val = route.value

        api_ctx.matched_upstream = route_val.upstream
    end

    local ok = resolve_upstream_client_cert(api_ctx)
    if not ok then
        if is_http then
            return core.response.exit(502)
        end
        return ngx_exit(1)
    end

    if enable_websocket then
        api_ctx.var.upstream_upgrade    = api_ctx.var.http_upgrade
        api_ctx.var.upstream_connection = api_ctx.var.http_connection
        core.log.info("enabled websocket for route: ", route.value.id)
    end

    -- load balancer is not required by kafka upstream, so the upstream
    -- node selection process is intercepted and left to kafka to
    -- handle on its own
    if api_ctx.matched_upstream and api_ctx.matched_upstream.scheme == "kafka" then
        return pubsub_kafka.access(api_ctx)
    end

    local code, err = set_upstream(route, api_ctx)
    if code then
        core.log.error("failed to set upstream: ", err)
        core.response.exit(code)
    end

    local server, err = load_balancer.pick_server(route, api_ctx)
    if not server then
        core.log.error("failed to pick server: ", err)
        return core.response.exit(502)
    end

    api_ctx.picked_server = server

    set_upstream_headers(api_ctx, server)

    -- run the before_proxy method in access phase first to avoid always reinit request
    common_phase("before_proxy")

    -- Mark that the request will be proxied to upstream via NGINX.
    -- Must be set after before_proxy plugins (which may call core.response.exit())
    -- and before proxy_pass dispatch, so the log phase can distinguish
    -- NGINX proxy errors from upstream responses.
    if not api_ctx._resp_source then
        api_ctx._apisix_proxied = true
    end

    local up_scheme = api_ctx.upstream_scheme
    if api_ctx.upstream_conf and api_ctx.upstream_conf.http_version == "2" then
        if not supports_upstream_http2 then
            core.log.error("upstream HTTP/2 requires NGINX 1.29.4 or newer with HTTP/2 support")
            return core.response.exit(503)
        end
        if up_scheme ~= "https" then
            core.log.error("upstream HTTP/2 requires the effective upstream scheme to be https")
            return core.response.exit(503)
        end

        local location = ngx.ctx.disable_proxy_buffering and "@https_upstream_http2_unbuffered"
                         or "@https_upstream_http2"
        stash_ngx_ctx()
        return ngx.exec(location)
    end

    if up_scheme == "grpcs" or up_scheme == "grpc" then
        stash_ngx_ctx()
        return ngx.exec("@grpc_pass")
    end

    if up_scheme == "wss" or up_scheme == "ws" then
        -- @websocket_pass never runs proxy_pass, so it never gets the
        -- `proxy_set_header X-Real-IP $remote_addr` / `... X-Forwarded-For
        -- $proxy_add_x_forwarded_for` that ngx_tpl.lua's proxy_pass location
        -- sends: set the same values here, once, so ws_handshake and later
        -- phases see what proxy_pass routes would have seen, and
        -- build_ws_forward_headers() (apisix/init.lua) can just forward them
        -- like any other header instead of special-casing these two.
        core.request.set_header(api_ctx, "X-Real-IP", api_ctx.var.remote_addr)
        core.request.set_header(api_ctx, "X-Forwarded-For",
                                api_ctx.var.proxy_add_x_forwarded_for)

        common_phase("ws_handshake")

        stash_ngx_ctx()
        return ngx.exec("@websocket_pass")
    end

    if api_ctx.dubbo_proxy_enabled then
        stash_ngx_ctx()
        return ngx.exec("@dubbo_pass")
    end

    if ngx.ctx.disable_proxy_buffering then
        stash_ngx_ctx()
        return ngx.exec("@disable_proxy_buffering")
    end
end


-- X-Forwarded-Proto/Host/Port and Forwarded are already neutralized by the time
-- this runs: `more_set_input_headers` in apisix/cli/ngx_tpl.lua does it in the
-- rewrite phase, in C, on every request. That is unconditional because with no
-- trust boundary configured -- the default -- it is what every request needs, and
-- keeping it in the config keeps Lua off that path entirely.
--
-- What is left needs a trust decision, so it stays here, behind a check that is a
-- constant for the worker's lifetime: with no `trusted_addresses` this returns on
-- its first line and nothing else runs.
--
-- `set` captures an absent header as the empty string, so "" means the peer sent
-- nothing and the value the config injected stays. That is a deliberate change
-- for a trusted peer: the Lua-only implementation skipped the whole rewrite for
-- one, so a header it did not send stayed absent and the upstream fell through to
-- `$host` / `$server_port`. A trusted peer now gets the same observed values an
-- untrusted one does -- the Host with its port and case, rather than the
-- lower-cased portless `$host` -- which is the value the untrusted path has always
-- produced. `ctx.var.http_x_forwarded_*` is updated alongside, so a plugin reading
-- it in a later phase sees the restored value rather than the injected one.
local function restore_if_sent(api_ctx, header_name, var_name, orig)
    if not orig or orig == "" then
        return
    end

    core.request.set_header(api_ctx, header_name, orig)
    api_ctx.var[var_name] = orig
end


-- Host header reduced to the form nginx gives $host: lower case, no port,
-- no trailing dot
local function host_header_name(http_host)
    local host = str_lower(http_host)
    local last
    if str_byte(host, 1) == str_byte("[") then
        last = str_find(host, "]", 1, true)
    else
        last = str_find(host, ":", 1, true)
        last = last and last - 1
    end
    if last then
        host = str_sub(host, 1, last)
    end
    if str_byte(host, -1) == str_byte(".") then
        host = str_sub(host, 1, -2)
    end
    return host
end


-- nginx takes $host from an absolute-form target ("GET http://a/ HTTP/1.1")
-- and ignores the Host header, which is what the upstream gets
local function host_header_differs(var)
    local http_host = var.http_host
    if not http_host or http_host == var.host then
        return false
    end

    local request = var.request
    local sp = str_find(request, " ", 1, true)
    local c = sp and str_byte(request, sp + 1)
    if not c or c == str_byte("/") or c == str_byte("*") then
        return false
    end

    return host_header_name(http_host) ~= var.host
end


local function handle_trusted_x_forwarded_headers(api_ctx)
    -- The other four originals are copied by the configuration; this one cannot be,
    -- because naming `$http_x_forwarded_for` there would pin it in `r->variables[]`
    -- and the clear below could not dislodge it. Copy it here instead, on every
    -- path: the header is only destroyed further down, but a plugin reading
    -- `ctx.var.original_x_forwarded_for` should not have to know that.
    local inbound_xff = api_ctx.var.http_x_forwarded_for
    if inbound_xff then
        api_ctx.var.original_x_forwarded_for = inbound_xff
    end

    if not trusted_addresses_util.is_configured() then
        return
    end

    if trusted_addresses_util.is_trusted(api_ctx.var.realip_remote_addr) then
        -- a trusted peer's own values go back, from the copies the config took
        -- before overwriting them
        restore_if_sent(api_ctx, "X-Forwarded-Proto", "http_x_forwarded_proto",
                        api_ctx.var.original_x_forwarded_proto)
        restore_if_sent(api_ctx, "X-Forwarded-Host", "http_x_forwarded_host",
                        api_ctx.var.original_x_forwarded_host)
        restore_if_sent(api_ctx, "X-Forwarded-Port", "http_x_forwarded_port",
                        api_ctx.var.original_x_forwarded_port)
        restore_if_sent(api_ctx, "Forwarded", "http_forwarded",
                        api_ctx.var.original_forwarded)

        return
    end

    -- An untrusted peer, with a trust boundary to measure it against: drop the
    -- inbound X-Forwarded-For so the upstream only sees the connection IP via
    -- `$proxy_add_x_forwarded_for`. Without a boundary the chain is preserved,
    -- which is the compatible default and is why this lives behind the check
    -- above rather than in the config.
    if inbound_xff then
        core.request.set_header(api_ctx, "X-Forwarded-For", nil)
        api_ctx.var.http_x_forwarded_for = nil
    end
end


function _M.http_access_phase()
    -- from HTTP/3 to HTTP/1.1 we need to convert :authority pesudo-header
    -- to Host header, so we set upstream_host variable here.
    if ngx.req.http_version() == 3 then
        ngx.var.upstream_host = ngx.var.host .. ":" .. ngx.var.server_port
    end
    local ngx_ctx = ngx.ctx

    -- always fetch table from the table pool, we don't need a reused api_ctx
    local api_ctx = core.tablepool.fetch("api_ctx", 0, 32)
    ngx_ctx.api_ctx = api_ctx
    api_ctx.ngx_ctx = ngx_ctx

    core.ctx.set_vars_meta(api_ctx)

    local span = tracer.start(ngx_ctx, "apisix.phase.access", tracer.kind.server)

    if host_header_differs(api_ctx.var) then
        core.log.warn("request target host ", api_ctx.var.host,
                      " does not match Host header ", api_ctx.var.http_host)
        return core.response.exit(400)
    end

    local verified, status = verify_https_client(api_ctx)
    if not verified then
        return core.response.exit(status or 400)
    end

    debug.dynamic_debug(api_ctx)

    local uri = api_ctx.var.uri
    if local_conf.apisix then
        if local_conf.apisix.delete_uri_tail_slash then
            if str_byte(uri, #uri) == str_byte("/") then
                api_ctx.var.uri = str_sub(api_ctx.var.uri, 1, #uri - 1)
                core.log.info("remove the end of uri '/', current uri: ", api_ctx.var.uri)
            end
        end

        if local_conf.apisix.normalize_uri_like_servlet then
            local new_uri, err = normalize_uri_like_servlet(uri)
            if not new_uri then
                core.log.error("failed to normalize: ", err)
                return core.response.exit(400)
            end

            api_ctx.var.uri = new_uri
            set_servlet_upstream_uri(api_ctx, uri)
        end
    end

    -- forward the path the route was matched on; binary allows decoded
    -- control chars, proxy_pass escapes them
    if not (local_conf.apisix and local_conf.apisix.normalize_uri_like_servlet)
       and uri_normalized_by_nginx(api_ctx.var.request_uri, uri) then
        ngx.req.set_uri(uri, false, true)
    end

    -- To prevent being hacked by untrusted request_uri, here we
    -- record the normalized but not rewritten uri as request_uri,
    -- the original request_uri can be accessed via var.real_request_uri
    api_ctx.var.real_request_uri = api_ctx.var.request_uri
    api_ctx.var.request_uri = api_ctx.var.uri .. api_ctx.var.is_args .. (api_ctx.var.args or "")

    -- var.request is read-only; copy to a writable variable so data-mask can redact query params
    api_ctx.var.request_line = api_ctx.var.request

    handle_trusted_x_forwarded_headers(api_ctx)

    -- When match_uri_encoded_slash is on, match the route against a uri that
    -- keeps the encoded slash (%2F) so it is treated as part of a path
    -- parameter. This is a router-match-only value: it is swapped in just for
    -- dispatch and restored right after, so the rewrite/access phases, plugins
    -- and the upstream keep seeing the normalized ctx.var.uri. Only the matched
    -- route and its captured params (uri_param_*) retain the encoded slash.
    local match_uri = encoded_slash_match_uri(api_ctx.var.real_request_uri,
                                              api_ctx.var.uri)

    local match_span = tracer.start(ngx_ctx, "http_router_match", tracer.kind.internal)
    if match_uri then
        local normalized_uri = api_ctx.var.uri
        api_ctx.var.uri = match_uri
        router.router_http.match(api_ctx)
        -- restore so downstream phases never observe the encoded-slash uri
        api_ctx.var.uri = normalized_uri
        -- kept for path based authz plugins to check this form too
        api_ctx.encoded_slash_uri = match_uri
    else
        router.router_http.match(api_ctx)
    end

    local route = api_ctx.matched_route
    if not route then
        match_span:set_status(tracer.status.ERROR, "no matched route")
        match_span:finish(ngx.ctx)
        -- run global rule when there is no matching route
        local global_rules, conf_version = apisix_global_rules.global_rules()
        plugin.run_global_rules(api_ctx, global_rules, conf_version, "rewrite")
        plugin.run_global_rules(api_ctx, global_rules, conf_version, "access")

        core.log.info("not find any matched route")
        return core.response.exit(404,
                    {error_msg = "404 Route Not Found"})
    end
    match_span:finish(ngx_ctx)

    core.log.info("matched route: ", api_ctx.matched_route.value.id)

    local enable_websocket = route.value.enable_websocket

    if route.value.plugin_config_id then
        local conf = plugin_config.get(route.value.plugin_config_id)
        if not conf then
            core.log.error("failed to fetch plugin config by ",
                            "id: ", route.value.plugin_config_id)
            return core.response.exit(503)
        end

        route = plugin_config.merge(route, conf)
    end

    if route.value.service_id then
        local service = service_fetch(route.value.service_id)
        if not service then
            core.log.error("failed to fetch service configuration by ",
                           "id: ", route.value.service_id)
            return core.response.exit(404)
        end

        route = plugin.merge_service_route(service, route)
        api_ctx.matched_route = route
        api_ctx.conf_type = "route&service"
        api_ctx.conf_version = route.modifiedIndex .. "&" .. service.modifiedIndex
        api_ctx.conf_id = route.value.id .. "&" .. service.value.id
        api_ctx.service_id = service.value.id
        api_ctx.service_name = service.value.name

        if enable_websocket == nil then
            enable_websocket = service.value.enable_websocket
        end

    else
        api_ctx.conf_type = "route"
        api_ctx.conf_version = route.modifiedIndex
        api_ctx.conf_id = route.value.id
    end
    api_ctx.route_id = route.value.id
    api_ctx.route_name = route.value.name

    -- Split global rule execution: run rewrite first so route/service plugins
    -- can set overrides (e.g., client-control FFI) before global rule access
    -- phase runs (e.g., logger body collection).
    local global_rules, conf_version = apisix_global_rules.global_rules()
    plugin.run_global_rules(api_ctx, global_rules, conf_version, "rewrite")

    if route.value.script then
        script.load(route, api_ctx)
        plugin.run_global_rules(api_ctx, global_rules, conf_version, "access")
        script.run("access", api_ctx)

    else
        local plugins = plugin.filter(api_ctx, route)
        api_ctx.plugins = plugins
        plugin.run_plugin("rewrite", plugins, api_ctx)
        if api_ctx.consumer then
            local changed
            local group_conf

            if api_ctx.consumer.group_id then
                group_conf = consumer_group.get(api_ctx.consumer.group_id)
                if not group_conf then
                    core.log.error("failed to fetch consumer group config by ",
                        "id: ", api_ctx.consumer.group_id)
                    return core.response.exit(503)
                end
            end

            local route_plugins = route.value.plugins
            route, changed = plugin.merge_consumer_route(
                route,
                api_ctx.consumer,
                group_conf,
                api_ctx
            )

            core.log.info("find consumer ", api_ctx.consumer.username,
                          ", config changed: ", changed)

            if changed then
                api_ctx.matched_route = route
                core.table.clear(api_ctx.plugins)
                api_ctx.plugins = plugin.filter(api_ctx, route, api_ctx.plugins)
                api_ctx.plugins_before_consumer_merge = route_plugins
                plugin.run_plugin("rewrite_in_consumer", api_ctx.plugins, api_ctx)
                api_ctx.plugins_before_consumer_merge = nil
            end
        end
        plugin.run_global_rules(api_ctx, global_rules, conf_version, "access")
        plugin.run_plugin("access", plugins, api_ctx)
    end
    span:finish(ngx_ctx)

    if api_ctx.servlet_upstream_uri then
        -- read nginx's value: a plugin may have set it through ngx.var,
        -- which leaves the cached ctx.var value outdated
        local upstream_uri = ngx_var.upstream_uri
        if (not api_ctx.servlet_upstream_uri_overridden and
            upstream_uri == api_ctx.servlet_upstream_uri_initial) or
           not upstream_uri or upstream_uri == "" then
            api_ctx.var.upstream_uri = api_ctx.servlet_upstream_uri
                                       .. (api_ctx.var.is_args or "")
                                       .. (api_ctx.var.args or "")
        elseif upstream_uri ~= api_ctx.var.upstream_uri then
            -- refresh the cached value for later readers, such as data-mask
            api_ctx.var.upstream_uri = upstream_uri
        end
    end

    _M.handle_upstream(api_ctx, route, enable_websocket)
end


function _M.dubbo_access_phase()
    ngx.ctx = fetch_ctx()
end


function _M.disable_proxy_buffering_access_phase()
    ngx.ctx = fetch_ctx()
end


local function restore_proxy_request_options(api_ctx)
    if api_ctx.enable_mirror == true and has_mod then
        apisix_ngx_client.enable_mirror()
    end

    if api_ctx.client_max_body_size then
        local ok, err = apisix_ngx_client.set_client_max_body_size(
            api_ctx.client_max_body_size)
        if not ok then
            core.log.error("failed to set client max body size: ", err)
            core.response.exit(503)
        end
    end
end


function _M.grpc_access_phase()
    ngx.ctx = fetch_ctx()

    local api_ctx = ngx.ctx.api_ctx
    if not api_ctx then
        return
    end

    local code, err = apisix_upstream.set_grpcs_upstream_param(api_ctx)
    if code then
        core.log.error("failed to set grpcs upstream param: ", err)
        core.response.exit(code)
    end

    restore_proxy_request_options(api_ctx)
end


function _M.https_upstream_http2_access_phase()
    ngx.ctx = fetch_ctx()

    local api_ctx = ngx.ctx.api_ctx
    local code, err = apisix_upstream.set_http_upstream_tls(api_ctx, api_ctx.upstream_conf)
    if code then
        core.log.error("failed to set HTTP/2 upstream TLS parameters: ", err)
        return core.response.exit(code)
    end

    restore_proxy_request_options(api_ctx)
end


-- call ws_x_frame hook
function _M.websocket_content_phase()
    ngx.ctx = fetch_ctx()
    local api_ctx = ngx.ctx.api_ctx
    local up_conf = api_ctx.upstream_conf
    local up_scheme = api_ctx.upstream_scheme
    -- a Route's own `timeout` overrides upstream.timeout, same as
    -- set_balancer_opts() does for the plain proxy_pass path
    local route = api_ctx.matched_route
    local up_timeout = (route and route.value and route.value.timeout) or up_conf.timeout
    local connect_timeout_ms = up_timeout and up_timeout.connect and up_timeout.connect * 1000
    local recv_timeout_ms = up_timeout and up_timeout.read and up_timeout.read * 1000
    -- upstream.timeout.send is silently ignored for ws/wss

    local ws_headers = build_ws_forward_headers(api_ctx)
    local ws_protocols = core.request.header(api_ctx, "Sec-WebSocket-Protocol")
    local ws_origin = core.request.header(api_ctx, "Origin")

    -- resolve upstream.tls once, same as https/grpcs in apisix/upstream.lua
    local ssl_verify, client_cert, client_priv_key
    if up_scheme == "wss" and up_conf.tls then
        ssl_verify = up_conf.tls.verify

        if up_conf.tls.client_cert or up_conf.tls.client_cert_id then
            local cert_pem, key_pem
            if up_conf.tls.client_cert_id then
                cert_pem = api_ctx.upstream_ssl and api_ctx.upstream_ssl.cert
                key_pem = api_ctx.upstream_ssl and api_ctx.upstream_ssl.key
            else
                cert_pem = up_conf.tls.client_cert
                key_pem = up_conf.tls.client_key
            end

            local cert_err, key_err
            client_cert, cert_err = apisix_ssl.fetch_cert(api_ctx.var.upstream_host, cert_pem)
            if not client_cert then
                ngx.log(ngx.ERR, "failed to fetch websocket upstream client cert: ", cert_err)
                return core.response.exit(503)
            end

            client_priv_key, key_err = apisix_ssl.fetch_pkey(api_ctx.var.upstream_host, key_pem)
            if not client_priv_key then
                ngx.log(ngx.ERR, "failed to fetch websocket upstream client key: ", key_err)
                return core.response.exit(503)
            end
        end
    end

    -- max_recv_len/max_send_len default to 65535 on each side unless the
    -- websocket-proxy plugin's ws_handshake set larger limits on ctx. Each
    -- side's receive limit is its own configured value; its send limit is
    -- the *other* side's configured value, since what a role sends out is
    -- always a message it just relayed in from its counterpart (a message
    -- the real client sent needs the upstream side's send limit raised to
    -- match the client side's receive limit, and vice versa). A nil field
    -- keeps that direction's library default instead of silently raising it.
    local client_new_opts, upstream_new_opts
    local client_max_len = api_ctx.websocket_proxy_client_max_payload_len
    local upstream_max_len = api_ctx.websocket_proxy_upstream_max_payload_len
    if client_max_len or upstream_max_len then
        client_new_opts = {max_recv_len = client_max_len, max_send_len = upstream_max_len}
        upstream_new_opts = {max_recv_len = upstream_max_len, max_send_len = client_max_len}
    end

    local proxy_opts = {
        aggregate_fragments = true,
        recv_timeout = recv_timeout_ms,
        client_new_opts = client_new_opts,
        upstream_new_opts = upstream_new_opts,
        on_frame = function(proxy, role, typ, payload, last, code)
            --   proxy: [table]       the proxy instance
            --    role: [string]      "client" or "upstream"
            --     typ: [string]      "text", "binary", "ping", "pong", "close"
            -- payload: [string|nil]  payload if any
            --    last: [boolean]     fin flag; true when aggregate_fragments is on
            --    code: [number|nil]  code for "close" frames

            local role_handler, err = core.websocket.get_role(role)
            if not role_handler then
                ngx.log(ngx.ERR, "invalid websocket role: ", err)
                return
            end

            role_handler.stash_frame({
                proxy = proxy,
                type = typ,
                payload = payload,
                last = last,
                code = code,
            })

            if role == "client" then
                common_phase("ws_client_frame")
            else
                common_phase("ws_upstream_frame")
            end

            local new_frame = role_handler.get_frame()
            return new_frame.payload, new_frame.code
        end
    }

    -- A client that got a non-101 answer is marked fatal and its socket
    -- closed (see resty.websocket.client), so it cannot serve a retry against
    -- another node: every connection attempt gets a fresh proxy.
    local function new_proxy()
        local ok, proxy, err = pcall(ws_proxy.new, proxy_opts)
        if not ok then
            return nil, proxy
        end

        return proxy, err
    end

    -- the 101 response goes to the downstream client only in connect_client(),
    -- after an upstream connection has succeeded, so it's safe to retry against
    -- another node here without having committed to the client yet.
    local retries = up_conf.retries
    if not retries or retries < 0 then
        retries = #up_conf.nodes - 1
    end

    local retry_deadline
    if retries > 0 and up_conf.retry_timeout and up_conf.retry_timeout > 0 then
        retry_deadline = ngx_now() + up_conf.retry_timeout
    end

    -- upstream_uri is only ever set by plugins like proxy-rewrite that
    -- explicitly rewrite the forwarded path; the normal proxy_pass paths get
    -- the client's original request URI for free from nginx's own passthrough
    -- behavior, but we build the request line ourselves here, so we have to
    -- fall back to the client's URI (plus query string) the same way
    -- proxy-mirror.lua does.
    local request_uri = api_ctx.var.upstream_uri
    if not request_uri or request_uri == "" then
        -- $uri is decoded, encode it again for the request line
        request_uri = core.utils.uri_safe_encode(api_ctx.var.uri)
                      .. (api_ctx.var.is_args or "") .. (api_ctx.var.args or "")
    end

    local proxy, ok, connect_err
    local server = api_ctx.picked_server
    for attempt = 0, retries do
        if attempt > 0 and retry_deadline and retry_deadline < ngx_now() then
            ngx.log(ngx.ERR, "websocket proxy retry timeout, retry count: ", attempt,
                   ", deadline: ", retry_deadline, " now: ", ngx_now())
            return core.response.exit(502)
        end

        local err
        proxy, err = new_proxy()
        if not proxy then
            ngx.log(ngx.ERR, "failed to create proxy: ", err)
            return core.response.exit(500)
        end

        if connect_timeout_ms then
            proxy.client:set_timeout(connect_timeout_ms)
        end

        -- what proxy_pass would send as Host and use as SNI: honors a host
        -- set by plugins such as proxy-rewrite, and follows a retried node
        -- for pass_host = node
        set_upstream_host(api_ctx, server)
        local host = api_ctx.var.upstream_host
        if not host or host == "" then
            host = api_ctx.var.http_host
        end

        -- the request URI is left out of anything logged: its query string
        -- may carry credentials
        local node_addr = str_format("%s://%s:%d", up_scheme, server.host, server.port)
        ok, connect_err = proxy:connect_upstream(node_addr .. request_uri, {
            host = host,
            server_name = host_without_port(host),
            headers = ws_headers,
            protocols = ws_protocols,
            origin = ws_origin,
            ssl_verify = ssl_verify,
            client_cert = client_cert,
            client_priv_key = client_priv_key,
        })
        if ok then
            break
        end

        ngx.log(ngx.ERR, "failed to connect to websocket upstream ", node_addr,
               ": ", connect_err)

        -- no balancer_by_lua* here, so report the outcome ourselves; a parsed
        -- HTTP status (just not 101) is a passive HTTP status report, not tcp_failure
        local prev_failure
        local resp_status_code = proxy.client.resp_status_code
        if resp_status_code then
            prev_failure = {state = "ok", code = tonumber(resp_status_code)}
        elseif connect_err and str_find(connect_err, "timeout", 1, true) then
            prev_failure = {state = "failed", code = 504}
        else
            prev_failure = {state = "failed", code = 599}
        end

        if attempt >= retries then
            -- last attempt: report it, pick_server() won't be called again
            load_balancer.report_failure(api_ctx, prev_failure)
            break
        end

        local next_server, pick_err = load_balancer.pick_server(api_ctx.matched_route,
                                                                 api_ctx, prev_failure)
        if not next_server then
            ngx.log(ngx.ERR, "failed to pick next websocket upstream server: ", pick_err)
            break
        end

        server = next_server
        api_ctx.picked_server = server
    end

    if not ok then
        return core.response.exit(502)
    end

    -- The server side of the proxy answers the client's Sec-WebSocket-Protocol
    -- offer by echoing it back as it stands, which would announce a subprotocol
    -- the upstream never selected. Leave it exactly what the upstream picked,
    -- or nothing, before completing the client handshake.
    local resp_headers = proxy.client:get_resp_headers()
    local selected = resp_headers and resp_headers.sec_websocket_protocol
    if type(selected) == "table" then
        selected = selected[1]
    end
    core.request.set_header(api_ctx, "Sec-WebSocket-Protocol", selected)

    local done, err = proxy:connect_client()
    if not done then
        ngx.log(ngx.ERR, "failed to complete the client websocket handshake: ", err)
        return core.response.exit(400)
    end

    -- there is no header filter phase on this path to do this on the 101
    api_ctx.var.request_type = "websocket"

    done, err = proxy:execute()
    if not done then
        ngx.log(ngx.ERR, "failed proxying: ", err)
        return core.response.exit(502)
    end
end


function _M.websocket_log_phase()
    common_phase("ws_close")
    _M.http_log_phase()
end


local function set_resp_upstream_status(up_status)
    local_conf = core.config.local_conf()

    if local_conf.apisix and local_conf.apisix.show_upstream_status_in_response_header then
        core.response.set_header("X-APISIX-Upstream-Status", up_status)
    elseif #up_status == 3 then
        if tonumber(up_status) >= 500 and tonumber(up_status) <= 599 then
            core.response.set_header("X-APISIX-Upstream-Status", up_status)
        end
    elseif #up_status > 3 then
        -- the up_status can be "502, 502" or "502, 502 : "
        local last_status
        if str_byte(up_status, -1) == str_byte(" ") then
            last_status = str_sub(up_status, -6, -3)
        else
            last_status = str_sub(up_status, -3)
        end

        if tonumber(last_status) >= 500 and tonumber(last_status) <= 599 then
            core.response.set_header("X-APISIX-Upstream-Status", up_status)
        end
    end
end


function _M.http_header_filter_phase()
    local ngx_ctx = ngx.ctx
    local span = tracer.start(ngx_ctx, "apisix.phase.header_filter", tracer.kind.server)
    core.response.set_header("Server", ver_header)

    local up_status = get_var("upstream_status")
    if up_status then
        set_resp_upstream_status(up_status)
    end

    local api_ctx = ngx_ctx.api_ctx
    if ngx.status == 101 then
        api_ctx.var.request_type = "websocket"
    end

    common_phase("header_filter")

    if not api_ctx then
        return
    end

    if debug.enable_debug() then
        -- report the plugin phase functions in the execution order: the ones
        -- executed so far were traced at execution time, while the
        -- post-header ones of the matched plugins have not run yet and are
        -- inferred, so they may not fully match the real execution
        plugin.trace_expected_plugins_for_debug(api_ctx)

        local debug_plugins = api_ctx.debug_plugins
        if debug_plugins then
            core.response.set_header("Apisix-Plugins",
                                     core.table.concat(debug_plugins, ", "))
        else
            core.response.set_header("Apisix-Plugins", "no plugin")
        end
    end
    span:finish(ngx_ctx)

    tracer.start(ngx_ctx, "apisix.phase.body_filter", tracer.kind.server)
end


function _M.http_body_filter_phase()
    common_phase("body_filter")
    common_phase("delayed_body_filter")
end


local function healthcheck_passive(api_ctx)
    local checker = api_ctx.up_checker
    if not checker then
        return
    end

    local up_conf = api_ctx.upstream_conf
    local passive = up_conf.checks and up_conf.checks.passive
    if not passive then
        return
    end

    core.log.info("enabled healthcheck passive")
    local host = up_conf.checks and up_conf.checks.active
                 and up_conf.checks.active.host
    local port = up_conf.checks and up_conf.checks.active
                 and up_conf.checks.active.port or api_ctx.balancer_port

    local resp_status = ngx.status

    if not is_http then
        -- 200 is the only success status code for TCP
        if resp_status ~= 200 then
            checker:report_tcp_failure(api_ctx.balancer_ip, port, host, nil, "passive")
        end
        return
    end

    local http_statuses = passive and passive.healthy and
                          passive.healthy.http_statuses
    core.log.info("passive.healthy.http_statuses: ",
                  core.json.delay_encode(http_statuses))
    if http_statuses then
        for i, status in ipairs(http_statuses) do
            if resp_status == status then
                checker:report_http_status(api_ctx.balancer_ip,
                                           port,
                                           host,
                                           resp_status)
            end
        end
    end

    http_statuses = passive and passive.unhealthy and
                    passive.unhealthy.http_statuses
    core.log.info("passive.unhealthy.http_statuses: ",
                  core.json.delay_encode(http_statuses))
    if not http_statuses then
        return
    end

    for i, status in ipairs(http_statuses) do
        if resp_status == status then
            checker:report_http_status(api_ctx.balancer_ip,
                                       port,
                                       host,
                                       resp_status)
        end
    end
end


function _M.status()
    core.response.exit(200, core.json.encode({ status = "ok" }))
end


local function discovery_ready_check()
    local discovery_type = local_conf.discovery
    if not discovery_type then
        return true
    end
    for discovery_name, _ in pairs(discovery_type) do
        local dis_module = discovery[discovery_name]
        if dis_module.check_discovery_ready then
            local ready, message = dis_module.check_discovery_ready()
            if not ready then
                return false, message
            end
        end
    end
    return true
end

local function config_ready_check()
    local role = core.table.try_read_attr(local_conf, "deployment", "role")
    local provider = core.table.try_read_attr(local_conf, "deployment",
                                              "role_" .. role, "config_provider")
    if provider ~= "yaml" and provider ~= "etcd" then
        return false, "unknown config provider: " .. tostring(provider)
    end

    local status_shdict = ngx.shared["status-report"]
    if not status_shdict then
        core.log.error("failed to get ngx.shared dict status-report")
        return false, "failed to get ngx.shared dict status-report"
    end
    local ids = status_shdict:get_keys()

    local worker_count = ngx.worker.count()
    if #ids ~= worker_count then
        local error = "worker count: " .. worker_count .. " but status report count: " .. #ids
        core.log.error(error)
        return false, error
    end
    for _, id in ipairs(ids) do
        local ready = status_shdict:get(id)
        if not ready then
            local error = "worker id: " .. id .. " has not received configuration"
            core.log.error(error)
            return false, error
        end
    end

    return true
end

function _M.status_ready()
    local ready, message = config_ready_check()
    if not ready then
        core.response.exit(503, core.json.encode({
            status = "error",
            error = message
        }))
        return
    end

    ready, message = discovery_ready_check()
    if not ready then
        core.response.exit(503, core.json.encode({
            status = "error",
            error = message
        }))
        return
    end

    core.response.exit(200, core.json.encode({ status = "ok" }))
    return
end


function _M.http_log_phase()
    local api_ctx = ngx.ctx.api_ctx
    if not api_ctx then
        return
    end
    tracer.finish_all(api_ctx.ngx_ctx)

    if not api_ctx.var.apisix_upstream_response_time or
    api_ctx.var.apisix_upstream_response_time == "" then
        api_ctx.var.apisix_upstream_response_time = ngx.var.upstream_response_time
    end
    local api_ctx = common_phase("log")
    if not api_ctx then
        return
    end

    healthcheck_passive(api_ctx)

    if api_ctx.server_picker and api_ctx.server_picker.after_balance then
        api_ctx.server_picker.after_balance(api_ctx, false)
    end

    core.ctx.release_vars(api_ctx)
    if api_ctx.plugins then
        core.tablepool.release("plugins", api_ctx.plugins)
    end

    if api_ctx.global_plugins then
        core.tablepool.release("global_plugins", api_ctx.global_plugins)
    end

    if api_ctx.curr_req_matched then
        core.tablepool.release("matched_route_record", api_ctx.curr_req_matched)
    end

    tracer.release(api_ctx.ngx_ctx)
    api_ctx.ngx_ctx = nil

    core.tablepool.release("api_ctx", api_ctx)
end


function _M.http_balancer_phase()
    local api_ctx = ngx.ctx.api_ctx
    if not api_ctx then
        core.log.error("invalid api_ctx")
        return core.response.exit(500)
    end

    load_balancer.run(api_ctx.matched_route, api_ctx, common_phase)
end


local function cors_admin()
    local_conf = core.config.local_conf()
    if not core.table.try_read_attr(local_conf, "deployment", "admin", "enable_admin_cors") then
        return
    end

    local method = get_method()
    if method == "OPTIONS" then
        core.response.set_header("Access-Control-Allow-Origin", "*",
            "Access-Control-Allow-Methods",
            "POST, GET, PUT, OPTIONS, DELETE, PATCH",
            "Access-Control-Max-Age", "3600",
            "Access-Control-Allow-Headers", "*",
            "Access-Control-Allow-Credentials", "true",
            "Content-Length", "0",
            "Content-Type", "text/plain")
        ngx_exit(200)
    end

    core.response.set_header("Access-Control-Allow-Origin", "*",
                            "Access-Control-Allow-Credentials", "true",
                            "Access-Control-Expose-Headers", "*",
                            "Access-Control-Max-Age", "3600")
end

local function add_content_type()
    core.response.set_header("Content-Type", "application/json")
end

do
    local router

function _M.http_admin()
    if not router then
        router = admin_init.get()
    end

    core.response.set_header("Server", ver_header)
    -- add cors rsp header
    cors_admin()

    -- add content type to rsp header
    add_content_type()

    -- core.log.info("uri: ", get_var("uri"), " method: ", get_method())
    local ok = router:dispatch(get_var("uri"), {method = get_method()})
    if not ok then
        ngx_exit(404)
    end
end

end -- do


function _M.http_control()
    local ok = control_api_router.match(get_var("uri"))
    if not ok then
        ngx_exit(404)
    end
end


function _M.stream_init(args)
    core.log.info("enter stream_init")

    core.resolver.init_resolver(args)
    core.env.init()

    if core.config.init then
        local ok, err = core.config.init()
        if not ok then
            core.log.error("failed to load the configuration: ", err)
        end
    end

    -- best effort, init_worker retries and reports a failure
    session_ticket_state.init()

    xrpc.init()
end


function _M.stream_init_worker()
    core.log.info("enter stream_init_worker")
    local seed, err = core.utils.get_seed_from_urandom()
    if not seed then
        core.log.warn('failed to get seed from urandom: ', err)
        seed = ngx_now() * 1000 + ngx.worker.pid()
    end
    math.randomseed(seed)
    -- for testing only
    core.log.info("random stream test in [1, 10000]: ", math.random(1, 10000))

    -- The stream subsystem runs in its own Lua VM, so the env snapshot built in
    -- http_init_worker is not visible here. Rebuild it before any consumer (e.g.
    -- kubernetes discovery's read_env) runs, otherwise core.env.get falls back to
    -- the buggy os.getenv shim. See #13055.
    core.env.init()

    core.lrucache.init_worker()

    -- admin.init.init_worker() registers an events callback, so events must
    -- already be initialized here
    require("apisix.events").init_worker()

    -- the background timers of the plugins, e.g. the reconciliation of
    -- ssl-session-ticket
    require("apisix.timers").init_worker()

    session_ticket_state.init_worker()

    -- must run before core.config.init_worker() and router.stream_init_worker():
    -- it patches the resource schemas (e.g. allowing modifiedIndex) that
    -- those two synchronously validate data against as part of their own
    -- worker startup, same as in http_init_worker
    require("apisix.admin.init").init_worker()

    if core.config.init_worker then
        local ok, err = core.config.init_worker()
        if not ok then
            core.log.error("failed to init worker process of ", core.config.type,
                           " config center, err: ", err)
        end
    end

    plugin.init_worker()
    session_ticket_consumer.init_worker()
    xrpc.init_worker()
    apisix_secret.init_worker()
    router.stream_init_worker()
    require("apisix.http.service").init_worker()
    apisix_upstream.init_worker()

    if discovery and discovery.init_worker then
        discovery.init_worker()
    end

    load_balancer = require("apisix.balancer")

    local_conf = core.config.local_conf()
end


-- Preread phase of a mixed TLS listen: pick which internal server gets the
-- connection. Plugins and the log phase run there, not here.
function _M.stream_tls_route_phase(terminate_upstream, passthrough_upstream)
    local ngx_ctx = ngx.ctx
    local api_ctx = core.tablepool.fetch("api_ctx", 0, 32)
    ngx_ctx.api_ctx = api_ctx
    -- nothing was terminated here, so the SNI can only come from the ClientHello
    api_ctx.tls_passthrough = true

    core.ctx.set_vars_meta(api_ctx)

    local ok, err = router.router_stream.match(api_ctx)
    if not ok then
        core.log.error(err)
    end

    -- an unmatched connection goes to the terminating server, which reports the miss
    local matched_route = api_ctx.matched_route
    local target = terminate_upstream
    if matched_route and matched_route.value.tls_passthrough then
        target = passthrough_upstream
    end
    ngx_var.stream_tls_target = target

    core.log.info("stream tls route: sni: ", api_ctx.var.ssl_preread_server_name,
                  ", target: ", target)

    core.ctx.release_vars(api_ctx)
    core.tablepool.release("api_ctx", api_ctx)
    ngx_ctx.api_ctx = nil
end


-- `tls_passthrough` is set by the template on listens running `ssl_preread on`:
-- no local handshake, so no client certificate to verify and the SNI is prereaded.
function _M.stream_preread_phase(tls_passthrough, behind_mixed_hop)
    local ngx_ctx = ngx.ctx
    local api_ctx = core.tablepool.fetch("api_ctx", 0, 32)
    ngx_ctx.api_ctx = api_ctx
    api_ctx.tls_passthrough = tls_passthrough

    if not tls_passthrough and not verify_tls_client(api_ctx) then
        return ngx_exit(1)
    end

    core.ctx.set_vars_meta(api_ctx)

    -- On the internal servers of a mixed listen the connection arrives over a unix
    -- socket, so $server_addr/$server_port describe that socket rather than the port
    -- the client reached. The real one is in the PROXY protocol header, and routes
    -- match on it.
    if behind_mixed_hop then
        local addr = ngx_var.proxy_protocol_server_addr
        if addr and addr ~= "" then
            api_ctx.var.server_addr = addr
        end
        local port = ngx_var.proxy_protocol_server_port
        if port and port ~= "" then
            api_ctx.var.server_port = port
        end
    end

    local ok, err = router.router_stream.match(api_ctx)
    if not ok then
        core.log.error(err)
        return ngx_exit(1)
    end

    local matched_route = api_ctx.matched_route
    if not matched_route then
        return ngx_exit(1)
    end

    core.log.info("matched route: ", matched_route.value.id)

    local up_id = matched_route.value.upstream_id
    if up_id then
        local upstream = apisix_upstream.get_by_id(up_id)
        if not upstream then
            if is_http then
                return core.response.exit(502)
            end

            return ngx_exit(1)
        end

        api_ctx.matched_upstream = upstream

    elseif matched_route.value.service_id then
        local service = service_fetch(matched_route.value.service_id)
        if not service then
            core.log.error("failed to fetch service configuration by ",
                    "id: ", matched_route.value.service_id)
            return core.response.exit(404)
        end

        matched_route = plugin.merge_service_stream_route(service, matched_route)
        api_ctx.matched_route = matched_route
        api_ctx.conf_type = "stream_route&service"
        api_ctx.conf_version = matched_route.modifiedIndex .. "&" .. service.modifiedIndex
        api_ctx.conf_id = matched_route.value.id .. "&" .. service.value.id
        api_ctx.service_id = service.value.id
        api_ctx.service_name = service.value.name
        api_ctx.matched_upstream = matched_route.value.upstream
        if matched_route.value.upstream_id and not matched_route.value.upstream then
            local upstream = apisix_upstream.get_by_id(matched_route.value.upstream_id)
            if not upstream then
                if is_http then
                    return core.response.exit(502)
                end

                return ngx_exit(1)
            end

            api_ctx.matched_upstream = upstream
        end
    else
        if matched_route.has_domain then
            local err
            matched_route, err = parse_domain_in_route(matched_route)
            if err then
                core.log.error("failed to get resolved route: ", err)
                return ngx_exit(1)
            end

            api_ctx.matched_route = matched_route
        end

        local route_val = matched_route.value
        api_ctx.matched_upstream = route_val.upstream
    end

    local plugins = core.tablepool.fetch("plugins", 32, 0)
    api_ctx.plugins = plugin.stream_filter(matched_route, plugins)
    -- core.log.info("valid plugins: ", core.json.delay_encode(plugins, true))

    if not api_ctx.conf_type then
        api_ctx.conf_type = "stream/route"
        api_ctx.conf_version = matched_route.modifiedIndex
        api_ctx.conf_id = matched_route.value.id
    end
    api_ctx.route_id = matched_route.value.id
    api_ctx.route_name = matched_route.value.name

    plugin.run_plugin("preread", plugins, api_ctx)

    if api_ctx.upstream_id then
        local new_upstream = apisix_upstream.get_by_id(api_ctx.upstream_id)
        if not new_upstream then
            return ngx_exit(1)
        end
        api_ctx.matched_upstream = new_upstream
    end

    if matched_route.value.protocol then
        xrpc.run_protocol(matched_route.value.protocol, api_ctx)
        return
    end

    local ok = resolve_upstream_client_cert(api_ctx)
    if not ok then
        return ngx_exit(1)
    end

    local code, err = set_upstream(matched_route, api_ctx)
    if code then
        core.log.error("failed to set upstream: ", err)
        return ngx_exit(1)
    end

    local server, err = load_balancer.pick_server(matched_route, api_ctx)
    if not server then
        core.log.error("failed to pick server: ", err)
        return ngx_exit(1)
    end

    api_ctx.picked_server = server

    -- run the before_proxy method in preread phase first to avoid always reinit request
    common_phase("before_proxy")
end


function _M.stream_balancer_phase()
    core.log.info("enter stream_balancer_phase")
    local api_ctx = ngx.ctx.api_ctx
    if not api_ctx then
        core.log.error("invalid api_ctx")
        return ngx_exit(1)
    end

    load_balancer.run(api_ctx.matched_route, api_ctx, common_phase)
end


function _M.stream_log_phase()
    core.log.info("enter stream_log_phase")

    local api_ctx = plugin.run_plugin("log")
    if not api_ctx then
        return
    end

    healthcheck_passive(api_ctx)

    if api_ctx.server_picker and api_ctx.server_picker.after_balance then
        api_ctx.server_picker.after_balance(api_ctx, false)
    end

    core.ctx.release_vars(api_ctx)
    if api_ctx.plugins then
        core.tablepool.release("plugins", api_ctx.plugins)
    end

    core.tablepool.release("api_ctx", api_ctx)
end


return _M
