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
local ffi = require("ffi")
local ipmatcher = require("resty.ipmatcher")
local x509 = require("resty.openssl.x509")
local C = ffi.C

ffi.cdef[[
int X509_check_host(X509 *x, const char *chk, size_t chklen,
                    unsigned int flags, char **peername);
int X509_check_ip_asc(X509 *x, const char *address, unsigned int flags);
]]

local _M = {}


-- Match a certificate against a server name the way nginx ngx_ssl_check_host
-- does for the cosocket sslhandshake: an IPv4 literal or a bracketed IPv6
-- literal only against the IP address SANs, any other name against the DNS
-- SANs (or the CN without them).
function _M.check_host(cert, server_name)
    local ip
    local ipv6 = server_name:match("^%[(.+)%]$")
    if ipv6 then
        ip = ipmatcher.parse_ipv6(ipv6) and ipv6
    else
        ip = ipmatcher.parse_ipv4(server_name) and server_name
    end

    local ok
    if ip then
        ok = C.X509_check_ip_asc(cert.ctx, ip, 0)
    else
        ok = C.X509_check_host(cert.ctx, server_name, #server_name, 0, nil)
    end

    if ok ~= 1 then
        return false, "certificate host mismatch"
    end

    return true
end


-- LuaSec only verifies the certificate chain.
function _M.verify_peer_host(sec_sock, server_name)
    local peer = sec_sock:getpeercertificate()
    if not peer then
        return false, "no peer certificate"
    end

    local cert, err = x509.new(peer:pem(), "PEM")
    if not cert then
        return false, err
    end

    return _M.check_host(cert, server_name)
end


return _M
