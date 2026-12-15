#
# Licensed to the Apache Software Foundation (ASF) under one or more
# contributor license agreements.  See the NOTICE file distributed with
# this work for additional information regarding copyright ownership.
# The ASF licenses this file to You under the Apache License, Version 2.0
# (the "License"); you may not use this file except in compliance with
# the License.  You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
use t::APISIX 'no_plan';

repeat_each(1);
no_long_string();
no_root_location();

run_tests;

__DATA__

=== TEST 1: check_host matches the certificate like the cosocket sslhandshake
--- http_config
    server {
        listen 127.0.0.1:6443 ssl;
        listen [::1]:6443 ssl;
        ssl_certificate ../../certs/mtls_server_ip_san.crt;
        ssl_certificate_key ../../certs/mtls_server_ip_san.key;
        return 200;
    }

    server {
        listen 127.0.0.1:6444 ssl;
        ssl_certificate ../../certs/mtls_server_ip_cn.crt;
        ssl_certificate_key ../../certs/mtls_server_ip_cn.key;
        return 200;
    }

    server {
        listen 127.0.0.1:6445 ssl;
        ssl_certificate ../../certs/mtls_server.crt;
        ssl_certificate_key ../../certs/mtls_server.key;
        return 200;
    }
--- custom_trusted_cert: ../../certs/mtls_ca.crt
--- config
    location /t {
        content_by_lua_block {
            local luasec = require("apisix.utils.luasec")
            local x509 = require("resty.openssl.x509")

            local cases = {
                {6443, "mtls_server_ip_san.crt", "127.0.0.1"},
                {6443, "mtls_server_ip_san.crt", "[::1]"},
                {6443, "mtls_server_ip_san.crt", "::1"},
                {6444, "mtls_server_ip_cn.crt", "127.0.0.1"},
                {6445, "mtls_server.crt", "admin.apisix.dev"},
                {6445, "mtls_server.crt", "127.0.0.1"},
            }

            for _, case in ipairs(cases) do
                local port, file, name = case[1], case[2], case[3]

                local sock = ngx.socket.tcp()
                local addr = name:find(":", 1, true) and "[::1]" or "127.0.0.1"
                assert(sock:connect(addr, port))
                local sess, err = sock:sslhandshake(nil, name, true)
                sock:close()

                local f = assert(io.open("t/certs/" .. file))
                local cert = assert(x509.new(f:read("*a"), "PEM"))
                f:close()
                local ok, check_err = luasec.check_host(cert, name)

                ngx.say(file, " ", name, ": cosocket ", sess and "ok" or err,
                        ", check_host ", ok and "ok" or check_err)
            end
        }
    }
--- request
GET /t
--- response_body
mtls_server_ip_san.crt 127.0.0.1: cosocket ok, check_host ok
mtls_server_ip_san.crt [::1]: cosocket ok, check_host ok
mtls_server_ip_san.crt ::1: cosocket certificate host mismatch, check_host certificate host mismatch
mtls_server_ip_cn.crt 127.0.0.1: cosocket certificate host mismatch, check_host certificate host mismatch
mtls_server.crt admin.apisix.dev: cosocket ok, check_host ok
mtls_server.crt 127.0.0.1: cosocket certificate host mismatch, check_host certificate host mismatch
