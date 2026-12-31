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

run_tests();

__DATA__

=== TEST 1: sanity
--- config
    location /t {
        content_by_lua_block {
            local test_cases = {
                {endpoint_addrs = {"http://127.0.0.1:8199"}},
                {endpoint_addrs = "http://127.0.0.1:8199"},
                {endpoint_addrs = {}},
                {},
                {endpoint_addrs = {"http://127.0.0.1:8199"}, endpoint_uri = "/loki/api/v1/push"},
                {endpoint_addrs = {"http://127.0.0.1:8199"}, endpoint_uri = 1234},
                {endpoint_addrs = {"http://127.0.0.1:8199"}, tenant_id = 1234},
                {endpoint_addrs = {"http://127.0.0.1:8199"}, headers = 1234},
                {endpoint_addrs = {"http://127.0.0.1:8199"}, log_labels = "1234"},
                {endpoint_addrs = {"http://127.0.0.1:8199"}, log_labels = {job = "apisix6"}},
            }
            local plugin = require("apisix.plugins.loki-logger")

            for _, case in ipairs(test_cases) do
                local ok, err = plugin.check_schema(case)
                ngx.say(ok and "done" or err)
            end
        }
    }
--- response_body
done
property "endpoint_addrs" validation failed: wrong type: expected array, got string
property "endpoint_addrs" validation failed: expect array to have at least 1 items
property "endpoint_addrs" is required
done
property "endpoint_uri" validation failed: wrong type: expected string, got number
property "tenant_id" validation failed: wrong type: expected string, got number
property "headers" validation failed: wrong type: expected object, got number
property "log_labels" validation failed: wrong type: expected object, got string
done



=== TEST 2: setup route
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "loki-logger": {
                            "endpoint_addrs": ["http://127.0.0.1:3100"],
                            "tenant_id": "tenant_1",
                            "batch_max_size": 1
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 3: hit route
--- request
GET /hello
--- more_headers
test-header: only-for-test#1
--- response_body
hello world



=== TEST 4: check loki log
--- config
    location /t {
        content_by_lua_block {
            local cjson = require("cjson")
            local now = ngx.now() * 1000
            local data, err = require("lib.grafana_loki").fetch_logs_from_loki(
                tostring(now - 3000) .. "000000", -- from
                tostring(now) .. "000000"         -- to
            )

            assert(err == nil, "fetch logs error: " .. (err or ""))
            assert(data.status == "success", "loki response error: " .. cjson.encode(data))
            assert(#data.data.result > 0, "loki log empty: " .. cjson.encode(data))

            local entry = data.data.result[1]
            assert(entry.stream.request_headers_test_header == "only-for-test#1",
                  "expected field request_headers_test_header value: " .. cjson.encode(entry))
        }
    }
--- error_code: 200



=== TEST 5: setup route (with log_labels)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "loki-logger": {
                            "endpoint_addrs": ["http://127.0.0.1:3100"],
                            "tenant_id": "tenant_1",
                            "log_labels": {
                                "custom_label": "custom_label_value"
                            },
                            "batch_max_size": 1
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 6: hit route
--- request
GET /hello
--- more_headers
test-header: only-for-test#2
--- response_body
hello world



=== TEST 7: check loki log (with custom_label)
--- config
    location /t {
        content_by_lua_block {
            local cjson = require("cjson")
            local now = ngx.now() * 1000
            local data, err = require("lib.grafana_loki").fetch_logs_from_loki(
                tostring(now - 3000) .. "000000", -- from
                tostring(now) .. "000000",        -- to
                { query = [[{custom_label="custom_label_value"} | json]] }
            )

            assert(err == nil, "fetch logs error: " .. (err or ""))
            assert(data.status == "success", "loki response error: " .. cjson.encode(data))
            assert(#data.data.result > 0, "loki log empty: " .. cjson.encode(data))

            local entry = data.data.result[1]
            assert(entry.stream.request_headers_test_header == "only-for-test#2",
                  "expected field request_headers_test_header value: " .. cjson.encode(entry))
        }
    }
--- error_code: 200



=== TEST 8: setup route (with tenant_id)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "loki-logger": {
                            "endpoint_addrs": ["http://127.0.0.1:3100"],
                            "tenant_id": "tenant_2",
                            "batch_max_size": 1
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 9: hit route
--- request
GET /hello
--- more_headers
test-header: only-for-test#3
--- response_body
hello world



=== TEST 10: check loki log (with tenant_id tenant_1)
--- config
    location /t {
        content_by_lua_block {
            local cjson = require("cjson")
            local now = ngx.now() * 1000
            local data, err = require("lib.grafana_loki").fetch_logs_from_loki(
                tostring(now - 10000) .. "000000", -- from
                tostring(now) .. "000000"          -- to
            )

            assert(err == nil, "fetch logs error: " .. (err or ""))
            assert(data.status == "success", "loki response error: " .. cjson.encode(data))
            assert(#data.data.result > 0, "loki log empty: " .. cjson.encode(data))

            local entry = data.data.result[1]
            assert(entry.stream.request_headers_test_header ~= "only-for-test#3",
                  "expected field request_headers_test_header value: " .. cjson.encode(entry))
        }
    }
--- error_code: 200



=== TEST 11: check loki log (with tenant_id tenant_2)
--- config
    location /t {
        content_by_lua_block {
            local cjson = require("cjson")
            local now = ngx.now() * 1000
            local data, err = require("lib.grafana_loki").fetch_logs_from_loki(
                tostring(now - 3000) .. "000000", -- from
                tostring(now) .. "000000",        -- to
                { headers = {
                        ["X-Scope-OrgID"] = "tenant_2"
                } }
            )

            assert(err == nil, "fetch logs error: " .. (err or ""))
            assert(data.status == "success", "loki response error: " .. cjson.encode(data))
            assert(#data.data.result > 0, "loki log empty: " .. cjson.encode(data))

            local entry = data.data.result[1]
            assert(entry.stream.request_headers_test_header == "only-for-test#3",
                  "expected field request_headers_test_header value: " .. cjson.encode(entry))
        }
    }
--- error_code: 200



=== TEST 12: setup route (with log_labels as variables)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "loki-logger": {
                            "endpoint_addrs": ["http://127.0.0.1:3100"],
                            "tenant_id": "tenant_1",
                            "log_labels": {
                                "custom_label": "$remote_addr"
                            },
                            "batch_max_size": 1
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 13: hit route
--- request
GET /hello
--- response_body
hello world



=== TEST 14: check loki log (with custom_label)
--- config
    location /t {
        content_by_lua_block {
            local cjson = require("cjson")
            local now = ngx.now() * 1000
            local data, err = require("lib.grafana_loki").fetch_logs_from_loki(
                tostring(now - 3000) .. "000000", -- from
                tostring(now) .. "000000",        -- to
                { query = [[{custom_label="127.0.0.1"} | json]] }
            )

            assert(err == nil, "fetch logs error: " .. (err or ""))
            assert(data.status == "success", "loki response error: " .. cjson.encode(data))
            assert(#data.data.result > 0, "loki log empty: " .. cjson.encode(data))
        }
    }
--- error_code: 200



=== TEST 15: setup route (test headers)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "loki-logger": {
                            "endpoint_addrs": ["http://127.0.0.1:1980"],
                            "endpoint_uri": "/log_request",
                            "headers": {"Authorization": "test1234"},
                            "batch_max_size": 1
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 16: hit route (test headers)
--- request
GET /hello
--- response_body
hello world
--- error_log
go(): authorization: test1234



=== TEST 17: setup route with a per-request variable label (same conf for all requests)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "loki-logger": {
                            "endpoint_addrs": ["http://127.0.0.1:3100"],
                            "tenant_id": "tenant_1",
                            "log_labels": {
                                "service": "$http_x_service_name"
                            },
                            "batch_max_size": 2
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 18: two requests with different label values share one worker and must not leak
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local cjson = require("cjson")

            -- all requests hit the same worker (worker_processes 1), so a buggy
            -- shared-conf / single-stream batch would freeze the first label and
            -- stamp every line with it. the last request omits x-service-name
            -- (boundary case): it must not inherit a prior request's label
            local req_headers = {
                { ["x-service-name"] = "svc-alpha" },
                { ["x-service-name"] = "svc-beta" },
                {},
            }
            for _, headers in ipairs(req_headers) do
                local httpc = http.new()
                local res, err = httpc:request_uri(
                    "http://127.0.0.1:" .. ngx.var.server_port .. "/hello",
                    { headers = headers })
                assert(res, "request failed: " .. (err or ""))
                assert(res.status == 200, "unexpected status: " .. res.status)
            end

            -- wait for the batch flush timer and Loki ingestion
            ngx.sleep(2)

            local loki = require("lib.grafana_loki")
            local now = ngx.now() * 1000
            local from = tostring(now - 10000) .. "000000"
            local to = tostring(now) .. "000000"

            for _, svc in ipairs({"svc-alpha", "svc-beta"}) do
                local data, err = loki.fetch_logs_from_loki(from, to,
                    { query = [[{service="]] .. svc .. [["} | json]] })

                assert(err == nil, "fetch logs error: " .. (err or ""))
                assert(data.status == "success",
                       "loki response error: " .. cjson.encode(data))
                assert(#data.data.result == 1,
                       "expected exactly one stream for service=" .. svc .. ": "
                       .. cjson.encode(data))

                local entry = data.data.result[1]
                assert(entry.stream.service == svc,
                       "expected stream service=" .. svc .. ": " .. cjson.encode(entry))
                assert(entry.stream.request_headers_x_service_name == svc,
                       "log line under service=" .. svc ..
                       " belongs to another request: " .. cjson.encode(entry))
            end

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 19: setup route (log_format_extra enriches default via plugin metadata)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            -- additive log format: keep the rich default and add the pre-DNS
            -- upstream host on top
            local code, body = t('/apisix/admin/plugin_metadata/loki-logger',
                ngx.HTTP_PUT,
                [[{
                    "log_format_extra": {
                        "upstream_host": "$upstream_unresolved_host"
                    }
                }]]
                )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "loki-logger": {
                            "endpoint_addrs": ["http://127.0.0.1:3100"],
                            "tenant_id": "tenant_1",
                            "log_labels": {
                                "enrich_label": "enrich_value"
                            },
                            "batch_max_size": 1
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 20: hit route
--- request
GET /hello
--- response_body
hello world



=== TEST 21: check loki log (default fields kept + extra field added)
--- config
    location /t {
        content_by_lua_block {
            local cjson = require("cjson")
            local now = ngx.now() * 1000
            local data, err = require("lib.grafana_loki").fetch_logs_from_loki(
                tostring(now - 3000) .. "000000", -- from
                tostring(now) .. "000000",        -- to
                { query = [[{enrich_label="enrich_value"} | json]] }
            )

            assert(err == nil, "fetch logs error: " .. (err or ""))
            assert(data.status == "success", "loki response error: " .. cjson.encode(data))
            assert(#data.data.result > 0, "loki log empty: " .. cjson.encode(data))

            local entry = data.data.result[1]
            -- the extra field is added
            assert(entry.stream.upstream_host == "127.0.0.1",
                  "expected extra field upstream_host: " .. cjson.encode(entry))
            -- the rich default fields are still present
            assert(entry.stream.route_id == "1",
                  "expected default field route_id: " .. cjson.encode(entry))
            assert(entry.stream.request_method == "GET",
                  "expected default field request_method: " .. cjson.encode(entry))
        }
    }
--- error_code: 200



=== TEST 22: data encryption for headers
--- yaml_config
apisix:
    data_encryption:
        enable_encrypt_fields: true
        keyring:
            - edd1c9f0985e76a2
--- config
    location /t {
        content_by_lua_block {
            local json = require("toolkit.json")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, {
                uri = "/hello",
                upstream = {
                    type = "roundrobin",
                    nodes = {
                        ["127.0.0.1:1980"] = 1
                    }
                },
                plugins = {
                    ["loki-logger"] = {
                        endpoint_addrs = {"http://127.0.0.1:8199"},
                        headers = {
                            Authorization = "Basic ZWxhc3RpYzoxMjM0NTY="
                        },
                        batch_max_size = 1,
                        inactive_timeout = 1
                    }
                }
            })

            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.1)

            -- get plugin conf from admin api, header is decrypted
            local code, message, res = t('/apisix/admin/routes/1',
                ngx.HTTP_GET
            )
            res = json.decode(res)
            if code >= 300 then
                ngx.status = code
                ngx.say(message)
                return
            end

            ngx.say(res.value.plugins["loki-logger"].headers.Authorization)

            -- get plugin conf from etcd, header is encrypted
            local etcd = require("apisix.core.etcd")
            local res = assert(etcd.get('/routes/1'))
            local stored = res.body.node.value.plugins["loki-logger"].headers.Authorization
            ngx.say(stored ~= "Basic ZWxhc3RpYzoxMjM0NTY=" and "encrypted" or "plaintext")
        }
    }
--- response_body
Basic ZWxhc3RpYzoxMjM0NTY=
encrypted



=== TEST 23: ssl_verify defaults to true
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.loki-logger")
            local conf = {endpoint_addrs = {"https://127.0.0.1:1983"}}
            local ok, err = plugin.check_schema(conf)
            if not ok then
                ngx.say(err)
                return
            end
            ngx.say("ssl_verify: ", conf.ssl_verify)
        }
    }
--- response_body
ssl_verify: true



=== TEST 24: set https endpoint whose certificate does not match the host, ssl_verify unset
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "loki-logger": {
                            "endpoint_addrs": ["https://127.0.0.1:1983"],
                            "endpoint_uri": "/echo",
                            "batch_max_size": 1
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 25: the log server certificate is verified by default
--- request
GET /hello
--- response_body
hello world
--- error_log
certificate host mismatch
--- wait: 2



=== TEST 26: set ssl_verify to false on the same endpoint
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "loki-logger": {
                            "endpoint_addrs": ["https://127.0.0.1:1983"],
                            "endpoint_uri": "/echo",
                            "batch_max_size": 1,
                            "ssl_verify": false
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 27: the log is delivered when ssl_verify is false
--- request
GET /hello
--- response_body
hello world
--- no_error_log
certificate host mismatch
failed to process entries
--- wait: 2



=== TEST 28: structured_metadata schema
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.loki-logger")
            local cases = {
                {endpoint_addrs = {"http://127.0.0.1:8199"},
                 structured_metadata = {trace_id = "$http_x_trace_id"}},
                {endpoint_addrs = {"http://127.0.0.1:8199"}, structured_metadata = "trace_id"},
                {endpoint_addrs = {"http://127.0.0.1:8199"}, structured_metadata = {trace_id = ""}},
            }

            for _, case in ipairs(cases) do
                local ok, err = plugin.check_schema(case)
                ngx.say(ok and "done" or err)
            end
        }
    }
--- response_body
done
property "structured_metadata" validation failed: wrong type: expected object, got string
property "structured_metadata" validation failed: failed to validate trace_id (matching ".*"): string too short, expected at least 1, got 0



=== TEST 29: setup route (with structured_metadata)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "loki-logger": {
                            "endpoint_addrs": ["http://127.0.0.1:12011"],
                            "endpoint_uri": "/loki/api/v1/push",
                            "structured_metadata": {
                                "client_ip": "$remote_addr",
                                "trace_id": "$http_x_trace_id"
                            },
                            "batch_max_size": 2
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 30: structured metadata is sent per line, empty values are dropped
--- http_config
    server {
        listen 12011;

        location /loki/api/v1/push {
            content_by_lua_block {
                local cjson = require("cjson.safe")
                ngx.req.read_body()
                local body = cjson.decode(ngx.req.get_body_data())

                for _, stream in ipairs(body.streams) do
                    for i, value in ipairs(stream.values) do
                        if value[2]:find("loki_", 1, true) then
                            ngx.log(ngx.ERR, "internal field leaked into log line: ", value[2])
                        end

                        local metadata = value[3]
                        local parts = {}
                        if metadata then
                            local keys = {}
                            for k in pairs(metadata) do
                                keys[#keys + 1] = k
                            end
                            table.sort(keys)
                            for _, k in ipairs(keys) do
                                parts[#parts + 1] = k .. "=" .. metadata[k]
                            end
                        end

                        ngx.log(ngx.WARN, "loki value ", i, ": elements=", #value,
                                " metadata=", table.concat(parts, ","))
                    end
                end

                ngx.status = 204
            }
        }
    }
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local req_headers = {
                { ["x-trace-id"] = "abc123" },
                {},
            }
            for _, headers in ipairs(req_headers) do
                local httpc = http.new()
                local res, err = httpc:request_uri(
                    "http://127.0.0.1:" .. ngx.var.server_port .. "/hello",
                    { headers = headers })
                assert(res, "request failed: " .. (err or ""))
                assert(res.status == 200, "unexpected status: " .. res.status)
            end

            ngx.sleep(1)
            ngx.say("passed")
        }
    }
--- response_body
passed
--- error_log
loki value 1: elements=3 metadata=client_ip=127.0.0.1,trace_id=abc123
loki value 2: elements=3 metadata=client_ip=127.0.0.1
--- no_error_log
internal field leaked into log line



=== TEST 31: no structured_metadata keeps two-element values
--- http_config
    server {
        listen 12011;

        location /loki/api/v1/push {
            content_by_lua_block {
                local cjson = require("cjson.safe")
                ngx.req.read_body()
                local body = cjson.decode(ngx.req.get_body_data())

                for _, stream in ipairs(body.streams) do
                    for i, value in ipairs(stream.values) do
                        ngx.log(ngx.WARN, "loki value ", i, ": elements=", #value)
                    end
                end

                ngx.status = 204
            }
        }
    }
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "loki-logger": {
                            "endpoint_addrs": ["http://127.0.0.1:12011"],
                            "batch_max_size": 1
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local http = require("resty.http")
            local httpc = http.new()
            local res, err = httpc:request_uri(
                "http://127.0.0.1:" .. ngx.var.server_port .. "/hello")
            assert(res, "request failed: " .. (err or ""))

            ngx.sleep(1)
            ngx.say("passed")
        }
    }
--- response_body
passed
--- error_log
loki value 1: elements=2
--- no_error_log
elements=3
[error]



=== TEST 32: metadata that resolves to nothing keeps two-element values
--- http_config
    server {
        listen 12011;

        location /loki/api/v1/push {
            content_by_lua_block {
                local cjson = require("cjson.safe")
                ngx.req.read_body()
                local body = cjson.decode(ngx.req.get_body_data())

                for _, stream in ipairs(body.streams) do
                    for i, value in ipairs(stream.values) do
                        ngx.log(ngx.WARN, "loki value ", i, ": elements=", #value,
                                " line=", value[2])
                    end
                end

                ngx.status = 204
            }
        }
    }
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "loki-logger": {
                            "endpoint_addrs": ["http://127.0.0.1:12011"],
                            "structured_metadata": {
                                "trace_id": "$http_x_trace_id"
                            },
                            "batch_max_size": 1
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            -- no x-trace-id header, so trace_id resolves to an empty string
            local http = require("resty.http")
            local httpc = http.new()
            local res, err = httpc:request_uri(
                "http://127.0.0.1:" .. ngx.var.server_port .. "/hello")
            assert(res, "request failed: " .. (err or ""))

            ngx.sleep(1)
            ngx.say("passed")
        }
    }
--- response_body
passed
--- error_log eval
qr/loki value 1: elements=2 line=\{.*"route_id":"1"/
--- no_error_log
elements=3
[error]



=== TEST 33: a log field named loki_structured_metadata stays in the line, also on retry
--- http_config
    server {
        listen 12011;

        location /loki/api/v1/push {
            content_by_lua_block {
                local cjson = require("cjson.safe")
                ngx.req.read_body()
                local body = cjson.decode(ngx.req.get_body_data())

                local state = package.loaded.loki_retry_test
                if not state then
                    state = {pushes = 0}
                    package.loaded.loki_retry_test = state
                end
                state.pushes = state.pushes + 1

                for _, stream in ipairs(body.streams) do
                    for i, value in ipairs(stream.values) do
                        ngx.log(ngx.WARN, "loki push ", state.pushes, " value ", i,
                                ": elements=", #value, " line=", value[2])
                    end
                end

                -- fail the first push so the batch processor retries it
                ngx.status = state.pushes == 1 and 500 or 204
            }
        }
    }
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/plugin_metadata/loki-logger',
                ngx.HTTP_PUT,
                [[{
                    "log_format": {
                        "route_id": "$route_id",
                        "loki_structured_metadata": "custom"
                    }
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "loki-logger": {
                            "endpoint_addrs": ["http://127.0.0.1:12011"],
                            "batch_max_size": 1,
                            "max_retry_count": 1,
                            "retry_delay": 0
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local http = require("resty.http")
            local httpc = http.new()
            local res, err = httpc:request_uri(
                "http://127.0.0.1:" .. ngx.var.server_port .. "/hello")
            assert(res, "request failed: " .. (err or ""))

            ngx.sleep(2)

            t('/apisix/admin/plugin_metadata/loki-logger', ngx.HTTP_DELETE)
            ngx.say("passed")
        }
    }
--- response_body
passed
--- error_log eval
[qr/loki push 1 value 1: elements=2 line=\{.*"loki_structured_metadata":"custom"/,
 qr/loki push 2 value 1: elements=2 line=\{.*"loki_structured_metadata":"custom"/]
--- no_error_log
elements=3
--- timeout: 10
