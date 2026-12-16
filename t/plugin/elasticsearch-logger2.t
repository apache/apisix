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

log_level('debug');
repeat_each(1);
no_long_string();
no_root_location();
no_shuffle();

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!defined $block->request) {
        $block->set_value("request", "GET /t");
    }

});

add_block_preprocessor(sub {
    my ($block) = @_;

    # The plugin no longer logs uri/body; reproduce the observability the
    # tests rely on by wrapping the HTTP client from a test-only hook. This
    # wraps whatever request_uri is in place (the real one or a per-block
    # mock), so it composes with the existing mocks.
    my $log_wrap = <<_EOC_;
    do
        local http = require("resty.http")
        local core = require("apisix.core")
        local _orig_request_uri = http.request_uri
        http.request_uri = function(self, uri, params)
            core.log.info("uri: ", uri, ", body: ", params and params.body or "")
            return _orig_request_uri(self, uri, params)
        end
    end
_EOC_
    $block->set_value("extra_init_by_lua",
                      ($block->extra_init_by_lua // '') . $log_wrap);
});

run_tests();

__DATA__

=== TEST 1: should drop entries when max_pending_entries is exceededA
--- extra_yaml_config
plugins:
  - elasticsearch-logger
--- config
location /t {
    content_by_lua_block {
        local http = require "resty.http"
        local httpc = http.new()
        local data = {
            {
                input = {
                    plugins = {
                        ["elasticsearch-logger"] = {
                            endpoint_addr = "http://127.0.0.1:1234",
                            field = {
                                index = "services"
                            },
                            batch_max_size = 1,
                            timeout = 1,
                            max_retry_count = 10
                        }
                    },
                    upstream = {
                        nodes = {
                            ["127.0.0.1:1980"] = 1
                        },
                        type = "roundrobin"
                    },
                    uri = "/hello",
                },
            },
        }

        local t = require("lib.test_admin").test

        -- Set plugin metadata
        local metadata = {
            log_format = {
                host = "$host",
                ["@timestamp"] = "$time_iso8601",
                client_ip = "$remote_addr"
            },
            max_pending_entries = 1
        }

        local code, body = t('/apisix/admin/plugin_metadata/elasticsearch-logger', ngx.HTTP_PUT, metadata)
        if code >= 300 then
            ngx.status = code
            ngx.say(body)
            return
        end

        -- Create route
        local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, data[1].input)
        if code >= 300 then
            ngx.status = code
            ngx.say(body)
            return
        end

        local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/hello"
        httpc:request_uri(uri, {
            method = "GET",
            keepalive_timeout = 1,
            keepalive_pool = 1,
        })
        httpc:request_uri(uri, {
            method = "GET",
            keepalive_timeout = 1,
            keepalive_pool = 1,
        })
        httpc:request_uri(uri, {
            method = "GET",
            keepalive_timeout = 1,
            keepalive_pool = 1,
        })
        ngx.sleep(2)
        local code, body = t('/apisix/admin/plugin_metadata/elasticsearch-logger', ngx.HTTP_DELETE)
        if not code or code >= 300 then
            ngx.status = code or ngx.HTTP_INTERNAL_SERVER_ERROR
            ngx.say(body)
            return
        end
    }
}
--- error_log
max pending entries limit exceeded. discarding entry
--- timeout: 5



=== TEST 2: set route with header auth
--- config
    location /t {
        content_by_lua_block {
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
                    ["elasticsearch-logger"] = {
                        endpoint_addr = "http://127.0.0.1:9201",
                        field = {
                            index = "services"
                        },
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
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 3: test route (auth success)
--- request
GET /hello
--- wait: 2
--- response_body
hello world
--- error_log
Batch Processor[elasticsearch-logger] successfully processed the entries



=== TEST 4: resolve_index_vars unit test
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.elasticsearch-logger")
            local configs = {
                ["%Y"] = "^\\d{4}$",
                ["%m"] = "^\\d{2}$",
                ["%d"] = "^\\d{2}$",
                ["%Y.%m.%d"] = "^\\d{4}\\.\\d{2}\\.\\d{2}$",
            }

            for format, regex in pairs(configs) do
                local new = plugin._resolve_index_vars("prefix{" .. format .. "}suffix")
                local ok = ngx.re.match(new, "^prefix" .. regex:sub(2, -2) .. "suffix$")
                if not ok then
                   ngx.say("error: " .. new)
                   return
                end
            end
            ngx.say("ok")
        }
    }
--- response_body
ok



=== TEST 5: test date variable in index
--- config
    location /t {
        content_by_lua_block {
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
                    ["elasticsearch-logger"] = {
                        endpoint_addr = "http://127.0.0.1:9201",
                        field = {
                            index = "services-{%Y.%m.%d}"
                        },
                        auth = {
                            username = "elastic",
                            password = "123456"
                        },
                        batch_max_size = 1,
                        inactive_timeout = 1,
                    }
                }
            })

            if code >= 300 then
                ngx.status = code
            end

            local code, _, body = t("/hello")
        }
    }
--- error_log eval
qr/body: \{"index":\{"_index":"services-\d\d\d\d\.\d\d\.\d\d"\}\}/



=== TEST 6: test APISIX variable in index
--- config
    location /t {
        content_by_lua_block {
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
                    ["elasticsearch-logger"] = {
                        endpoint_addr = "http://127.0.0.1:9201",
                        field = {
                            index = "services-$host"
                        },
                        auth = {
                            username = "elastic",
                            password = "123456"
                        },
                        batch_max_size = 1,
                        inactive_timeout = 1,
                    }
                }
            })

            if code >= 300 then
                ngx.status = code
            end

            local code, _, body = t("/hello")
        }
    }
--- error_log eval
qr/body: \{"index":\{"_index":"services-127.0.0.1"\}\}/



=== TEST 7: test both APISIX variable and date variable in index
--- config
    location /t {
        content_by_lua_block {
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
                    ["elasticsearch-logger"] = {
                        endpoint_addr = "http://127.0.0.1:9201",
                        field = {
                            index = "services-$host-{%Y.%m.%d}"
                        },
                        auth = {
                            username = "elastic",
                            password = "123456"
                        },
                        batch_max_size = 1,
                        inactive_timeout = 1,
                    }
                }
            })

            if code >= 300 then
                ngx.status = code
            end

            local code, _, body = t("/hello")
        }
    }
--- error_log eval
qr/body: \{"index":\{"_index":"services-127.0.0.1-\d\d\d\d\.\d\d\.\d\d"\}\}/



=== TEST 8: dynamic index template should not be mutated across requests
--- config
    location /t {
        content_by_lua_block {
            local http = require "resty.http"
            local httpc = http.new()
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
                    ["elasticsearch-logger"] = {
                        endpoint_addr = "http://127.0.0.1:9201",
                        field = {
                            index = "services-$arg_id-{%Y.%m.%d}"
                        },
                        auth = {
                            username = "elastic",
                            password = "123456"
                        },
                        batch_max_size = 1,
                        inactive_timeout = 1,
                    }
                }
            })

            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local port = ngx.var.server_port
            local res, err = httpc:request_uri("http://127.0.0.1:" .. port .. "/hello?id=first", {method = "GET"})
            if not res then
                ngx.say("request 1 failed: ", err)
                return
            end
            res, err = httpc:request_uri("http://127.0.0.1:" .. port .. "/hello?id=second", {method = "GET"})
            if not res then
                ngx.say("request 2 failed: ", err)
                return
            end
            ngx.sleep(2)
            ngx.say("done")
        }
    }
--- response_body
done
--- error_log eval
[qr/body: \{"index":\{"_index":"services-first-\d\d\d\d\.\d\d\.\d\d"\}\}/, qr/body: \{"index":\{"_index":"services-second-\d\d\d\d\.\d\d\.\d\d"\}\}/]
--- timeout: 5



=== TEST 9: ${xx} variable syntax should not trigger time replacement
--- config
    location /t {
        content_by_lua_block {
            local http = require "resty.http"
            local httpc = http.new()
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
                    ["elasticsearch-logger"] = {
                        endpoint_addr = "http://127.0.0.1:9201",
                        field = {
                            index = "services-${arg_id}-{%Y.%m.%d}"
                        },
                        auth = {
                            username = "elastic",
                            password = "123456"
                        },
                        batch_max_size = 1,
                        inactive_timeout = 1,
                    }
                }
            })

            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local port = ngx.var.server_port
            local res, err = httpc:request_uri("http://127.0.0.1:" .. port .. "/hello?id=myservice", {method = "GET"})
            if not res then
                ngx.say("request failed: ", err)
                return
            end
            ngx.sleep(2)
            ngx.say("done")
        }
    }
--- response_body
done
--- error_log eval
qr/body: \{"index":\{"_index":"services-myservice-\d\d\d\d\.\d\d\.\d\d"\}\}/
--- no_error_log
failed to parse time format
--- timeout: 5



=== TEST 10: non-string time format (os.date "*t" returns a table) falls back
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.elasticsearch-logger")
            -- "*t"/"!*t" make os.date return a table instead of a string;
            -- replace_time must reject it rather than stringify a garbage index.
            for _, fmt in ipairs({"*t", "!*t"}) do
                local new = plugin._resolve_index_vars("prefix{" .. fmt .. "}suffix")
                if new ~= "prefixsuffix" then
                    ngx.say("error: " .. new)
                    return
                end
            end
            ngx.say("ok")
        }
    }
--- response_body
ok
--- error_log
failed to parse time format



=== TEST 11: two routes whose clusters run the same Elasticsearch major version
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local function put_route(id, uri, es_conf)
                return t('/apisix/admin/routes/' .. id, ngx.HTTP_PUT, {
                    uri = uri,
                    upstream = {
                        type = "roundrobin",
                        nodes = {
                            ["127.0.0.1:1980"] = 1
                        }
                    },
                    plugins = {
                        ["elasticsearch-logger"] = es_conf
                    }
                })
            end

            -- both clusters are Elasticsearch 8, the second one with authentication
            local code, body = put_route(1, "/hello", {
                endpoint_addrs = {"http://127.0.0.1:9200"},
                field = {
                    index = "route-a-logs"
                },
                batch_max_size = 1,
                inactive_timeout = 1,
            })
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            code, body = put_route(2, "/hello1", {
                endpoint_addrs = {"http://127.0.0.1:9201"},
                field = {
                    index = "route-b-logs"
                },
                auth = {
                    username = "elastic",
                    password = "123456"
                },
                batch_max_size = 1,
                inactive_timeout = 1,
            })
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 12: each route sends its logs to its own cluster with its own credentials
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local json = require("toolkit.json")

            -- the routes only shared a processor when both clusters reported the
            -- same major version, so check that this still holds for the CI services
            local function major_version(uri, headers)
                local res, err = http.new():request_uri(uri, {headers = headers})
                if not res or res.status ~= 200 then
                    return nil, err or res.status
                end
                return json.decode(res.body).version.number:match("^(%d+)%.")
            end
            local version_a, err_a = major_version("http://127.0.0.1:9200")
            local version_b, err_b = major_version("http://127.0.0.1:9201", {
                Authorization = "Basic " .. ngx.encode_base64("elastic:123456")
            })
            if not version_a or version_a ~= version_b then
                ngx.say("the clusters do not run the same major version: ",
                        version_a or err_a, " and ", version_b or err_b)
                return
            end

            local base = "http://127.0.0.1:" .. ngx.var.server_port
            -- the first route's batch processor exists by the time the second logs; the
            -- second round runs once both confs have been probed
            for _ = 1, 2 do
                for _, uri in ipairs({"/hello", "/hello1"}) do
                    local httpc = http.new()
                    local res, err = httpc:request_uri(base .. uri)
                    if not res or res.status ~= 200 then
                        ngx.say("request to ", uri, " failed: ", err or res.status)
                        return
                    end
                    ngx.sleep(0.5)
                end
            end
            ngx.sleep(1)
            ngx.say("done")
        }
    }
--- response_body
done
--- error_log
uri: http://127.0.0.1:9200/_bulk, body: {"index":{"_index":"route-a-logs"}}
uri: http://127.0.0.1:9201/_bulk, body: {"index":{"_index":"route-b-logs"}}
--- no_error_log
uri: http://127.0.0.1:9200/_bulk, body: {"index":{"_index":"route-b-logs"}}
failed to get Elasticsearch version
failed to process entries
--- grep_error_log eval
qr/uri: http:\/\/127\.0\.0\.1:920[01], body:/
--- grep_error_log_out
uri: http://127.0.0.1:9200, body:
uri: http://127.0.0.1:9201, body:
uri: http://127.0.0.1:9200, body:
uri: http://127.0.0.1:9201, body:
--- timeout: 8



=== TEST 13: a route whose credentials the cluster rejects
--- config
    location /t {
        content_by_lua_block {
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
                    ["elasticsearch-logger"] = {
                        endpoint_addrs = {"http://127.0.0.1:9201"},
                        field = {
                            index = "services"
                        },
                        auth = {
                            username = "elastic",
                            password = "wrong-password"
                        },
                        batch_max_size = 1,
                    }
                }
            })
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 14: a version probe that failed is not repeated for every request and batch
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/hello"
            for _ = 1, 3 do
                local httpc = http.new()
                local res, err = httpc:request_uri(uri)
                if not res or res.status ~= 200 then
                    ngx.say("request failed: ", err or res.status)
                    return
                end
                -- each entry is sent in a batch of its own, from a timer; let it end
                -- before the next one starts
                ngx.sleep(1)
            end
            ngx.say("done")
        }
    }
--- response_body
done
--- grep_error_log eval
qr/failed to get Elasticsearch version/
--- grep_error_log_out
failed to get Elasticsearch version
--- timeout: 10



=== TEST 15: a route on Elasticsearch 6 whose version probe takes a while
--- config
    location /t {
        content_by_lua_block {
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
                    ["elasticsearch-logger"] = {
                        -- Elasticsearch 6 behind the locations of the next block
                        endpoint_addrs = {"http://127.0.0.1:1984/es6"},
                        field = {
                            index = "services"
                        },
                        auth = {
                            username = "elastic",
                            password = "123456"
                        },
                        batch_max_size = 1,
                    }
                }
            })
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 16: requests that come while the first version probe is in flight are logged with `_type`
--- config
    location = /es6 {
        # the version probe answers after two seconds
        access_by_lua_block {
            ngx.sleep(2)
        }
        proxy_pass http://127.0.0.1:9501/;
    }
    location /es6/ {
        proxy_pass http://127.0.0.1:9501/;
    }
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/hello"
            ngx.update_time()
            local start = ngx.now()
            local threads = {}
            for i = 1, 3 do
                threads[i] = ngx.thread.spawn(function()
                    local res, err = http.new():request_uri(uri)
                    return res and res.status, err
                end)
            end
            for i = 1, 3 do
                local _, status, err = ngx.thread.wait(threads[i])
                if status ~= 200 then
                    ngx.say("request failed: ", status or err)
                    return
                end
            end
            ngx.update_time()
            if ngx.now() - start >= 2 then
                ngx.say("the requests waited for the version probe")
                return
            end
            -- Elasticsearch 6 rejects a bulk request whose action line lacks `_type`
            ngx.sleep(4)
            ngx.say("done")
        }
    }
--- response_body
done
--- grep_error_log eval
qr/successfully processed the entries/
--- grep_error_log_out
successfully processed the entries
successfully processed the entries
successfully processed the entries
--- error_log
"_type":"_doc"
--- no_error_log
failed to process entries
{"index":{"_index":"services"}}
--- timeout: 12



=== TEST 17: a route on Elasticsearch 6 that rejects requests before elasticsearch-logger's access phase
--- config
    location /t {
        content_by_lua_block {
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
                    ["key-auth"] = {},
                    ["elasticsearch-logger"] = {
                        endpoint_addrs = {"http://127.0.0.1:9501"},
                        field = {
                            index = "services"
                        },
                        auth = {
                            username = "elastic",
                            password = "123456"
                        },
                        batch_max_size = 1,
                    }
                }
            })
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 18: a request rejected before the access phase is logged with `_type`
--- request
GET /hello
--- error_code: 401
--- wait: 2
--- error_log
successfully processed the entries
"_type":"_doc"
--- no_error_log
failed to process entries
{"index":{"_index":"services"}}



=== TEST 19: a route whose body expressions match an exact IPv6 address
--- config
    location /t {
        content_by_lua_block {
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
                    ["elasticsearch-logger"] = {
                        endpoint_addrs = {"http://127.0.0.1:9200"},
                        field = {
                            index = "services"
                        },
                        include_req_body = true,
                        include_req_body_expr = {
                            {"remote_addr", "ipmatch", {"127.0.0.1", "::1"}}
                        },
                        include_resp_body = true,
                        include_resp_body_expr = {
                            {"remote_addr", "ipmatch", {"127.0.0.1", "::1"}}
                        },
                        batch_max_size = 1,
                    }
                }
            })
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 20: such a route is logged with both bodies, and the rest of the log phase runs
--- request
POST /hello
ipv6-expr-req-body
--- response_body
hello world
--- wait: 2
--- error_log
successfully processed the entries
"body":"ipv6-expr-req-body"
"body":"hello world\n"
--- no_error_log
failed to run log_by_lua
attempt to compare
failed to process entries



=== TEST 21: a route that logs only requests with ?log=yes
--- config
    location /t {
        content_by_lua_block {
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
                    ["elasticsearch-logger"] = {
                        endpoint_addrs = {"http://127.0.0.1:9200"},
                        field = {
                            index = "services"
                        },
                        match = {
                            {
                                {"arg_log", "==", "yes"}
                            }
                        },
                        batch_max_size = 1,
                    }
                }
            })
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 22: a request that `match` leaves out is not sent
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/hello"
            for _, query in ipairs({"", "?log=yes"}) do
                local res, err = http.new():request_uri(uri .. query)
                if not res or res.status ~= 200 then
                    ngx.say("request failed: ", err or res.status)
                    return
                end
            end
            ngx.sleep(1)
            ngx.say("done")
        }
    }
--- response_body
done
--- grep_error_log eval
qr/uri: http:\/\/127.0.0.1:9200\/_bulk/
--- grep_error_log_out
uri: http://127.0.0.1:9200/_bulk
--- no_error_log
failed to process entries



=== TEST 23: a route on Elasticsearch 6 that sends three entries per batch
--- config
    location /t {
        content_by_lua_block {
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
                    ["elasticsearch-logger"] = {
                        endpoint_addrs = {"http://127.0.0.1:9501"},
                        field = {
                            index = "services"
                        },
                        auth = {
                            username = "elastic",
                            password = "123456"
                        },
                        batch_max_size = 3,
                    }
                }
            })
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 24: every action line of a batch of three carries `_type`
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/hello"
            for _ = 1, 3 do
                local res, err = http.new():request_uri(uri)
                if not res or res.status ~= 200 then
                    ngx.say("request failed: ", err or res.status)
                    return
                end
            end
            ngx.sleep(2)
            ngx.say("done")
        }
    }
--- response_body
done
--- grep_error_log eval
qr/successfully processed the entries/
--- grep_error_log_out
successfully processed the entries
--- no_error_log
failed to process entries
{"index":{"_index":"services"}}



=== TEST 25: a route whose conf holds a JSON null
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            -- the null is the operand of the expression: read the body only when the
            -- request has an X-Debug header
            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [=[{
                "uri": "/hello",
                "upstream": {
                    "type": "roundrobin",
                    "nodes": {
                        "127.0.0.1:1980": 1
                    }
                },
                "plugins": {
                    "elasticsearch-logger": {
                        "endpoint_addrs": ["http://127.0.0.1:9200"],
                        "field": {
                            "index": "services"
                        },
                        "include_req_body": true,
                        "include_req_body_expr": [["http_x_debug", "~=", null]],
                        "batch_max_size": 1
                    }
                }
            }]=])
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 26: such a route is logged, and the rest of the log phase runs
--- request
GET /hello
--- response_body
hello world
--- wait: 2
--- error_log eval
[qr/successfully processed the entries/,
qr/init plugin-level conf version: \d+ while logging request, client: /]
--- no_error_log
failed to run log_by_lua
is not supported by JSON
failed to process entries



=== TEST 27: a route on Elasticsearch 6 whose first version probe fails transiently
--- config
    location /t {
        content_by_lua_block {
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
                    ["elasticsearch-logger"] = {
                        endpoint_addrs = {"http://127.0.0.1:1984/es6-flaky"},
                        field = {
                            index = "services"
                        },
                        auth = {
                            username = "elastic",
                            password = "123456"
                        },
                        batch_max_size = 1,
                    }
                }
            })
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 28: Elasticsearch 6 recovers after a transient version probe failure with bounded backoff
--- http_config
    lua_shared_dict es_probe_test 1m;
--- config
    location = /es6-flaky {
        access_by_lua_block {
            local dict = ngx.shared.es_probe_test
            local n = dict:incr("es6_probes", 1, 0)
            if n == 1 then
                ngx.status = 503
                ngx.say("temporarily unavailable")
                return ngx.exit(ngx.HTTP_OK)
            end
        }
        proxy_pass http://127.0.0.1:9501/;
    }
    location /es6-flaky/ {
        proxy_pass http://127.0.0.1:9501/;
    }
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/hello"
            local dict = ngx.shared.es_probe_test

            -- 1st request: initial version probe gets 503, bulk fails on ES 6
            local res, err = http.new():request_uri(uri)
            if not res or res.status ~= 200 then
                ngx.say("request 1 failed: ", err or res.status)
                return
            end
            ngx.sleep(0.3)

            -- 2nd request within backoff window: must not re-probe
            res, err = http.new():request_uri(uri)
            if not res or res.status ~= 200 then
                ngx.say("request 2 failed: ", err or res.status)
                return
            end
            ngx.sleep(0.3)
            local probes_during_backoff = dict:get("es6_probes") or 0

            -- Wait past the 1s base backoff, then 3rd request probes and succeeds
            ngx.sleep(0.8)
            res, err = http.new():request_uri(uri)
            if not res or res.status ~= 200 then
                ngx.say("request 3 failed: ", err or res.status)
                return
            end
            ngx.sleep(1.0)

            -- 4th request uses the cached major version without probing again
            res, err = http.new():request_uri(uri)
            if not res or res.status ~= 200 then
                ngx.say("request 4 failed: ", err or res.status)
                return
            end
            ngx.sleep(1.0)

            ngx.say("probes_during_backoff: ", probes_during_backoff)
            ngx.say("probes_total: ", dict:get("es6_probes") or 0)
        }
    }
--- response_body
probes_during_backoff: 1
probes_total: 2
--- grep_error_log eval
qr/failed to get Elasticsearch version|successfully processed the entries/
--- grep_error_log_out
failed to get Elasticsearch version
successfully processed the entries
successfully processed the entries
--- error_log
"_type":"_doc"
--- timeout: 12



=== TEST 29: a route on Elasticsearch 8 whose version probe always returns 503
--- config
    location /t {
        content_by_lua_block {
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
                    ["elasticsearch-logger"] = {
                        endpoint_addrs = {"http://127.0.0.1:1984/es8-no-probe"},
                        field = {
                            index = "services"
                        },
                        batch_max_size = 1,
                    }
                }
            })
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 30: Elasticsearch 8 stops retrying version probes once a bulk write succeeds
--- http_config
    lua_shared_dict es_probe_test 1m;
--- config
    location = /es8-no-probe {
        content_by_lua_block {
            local dict = ngx.shared.es_probe_test
            dict:incr("es8_probes", 1, 0)
            ngx.status = 503
            ngx.say("probe blocked")
        }
    }
    location /es8-no-probe/ {
        proxy_pass http://127.0.0.1:9200/;
    }
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/hello"
            local dict = ngx.shared.es_probe_test

            for i = 1, 3 do
                local res, err = http.new():request_uri(uri)
                if not res or res.status ~= 200 then
                    ngx.say("request ", i, " failed: ", err or res.status)
                    return
                end
                ngx.sleep(1.2)
            end
            ngx.say("probes_total: ", dict:get("es8_probes") or 0)
        }
    }
--- response_body
probes_total: 1
--- grep_error_log eval
qr/failed to get Elasticsearch version|successfully processed the entries/
--- grep_error_log_out
failed to get Elasticsearch version
successfully processed the entries
successfully processed the entries
successfully processed the entries
--- timeout: 10



=== TEST 31: a route on Elasticsearch 6 whose first bulk response returns 200 without `errors`
--- config
    location /t {
        content_by_lua_block {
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
                    ["elasticsearch-logger"] = {
                        endpoint_addrs = {"http://127.0.0.1:1984/es6-unconfirmed-bulk"},
                        field = {
                            index = "services"
                        },
                        auth = {
                            username = "elastic",
                            password = "123456"
                        },
                        batch_max_size = 1,
                    }
                }
            })
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 32: a 200 bulk response without `errors == false` keeps probing, and `_type` resumes after recovery
--- http_config
    lua_shared_dict es_probe_test 1m;
--- config
    location = /es6-unconfirmed-bulk {
        access_by_lua_block {
            local dict = ngx.shared.es_probe_test
            local n = dict:incr("unconfirmed_probes", 1, 0)
            if n == 1 then
                ngx.status = 503
                ngx.say("temporarily unavailable")
                return ngx.exit(ngx.HTTP_OK)
            end
        }
        proxy_pass http://127.0.0.1:9501/;
    }
    location = /es6-unconfirmed-bulk/_bulk {
        access_by_lua_block {
            ngx.req.read_body()
            local body = ngx.req.get_body_data() or ""
            local action_line = body:match("^([^\n]+)") or "{}"
            local dict = ngx.shared.es_probe_test
            local n = dict:incr("unconfirmed_bulks", 1, 0)
            dict:set("bulk_action_" .. n, action_line)
            if n == 1 then
                ngx.header["Content-Type"] = "application/json"
                ngx.say("{}")
                return ngx.exit(ngx.HTTP_OK)
            end
        }
        proxy_pass http://127.0.0.1:9501/_bulk;
    }
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local json = require("toolkit.json")
            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/hello"
            local dict = ngx.shared.es_probe_test

            -- 1st request: initial probe returns 503; bulk returns 200 with `{}` (no `errors` field)
            local res, err = http.new():request_uri(uri)
            if not res or res.status ~= 200 then
                ngx.say("request 1 failed: ", err or res.status)
                return
            end
            ngx.sleep(1.2)

            -- 2nd request after backoff: probe retries and discovers ES 6, restoring `_type`
            res, err = http.new():request_uri(uri)
            if not res or res.status ~= 200 then
                ngx.say("request 2 failed: ", err or res.status)
                return
            end
            ngx.sleep(0.8)

            -- 3rd request: uses cached ES 6 version without probing again and keeps `_type`
            res, err = http.new():request_uri(uri)
            if not res or res.status ~= 200 then
                ngx.say("request 3 failed: ", err or res.status)
                return
            end
            ngx.sleep(0.8)

            local function action_type(idx)
                local raw = dict:get("bulk_action_" .. idx)
                if not raw then
                    return "missing"
                end
                local decoded = json.decode(raw)
                return tostring(decoded and decoded.index and decoded.index._type)
            end

            ngx.say("probes_total: ", dict:get("unconfirmed_probes") or 0)
            ngx.say("bulks_total: ", dict:get("unconfirmed_bulks") or 0)
            ngx.say("bulk_1_type: ", action_type(1))
            ngx.say("bulk_2_type: ", action_type(2))
            ngx.say("bulk_3_type: ", action_type(3))
        }
    }
--- response_body
probes_total: 2
bulks_total: 3
bulk_1_type: nil
bulk_2_type: _doc
bulk_3_type: _doc
--- grep_error_log eval
qr/failed to get Elasticsearch version|successfully processed the entries/
--- grep_error_log_out
failed to get Elasticsearch version
successfully processed the entries
successfully processed the entries
successfully processed the entries
--- no_error_log
failed to process entries
--- timeout: 12
