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
log_level("info");

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }

    # A mock vault holding a cert and its key at kv/apisix/pair. Unless a version
    # is pinned, every read returns the next version of the pair, so any two
    # reads straddle a rotation.
    my $http_config = $block->http_config // <<_EOC_;
    lua_shared_dict mock_vault 1m;

    server {
        listen 18200;

        # the same path under another prefix, as a second config sees it
        location /v1/kv/other/pair {
            content_by_lua_block {
                ngx.shared.mock_vault:incr("other_reads", 1, 0)
                ngx.say(require("toolkit.json").encode({data = {
                    cert = "other-cert",
                    key = "other-key",
                }}))
            }
        }

        location /v1/kv/apisix/pair {
            content_by_lua_block {
                local dict = ngx.shared.mock_vault
                if dict:get("fail") then
                    return ngx.exit(500)
                end
                local version = dict:get("pinned") or dict:incr("reads", 1, 0)
                local name = version % 2 == 0 and "mtls_client" or "mtls_server"
                local t = require("lib.test_admin")
                ngx.say(require("toolkit.json").encode({data = {
                    cert = t.read_file("t/certs/" .. name .. ".crt"),
                    key = t.read_file("t/certs/" .. name .. ".key"),
                }}))
            }
        }
    }
_EOC_

    $block->set_value("http_config", $http_config);

    if (!defined $block->upstream_server_config) {
        $block->set_value("upstream_server_config", <<_EOC_);
    ssl_client_certificate ../../certs/mtls_ca.crt;
    ssl_verify_client on;

    location /client_dn {
        return 200;
    }
_EOC_
    }
});

run_tests;

__DATA__

=== TEST 1: ssl objects whose cert and key are refs into the same vault entry
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/secrets/vault/pair',
                ngx.HTTP_PUT,
                [[{
                    "uri": "http://127.0.0.1:18200",
                    "prefix": "kv/apisix",
                    "token": "root"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end

            code, body = t('/apisix/admin/ssls/1',
                ngx.HTTP_PUT,
                [[{
                    "cert": "$secret://vault/pair/pair/cert",
                    "key": "$secret://vault/pair/pair/key",
                    "sni": "test.com"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end

            code, body = t('/apisix/admin/ssls/2',
                ngx.HTTP_PUT,
                [[{
                    "type": "client",
                    "cert": "$secret://vault/pair/pair/cert",
                    "key": "$secret://vault/pair/pair/key"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end

            code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/client_dn",
                    "upstream": {
                        "scheme": "https",
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1983": 1
                        },
                        "tls": {
                            "client_cert_id": 2
                        }
                    }
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 2: handshakes keep a matching pair while the secret rotates on every read
--- yaml_config
apisix:
  lru:
    secret:
      ttl: 1
--- config
    listen unix:$TEST_NGINX_HTML_DIR/nginx.sock ssl;

    location /t {
        content_by_lua_block {
            -- wait for the secret config to sync
            ngx.sleep(0.5)

            local failed = 0
            -- past the 10 seconds the reads of the secret manager are cached
            local deadline = ngx.now() + 11.5
            while ngx.now() < deadline do
                local sock = ngx.socket.tcp()
                sock:settimeout(2000)
                local ok, err = sock:connect("unix:$TEST_NGINX_HTML_DIR/nginx.sock")
                if not ok then
                    return ngx.say("failed to connect: ", err)
                end

                if not sock:sslhandshake(nil, "test.com", false) then
                    failed = failed + 1
                end
                sock:close()
                ngx.sleep(0.1)
            end

            ngx.say("failed handshakes: ", failed)
            ngx.say("rotated: ", ngx.shared.mock_vault:get("reads") >= 2)
        }
    }
--- response_body
failed handshakes: 0
rotated: true
--- error_log
successfully refresh stale obj for key
--- timeout: 15



=== TEST 3: a cert fetched after its key was cached alone still gets a matching key
--- config
    listen unix:$TEST_NGINX_HTML_DIR/nginx.sock ssl;

    location /t {
        content_by_lua_block {
            -- wait for the secret config to sync
            ngx.sleep(0.5)

            local dict = ngx.shared.mock_vault
            dict:set("pinned", 0)
            require("apisix.secret").fetch_secrets({key = "$secret://vault/pair/pair/key"}, true)

            -- rotate
            dict:set("pinned", 1)

            local sock = ngx.socket.tcp()
            sock:settimeout(2000)
            local ok, err = sock:connect("unix:$TEST_NGINX_HTML_DIR/nginx.sock")
            if not ok then
                return ngx.say("failed to connect: ", err)
            end

            local sess, err = sock:sslhandshake(nil, "test.com", false)
            if not sess then
                return ngx.say("failed to do SSL handshake: ", err)
            end
            ngx.say("ssl handshake: true")
        }
    }
--- response_body
ssl handshake: true



=== TEST 4: upstream client certs keep a matching pair while the secret rotates on every read
--- yaml_config
apisix:
  lru:
    secret:
      ttl: 1
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            -- wait for the secret config to sync
            ngx.sleep(0.5)

            local failed = 0
            -- past the 10 seconds the reads of the secret manager are cached
            local deadline = ngx.now() + 11.5
            while ngx.now() < deadline do
                local res = http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                                   .. "/client_dn")
                if not (res and res.status == 200) then
                    failed = failed + 1
                end
                ngx.sleep(0.1)
            end

            ngx.say("failed requests: ", failed)
            ngx.say("rotated: ", ngx.shared.mock_vault:get("reads") >= 2)
        }
    }
--- response_body
failed requests: 0
rotated: true
--- error_log
successfully refresh stale obj for key
--- timeout: 15



=== TEST 5: one ssl object reads each container of each secret config once
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/secrets/vault/other',
                ngx.HTTP_PUT,
                [[{
                    "uri": "http://127.0.0.1:18200",
                    "prefix": "kv/other",
                    "token": "root"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end
            -- wait for the secret config to sync
            ngx.sleep(0.5)

            -- the same path in two configs is two containers
            local conf, err = require("apisix.secret").fetch_ssl_secrets({
                cert = "$secret://vault/pair/pair/cert",
                key = "$secret://vault/pair/pair/key",
                certs = {"$secret://vault/other/pair/cert"},
                keys = {"$secret://vault/other/pair/key"},
            })
            if not conf then
                return ngx.say("failed to fetch: ", err)
            end

            local lib = require("lib.test_admin")
            local name = ngx.shared.mock_vault:get("reads") % 2 == 0
                         and "mtls_client" or "mtls_server"
            ngx.say("pair: ", conf.cert == lib.read_file("t/certs/" .. name .. ".crt")
                              and conf.key == lib.read_file("t/certs/" .. name .. ".key"))
            ngx.say("other: ", conf.certs[1], " ", conf.keys[1])
            ngx.say("reads: ", ngx.shared.mock_vault:get("reads"),
                    ", other reads: ", ngx.shared.mock_vault:get("other_reads"))
        }
    }
--- response_body
pair: true
other: other-cert other-key
reads: 1, other reads: 1



=== TEST 6: ssl objects whose references cannot be resolved
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/ssls/3',
                ngx.HTTP_PUT,
                [[{
                    "cert": "$secret://vault/missing/pair/cert",
                    "key": "$secret://vault/missing/pair/key",
                    "sni": "missing.com"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end

            code, body = t('/apisix/admin/ssls/4',
                ngx.HTTP_PUT,
                [[{
                    "type": "client",
                    "cert": "$secret://vault/missing/pair/cert",
                    "key": "$secret://vault/missing/pair/key"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end

            code, body = t('/apisix/admin/routes/2',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/missing_client_cert",
                    "upstream": {
                        "scheme": "https",
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1983": 1
                        },
                        "tls": {
                            "client_cert_id": 4
                        }
                    }
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end

            -- a plain http upstream never presents a client certificate
            code, body = t('/apisix/admin/routes/4',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "tls": {
                            "client_cert_id": 4
                        }
                    }
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end

            -- traffic-split sends every request to a plain http upstream
            code, body = t('/apisix/admin/routes/5',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/hello1",
                    "plugins": {
                        "traffic-split": {
                            "rules": [{
                                "weighted_upstreams": [{
                                    "upstream": {
                                        "type": "roundrobin",
                                        "nodes": {
                                            "127.0.0.1:1980": 1
                                        }
                                    },
                                    "weight": 1
                                }]
                            }]
                        }
                    },
                    "upstream": {
                        "scheme": "https",
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1983": 1
                        },
                        "tls": {
                            "client_cert_id": 4
                        }
                    }
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end

            -- certs and keys are not used by a client certificate
            code, body = t('/apisix/admin/ssls/5',
                ngx.HTTP_PUT,
                [[{
                    "type": "client",
                    "cert": "$secret://vault/pair/pair/cert",
                    "key": "$secret://vault/pair/pair/key",
                    "certs": ["$secret://vault/missing/pair/cert"],
                    "keys": ["$secret://vault/missing/pair/key"]
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end

            code, body = t('/apisix/admin/routes/3',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/unused_client_certs",
                    "plugins": {
                        "proxy-rewrite": {
                            "uri": "/client_dn"
                        }
                    },
                    "upstream": {
                        "scheme": "https",
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1983": 1
                        },
                        "tls": {
                            "client_cert_id": 5
                        }
                    }
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 7: a handshake fails with the resolution error when the cert and key cannot be fetched
--- config
    listen unix:$TEST_NGINX_HTML_DIR/nginx.sock ssl;

    location /t {
        content_by_lua_block {
            -- wait for the ssl objects to sync
            ngx.sleep(0.5)

            local sock = ngx.socket.tcp()
            sock:settimeout(2000)
            local ok, err = sock:connect("unix:$TEST_NGINX_HTML_DIR/nginx.sock")
            if not ok then
                return ngx.say("failed to connect: ", err)
            end

            ngx.say("ssl handshake: ", sock:sslhandshake(nil, "missing.com", false) ~= nil)
        }
    }
--- response_body
ssl handshake: false
--- error_log
failed to resolve secret reference: $secret://vault/missing/pair/cert, err: no secret conf
--- no_error_log
failed to parse PEM



=== TEST 8: an upstream client cert that cannot be fetched fails the request with 502
--- config
    location /t {
        content_by_lua_block {
            -- wait for the route and ssl objects to sync
            ngx.sleep(0.5)

            local res, err = require("resty.http").new():request_uri(
                "http://127.0.0.1:" .. ngx.var.server_port .. "/missing_client_cert")
            ngx.say(res and res.status or err)
        }
    }
--- response_body
502
--- error_log
failed to get ssl cert: failed to resolve secret reference: $secret://vault/missing/pair/cert



=== TEST 9: an upstream client cert ignores certs and keys that cannot be fetched
--- config
    location /t {
        content_by_lua_block {
            -- wait for the route and ssl objects to sync
            ngx.sleep(0.5)

            local res, err = require("resty.http").new():request_uri(
                "http://127.0.0.1:" .. ngx.var.server_port .. "/unused_client_certs")
            ngx.say(res and res.status or err)
        }
    }
--- response_body
200
--- no_error_log
vault/missing



=== TEST 10: two spellings of one vault path are read once
--- config
    location /t {
        content_by_lua_block {
            -- wait for the secret config to sync
            ngx.sleep(0.5)

            -- every read misses the cache of the secret manager, so only
            -- secret.read_container keeps the reads of one resolution together
            local lrucache = require("resty.lrucache")
            local lru_get = lrucache.get
            lrucache.get = function() return nil end

            local conf, err = require("apisix.secret").fetch_ssl_secrets({
                cert = "$secret://vault/pair/pair/cert",
                key = "$secret://vault/pair/pair//key",
            })
            lrucache.get = lru_get
            if not conf then
                return ngx.say("failed to fetch: ", err)
            end

            local t = require("lib.test_admin")
            local name = ngx.shared.mock_vault:get("reads") % 2 == 0
                         and "mtls_client" or "mtls_server"
            ngx.say("pair matches: ", conf.cert == t.read_file("t/certs/" .. name .. ".crt")
                                      and conf.key == t.read_file("t/certs/" .. name .. ".key"))
            ngx.say("reads: ", ngx.shared.mock_vault:get("reads"))
        }
    }
--- response_body
pair matches: true
reads: 1



=== TEST 11: handshakes keep the previous pair while its background refresh fails
--- yaml_config
apisix:
  lru:
    secret:
      ttl: 1
--- config
    listen unix:$TEST_NGINX_HTML_DIR/nginx.sock ssl;

    location /t {
        content_by_lua_block {
            local function handshake()
                local sock = ngx.socket.tcp()
                sock:settimeout(2000)
                local ok, err = sock:connect("unix:$TEST_NGINX_HTML_DIR/nginx.sock")
                if not ok then
                    return "failed to connect: " .. err
                end
                local sess, err = sock:sslhandshake(nil, "test.com", false)
                sock:close()
                return sess ~= nil or err
            end

            -- wait for the secret config to sync
            ngx.sleep(0.5)

            local dict = ngx.shared.mock_vault
            dict:set("pinned", 0)
            ngx.say("before the secret manager fails: ", handshake())

            dict:set("fail", true)
            -- past the 10 seconds the reads of the secret manager are cached
            ngx.sleep(11)
            ngx.say("on the stale entry: ", handshake())
            ngx.sleep(1.5)
            ngx.say("after a failed refresh: ", handshake())
        }
    }
--- response_body
before the secret manager fails: true
on the stale entry: true
after a failed refresh: true
--- error_log
failed to refresh stale obj for key
--- timeout: 20



=== TEST 12: a plain http upstream ignores a client cert that cannot be fetched
--- config
    location /t {
        content_by_lua_block {
            -- wait for the route and ssl objects to sync
            ngx.sleep(0.5)

            local res, err = require("resty.http").new():request_uri(
                "http://127.0.0.1:" .. ngx.var.server_port .. "/hello")
            if not res then
                return ngx.say(err)
            end
            ngx.print(res.status, " ", res.body)
        }
    }
--- response_body
200 hello world
--- no_error_log
failed to get ssl cert



=== TEST 13: an upstream picked by traffic-split ignores the client cert of the route upstream
--- config
    location /t {
        content_by_lua_block {
            -- wait for the route and ssl objects to sync
            ngx.sleep(0.5)

            local res, err = require("resty.http").new():request_uri(
                "http://127.0.0.1:" .. ngx.var.server_port .. "/hello1")
            if not res then
                return ngx.say(err)
            end
            ngx.print(res.status, " ", res.body)
        }
    }
--- response_body
200 hello1 world
--- no_error_log
failed to get ssl cert
