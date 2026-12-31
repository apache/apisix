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

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!defined $block->request) {
        $block->set_value("request", "GET /t");
    }
});

add_block_preprocessor(sub {
    my ($block) = @_;

    my $extra_init_worker_by_lua = <<_EOC_;
        local b64 = require("ngx.base64")
        local json = require("cjson.safe")
        local mac = require("resty.openssl.mac")

        function _G.read_file(path)
            local f = assert(io.open(path))
            local data = f:read("*a")
            f:close()
            return data
        end

        function _G.claims()
            return {
                iss = "https://example.com/issuer",
                sub = "jack",
                key = "user-key",
                exp = ngx.time() + 3600,
                iat = ngx.time(),
            }
        end

        function _G.rs256_token()
            return require("resty.jwt"):sign(read_file("t/certs/private.pem"), {
                header = { typ = "JWT", alg = "RS256" },
                payload = claims(),
            })
        end

        -- resty.jwt refuses to sign with key material, so MAC the token by hand
        function _G.hs256_token(secret)
            local input = b64.encode_base64url(json.encode({ typ = "JWT", alg = "HS256" }))
                          .. "." .. b64.encode_base64url(json.encode(claims()))
            local sig = assert(mac.new(secret, "HMAC", nil, "sha256")):final(input)
            return input .. "." .. b64.encode_base64url(sig)
        end

        -- each block restarts nginx, and the harness waits for etcd only after the
        -- TLS handshake, so wait until this worker has the certificate
        function _G.wait_for_ssl(id)
            local get_ssl = require("apisix.ssl.router.radixtree_sni").get_by_id
            local deadline = ngx.now() + 5
            while not get_ssl(id) do
                assert(ngx.now() < deadline, "SSL object not synced from etcd: " .. id)
                ngx.sleep(0.01)
            end
        end

        function _G.status_of(uri, token)
            local httpc = require("resty.http").new()
            local res, err = httpc:request_uri(uri, {
                headers = { Host = "test.com", Authorization = "Bearer " .. token },
                ssl_server_name = "test.com",
                ssl_verify = false,
                keepalive = false,
            })
            return res and res.status or err
        end
_EOC_

    $block->set_value("extra_init_worker_by_lua", $extra_init_worker_by_lua);
});

run_tests();

__DATA__

=== TEST 1: set up an SSL object, and a route verifying tokens with a public key
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local json = require("toolkit.json")

            local code, body = t('/apisix/admin/ssls/1', ngx.HTTP_PUT, json.encode({
                cert = read_file("t/certs/apisix.crt"),
                key = read_file("t/certs/apisix.key"),
                sni = "test.com",
            }))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, json.encode({
                uri = "/hello",
                plugins = {
                    ["openid-connect"] = {
                        client_id = "apisix",
                        client_secret = "secret",
                        -- never fetched: valid_issuers is configured explicitly
                        discovery = "http://127.0.0.1:1980/discovery-unavailable",
                        bearer_only = true,
                        public_key = read_file("t/certs/public.pem"),
                        claim_validator = {
                            issuer = { valid_issuers = {"https://example.com/issuer"} },
                        },
                    },
                },
                upstream = {
                    type = "roundrobin",
                    nodes = { ["127.0.0.1:1980"] = 1 },
                },
            }))
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 2: a bad RS256 signature over HTTPS leaves no stale OpenSSL error on the connection
--- config
    location /t {
        content_by_lua_block {
            wait_for_ssl("1")
            local uri = "https://127.0.0.1:1994/hello"
            local token = rs256_token()
            local bad = token:match("^(.+)%.[^.]+$") .. "."
                        .. require("ngx.base64").encode_base64url("bad signature")

            ngx.say("valid: ", status_of(uri, token))
            ngx.say("bad signature: ", status_of(uri, bad))
        }
    }
--- response_body
valid: 200
bad signature: 401
--- error_log
jwt signature verification failed
--- no_error_log
ignoring stale global SSL error



=== TEST 3: an HS256 token MACed with the configured public key is rejected
--- config
    location /t {
        content_by_lua_block {
            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/hello"
            ngx.say(status_of(uri, hs256_token(read_file("t/certs/public.pem"))))
        }
    }
--- response_body
401
--- error_log
jwt signature verification failed



=== TEST 4: only the canonical compact serialization of a valid token is accepted
--- config
    location /t {
        content_by_lua_block {
            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/hello"
            local token = rs256_token()
            local header, payload, sig = token:match("^([^.]+)%.([^.]+)%.([^.]+)$")

            for _, case in ipairs({
                { "canonical", token },
                { "leading dot", "." .. token },
                { "doubled dot", header .. ".." .. payload .. "." .. sig },
                { "wrong padding", token .. "=" },
                { "non-alphabet character", token .. "!" },
            }) do
                ngx.say(case[1], ": ", status_of(uri, case[2]))
            end
        }
    }
--- response_body
canonical: 200
leading dot: 401
doubled dot: 401
wrong padding: 401
non-alphabet character: 401
--- error_log
invalid jwt



=== TEST 5: set up a jwt-auth route with an RS256 consumer
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local json = require("toolkit.json")

            local code, body = t('/apisix/admin/consumers', ngx.HTTP_PUT, json.encode({
                username = "jack",
                plugins = {
                    ["jwt-auth"] = {
                        key = "user-key",
                        algorithm = "RS256",
                        public_key = read_file("t/certs/public.pem"),
                    },
                },
            }))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, json.encode({
                uri = "/hello",
                plugins = { ["jwt-auth"] = {_meta = {disable = false}} },
                upstream = {
                    type = "roundrobin",
                    nodes = { ["127.0.0.1:1980"] = 1 },
                },
            }))
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 6: jwt-auth rejects a bad signature, a token MACed with the public key and non-canonical tokens
--- config
    location /t {
        content_by_lua_block {
            wait_for_ssl("1")
            local uri = "https://127.0.0.1:1994/hello"
            local token = rs256_token()
            local input, sig = token:match("^(.+)%.([^.]+)$")
            local header, payload = input:match("^([^.]+)%.([^.]+)$")

            for _, case in ipairs({
                { "canonical", token },
                { "bad signature", input .. "."
                                   .. require("ngx.base64").encode_base64url("bad signature") },
                { "HS256 with the public key", hs256_token(read_file("t/certs/public.pem")) },
                { "leading dot", "." .. token },
                { "trailing dot", token .. "." },
                { "doubled dot", header .. ".." .. payload .. "." .. sig },
                { "wrong padding", token .. "=" },
                { "non-alphabet character", token .. "!" },
            }) do
                ngx.say(case[1], ": ", status_of(uri, case[2]))
            end
        }
    }
--- response_body
canonical: 200
bad signature: 401
HS256 with the public key: 401
leading dot: 401
trailing dot: 401
doubled dot: 401
wrong padding: 401
non-alphabet character: 401
--- error_log
JWT token invalid
--- no_error_log
ignoring stale global SSL error



=== TEST 7: set up a route authenticating to the introspection endpoint with client_secret_jwt
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local json = require("toolkit.json")

            for id, client_secret in ipairs({"secret", read_file("t/certs/public.pem"), ""}) do
                local code, body = t('/apisix/admin/routes/' .. id, ngx.HTTP_PUT, json.encode({
                    uri = "/hello",
                    vars = {{"arg_id", "==", tostring(id)}},
                    plugins = {
                        ["openid-connect"] = {
                            client_id = "apisix",
                            client_secret = client_secret,
                            discovery = "http://127.0.0.1:16969/.well-known/openid-configuration",
                            introspection_endpoint = "http://127.0.0.1:16969/introspect",
                            introspection_endpoint_auth_method = "client_secret_jwt",
                            bearer_only = true,
                        },
                    },
                    upstream = {
                        type = "roundrobin",
                        nodes = { ["127.0.0.1:1980"] = 1 },
                    },
                }))
                if code >= 300 then
                    ngx.status = code
                    ngx.say(body)
                    return
                end
            end
            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 8: a client_secret that is key material or empty never signs a client assertion
--- http_config
    server {
        listen 16969;
        server_name localhost;

        location /introspect {
            content_by_lua_block {
                ngx.req.read_body()
                local args = ngx.req.get_post_args()
                ngx.log(ngx.WARN, "client assertion received: ", args.client_assertion ~= nil)
                ngx.header.content_type = "application/json"
                ngx.print('{"active":true}')
            }
        }
    }
--- config
    location /t {
        content_by_lua_block {
            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/hello?id="
            for id, name in ipairs({"plain secret", "PEM key", "empty"}) do
                ngx.say(name, ": ", status_of(uri .. id, "opaque-token"))
            end
        }
    }
--- response_body
plain secret: 200
PEM key: 500
empty: 500
--- grep_error_log eval
qr/client assertion received: \w+/
--- grep_error_log_out
client assertion received: true
--- error_log
lua entry thread aborted



=== TEST 9: the Google OAuth helper reports why a private key cannot sign
--- config
    location /t {
        content_by_lua_block {
            local json = require("toolkit.json")
            local auth = require("apisix.plugins.ai-transport.auth")

            for _, private_key in ipairs({"not a key", read_file("t/certs/apisix_ecc.key")}) do
                local token, err = auth.fetch_gcp_access_token("test", {
                    service_account_json = json.encode({
                        client_email = "test@example.com",
                        private_key = private_key,
                        -- never reached: signing fails first
                        token_uri = "http://127.0.0.1:1/token",
                    }),
                })
                ngx.say(token, " ", err)
            end
        }
    }
--- response_body
nil failed to get google oauth token
nil failed to get google oauth token
--- error_log eval
[
qr/failed to refresh google oauth access token, failed to sign jwt: signer error: (?!expecting)/,
qr/failed to refresh google oauth access token, failed to sign jwt: signer error: expecting an rsa key/,
]
