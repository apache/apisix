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

        # a second pair in its own entry, read slowly
        location /v1/kv/apisix/pair/ecdsa {
            content_by_lua_block {
                ngx.sleep(1.1)
                local t = require("lib.test_admin")
                ngx.say(require("toolkit.json").encode({data = {
                    cert = t.read_file("t/certs/mtls_server.crt"),
                    key = t.read_file("t/certs/mtls_server.key"),
                }}))
            }
        }

        # responds within a per-step timeout of 1s, but takes longer than 1s in total
        location /v1/kv/apisix/slow {
            content_by_lua_block {
                ngx.sleep(0.6)
                ngx.send_headers()
                ngx.flush(true)
                ngx.sleep(0.6)
                ngx.say(require("toolkit.json").encode({data = {value = "slow"}}))
            }
        }

        location /v1/kv/apisix/pair {
            content_by_lua_block {
                local dict = ngx.shared.mock_vault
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
            local deadline = ngx.now() + 3.5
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
            local deadline = ngx.now() + 3.5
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



=== TEST 5: callers sharing a container read are released when the read fails or its caller goes away
--- config
    location /t {
        content_by_lua_block {
            local cache = require("apisix.secret").new_container_cache()
            local reads = 0
            local function failing_read()
                reads = reads + 1
                ngx.sleep(0.2)
                error("boom")
            end
            local function slow_read()
                reads = reads + 1
                ngx.sleep(0.2)
                return "value" .. reads
            end

            local start = ngx.now()
            local threads = {}
            for i = 1, 3 do
                threads[i] = ngx.thread.spawn(cache, "failing", "v", nil, failing_read)
            end
            for i = 1, 3 do
                local _, val, err = ngx.thread.wait(threads[i])
                ngx.say("failing read: ", val, " ", err:find("boom", 1, true) ~= nil)
            end

            -- the first caller is killed while the read is in flight
            local first = ngx.thread.spawn(cache, "slow", "v", nil, slow_read)
            local second = ngx.thread.spawn(cache, "slow", "v", nil, slow_read)
            ngx.thread.kill(first)
            local _, val = ngx.thread.wait(second)
            ngx.say("after the first caller went away: ", val)

            ngx.update_time()
            ngx.say("reads: ", reads, ", waited less than a second: ", ngx.now() - start < 1)
        }
    }
--- response_body
failing read: nil true
failing read: nil true
failing read: nil true
after the first caller went away: value2
reads: 2, waited less than a second: true



=== TEST 6: concurrent reads of fields in one vault entry share one request, and a completed read is not reused
--- config
    location /t {
        content_by_lua_block {
            local secret = require("apisix.secret")
            -- wait for the secret config to sync
            ngx.sleep(0.5)

            local dict = ngx.shared.mock_vault
            local uris = {
                "$secret://vault/pair/pair/cert",
                "$secret://vault/pair/pair/key",
                "$secret://vault/pair/pair/cert",
                "$secret://vault/pair/pair/key",
            }
            local threads = {}
            for i, uri in ipairs(uris) do
                threads[i] = ngx.thread.spawn(secret.fetch_by_uri, uri)
            end
            local vals = {}
            for i = 1, #uris do
                local _, val = ngx.thread.wait(threads[i])
                vals[i] = val
            end

            local t = require("lib.test_admin")
            local name = dict:get("reads") % 2 == 0 and "mtls_client" or "mtls_server"
            ngx.say("pair matches: ", vals[1] == t.read_file("t/certs/" .. name .. ".crt")
                                     and vals[2] == t.read_file("t/certs/" .. name .. ".key")
                                     and vals[3] == vals[1] and vals[4] == vals[2])
            ngx.say("reads after concurrent fetches: ", dict:get("reads"))

            secret.fetch_by_uri("$secret://vault/pair/pair/key")
            ngx.say("reads after a later fetch: ", dict:get("reads"))
        }
    }
--- response_body
pair matches: true
reads after concurrent fetches: 1
reads after a later fetch: 2



=== TEST 7: a slow pair does not separate another certificate from its key
--- config
    location /t {
        content_by_lua_block {
            -- wait for the secret config to sync
            ngx.sleep(0.5)

            -- sorted, these references would put pair/ecdsa between pair/cert and pair/key
            local conf, err = require("apisix.secret").fetch_ssl_secrets({
                cert = "$secret://vault/pair/pair/cert",
                key = "$secret://vault/pair/pair/key",
                certs = {"$secret://vault/pair/pair/ecdsa/cert"},
                keys = {"$secret://vault/pair/pair/ecdsa/key"},
            })
            if not conf then
                return ngx.say("failed to fetch: ", err)
            end

            local t = require("lib.test_admin")
            local names = {}
            for _, name in ipairs({"mtls_client", "mtls_server"}) do
                names[t.read_file("t/certs/" .. name .. ".crt")] = name
                names[t.read_file("t/certs/" .. name .. ".key")] = name
            end
            ngx.say("pair matches: ", names[conf.cert] == names[conf.key])
            ngx.say("second pair matches: ", names[conf.certs[1]] == names[conf.keys[1]])
        }
    }
--- response_body
pair matches: true
second pair matches: true



=== TEST 8: callers wait for a shared read that outlasts the per-step timeout
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/secrets/vault/slow',
                ngx.HTTP_PUT,
                [[{
                    "uri": "http://127.0.0.1:18200",
                    "prefix": "kv/apisix",
                    "token": "root",
                    "timeout": 1
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end
            -- wait for the secret config to sync
            ngx.sleep(0.5)

            local secret = require("apisix.secret")
            local threads = {}
            for i = 1, 2 do
                threads[i] = ngx.thread.spawn(secret.fetch_by_uri, "$secret://vault/slow/slow/value")
            end
            for i = 1, 2 do
                local _, val, err = ngx.thread.wait(threads[i])
                ngx.say(val or err)
            end
        }
    }
--- response_body
slow
slow



=== TEST 9: callers read directly when nginx drops the timer of the shared read
--- config
    location /t {
        content_by_lua_block {
            -- a timer that is queued but dropped by nginx before it runs
            local loaded = package.loaded["apisix.secret"]
            local timer_at = ngx.timer.at
            package.loaded["apisix.secret"] = nil
            ngx.timer.at = function() return true end
            local cache = require("apisix.secret").new_container_cache()
            ngx.timer.at = timer_at
            package.loaded["apisix.secret"] = loaded

            local reads = 0
            local function read()
                reads = reads + 1
                return "value"
            end

            local start = ngx.now()
            local threads = {}
            for i = 1, 2 do
                threads[i] = ngx.thread.spawn(cache, "dropped", "v", nil, read)
            end
            for i = 1, 2 do
                local _, val = ngx.thread.wait(threads[i])
                ngx.say("waiter: ", val)
            end
            ngx.say("later caller: ", (cache("dropped", "v", nil, read)))

            ngx.update_time()
            ngx.say("reads: ", reads, ", waited less than three seconds: ", ngx.now() - start < 3)
        }
    }
--- response_body
waiter: value
waiter: value
later caller: value
reads: 3, waited less than three seconds: true
--- timeout: 10



=== TEST 10: a phase that cannot yield does not wait for a shared read
--- config
    location /t {
        content_by_lua_block {
            -- wait for the secret config to sync
            ngx.sleep(0.5)

            -- a shared read of the slow entry is in flight
            ngx.timer.at(0, function()
                require("apisix.secret").fetch_by_uri("$secret://vault/slow/slow/value")
            end)
            ngx.sleep(0.1)

            ngx.say("done")
        }
        header_filter_by_lua_block {
            -- it reads on its own, which fails here as it did before reads were shared
            local ok, val, err = pcall(require("apisix.secret").fetch_by_uri,
                                       "$secret://vault/slow/slow/value")
            ngx.header["X-Value"] = ok and tostring(val) or "nil"
            ngx.header["X-Err"] = ok and err or val
        }
    }
--- response_body
done
--- response_headers_like
X-Value: nil
X-Err: .*API disabled in the context of header_filter_by_lua.*



=== TEST 11: two configs with the same path share nothing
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

            local secret = require("apisix.secret")
            local uris = {
                "$secret://vault/pair/pair/cert",
                "$secret://vault/other/pair/cert",
                "$secret://vault/pair/pair/key",
                "$secret://vault/other/pair/key",
            }
            local threads = {}
            for i, uri in ipairs(uris) do
                threads[i] = ngx.thread.spawn(secret.fetch_by_uri, uri)
            end
            local vals = {}
            for i = 1, #uris do
                local _, val = ngx.thread.wait(threads[i])
                vals[i] = val
            end

            local lib = require("lib.test_admin")
            local name = ngx.shared.mock_vault:get("reads") % 2 == 0
                         and "mtls_client" or "mtls_server"
            ngx.say("pair: ", vals[1] == lib.read_file("t/certs/" .. name .. ".crt")
                              and vals[3] == lib.read_file("t/certs/" .. name .. ".key"))
            ngx.say("other: ", vals[2], " ", vals[4])
            ngx.say("reads: ", ngx.shared.mock_vault:get("reads"),
                    ", other reads: ", ngx.shared.mock_vault:get("other_reads"))
        }
    }
--- response_body
pair: true
other: other-cert other-key
reads: 1, other reads: 1
