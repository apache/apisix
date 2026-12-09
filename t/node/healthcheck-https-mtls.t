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

BEGIN {
    sub set_env_from_file {
        my ($env_name, $file_path) = @_;

        open my $fh, '<', $file_path or die $!;
        my $content = do { local $/; <$fh> };
        close $fh;

        $ENV{$env_name} = $content;
    }
    set_env_from_file('MTLS_CERT_VAR', 't/certs/mtls_client.crt');
    set_env_from_file('MTLS_KEY_VAR', 't/certs/mtls_client.key');
}

use t::APISIX 'no_plan';

repeat_each(1);
log_level('info');
no_root_location();
no_shuffle();

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->http_config) {
        # /healthz answers 200 only to a client that presented a certificate signed by
        # mtls_ca.crt, as an upstream that requires mutual TLS would
        my $http_config = <<'_EOC_';
server {
    listen 8769 ssl;
    ssl_certificate ../../certs/mtls_server.crt;
    ssl_certificate_key ../../certs/mtls_server.key;
    ssl_client_certificate ../../certs/mtls_ca.crt;
    ssl_verify_client optional;

    location /ping {
        return 200 'pong';
    }

    location /healthz {
        content_by_lua_block {
            local verify = ngx.var.ssl_client_verify
            ngx.log(ngx.WARN, "health check client verify: ", verify)
            if verify ~= "SUCCESS" then
                ngx.exit(500)
            end
            ngx.say("ok")
        }
    }
}
_EOC_
        $block->set_value("http_config", $http_config);
    }

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }

    if (!$block->timeout) {
        $block->set_value("timeout", 10);
    }
});

run_tests;

__DATA__

=== TEST 1: no client certificate: the check is refused by an upstream that requires one
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin")
            local core = require("apisix.core")
            local http = require("resty.http")

            local code, body = t.test('/apisix/admin/routes/1', ngx.HTTP_PUT,
                core.json.encode({
                    uri = "/ping",
                    upstream = {
                        scheme = "https",
                        nodes = {["127.0.0.1:8769"] = 1},
                        checks = {
                            active = {
                                type = "https",
                                http_path = "/healthz",
                                https_verify_certificate = false,
                                healthy = {interval = 1, successes = 1},
                                unhealthy = {interval = 1, http_failures = 1},
                            },
                        },
                    },
                }))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local base = "http://127.0.0.1:" .. ngx.var.server_port
            http.new():request_uri(base .. "/ping")
            ngx.sleep(3)
            local res = http.new():request_uri(base .. "/v1/healthcheck/routes/1")
            ngx.say(core.json.decode(res.body).nodes[1].status)
        }
    }
--- response_body
unhealthy
--- error_log
health check client verify: NONE



=== TEST 2: tls.client_cert and tls.client_key are presented by the check
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin")
            local core = require("apisix.core")
            local http = require("resty.http")

            local code, body = t.test('/apisix/admin/routes/1', ngx.HTTP_PUT,
                core.json.encode({
                    uri = "/ping",
                    upstream = {
                        scheme = "https",
                        nodes = {["127.0.0.1:8769"] = 1},
                        tls = {
                            client_cert = t.read_file("t/certs/mtls_client.crt"),
                            client_key = t.read_file("t/certs/mtls_client.key"),
                        },
                        checks = {
                            active = {
                                type = "https",
                                http_path = "/healthz",
                                https_verify_certificate = false,
                                healthy = {interval = 1, successes = 1},
                                unhealthy = {interval = 1, http_failures = 1},
                            },
                        },
                    },
                }))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local base = "http://127.0.0.1:" .. ngx.var.server_port
            http.new():request_uri(base .. "/ping")
            ngx.sleep(3)
            local res = http.new():request_uri(base .. "/v1/healthcheck/routes/1")
            ngx.say(core.json.decode(res.body).nodes[1].status)
        }
    }
--- response_body
healthy
--- error_log
health check client verify: SUCCESS
--- no_error_log
health check client verify: NONE
[error]



=== TEST 3: the client ssl object named by tls.client_cert_id is presented by the check
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin")
            local core = require("apisix.core")
            local http = require("resty.http")

            local code, body = t.test('/apisix/admin/ssls/1', ngx.HTTP_PUT,
                core.json.encode({
                    type = "client",
                    cert = t.read_file("t/certs/mtls_client.crt"),
                    key = t.read_file("t/certs/mtls_client.key"),
                }))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            code, body = t.test('/apisix/admin/routes/1', ngx.HTTP_PUT,
                core.json.encode({
                    uri = "/ping",
                    upstream = {
                        scheme = "https",
                        nodes = {["127.0.0.1:8769"] = 1},
                        tls = {client_cert_id = 1},
                        checks = {
                            active = {
                                type = "https",
                                http_path = "/healthz",
                                https_verify_certificate = false,
                                healthy = {interval = 1, successes = 1},
                                unhealthy = {interval = 1, http_failures = 1},
                            },
                        },
                    },
                }))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local base = "http://127.0.0.1:" .. ngx.var.server_port
            http.new():request_uri(base .. "/ping")
            ngx.sleep(3)
            local res = http.new():request_uri(base .. "/v1/healthcheck/routes/1")
            ngx.say(core.json.decode(res.body).nodes[1].status)
        }
    }
--- response_body
healthy
--- error_log
health check client verify: SUCCESS
--- no_error_log
health check client verify: NONE
[error]



=== TEST 4: secret references in the client ssl object are resolved for the check
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin")
            local core = require("apisix.core")
            local http = require("resty.http")

            local code, body = t.test('/apisix/admin/ssls/1', ngx.HTTP_PUT,
                core.json.encode({
                    type = "client",
                    cert = "$env://MTLS_CERT_VAR",
                    key = "$env://MTLS_KEY_VAR",
                }))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            code, body = t.test('/apisix/admin/routes/1', ngx.HTTP_PUT,
                core.json.encode({
                    uri = "/ping",
                    upstream = {
                        scheme = "https",
                        nodes = {["127.0.0.1:8769"] = 1},
                        tls = {client_cert_id = 1},
                        checks = {
                            active = {
                                type = "https",
                                http_path = "/healthz",
                                https_verify_certificate = false,
                                healthy = {interval = 1, successes = 1},
                                unhealthy = {interval = 1, http_failures = 1},
                            },
                        },
                    },
                }))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local base = "http://127.0.0.1:" .. ngx.var.server_port
            http.new():request_uri(base .. "/ping")
            ngx.sleep(3)
            local res = http.new():request_uri(base .. "/v1/healthcheck/routes/1")
            ngx.say(core.json.decode(res.body).nodes[1].status)
        }
    }
--- response_body
healthy
--- error_log
health check client verify: SUCCESS
--- no_error_log
health check client verify: NONE
[error]



=== TEST 5: a tls change rebuilds the checker even when checks is unchanged
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin")
            local core = require("apisix.core")
            local http = require("resty.http")

            local function put_route(tls)
                return t.test('/apisix/admin/routes/1', ngx.HTTP_PUT,
                    core.json.encode({
                        uri = "/ping",
                        upstream = {
                            scheme = "https",
                            nodes = {["127.0.0.1:8769"] = 1},
                            tls = tls,
                            checks = {
                                active = {
                                    type = "https",
                                    http_path = "/healthz",
                                    https_verify_certificate = false,
                                    healthy = {interval = 1, successes = 1},
                                    unhealthy = {interval = 1, http_failures = 1},
                                },
                            },
                        },
                    }))
            end

            local base = "http://127.0.0.1:" .. ngx.var.server_port
            local function node_status()
                http.new():request_uri(base .. "/ping")
                ngx.sleep(3)
                local res = http.new():request_uri(base .. "/v1/healthcheck/routes/1")
                return core.json.decode(res.body).nodes[1].status
            end

            local client_tls = {
                client_cert = t.read_file("t/certs/mtls_client.crt"),
                client_key = t.read_file("t/certs/mtls_client.key"),
            }
            -- no tls, then a client certificate, then a tls table without one
            for _, tls in ipairs({false, client_tls, {verify = false}}) do
                local code, body = put_route(tls or nil)
                if code >= 300 then
                    ngx.status = code
                    ngx.say(body)
                    return
                end
                ngx.say(node_status())
            end
        }
    }
--- response_body
unhealthy
healthy
unhealthy
--- timeout: 15



=== TEST 6: a client certificate that cannot be parsed is logged, and the check runs without it
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin")
            local core = require("apisix.core")
            local http = require("resty.http")

            -- write to etcd directly: the Admin API rejects a certificate it cannot parse
            local res, err = core.etcd.set("/routes/1", {
                uri = "/ping",
                upstream = {
                    scheme = "https",
                    nodes = {["127.0.0.1:8769"] = 1},
                    tls = {
                        client_cert = string.rep("x", 200),
                        client_key = t.read_file("t/certs/mtls_client.key"),
                    },
                    checks = {
                        active = {
                            type = "https",
                            http_path = "/healthz",
                            https_verify_certificate = false,
                            healthy = {interval = 1, successes = 1},
                            unhealthy = {interval = 1, http_failures = 1},
                        },
                    },
                },
            })
            if not res or res.status >= 300 then
                ngx.status = res and res.status or 500
                ngx.say(err)
                return
            end
            ngx.sleep(0.5)

            local base = "http://127.0.0.1:" .. ngx.var.server_port
            http.new():request_uri(base .. "/ping")
            ngx.sleep(3)
            res = http.new():request_uri(base .. "/v1/healthcheck/routes/1")
            ngx.say(core.json.decode(res.body).nodes[1].status)
        }
    }
--- response_body
unhealthy
--- error_log
failed to get the client certificate of upstream /apisix/routes/1 for the health check: failed to parse client cert: PEM_read_bio_X509_AUX() failed
health check client verify: NONE



=== TEST 7: a client key that cannot be parsed is logged, and the check runs without it
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin")
            local core = require("apisix.core")
            local http = require("resty.http")

            -- write to etcd directly: the Admin API rejects a key it cannot parse
            local res, err = core.etcd.set("/routes/1", {
                uri = "/ping",
                upstream = {
                    scheme = "https",
                    nodes = {["127.0.0.1:8769"] = 1},
                    tls = {
                        client_cert = t.read_file("t/certs/mtls_client.crt"),
                        client_key = string.rep("!", 100),
                    },
                    checks = {
                        active = {
                            type = "https",
                            http_path = "/healthz",
                            https_verify_certificate = false,
                            healthy = {interval = 1, successes = 1},
                            unhealthy = {interval = 1, http_failures = 1},
                        },
                    },
                },
            })
            if not res or res.status >= 300 then
                ngx.status = res and res.status or 500
                ngx.say(err)
                return
            end
            ngx.sleep(0.5)

            local base = "http://127.0.0.1:" .. ngx.var.server_port
            http.new():request_uri(base .. "/ping")
            ngx.sleep(3)
            res = http.new():request_uri(base .. "/v1/healthcheck/routes/1")
            ngx.say(core.json.decode(res.body).nodes[1].status)
        }
    }
--- response_body
unhealthy
--- error_log
failed to get the client certificate of upstream /apisix/routes/1 for the health check: failed to parse client key: base64 decode ssl key failed
health check client verify: NONE



=== TEST 8: a client_cert_id that does not name a client ssl object is logged on rebuild
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin")
            local core = require("apisix.core")
            local http = require("resty.http")

            local code, body = t.test('/apisix/admin/ssls/1', ngx.HTTP_PUT,
                core.json.encode({
                    type = "client",
                    cert = t.read_file("t/certs/mtls_client.crt"),
                    key = t.read_file("t/certs/mtls_client.key"),
                }))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local route = {
                uri = "/ping",
                upstream = {
                    scheme = "https",
                    nodes = {["127.0.0.1:8769"] = 1},
                    tls = {client_cert_id = 1},
                    checks = {
                        active = {
                            type = "https",
                            http_path = "/healthz",
                            https_verify_certificate = false,
                            healthy = {interval = 1, successes = 1},
                            unhealthy = {interval = 1, http_failures = 1},
                        },
                    },
                },
            }
            code, body = t.test('/apisix/admin/routes/1', ngx.HTTP_PUT,
                                core.json.encode(route))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local base = "http://127.0.0.1:" .. ngx.var.server_port
            http.new():request_uri(base .. "/ping")
            ngx.sleep(3)
            local res = http.new():request_uri(base .. "/v1/healthcheck/routes/1")
            ngx.say(core.json.decode(res.body).nodes[1].status)

            -- turn the ssl object into a server certificate
            code, body = t.test('/apisix/admin/ssls/1', ngx.HTTP_PUT,
                core.json.encode({
                    type = "server",
                    sni = "test.com",
                    cert = t.read_file("t/certs/mtls_client.crt"),
                    key = t.read_file("t/certs/mtls_client.key"),
                }))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            -- point client_cert_id at that server certificate, then at an id with no ssl
            -- object, and change the checks each time so that the checker is rebuilt.
            -- The Admin API rejects both routes, so write them to etcd directly.
            for i, id in ipairs({1, 9999}) do
                route.upstream.tls.client_cert_id = id
                route.upstream.checks.active.http_path = "/healthz?rebuild=" .. i
                local etcd_res, err = core.etcd.set("/routes/1", route)
                if not etcd_res or etcd_res.status >= 300 then
                    ngx.status = etcd_res and etcd_res.status or 500
                    ngx.say(err)
                    return
                end

                ngx.sleep(3)
                res = http.new():request_uri(base .. "/v1/healthcheck/routes/1")
                ngx.say(core.json.decode(res.body).nodes[1].status)
            end
        }
    }
--- response_body
healthy
unhealthy
unhealthy
--- error_log
failed to get the client certificate of upstream /apisix/routes/1 for the health check: ssl id [1] does not exist or its type is not 'client'
failed to get the client certificate of upstream /apisix/routes/1 for the health check: ssl id [9999] does not exist or its type is not 'client'
--- timeout: 20
