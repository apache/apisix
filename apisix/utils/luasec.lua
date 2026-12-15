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
local x509 = require("resty.openssl.x509")
local C = ffi.C

ffi.cdef[[
int X509_check_host(X509 *x, const char *chk, size_t chklen,
                    unsigned int flags, char **peername);
]]

local _M = {}


-- LuaSec only verifies the certificate chain. Match the peer certificate
-- against the server name the same way the cosocket sslhandshake does
-- (nginx ngx_ssl_check_host: X509_check_host with no flags).
function _M.verify_peer_host(sec_sock, server_name)
    local peer = sec_sock:getpeercertificate()
    if not peer then
        return false, "no peer certificate"
    end

    local cert, err = x509.new(peer:pem(), "PEM")
    if not cert then
        return false, err
    end

    if C.X509_check_host(cert.ctx, server_name, #server_name, 0, nil) ~= 1 then
        return false, "certificate host mismatch"
    end

    return true
end


return _M
