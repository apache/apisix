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
local ver = require("apisix.core.version")
local etcd = require("apisix.cli.etcd")
local util = require("apisix.cli.util")
local file = require("apisix.cli.file")
local schema = require("apisix.cli.schema")
local ngx_tpl = require("apisix.cli.ngx_tpl")
local cli_ip = require("apisix.cli.ip")
local profile = require("apisix.core.profile")
local template = require("resty.template")
local argparse = require("argparse")
local pl_path = require("pl.path")
local lfs = require("lfs")
local signal = require("posix.signal")
local errno = require("posix.errno")

local stderr = io.stderr
local ipairs = ipairs
local pairs = pairs
local print = print
local type = type
local tostring = tostring
local tonumber = tonumber
local select = select
local io_open = io.open
local execute = os.execute
local os_rename = os.rename
local os_remove = os.remove
local table_insert = table.insert
local table_remove = table.remove
local getenv = os.getenv
local max = math.max
local floor = math.floor
local str_find = string.find
local str_byte = string.byte
local str_sub = string.sub
local str_format = string.format


local _M = {}


-- Validate a port number or port range string.
-- Accepts: integer, "port", "start-end", "addr:port", "addr:start-end",
--          "[ipv6]:port", "[ipv6]:start-end"
-- Returns true on success, or nil + error message.
local function validate_port_or_range(port_entry)
    local entry_type = type(port_entry)
    if entry_type ~= "string" and entry_type ~= "number" then
        return nil, "invalid port value type: " .. entry_type
    end

    -- For number type, require integer in valid port range
    if entry_type == "number" then
        if floor(port_entry) ~= port_entry then
            return nil, "port must be an integer, got: " .. tostring(port_entry)
        end
        if port_entry < 1 or port_entry > 65535 then
            return nil, "port out of range (1-65535): " .. tostring(port_entry)
        end
        return true
    end

    local addr_str = port_entry

    -- Extract the port part (after last colon for addr:port, or the whole string)
    local port_part
    if str_find(addr_str, "[", 1, true) then
        -- IPv6: [::1]:port or [::1]:start-end
        local bracket_end = str_find(addr_str, "]", 1, true)
        if bracket_end and str_sub(addr_str, bracket_end + 1, bracket_end + 1) == ":" then
            port_part = str_sub(addr_str, bracket_end + 2)
        else
            return true  -- let nginx validate complex IPv6 formats
        end
    elseif str_find(addr_str, ":", 1, true) then
        -- IPv4 addr:port or addr:start-end
        local colon_pos = str_find(addr_str, ":", 1, true)
        port_part = str_sub(addr_str, colon_pos + 1)
    else
        port_part = addr_str
    end

    -- Check if port_part is a range (start-end), only when both sides are digits
    local start_str, end_str = port_part:match("^(%d+)%-(%d+)$")
    if start_str then
        local start_port = tonumber(start_str)
        local end_port = tonumber(end_str)
        if start_port < 1 or start_port > 65535 then
            return nil, "port out of range (1-65535): " .. start_str
        end
        if end_port < 1 or end_port > 65535 then
            return nil, "port out of range (1-65535): " .. end_str
        end
        if start_port > end_port then
            return nil, "invalid port range (start > end): " .. addr_str
        end
    else
        if port_part == "" then
            return nil, "missing port: " .. addr_str
        end

        if port_part:match("^%d+$") then
            local port = tonumber(port_part)
            if port < 1 or port > 65535 then
                return nil, "port out of range (1-65535): " .. port_part
            end
        elseif port_part:match("^%d") then
            -- Starts with digit but not a pure integer or valid range — reject
            -- (catches "80.5", "1e3", etc.)
            return nil, "invalid port format: " .. addr_str
        end
        -- Non-digit-starting port_part (e.g., unix socket) - let nginx validate
    end

    return true
end


-- Split a stream_proxy.tcp `addr` into its address and port range. Returns nil for
-- the forms validate_port_or_range leaves to nginx.
local function parse_listen_addr(addr)
    if type(addr) == "number" then
        return "", addr, addr
    end

    local ip, port_part
    if str_find(addr, "[", 1, true) then
        local bracket_end = str_find(addr, "]", 1, true)
        if not (bracket_end and str_sub(addr, bracket_end + 1, bracket_end + 1) == ":") then
            return nil
        end
        ip = str_sub(addr, 1, bracket_end)
        port_part = str_sub(addr, bracket_end + 2)
    else
        local colon_pos = str_find(addr, ":", 1, true)
        if colon_pos then
            ip = str_sub(addr, 1, colon_pos - 1)
            port_part = str_sub(addr, colon_pos + 1)
        else
            ip = ""
            port_part = addr
        end
    end

    if ip == "0.0.0.0" then
        ip = ""
    end

    local start_str, end_str = port_part:match("^(%d+)%-(%d+)$")
    if start_str then
        return ip, tonumber(start_str), tonumber(end_str)
    end

    local port = tonumber(port_part)
    if not port then
        return nil
    end

    return ip, port, port
end


-- Whether a snippet of nginx_config sets the native session ticket keys, which
-- conflict with the takeover of the keys: the business listeners of that
-- subsystem then keep the native session tickets of NGINX.
local function sets_ticket_key(...)
    for i = 1, select("#", ...) do
        local snippet = select(i, ...)
        if type(snippet) == "string" then
            for line in snippet:gmatch("[^\n]+") do
                line = line:gsub("#.*", "")
                if line:find("%f[%w_]ssl_session_ticket_key%f[^%w_]") then
                    return true
                end
            end
        end
    end

    return false
end


local function help()
    print([[
Usage: apisix [action] <argument>

help:       print the apisix cli help message
init:       initialize the local nginx.conf
init_etcd:  initialize the data of etcd
start:      start the apisix server
stop:       stop the apisix server
quit:       stop the apisix server gracefully
restart:    restart the apisix server
reload:     reload the apisix server
test:       test the generated nginx.conf
version:    print the version of apisix
]])
end


local function version_greater_equal(cur_ver_s, need_ver_s)
    local cur_vers = util.split(cur_ver_s, [[.]])
    local need_vers = util.split(need_ver_s, [[.]])
    local len = max(#cur_vers, #need_vers)

    for i = 1, len do
        local cur_ver = tonumber(cur_vers[i]) or 0
        local need_ver = tonumber(need_vers[i]) or 0
        if cur_ver > need_ver then
            return true
        end

        if cur_ver < need_ver then
            return false
        end
    end

    return true
end


local function get_openresty_version()
    local str = "nginx version: openresty/"
    local ret = util.execute_cmd("openresty -v 2>&1")
    local pos = str_find(ret, str, 1, true)
    if pos then
        return str_sub(ret, pos + #str)
    end

    str = "nginx version: nginx/"
    pos = str_find(ret, str, 1, true)
    if pos then
        return str_sub(ret, pos + #str)
    end
end


local function local_dns_resolver(file_path)
    local file, err = io_open(file_path, "rb")
    if not file then
        return false, "failed to open file: " .. file_path .. ", error info:" .. err
    end

    local dns_addrs = {}
    for line in file:lines() do
        local addr, n = line:gsub("^nameserver%s+([^%s]+)%s*$", "%1")
        if n == 1 then
            table_insert(dns_addrs, addr)
        end
    end

    file:close()
    return dns_addrs
end
-- exported for test
_M.local_dns_resolver = local_dns_resolver


local function version()
    print(ver['VERSION'])
end


local function get_lua_path(conf)
    -- we use "" as the placeholder to enforce the type to be string
    if conf and conf ~= "" then
        if #conf < 2 then
            -- the shortest valid path is ';;'
            util.die("invalid extra_lua_path/extra_lua_cpath: \"", conf, "\"\n")
        end

        local path = conf
        if path:byte(-1) ~= str_byte(';') then
            path = path .. ';'
        end
        return path
    end

    return ""
end


-- the name of an entry of deployment.admin.admin_key, for messages
local function admin_key_name(admin, index)
    if type(admin.name) == "string" and admin.name ~= "" then
        return admin.name
    end
    return "#" .. index
end


local function init(env)
    if env.is_root_path then
        print('Warning! Running apisix under /root is only suitable for '
              .. 'development environments and it is dangerous to do so. '
              .. 'It is recommended to run APISIX in a directory '
              .. 'other than /root.')
    end

    local min_ulimit = 1024
    if env.ulimit ~= "unlimited" and env.ulimit <= min_ulimit then
        print(str_format("Warning! Current maximum number of open file "
                .. "descriptors [%d] is not greater than %d, please increase user limits by "
                .. "execute \'ulimit -n <new user limits>\' , otherwise the performance"
                .. " is low.", env.ulimit, min_ulimit))
    end

    -- read_yaml_conf
    local yaml_conf, err = file.read_yaml_conf(env.apisix_home)
    if not yaml_conf then
        util.die("failed to read local yaml config of apisix: ", err, "\n")
    end

    local ok, err = schema.validate(yaml_conf)
    if not ok then
        util.die(err, "\n")
    end

    -- validate standalone mode config
    local standalone_env = getenv("APISIX_STAND_ALONE")
    if standalone_env == "true" then
        local role = yaml_conf.deployment.role
        local config_provider

        if role == "data_plane" then
            config_provider = yaml_conf.deployment.role_data_plane.config_provider
        elseif role == "traditional" then
            config_provider = yaml_conf.deployment.role_traditional and
                yaml_conf.deployment.role_traditional.config_provider
        end

        if config_provider ~= "yaml" and config_provider ~= "json" then
            util.die("APISIX_STAND_ALONE is set to 'true' but config_provider is '"
                .. tostring(config_provider) .. "'\n"
                .. "For standalone mode, config_provider must be 'yaml' or 'json'\n"
                .. "Current role: " .. tostring(role) .. "\n"
                .. "See: https://apisix.apache.org/docs/apisix/deployment-modes/\n")
        end
    end

    -- check the Admin API token
    local checked_admin_key = false
    local allow_admin = yaml_conf.deployment.admin and
        yaml_conf.deployment.admin.allow_admin
    if yaml_conf.apisix.enable_admin and allow_admin
       and #allow_admin == 1 and allow_admin[1] == "127.0.0.0/24" then
        checked_admin_key = true
    end
    -- check if admin_key is required; deployment.admin is guarded above and below
    -- because `admin:` written as YAML null makes merge_conf drop it
    if yaml_conf.deployment.admin
       and yaml_conf.deployment.admin.admin_key_required == false then
        checked_admin_key = true
        print("Warning! Admin key is bypassed! "
                .. "If you are deploying APISIX in a production environment, "
                .. "please enable `admin_key_required` and set a secure admin key!")
    end

    -- report empty keys of the viewer role, which never match a request
    local admin_conf = yaml_conf.deployment.admin
    if yaml_conf.apisix.enable_admin and admin_conf
       and admin_conf.admin_key_required ~= false
       and type(admin_conf.admin_key) == "table" then
        for i, admin in ipairs(admin_conf.admin_key) do
            -- only the key of the admin role is generated, and an empty key
            -- never matches a request
            if admin.role ~= "admin" and (admin.key == nil or admin.key == ""
                                          or type(admin.key) == "table") then
                stderr:write("WARNING: Admin API key ", admin_key_name(admin, i),
                             " is empty, so it does not match any request.\n")
            end
        end
    end

    if yaml_conf.apisix.enable_admin and not checked_admin_key then
        local help = [[

%s
Please modify "admin_key" in conf/config.yaml .

]]
        local admin_key = yaml_conf.deployment.admin
        if admin_key then
            admin_key = admin_key.admin_key
        end

        if type(admin_key) ~= "table" or #admin_key == 0
        then
            util.die(help:format("ERROR: missing valid Admin API token."))
        end

        -- the schema has checked entries when the key check is enabled
        for _, admin in ipairs(admin_key) do
            if type(admin.key) == "table" then
                admin.key = ""
            else
                admin.key = tostring(admin.key)
            end

            if admin.key == "" and admin.role == "admin" then
                stderr:write(
                    help:format([[WARNING: using empty Admin API.
                    This will trigger APISIX to automatically generate a random Admin API token.]]),
                    "\n"
                )
            end
        end
    end

    if yaml_conf.deployment.admin then
        local admin_api_mtls = yaml_conf.deployment.admin.admin_api_mtls
        local https_admin = yaml_conf.deployment.admin.https_admin
        if https_admin and not (admin_api_mtls and
            admin_api_mtls.admin_ssl_cert and
            admin_api_mtls.admin_ssl_cert ~= "" and
            admin_api_mtls.admin_ssl_cert_key and
            admin_api_mtls.admin_ssl_cert_key ~= "")
        then
            util.die("missing ssl cert for https admin")
        end
    end

    local or_ver = get_openresty_version()
    if or_ver == nil then
        util.die("can not find openresty\n")
    end

    local need_ver = "1.21.4"
    if not version_greater_equal(or_ver, need_ver) then
        util.die("openresty version must >=", need_ver, " current ", or_ver, "\n")
    end

    local or_info = env.openresty_info
    if not or_info:find("http_stub_status_module", 1, true) then
        util.die("'http_stub_status_module' module is missing in ",
                 "your openresty, please check it out.\n")
    end

    --- http is enabled by default
    local enable_http = true
    --- stream is disabled by default
    local enable_stream = false
    if yaml_conf.apisix.proxy_mode then
        --- check for "http"
        if yaml_conf.apisix.proxy_mode == "http" then
            enable_http = true
            enable_stream = false
        --- check for "stream"
        elseif yaml_conf.apisix.proxy_mode == "stream" then
            enable_stream = true
            enable_http = false
        --- check for "http&stream"
        elseif yaml_conf.apisix.proxy_mode == "http&stream" then
            enable_stream = true
            enable_http = true
        end
    end

    local enabled_discoveries = {}
    for name in pairs(yaml_conf.discovery or {}) do
        enabled_discoveries[name] = true
    end

    local enabled_plugins = {}
    for i, name in ipairs(yaml_conf.plugins or {}) do
        enabled_plugins[name] = true
    end

    local enabled_stream_plugins = {}
    for i, name in ipairs(yaml_conf.stream_plugins or {}) do
        enabled_stream_plugins[name] = true
    end

    if enabled_plugins["proxy-cache"] and not yaml_conf.apisix.proxy_cache then
        util.die("missing apisix.proxy_cache for plugin proxy-cache\n")
    end

    if enabled_plugins["batch-requests"] then
        local pass_real_client_ip = false
        local real_ip_from = yaml_conf.nginx_config.http.real_ip_from
        -- the real_ip_from is enabled by default, we just need to make sure it's
        -- not disabled by the users
        if real_ip_from then
            for _, ip in ipairs(real_ip_from) do
                local _ip = cli_ip:new(ip)
                if _ip then
                    if _ip:is_loopback() or _ip:is_unspecified() then
                        pass_real_client_ip = true
                    end
                end
            end
        end

        if not pass_real_client_ip then
            util.die("missing loopback or unspecified in the nginx_config.http.real_ip_from" ..
                     " for plugin batch-requests\n")
        end
    end

    local ports_to_check = {}

    local function validate_and_get_listen_addr(port_name, default_ip, configured_ip,
                                                default_port, configured_port)
        local ip = configured_ip or default_ip
        local port = tonumber(configured_port) or default_port
        if ports_to_check[port] ~= nil then
            util.die(port_name .. " ", port, " conflicts with ", ports_to_check[port], "\n")
        end
        ports_to_check[port] = port_name
        return ip .. ":" .. port
    end

    -- listen in admin use a separate port, support specific IP, compatible with the original style
    local admin_server_addr
    if yaml_conf.apisix.enable_admin then
        local ip = yaml_conf.deployment.admin.admin_listen.ip
        local port = yaml_conf.deployment.admin.admin_listen.port
        admin_server_addr = validate_and_get_listen_addr("admin port", "0.0.0.0", ip,
                                                          9180, port)
    end

    local status_server_addr
    if yaml_conf.apisix.status then
        status_server_addr = validate_and_get_listen_addr("status port", "127.0.0.1",
                             yaml_conf.apisix.status.ip, 7085,
                             yaml_conf.apisix.status.port)
    end

    local control_server_addr
    if yaml_conf.apisix.enable_control then
        if not yaml_conf.apisix.control then
            control_server_addr = validate_and_get_listen_addr("control port", "127.0.0.1", nil,
                                          9090, nil)
        else
            control_server_addr = validate_and_get_listen_addr("control port", "127.0.0.1",
                                          yaml_conf.apisix.control.ip,
                                          9090, yaml_conf.apisix.control.port)
        end
    end

    local prometheus_server_addr
    if yaml_conf.plugin_attr.prometheus then
        local prometheus = yaml_conf.plugin_attr.prometheus
        if prometheus.enable_export_server then
            prometheus_server_addr = validate_and_get_listen_addr("prometheus port", "127.0.0.1",
                                             prometheus.export_addr.ip,
                                             9091, prometheus.export_addr.port)
        end
    end

    if enabled_stream_plugins["prometheus"] and not prometheus_server_addr then
        util.die("L4 prometheus metric should be exposed via export server\n")
    end

    local ip_port_to_check = {}

    local function listen_table_insert(listen_table, scheme, ip, port,
                                enable_http3, enable_ipv6)
        if type(ip) ~= "string" then
            util.die(scheme, " listen ip format error, must be string", "\n")
        end

        if type(port) ~= "number" then
            util.die(scheme, " listen port format error, must be number", "\n")
        end

        if ports_to_check[port] ~= nil then
            util.die(scheme, " listen port ", port, " conflicts with ",
                ports_to_check[port], "\n")
        end

        local addr = ip .. ":" .. port

        if ip_port_to_check[addr] == nil then
            table_insert(listen_table,
                    {
                        ip = ip,
                        port = port,
                        enable_http3 = enable_http3
                    })
            ip_port_to_check[addr] = scheme
        end

        if enable_ipv6 then
            ip = "[::]"
            addr = ip .. ":" .. port

            if ip_port_to_check[addr] == nil then
                table_insert(listen_table,
                        {
                            ip = ip,
                            port = port,
                            enable_http3 = enable_http3
                        })
                ip_port_to_check[addr] = scheme
            end
        end
    end

    local node_listen = {}
    -- listen in http, support multiple ports and specific IP, compatible with the original style
    if type(yaml_conf.apisix.node_listen) == "number" then
        listen_table_insert(node_listen, "http", "0.0.0.0", yaml_conf.apisix.node_listen,
                false, yaml_conf.apisix.enable_ipv6)
    elseif type(yaml_conf.apisix.node_listen) == "table" then
        for _, value in ipairs(yaml_conf.apisix.node_listen) do
            if type(value) == "number" then
                listen_table_insert(node_listen, "http", "0.0.0.0", value,
                        false, yaml_conf.apisix.enable_ipv6)
            elseif type(value) == "table" then
                local ip = value.ip
                local port = value.port
                local enable_ipv6 = false
                local enable_http2 = value.enable_http2

                if ip == nil then
                    ip = "0.0.0.0"
                    if yaml_conf.apisix.enable_ipv6 then
                        enable_ipv6 = true
                    end
                end

                if port == nil then
                    port = 9080
                end

                if enable_http2 ~= nil then
                    util.die("ERROR: port level enable_http2 in node_listen is deprecated"
                            .. "from 3.9 version, and you should use enable_http2 in "
                            .. "apisix level.", "\n")
                end

                listen_table_insert(node_listen, "http", ip, port,
                        false, enable_ipv6)
            end
        end
    end
    yaml_conf.apisix.node_listen = node_listen

    local enable_http3_in_server_context = false
    local ssl_listen = {}
    -- listen in https, support multiple ports, support specific IP
    for _, value in ipairs(yaml_conf.apisix.ssl.listen) do
        local ip = value.ip
        local port = value.port
        local enable_ipv6 = false
        local enable_http2 = value.enable_http2
        local enable_http3 = value.enable_http3

        if ip == nil then
            ip = "0.0.0.0"
            if yaml_conf.apisix.enable_ipv6 then
                enable_ipv6 = true
            end
        end

        if port == nil then
            port = 9443
        end

        if enable_http2 ~= nil then
            util.die("ERROR: port level enable_http2 in ssl.listen is deprecated"
                      .. "from 3.9 version, and you should use enable_http2 in "
                      .. "apisix level.", "\n")
        end

        if enable_http3 == nil then
            enable_http3 = false
        end
        if enable_http3 == true then
            enable_http3_in_server_context = true
        end

        listen_table_insert(ssl_listen, "https", ip, port,
                enable_http3, enable_ipv6)
    end

    yaml_conf.apisix.ssl.listen = ssl_listen
    yaml_conf.apisix.enable_http3_in_server_context = enable_http3_in_server_context

    -- enable ssl with place holder crt&key
    yaml_conf.apisix.ssl.ssl_cert = "cert/ssl_PLACE_HOLDER.crt"
    yaml_conf.apisix.ssl.ssl_cert_key = "cert/ssl_PLACE_HOLDER.key"

    -- compatible with the original style which only has the addr
    if enable_stream and yaml_conf.apisix.stream_proxy and yaml_conf.apisix.stream_proxy.tcp then
        local tcp = yaml_conf.apisix.stream_proxy.tcp
        local normalized_tcp = {}
        for _, item in ipairs(tcp) do
            if type(item) == "table" then
                local ok, verr = validate_port_or_range(item.addr)
                if not ok then
                    util.die("invalid stream_proxy.tcp entry: ", verr, "\n")
                end
                table_insert(normalized_tcp, item)
            else
                local ok, verr = validate_port_or_range(item)
                if not ok then
                    util.die("invalid stream_proxy.tcp entry: ", verr, "\n")
                end
                table_insert(normalized_tcp, {addr = item})
            end
        end
        yaml_conf.apisix.stream_proxy.tcp = normalized_tcp
    end

    if enable_stream and yaml_conf.apisix.stream_proxy and yaml_conf.apisix.stream_proxy.udp then
        local udp = yaml_conf.apisix.stream_proxy.udp
        for _, item in ipairs(udp) do
            local ok, verr = validate_port_or_range(item)
            if not ok then
                util.die("invalid stream_proxy.udp entry: ", verr, "\n")
            end
        end
    end

    -- Split stream listens into nginx server blocks, one per combination of the
    -- server-level directives a listen needs: `proxy_protocol on` (PROXY protocol to
    -- the upstream) and the TLS mode -- plain (`listen ... [ssl]`), passthrough
    -- (`ssl_preread on`) or mixed (`ssl_preread on` plus the two internal servers the
    -- route picks between). The accept-side `proxy_protocol` and `ssl` are per-listen
    -- and coexist in one block. Per-listen settings fall back to the global
    -- `proxy_protocol` options; UDP always joins the plain block.
    if enable_stream and yaml_conf.apisix.stream_proxy then
        local stream_proxy = yaml_conf.apisix.stream_proxy
        local pp = yaml_conf.apisix.proxy_protocol or {}
        local plain = {
            tcp = {}, udp = stream_proxy.udp or {},
            proxy_protocol_to_upstream = false, tcp_enable_ssl = false,
            tls_passthrough = false, tls_mixed = false,
        }
        local servers = {plain}
        local group_by_key = {["false|plain"] = plain}
        for _, item in ipairs(stream_proxy.tcp or {}) do
            if item.proxy_protocol == nil then
                item.proxy_protocol = pp.enable_tcp_pp
            end
            local up = item.proxy_protocol_to_upstream
            if up == nil then
                up = pp.enable_tcp_pp_to_upstream
            end
            up = up and true or false
            local mode = "plain"
            if item.tls_passthrough then
                mode = item.tls and "mixed" or "passthrough"
            end
            if mode == "mixed" and up then
                -- The mixed block reaches its internal servers over a unix socket,
                -- and nginx builds the upstream PROXY protocol header from that
                -- socket: the destination comes out as `unix:/... 0`, which is not
                -- a valid TCP4/TCP6 address and strict backends reject it. A
                -- dedicated tls or tls_passthrough listen has no internal hop and
                -- writes a correct header.
                util.die("invalid stream_proxy.tcp entry: `", tostring(item.addr),
                         "` can not combine proxy_protocol_to_upstream with a mixed ",
                         "`tls` + `tls_passthrough` listen; use a dedicated listen ",
                         "for either mode\n")
            end

            local key = tostring(up) .. "|" .. mode
            local group = group_by_key[key]
            if not group then
                group = {
                    tcp = {}, udp = {},
                    proxy_protocol_to_upstream = up, tcp_enable_ssl = false,
                    tls_passthrough = mode ~= "plain", tls_mixed = mode == "mixed",
                }
                group_by_key[key] = group
                table_insert(servers, group)
            end
            -- in mixed mode the internal server terminates, so the listen stays plain
            if item.tls and mode == "plain" then
                group.tcp_enable_ssl = true
            end
            table_insert(group.tcp, item)
        end
        if #plain.tcp == 0 and #plain.udp == 0 then
            table_remove(servers, 1)
        end
        -- Two listens needing different server blocks can not share an address: nginx
        -- refuses to start with reuseport on, and silently keeps only the first without.
        local addr_owner = {}
        for idx, group in ipairs(servers) do
            for _, item in ipairs(group.tcp) do
                local ip, first, last = parse_listen_addr(item.addr)
                if ip then
                    for port = first, last do
                        local key = ip .. "|" .. port
                        if addr_owner[key] and addr_owner[key] ~= idx then
                            util.die("invalid stream_proxy.tcp entry: `", tostring(item.addr),
                                     "` collides with an earlier entry on the same address ",
                                     "that needs a different nginx server block; one address ",
                                     "can only have one TLS mode and one ",
                                     "proxy_protocol_to_upstream setting\n")
                        end
                        addr_owner[key] = idx
                    end
                end
            end
        end

        -- Short names on purpose: the kernel caps a unix socket path at ~108 bytes and
        -- it is rooted at the user-chosen apisix home.
        for idx, group in ipairs(servers) do
            if group.tls_mixed then
                group.tls_terminate_sock = env.apisix_home .. "/logs/stls-t" .. idx .. ".sock"
                group.tls_passthrough_sock = env.apisix_home .. "/logs/stls-p" .. idx .. ".sock"
                group.tls_terminate_up = "apisix_stream_tls_terminate_" .. idx
                group.tls_passthrough_up = "apisix_stream_tls_passthrough_" .. idx
                for _, path in ipairs({group.tls_terminate_sock, group.tls_passthrough_sock}) do
                    if #path > 100 then
                        util.die("mixed TLS listens need internal unix sockets under ",
                                 env.apisix_home, "/logs, but `", path, "` is ", #path,
                                 " bytes, over the ~108 byte limit; install APISIX ",
                                 "under a shorter path\n")
                    end
                end
            end
        end
        stream_proxy.servers = servers
    end

    local dubbo_upstream_multiplex_count = 32
    if yaml_conf.plugin_attr and yaml_conf.plugin_attr["dubbo-proxy"] then
        local dubbo_conf = yaml_conf.plugin_attr["dubbo-proxy"]
        if tonumber(dubbo_conf.upstream_multiplex_count) >= 1 then
            dubbo_upstream_multiplex_count = dubbo_conf.upstream_multiplex_count
        end
    end

    if yaml_conf.apisix.dns_resolver_valid then
        if tonumber(yaml_conf.apisix.dns_resolver_valid) == nil then
            util.die("apisix->dns_resolver_valid should be a number")
        end
    end

    local proxy_mirror_timeouts
    if yaml_conf.plugin_attr["proxy-mirror"] then
        proxy_mirror_timeouts = yaml_conf.plugin_attr["proxy-mirror"].timeout
    end

    if yaml_conf.deployment and yaml_conf.deployment.role then
        local role = yaml_conf.deployment.role
        env.deployment_role = role

        if role == "control_plane" and not admin_server_addr then
            local listen = node_listen[1]
            admin_server_addr = str_format("%s:%s", listen.ip, listen.port)
        end
    end

    local zipkin_set_ngx_var
    if enabled_plugins["zipkin"] and yaml_conf.plugin_attr["zipkin"] then
        zipkin_set_ngx_var = yaml_conf.plugin_attr["zipkin"].set_ngx_var
    end

    local http_takeover = env.ssl_session_ticket_takeover
    local stream_takeover = env.ssl_session_ticket_takeover
    local ngx_conf = yaml_conf.nginx_config or {}
    if http_takeover and sets_ticket_key(ngx_conf.http_configuration_snippet,
                                         ngx_conf.http_server_configuration_snippet) then
        http_takeover = false
        stderr:write("WARNING: nginx_config sets ssl_session_ticket_key, the business ",
                     "HTTPS listeners keep the native session tickets and do not use ",
                     "the keys of the ssl-session-ticket plugin\n")
    end
    if stream_takeover and sets_ticket_key(ngx_conf.stream_configuration_snippet) then
        stream_takeover = false
        stderr:write("WARNING: nginx_config sets ssl_session_ticket_key, the Stream TLS ",
                     "listeners keep the native session tickets and do not use the keys ",
                     "of the ssl-session-ticket plugin\n")
    end

    -- Using template.render
    local sys_conf = {
        lua_path = env.pkg_path_org,
        lua_cpath = env.pkg_cpath_org,
        os_name = util.trim(util.execute_cmd("uname")),
        apisix_lua_home = env.apisix_home,
        deployment_role = env.deployment_role,
        use_apisix_base = env.use_apisix_base,
        ssl_session_ticket_takeover = http_takeover,
        stream_ssl_session_ticket_takeover = stream_takeover,
        error_log = {level = "warn"},
        enable_http = enable_http,
        enable_stream = enable_stream,
        enabled_discoveries = enabled_discoveries,
        enabled_plugins = enabled_plugins,
        enabled_stream_plugins = enabled_stream_plugins,
        dubbo_upstream_multiplex_count = dubbo_upstream_multiplex_count,
        status_server_addr = status_server_addr,
        admin_server_addr = admin_server_addr,
        control_server_addr = control_server_addr,
        prometheus_server_addr = prometheus_server_addr,
        proxy_mirror_timeouts = proxy_mirror_timeouts,
        zipkin_set_ngx_var = zipkin_set_ngx_var
    }

    if not yaml_conf.apisix then
        util.die("failed to read `apisix` field from yaml file")
    end

    if not yaml_conf.nginx_config then
        util.die("failed to read `nginx_config` field from yaml file")
    end

    if util.is_32bit_arch() then
        sys_conf["worker_rlimit_core"] = "4G"
    else
        sys_conf["worker_rlimit_core"] = "16G"
    end

    for k,v in pairs(yaml_conf.apisix) do
        sys_conf[k] = v
    end
    for k,v in pairs(yaml_conf.nginx_config) do
        sys_conf[k] = v
    end
    if yaml_conf.deployment.admin then
        for k,v in pairs(yaml_conf.deployment.admin) do
            sys_conf[k] = v
        end
    end

    sys_conf.standalone_with_admin_api = env.deployment_role == "traditional" and
        yaml_conf.apisix.enable_admin and yaml_conf.deployment.config_provider == "yaml"

    sys_conf["wasm"] = yaml_conf.wasm


    local wrn = sys_conf["worker_rlimit_nofile"]
    local wc = sys_conf["event"]["worker_connections"]
    if not wrn or wrn <= wc then
        -- ensure the number of fds is slightly larger than the number of conn
        sys_conf["worker_rlimit_nofile"] = wc + 128
    end

    if sys_conf["enable_dev_mode"] == true then
        sys_conf["worker_processes"] = 1
        sys_conf["enable_reuseport"] = false

    elseif tonumber(sys_conf["worker_processes"]) == nil then
        sys_conf["worker_processes"] = "auto"
    end

    local dns_resolver = sys_conf["dns_resolver"]
    if not dns_resolver or #dns_resolver == 0 then
        local dns_addrs, err = local_dns_resolver("/etc/resolv.conf")
        if not dns_addrs then
            util.die("failed to import local DNS: ", err, "\n")
        end

        if #dns_addrs == 0 then
            util.die("local DNS is empty\n")
        end

        sys_conf["dns_resolver"] = dns_addrs
    end

    for i, r in ipairs(sys_conf["dns_resolver"]) do
        if r:match(":[^:]*:") then
            -- more than one colon, is IPv6
            if r:byte(1) ~= str_byte('[') then
                -- ensure IPv6 address is always wrapped in []
                sys_conf["dns_resolver"][i] = "[" .. r .. "]"
            end
        end

        -- check if the dns_resolver is ipv6 address with zone_id
        -- Nginx does not support this form
        if r:find("%%") then
            stderr:write("unsupported DNS resolver: " .. r ..
                         ", would ignore this item\n")
            table_remove(sys_conf["dns_resolver"], i)
        end
    end

    local env_worker_processes = getenv("APISIX_WORKER_PROCESSES")
    if env_worker_processes then
        sys_conf["worker_processes"] = floor(tonumber(env_worker_processes))
    end

    local exported_vars = file.get_exported_vars()
    if exported_vars then
        if not sys_conf["envs"] then
            sys_conf["envs"]= {}
        end
        for _, cfg_env in ipairs(sys_conf["envs"]) do
            local cfg_name
            local from = str_find(cfg_env, "=", 1, true)
            if from then
                cfg_name = str_sub(cfg_env, 1, from - 1)
            else
                cfg_name = cfg_env
            end

            exported_vars[cfg_name] = false
        end

        for name, value in pairs(exported_vars) do
            if value then
                table_insert(sys_conf["envs"], name)
            end
        end
    end

    -- inject kubernetes discovery shared dict and environment variable
    if enabled_discoveries["kubernetes"] then

        if not sys_conf["discovery_shared_dicts"] then
            sys_conf["discovery_shared_dicts"] = {}
        end

        local kubernetes_conf = yaml_conf.discovery["kubernetes"]

        local inject_environment = function(conf, envs)
            local keys = {
                conf.service.host,
                conf.service.port,
            }

            if conf.client.token then
                table_insert(keys, conf.client.token)
            end

            if conf.client.token_file then
                table_insert(keys, conf.client.token_file)
            end

            for _, key in ipairs(keys) do
                if #key > 3 then
                    local first, second = str_byte(key, 1, 2)
                    if first == str_byte('$') and second == str_byte('{') then
                        local last = str_byte(key, #key)
                        if last == str_byte('}') then
                            envs[str_sub(key, 3, #key - 1)] = ""
                        end
                    end
                end
            end

        end

        local envs = {}
        if #kubernetes_conf == 0 then
            sys_conf["discovery_shared_dicts"]["kubernetes"] = kubernetes_conf.shared_size
            inject_environment(kubernetes_conf, envs)
        else
            for _, item in ipairs(kubernetes_conf) do
                sys_conf["discovery_shared_dicts"]["kubernetes-" .. item.id] = item.shared_size
                inject_environment(item, envs)
            end
        end

        if not sys_conf["envs"] then
            sys_conf["envs"] = {}
        end

        for item in pairs(envs) do
            table_insert(sys_conf["envs"], item)
        end

    end

    -- inject consul discovery shared dict
    if enabled_discoveries["consul"] then
        if not sys_conf["discovery_shared_dicts"] then
            sys_conf["discovery_shared_dicts"] = {}
        end

        local consul_conf = yaml_conf.discovery["consul"]
        sys_conf["discovery_shared_dicts"]["consul"] = consul_conf.shared_size or "64m"
    end

    -- env entries are rendered as double-quoted nginx directive parameters
    -- (`env "{*name*}";` in ngx_tpl.lua), so embedded `\` and `"` must be
    -- escaped; nginx unescapes them when reading the quoted token
    -- entries synthesized after schema validation (kubernetes discovery copies
    -- whatever sits between `${` and `}`) never went through the schema
    -- pattern, so re-check them here rather than emitting a conf that nginx
    -- rejects with an error pointing at a line the user never wrote
    if sys_conf["envs"] then
        for i, cfg_env in ipairs(sys_conf["envs"]) do
            if cfg_env:find("%c") then
                util.die("invalid environment variable entry: ",
                         "control characters are not allowed\n")
            end
            sys_conf["envs"][i] = cfg_env:gsub('[\\"]', '\\%0')
        end
    end

    -- fix up lua path
    sys_conf["extra_lua_path"] = get_lua_path(yaml_conf.apisix.extra_lua_path)
    sys_conf["extra_lua_cpath"] = get_lua_path(yaml_conf.apisix.extra_lua_cpath)

    local conf_render = template.compile(ngx_tpl)
    local ngxconf = conf_render(sys_conf)

    local ok, err = util.write_file(env.apisix_home .. "/conf/nginx.conf",
                                    ngxconf)
    if not ok then
        util.die("failed to update nginx.conf: ", err, "\n")
    end
end


local function init_etcd(env, args)
    etcd.init(env, args)
end


local function cleanup(env)
    if env.apisix_home then
        profile.apisix_home = env.apisix_home
    end

    os_remove(profile:customized_yaml_index())
end


local function sleep(n)
  execute("sleep " .. tonumber(n))
end


local function check_running(env)
    local pid_path = env.apisix_home .. "/logs/nginx.pid"
    local pid = util.read_file(pid_path)
    pid = tonumber(pid)
    if not pid then
        return false, nil
    end
    return true, pid
end


local function start(env, ...)
    cleanup(env)

    -- Because the worker process started by apisix has "nobody" permission,
    -- it cannot access the `/root` directory. Therefore, it is necessary to
    -- prohibit APISIX from running in the /root directory.
    if env.is_root_path then
        util.die("Error: It is forbidden to run APISIX in the /root directory.\n")
    end

    local logs_path = env.apisix_home .. "/logs"
    if not pl_path.exists(logs_path) then
        local _, err = pl_path.mkdir(logs_path)
        if err ~= nil then
            util.die("failed to mkdir ", logs_path, ", error: ", err)
        end
    elseif not pl_path.isdir(logs_path) and not pl_path.islink(logs_path) then
        util.die(logs_path, " is not directory nor symbol link")
    end

    -- check running and wait old apisix stop
    local pid = nil
    for i = 1, 30 do
        local running
        running, pid = check_running(env)
        if not running then
            break
        else
            sleep(0.1)
        end
    end

    if pid then
        if pid <= 0 then
            print("invalid pid")
            return
        end

        local signone = 0

        local ok, err, err_no = signal.kill(pid, signone)
        if ok then
            print("the old APISIX is still running, the new one will not start")
            return
        -- no such process
        elseif err_no ~= errno.ESRCH then
            print(err)
            return
        end

        print("nginx.pid exists but there's no corresponding process with pid ", pid,
              ", the file will be overwritten")
    end

    -- start a new APISIX instance

    local parser = argparse()
    parser:argument("_", "Placeholder")
    parser:option("-c --config", "location of customized config.yaml")
    -- TODO: more logs for APISIX cli could be added using this feature
    parser:flag("-v --verbose", "show init_etcd debug information")
    local args = parser:parse()

    local customized_yaml = args["config"]
    if customized_yaml then
        local customized_yaml_path
        local idx = str_find(customized_yaml, "/")
        if idx and idx == 1 then
            customized_yaml_path = customized_yaml
        else
            local cur_dir, err = lfs.currentdir()
            if err then
                util.die("failed to get current directory")
            end
            customized_yaml_path = cur_dir .. "/" .. customized_yaml
        end

        if not util.file_exists(customized_yaml_path) then
           util.die("customized config file not exists, path: " .. customized_yaml_path)
        end

        local ok, err = util.write_file(profile:customized_yaml_index(), customized_yaml_path)
        if not ok then
            util.die("write customized config index failed, err: " .. err)
        end

        print("Use customized yaml: ", customized_yaml)
    end

    init(env)

    if env.deployment_role ~= "data_plane" then
        init_etcd(env, args)
    end

    -- Don't capture openresty's stdout: a log file configured as /dev/stdout
    -- would be opened on the capture pipe and kept by the daemonized workers,
    -- so the read would never see EOF and would buffer every log line.
    execute(env.openresty_args)
end


local function test(env, backup_ngx_conf)
    -- backup nginx.conf
    local ngx_conf_path = env.apisix_home .. "/conf/nginx.conf"
    local ngx_conf_path_bak = ngx_conf_path .. ".bak"
    local ngx_conf_exist = pl_path.exists(ngx_conf_path)
    if ngx_conf_exist then
        local ok, err = os_rename(ngx_conf_path, ngx_conf_path_bak)
        if not ok then
            util.die("failed to backup nginx.conf, error: ", err)
        end
    end

    -- reinit nginx.conf
    init(env)

    local test_cmd = env.openresty_args .. [[ -t -q ]]
    local test_ret = execute((test_cmd))

    -- restore nginx.conf
    if ngx_conf_exist then
        local ok, err = os_rename(ngx_conf_path_bak, ngx_conf_path)
        if not ok then
            util.die("failed to restore original nginx.conf, error: ", err)
        end
    end

    -- When success,
    -- On linux, os.execute returns 0,
    -- On macos, os.execute returns 3 values: true, exit, 0, and we need the first.
    if (test_ret == 0 or test_ret == true) then
        print("configuration test is successful")
        return
    end

    util.die("configuration test failed")
end


local function quit(env)
    cleanup(env)

    local cmd = env.openresty_args .. [[ -s quit]]
    util.execute_cmd(cmd)
end


local function stop(env)
    cleanup(env)

    local cmd = env.openresty_args .. [[ -s stop]]
    util.execute_cmd(cmd)
end


local function restart(env)
  -- test configuration
  test(env)
  stop(env)
  start(env)
end


local function reload(env)
    -- reinit nginx.conf
    init(env)

    local test_cmd = env.openresty_args .. [[ -t -q ]]
    -- When success,
    -- On linux, os.execute returns 0,
    -- On macos, os.execute returns 3 values: true, exit, 0, and we need the first.
    local test_ret = execute((test_cmd))
    if (test_ret == 0 or test_ret == true) then
        local cmd = env.openresty_args .. [[ -s reload]]
        execute(cmd)
        return
    end

    print("test openresty failed")
end



local action = {
    help = help,
    version = version,
    init = init,
    init_etcd = etcd.init,
    start = start,
    stop = stop,
    quit = quit,
    restart = restart,
    reload = reload,
    test = test,
}


function _M.execute(env, arg)
    local cmd_action = arg[1]
    if not cmd_action then
        return help()
    end

    if not action[cmd_action] then
        stderr:write("invalid argument: ", cmd_action, "\n")
        return help()
    end

    action[cmd_action](env, arg[2])
end


return _M
