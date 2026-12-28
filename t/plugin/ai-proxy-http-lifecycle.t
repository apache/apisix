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
no_shuffle();

add_block_preprocessor(sub {
    my ($block) = @_;

    my $http_config = $block->http_config // <<'_EOC_';
    server {
        listen 16738;
        default_type 'application/json';

        location /openapi.json {
            content_by_lua_block {
                ngx.say('{"openapi":"3.0.0","info":{"title":"t","version":"1"},"paths":{}}')
            }
        }

        location /empty-sse {
            content_by_lua_block {
                ngx.header["Content-Type"] = "text/event-stream"
                ngx.flush(true)
            }
        }

        location /v1/chat/completions {
            content_by_lua_block {
                local json = require("cjson.safe")
                ngx.req.read_body()
                local body = ngx.req.get_body_data() or ""
                local headers = ngx.req.get_headers()
                local leaked = {}
                local forbidden = {
                    "transfer-encoding",
                    "accept-encoding",
                    "keep-alive",
                    "proxy-connection",
                    "proxy-authorization",
                    "proxy-authenticate",
                    "te",
                    "trailer",
                    "upgrade",
                    "http2-settings",
                    "expect",
                }
                for _, name in ipairs(forbidden) do
                    if headers[name] ~= nil then
                        leaked[#leaked + 1] = name
                    end
                end
                table.sort(leaked)
                local auth_hdr = tostring(headers["authorization"] or "")
                local x_api_key = tostring(headers["x-api-key"] or "none")
                local ua = tostring(headers["user-agent"] or "")
                local decoded = json.decode(body) or {}
                local first_msg = decoded.messages and decoded.messages[1]
                                  and decoded.messages[1].content or ""
                ngx.say(json.encode({
                    conn_req = tonumber(ngx.var.connection_requests),
                    conn_hdr = tostring(headers["connection"] or "none"),
                    host_hdr = tostring(headers["host"] or ""),
                    auth_hdr = auth_hdr,
                    x_api_key = x_api_key,
                    consumer = tostring(headers["x-consumer-username"] or "none"),
                    custom_auth = tostring(headers["x-custom-auth"] or "none"),
                    ua_resty = ua:find("lua-resty-http", 1, true) ~= nil,
                    cl_match = tonumber(headers["content-length"]) == #body,
                    first_msg = tostring(first_msg),
                    model = tostring(decoded.model or ""),
                    temp = tonumber(decoded.temperature) or 0,
                    leaked = table.concat(leaked, ","),
                    choices = {
                        {
                            index = 0,
                            message = {
                                role = "assistant",
                                content = "auth=" .. auth_hdr
                                    .. "|x_api_key=" .. x_api_key,
                            },
                            finish_reason = "stop",
                        },
                    },
                }))
            }
        }
    }
_EOC_

    my $stream_server_config = $block->stream_server_config // <<'_EOC_';
    lua_socket_log_errors off;
    content_by_lua_block {
        local json = require("cjson.safe")
        local sock = assert(ngx.req.socket(true))
        sock:settimeout(5000)
        local served = 0

        while true do
            local req_line = sock:receive("*l")
            if not req_line then
                return
            end
            if not req_line:match("^[A-Z]+ /%S* HTTP/1%.1$") then
                sock:send("HTTP/1.1 400 Bad Request Line\r\n"
                          .. "Content-Length: 0\r\n\r\n")
                return
            end
            local q = req_line:match("%?(%S*)")
            local args = q and ngx.decode_args(q) or {}
            local cl = 0
            local expect_hdr = ""
            while true do
                local line = sock:receive("*l")
                if not line or line == "" then
                    break
                end
                local lower = line:lower()
                local m = lower:match("^content%-length:%s*(%d+)")
                if m then
                    cl = tonumber(m) or 0
                end
                local ex = lower:match("^expect:%s*(.*)$")
                if ex then
                    expect_hdr = ex
                end
            end

            local mode = tostring(args.mode or "")
            local premature_body = false
            local got_body = false

            if expect_hdr ~= "100-continue" and cl > 0 then
                local data = sock:receive(cl)
                if not data then
                    return
                end
                got_body = (#data == cl)
            end

            if mode == "expect_103_100_100" then
                sock:settimeout(25)
                if sock:receive(1) then
                    premature_body = true
                end
                sock:settimeout(5000)
                if not sock:send("HTTP/1.1 103 Early Hints\r\n"
                                 .. "X-Interim: 1\r\n\r\n") then
                    return
                end
                sock:settimeout(25)
                if sock:receive(1) then
                    premature_body = true
                end
                sock:settimeout(5000)
                if not sock:send("HTTP/1.1 100 Continue\r\n\r\n") then
                    return
                end
                if cl > 0 and not premature_body then
                    local data = sock:receive(cl)
                    got_body = (data ~= nil and #data == cl)
                end
                if not sock:send("HTTP/1.1 100 Continue\r\n\r\n") then
                    return
                end

            elseif mode == "expect_100" then
                if not sock:send("HTTP/1.1 100 Continue\r\n\r\n") then
                    return
                end
                if cl > 0 then
                    local data = sock:receive(cl)
                    got_body = (data ~= nil and #data == cl)
                end

            elseif mode == "expect_direct_200" then
                -- Skip 100 Continue and answer 200 directly; body remains unsent
                got_body = false

            elseif mode == "expect_9_interims" then
                if not sock:send("HTTP/1.1 100 Continue\r\n\r\n") then
                    return
                end
                if cl > 0 then
                    local data = sock:receive(cl)
                    got_body = (data ~= nil and #data == cl)
                end
                for _ = 1, 8 do
                    if not sock:send("HTTP/1.1 103 Early Hints\r\n\r\n") then
                        return
                    end
                end

            elseif mode == "slow_first_103" then
                ngx.sleep(0.035)
                if not sock:send("HTTP/1.1 103 Early Hints\r\n") then
                    return
                end
                ngx.sleep(0.035)
                if not sock:send("Link: </a.js>; rel=preload\r\n") then
                    return
                end
                ngx.sleep(0.045)
                if not sock:send("Link: </b.js>; rel=preload\r\n") then
                    return
                end
                ngx.sleep(0.350)
                if not sock:send("\r\nHTTP/1.1 200 OK\r\n"
                                 .. "Content-Length: 2\r\n\r\n{}") then
                    return
                end
                goto NEXT_REQ

            elseif mode == "slow_headers" then
                ngx.sleep(0.035)
                if not sock:send("HTTP/1.1 103 Early Hints\r\n\r\n") then
                    return
                end
                ngx.sleep(0.035)
                if not sock:send("HTTP/1.1 200 OK\r\n") then
                    return
                end
                ngx.sleep(0.055)
                local payload = '{"slow":true}'
                if not sock:send("Content-Type: application/json\r\n"
                                 .. "Content-Length: " .. #payload .. "\r\n\r\n"
                                 .. payload) then
                    return
                end
                goto NEXT_REQ

            elseif mode == "101_keep_open" then
                if not sock:send("HTTP/1.1 101 Switching Protocols\r\n"
                                 .. "Upgrade: websocket\r\n"
                                 .. "Connection: Upgrade\r\n\r\n") then
                    return
                end
                goto NEXT_REQ

            elseif args.raw_status then
                if not sock:send("HTTP/1.1 " .. tostring(args.raw_status)
                                 .. "\r\n\r\n") then
                    return
                end
                goto NEXT_REQ

            else
                local interim = tonumber(args.interim) or 100
                local count = tonumber(args.count) or 0
                local code_str = string.format("%03d", interim)
                for _ = 1, count do
                    local ok = sock:send("HTTP/1.1 " .. code_str
                                         .. " Interim\r\nX-Interim: true\r\n\r\n")
                    if not ok then
                        return
                    end
                    if interim == 101 then
                        goto NEXT_REQ
                    end
                end
            end

            served = served + 1
            local payload = json.encode({
                id = tostring(args.id or ""),
                conn_req = served,
                premature_body = premature_body,
                got_body = got_body,
            })

            if mode == "chunked_ok" then
                local hex = string.format("%x", #payload)
                if not sock:send("HTTP/1.1 200 OK\r\n"
                                 .. "Content-Type: application/json\r\n"
                                 .. "Transfer-Encoding: chunked\r\n\r\n"
                                 .. hex .. "\r\n" .. payload .. "\r\n"
                                 .. "0\r\n\r\n") then
                    return
                end

            elseif mode == "chunked_undeclared_trailer" then
                local hex = string.format("%x", #payload)
                if not sock:send("HTTP/1.1 200 OK\r\n"
                                 .. "Content-Type: application/json\r\n"
                                 .. "Transfer-Encoding: chunked\r\n\r\n"
                                 .. hex .. "\r\n" .. payload .. "\r\n"
                                 .. "0\r\nX-Checksum: abc\r\n\r\n") then
                    return
                end

            elseif mode == "chunked_declared_trailer" then
                local hex = string.format("%x", #payload)
                if not sock:send("HTTP/1.1 200 OK\r\n"
                                 .. "Content-Type: application/json\r\n"
                                 .. "Trailer: X-Checksum\r\n"
                                 .. "Transfer-Encoding: chunked\r\n\r\n"
                                 .. hex .. "\r\n" .. payload .. "\r\n"
                                 .. "0\r\nX-Checksum: abc\r\n\r\n") then
                    return
                end

            elseif mode == "chunked_bare_lf" then
                if not sock:send("HTTP/1.1 200 OK\r\n"
                                 .. "Content-Type: application/json\r\n"
                                 .. "Transfer-Encoding: chunked\r\n\r\n"
                                 .. "2\r\n{}\r\n0\n\r\n") then
                    return
                end
                goto NEXT_REQ

            elseif mode == "chunked_bad_crlf" then
                if not sock:send("HTTP/1.1 200 OK\r\n"
                                 .. "Content-Type: application/json\r\n"
                                 .. "Transfer-Encoding: chunked\r\n\r\n"
                                 .. "5\r\n{\"a\":XX0\r\n\r\n") then
                    return
                end
                goto NEXT_REQ

            elseif mode == "resp_multi_conn_close" then
                if not sock:send("HTTP/1.1 200 OK\r\n"
                                 .. "Content-Type: application/json\r\n"
                                 .. "Connection: keep-alive\r\n"
                                 .. "Connection: close\r\n"
                                 .. "Content-Length: " .. #payload .. "\r\n\r\n"
                                 .. payload) then
                    return
                end

            else
                if not sock:send("HTTP/1.1 200 OK\r\n"
                                 .. "Content-Type: application/json\r\n"
                                 .. "Content-Length: " .. #payload .. "\r\n\r\n"
                                 .. payload) then
                    return
                end
            end

            ::NEXT_REQ::
        end
    }
_EOC_

    $block->set_value("http_config", $http_config);
    $block->set_value("stream_conf_enable", 1);
    $block->set_value("stream_server_config", $stream_server_config);

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }
    if (!$block->no_error_log && !$block->error_log) {
        $block->set_value("no_error_log", "[error]\n[alert]");
    }
});

run_tests;

__DATA__

=== TEST 1: construct_forward_headers, Host resolution precedence, and convert_headers invariants
--- config
    location /t {
        content_by_lua_block {
            local http = require("apisix.plugins.ai-transport.http")
            local conv = require(
                "apisix.plugins.ai-protocols.converters.anthropic-messages-to-openai-chat")
            local provider = require("apisix.plugins.ai-providers.openai-compatible")

            local headers = http.construct_forward_headers({
                Authorization = "Bearer configured",
                Host = "custom.vhost.internal",
                ["Content-Type"] = "text/plain",
                ["X-Custom-Auth"] = "ok",
                ["Transfer-Encoding"] = "chunked",
                ["Content-Length"] = "99",
                ["Accept-Encoding"] = "gzip",
            }, {
                Host = "client.gateway.local",
                ["Content-Length"] = "12",
                ["Transfer-Encoding"] = "chunked",
                ["Accept-Encoding"] = "br",
                Connection = "close, Upgrade, HTTP2-Settings, X-Consumer-Username",
                ["Keep-Alive"] = "timeout=5",
                ["Proxy-Connection"] = "keep-alive",
                ["Proxy-Authorization"] = "Basic secret",
                ["Proxy-Authenticate"] = "Basic",
                TE = "trailers",
                Trailer = "X-Checksum",
                Upgrade = "h2c",
                ["HTTP2-Settings"] = "AAMAAABkAAQAAP__",
                Expect = "100-Continue",
                ["X-Consumer-Username"] = "alice",
                ["X-App"] = "1",
            })

            local must_drop = {
                "content-length", "transfer-encoding", "accept-encoding",
                "connection", "keep-alive", "proxy-connection",
                "proxy-authorization", "proxy-authenticate",
                "te", "trailer", "upgrade", "http2-settings", "expect",
            }
            for _, h in ipairs(must_drop) do
                assert(headers[h] == nil, "leaked header: " .. h)
            end

            assert(headers["host"] == "custom.vhost.internal", "auth.header.Host lost")
            assert(headers["authorization"] == "Bearer configured", "auth lost")
            assert(headers["x-custom-auth"] == "ok", "x-custom-auth lost")
            assert(headers["x-consumer-username"] == "alice", "trusted header lost")
            assert(headers["x-app"] == "1", "app header lost")
            assert(headers["content-type"] == "application/json", "content-type wrong")

            -- Configured Connection/Expect/Host in auth.header are preserved
            local configured = http.construct_forward_headers({
                Connection = "close",
                Expect = "100-continue",
                Host = "configured.example",
            }, {
                Host = "client.gateway.local",
                Connection = "X-Consumer-Username",
                ["X-Consumer-Username"] = "alice",
            })
            assert(configured.connection == "close")
            assert(configured.expect == "100-continue")
            assert(configured.host == "configured.example")
            assert(configured["x-consumer-username"] == "alice")

            -- Without auth.header.Host, opts.host_header supplies default Host;
            -- with auth.header.Host, operator Host wins over opts.host_header.
            local p_default = assert(provider:build_request({}, {}, {
                endpoint = "http://127.0.0.1:16738/chat",
                auth = {header = {Authorization = "Bearer k"}},
                host_header = "resolved.example",
                client_headers = {Host = "client.gateway.local"},
            }))
            assert(p_default.headers.Host == "resolved.example")
            assert(p_default.headers.host == nil)

            local p_override = assert(provider:build_request({}, {}, {
                endpoint = "http://127.0.0.1:16738/chat",
                auth = {header = {Host = "configured.example"}},
                host_header = "resolved.example",
                client_headers = {Host = "client.gateway.local"},
            }))
            assert(p_override.headers.host == "configured.example")
            assert(p_override.headers.Host == nil)

            -- Repeated x-api-key table converted when Authorization is absent
            local h3 = {["x-api-key"] = {"sk-ant-1", "sk-ant-2"}}
            conv.convert_headers(h3)
            assert(h3["authorization"] == "Bearer sk-ant-1")
            assert(h3["x-api-key"] == nil)

            -- Existing Authorization is preserved and mixed-case keys are cleaned
            local h4 = {
                Authorization = "Bearer configured",
                ["X-Api-Key"] = {"first", "second"},
                ["Anthropic-Version"] = "2023-06-01",
                ["X-Stainless-OS"] = "Linux",
            }
            conv.convert_headers(h4)
            assert(h4.Authorization == "Bearer configured")
            assert(h4.authorization == nil)
            assert(h4["X-Api-Key"] == nil and h4["x-api-key"] == nil)
            assert(h4["Anthropic-Version"] == nil and h4["X-Stainless-OS"] == nil)

            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 2: create static test routes and wait for config sync
--- config
    location /t {
        content_by_lua_block {
            local admin = require("lib.test_admin")
            local t = admin.test
            local json = require("toolkit.json")

            local endpoint_chat = "http://127.0.0.1:16738/v1/chat/completions"
            local endpoint_raw = "http://127.0.0.1:1985"
            local rewrite_file_fn = [[return function()
                local f = "/tmp/apisix_ai_body_rewrite.json"
                local fh = assert(io.open(f, "wb"))
                fh:write('{"model":"file-m","messages":[{"role":"user","content":"from-file"}]}')
                fh:close()
                ngx.req.read_body()
                ngx.req.set_body_file(f, true)
            end]]
            local rewrite_scalar_fn = [[return function()
                ngx.req.read_body()
                ngx.req.set_body_data("123")
            end]]

            local routes = {
                ai_ka = {
                    uri = "/ai-ka",
                    plugins = {
                        ["ai-proxy"] = {
                            provider = "openai-compatible",
                            auth = {
                                header = {
                                    Authorization = "Bearer secret",
                                    ["X-Custom-Auth"] = "from-auth",
                                },
                            },
                            keepalive = true,
                            override = {endpoint = endpoint_chat},
                            ssl_verify = false,
                        },
                    },
                },
                ai_host = {
                    uri = "/ai-host",
                    plugins = {
                        ["ai-proxy"] = {
                            provider = "openai-compatible",
                            auth = {
                                header = {
                                    Authorization = "Bearer secret",
                                    Host = "custom.llm.internal",
                                },
                            },
                            keepalive = true,
                            override = {endpoint = endpoint_chat},
                            ssl_verify = false,
                        },
                    },
                },
                ai_noka = {
                    uri = "/ai-noka",
                    plugins = {
                        ["ai-proxy"] = {
                            provider = "openai-compatible",
                            auth = {header = {Authorization = "Bearer secret"}},
                            keepalive = false,
                            override = {endpoint = endpoint_chat},
                            ssl_verify = false,
                        },
                    },
                },
                ai_conn_close = {
                    uri = "/ai-conn-close",
                    plugins = {
                        ["ai-proxy"] = {
                            provider = "openai-compatible",
                            auth = {
                                header = {
                                    Authorization = "Bearer k",
                                    Connection = "close",
                                },
                            },
                            keepalive = true,
                            override = {endpoint = endpoint_raw},
                            ssl_verify = false,
                        },
                    },
                },
                ai_empty_sse = {
                    uri = "/ai-empty-sse",
                    plugins = {
                        ["ai-proxy"] = {
                            provider = "openai-compatible",
                            auth = {header = {Authorization = "Bearer secret"}},
                            keepalive = true,
                            streaming_flush_interval_ms = 10,
                            override = {
                                endpoint = "http://127.0.0.1:16738/empty-sse",
                            },
                            ssl_verify = false,
                        },
                    },
                },
                ai_conv = {
                    uri = "/anthropic/v1/messages",
                    plugins = {
                        ["ai-proxy"] = {
                            provider = "openai-compatible",
                            auth = {header = {["X-Dummy"] = "1"}},
                            override = {endpoint = endpoint_chat},
                            ssl_verify = false,
                        },
                    },
                },
                ai_raw = {
                    uri = "/ai-raw",
                    plugins = {
                        ["ai-proxy"] = {
                            provider = "openai-compatible",
                            auth = {header = {Authorization = "Bearer k"}},
                            keepalive = true,
                            override = {endpoint = endpoint_raw},
                            ssl_verify = false,
                        },
                    },
                },
                ai_expect = {
                    uri = "/ai-expect",
                    plugins = {
                        ["ai-proxy"] = {
                            provider = "openai-compatible",
                            auth = {
                                header = {
                                    Authorization = "Bearer k",
                                    Expect = "100-Continue",
                                },
                            },
                            keepalive = true,
                            override = {endpoint = endpoint_raw},
                            ssl_verify = false,
                        },
                    },
                },
                ai_short_to = {
                    uri = "/ai-short-to",
                    plugins = {
                        ["ai-proxy"] = {
                            provider = "openai-compatible",
                            auth = {header = {Authorization = "Bearer k"}},
                            keepalive = true,
                            timeout = 90,
                            override = {endpoint = endpoint_raw},
                            ssl_verify = false,
                        },
                    },
                },
                ai_rw_file = {
                    uri = "/ai-rw-file",
                    plugins = {
                        ["ai-proxy"] = {
                            provider = "openai-compatible",
                            auth = {header = {Authorization = "Bearer secret"}},
                            options = {temperature = 0.5},
                            override = {endpoint = endpoint_chat},
                            ssl_verify = false,
                        },
                        ["serverless-post-function"] = {
                            phase = "access",
                            functions = {rewrite_file_fn},
                        },
                    },
                },
                ai_rw_scalar = {
                    uri = "/ai-rw-scalar",
                    plugins = {
                        ["ai-proxy"] = {
                            provider = "openai-compatible",
                            auth = {header = {Authorization = "Bearer secret"}},
                            override = {endpoint = endpoint_chat},
                            ssl_verify = false,
                        },
                        ["serverless-post-function"] = {
                            phase = "access",
                            functions = {rewrite_scalar_fn},
                        },
                    },
                },
                ai_tpl_cap = {
                    uri = "/ai-tpl-cap",
                    plugins = {
                        ["ai-prompt-template"] = {
                            templates = {
                                {
                                    name = "short_chat",
                                    template = {
                                        model = "m",
                                        messages = {{role = "user", content = "{{ q }}"}},
                                    },
                                },
                            },
                        },
                        ["ai-proxy"] = {
                            provider = "openai-compatible",
                            auth = {header = {Authorization = "Bearer secret"}},
                            max_req_body_size = 95,
                            override = {endpoint = endpoint_chat},
                            ssl_verify = false,
                        },
                    },
                },
                ai_tpl = {
                    uri = "/ai-tpl",
                    upstream = {
                        type = "roundrobin",
                        nodes = {["127.0.0.1:16738"] = 1},
                    },
                    plugins = {
                        ["ai-prompt-template"] = {
                            templates = {
                                {
                                    name = "t1",
                                    template = {
                                        model = "m",
                                        messages = {{role = "user", content = "{{ q }}"}},
                                    },
                                },
                            },
                        },
                    },
                },
                ai_dec = {
                    uri = "/ai-dec",
                    upstream = {
                        type = "roundrobin",
                        nodes = {["127.0.0.1:16738"] = 1},
                    },
                    plugins = {
                        ["ai-prompt-decorator"] = {
                            prepend = {{role = "system", content = "sys"}},
                        },
                    },
                },
                ai_mcp = {
                    uri = "/mcp-streamable",
                    plugins = {
                        ["openapi-to-mcp"] = {
                            transport = "streamable_http",
                            openapi_url = "http://127.0.0.1:16738/openapi.json",
                            base_url = "http://127.0.0.1:16738",
                        },
                    },
                },
                ai_mcp_sse = {
                    uris = {"/mcp-sse", "/mcp-sse/messages"},
                    plugins = {
                        ["openapi-to-mcp"] = {
                            transport = "sse",
                            openapi_url = "http://127.0.0.1:16738/openapi.json",
                            base_url = "http://127.0.0.1:16738",
                        },
                    },
                },
            }

            for id, body in pairs(routes) do
                local code, msg = t("/apisix/admin/routes/" .. id,
                                    ngx.HTTP_PUT, json.encode(body))
                assert(code and code < 300, tostring(id) .. ": " .. tostring(msg))
            end
            admin.wait_config_sync("/routes")
            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 3: default FFI client strips client hop-by-hop/proxy/expect headers and reuses connection
--- skip_eval: 3: system((($ENV{TEST_NGINX_BINARY} || "nginx") . " -V 2>&1 | grep -q ngx_http_ffi_client")) != 0
--- config
    location /t {
        content_by_lua_block {
            local json = require("cjson.safe")
            local body = [[{"model":"m","messages":[{"role":"user","content":"hi"}]}]]
            local port = tonumber(ngx.var.server_port)

            local function send_raw(uri)
                local sock = assert(ngx.socket.tcp())
                sock:settimeout(5000)
                assert(sock:connect("127.0.0.1", port))
                local half = math.floor(#body / 2)
                local req = "POST " .. uri .. " HTTP/1.1\r\n"
                    .. "Host: client.example\r\n"
                    .. "Content-Type: application/json\r\n"
                    .. "Transfer-Encoding: chunked\r\n"
                    .. "Connection: close, Upgrade, HTTP2-Settings, X-Consumer-Username\r\n"
                    .. "Keep-Alive: timeout=5\r\n"
                    .. "Proxy-Connection: keep-alive\r\n"
                    .. "Proxy-Authorization: Basic secret\r\n"
                    .. "Proxy-Authenticate: Basic\r\n"
                    .. "TE: trailers\r\n"
                    .. "Trailer: X-Sum\r\n"
                    .. "Upgrade: h2c\r\n"
                    .. "HTTP2-Settings: AAMAAABkAAQAAP__\r\n"
                    .. "Expect: 100-Continue\r\n"
                    .. "X-Consumer-Username: alice\r\n\r\n"
                    .. string.format("%x\r\n", half) .. body:sub(1, half) .. "\r\n"
                    .. string.format("%x\r\n", #body - half)
                    .. body:sub(half + 1) .. "\r\n0\r\n\r\n"
                assert(sock:send(req))
                local resp = assert(sock:receive("*a"))
                sock:close()
                resp = resp:gsub("^HTTP/1%.1 100[^\r\n]*\r\n\r\n", "")
                local status = resp:match("^HTTP/1%.1 (%d+)")
                local payload = (resp:match("\r\n\r\n(.*)$") or ""):match("(%b{})")
                return status, json.decode(payload or "{}") or {}
            end

            local s1, d1 = send_raw("/ai-ka")
            local s2, d2 = send_raw("/ai-ka")
            local s3, d3 = send_raw("/ai-host")

            ngx.say(string.format(
                "1: status=%s conn_req=%s conn=%s consumer=%s custom=%s cl=%s leaked=[%s]",
                tostring(s1), tostring(d1.conn_req), tostring(d1.conn_hdr),
                tostring(d1.consumer), tostring(d1.custom_auth),
                tostring(d1.cl_match), tostring(d1.leaked)))
            ngx.say(string.format("2: status=%s conn_req=%s",
                tostring(s2), tostring(d2.conn_req)))
            ngx.say(string.format("3: status=%s host=%s",
                tostring(s3), tostring(d3.host_hdr)))
        }
    }
--- response_body
1: status=200 conn_req=1 conn=keep-alive consumer=alice custom=from-auth cl=true leaked=[]
2: status=200 conn_req=2
3: status=200 host=custom.llm.internal
--- no_error_log
[error]
failed to keepalive connection



=== TEST 4: lua-resty-http client strips client hop-by-hop/proxy/expect headers and reuses connection
--- extra_yaml_config
plugin_attr:
    ai-proxy:
        http_client: lua-resty-http
--- config
    location /t {
        content_by_lua_block {
            local json = require("cjson.safe")
            local body = [[{"model":"m","messages":[{"role":"user","content":"hi"}]}]]
            local port = tonumber(ngx.var.server_port)

            local function send_raw(uri)
                local sock = assert(ngx.socket.tcp())
                sock:settimeout(5000)
                assert(sock:connect("127.0.0.1", port))
                local half = math.floor(#body / 2)
                local req = "POST " .. uri .. " HTTP/1.1\r\n"
                    .. "Host: client.example\r\n"
                    .. "Content-Type: application/json\r\n"
                    .. "Transfer-Encoding: chunked\r\n"
                    .. "Connection: close, Upgrade, HTTP2-Settings, X-Consumer-Username\r\n"
                    .. "Keep-Alive: timeout=5\r\n"
                    .. "Proxy-Connection: keep-alive\r\n"
                    .. "Proxy-Authorization: Basic secret\r\n"
                    .. "Proxy-Authenticate: Basic\r\n"
                    .. "TE: trailers\r\n"
                    .. "Trailer: X-Sum\r\n"
                    .. "Upgrade: h2c\r\n"
                    .. "HTTP2-Settings: AAMAAABkAAQAAP__\r\n"
                    .. "Expect: 100-Continue\r\n"
                    .. "X-Consumer-Username: alice\r\n\r\n"
                    .. string.format("%x\r\n", half) .. body:sub(1, half) .. "\r\n"
                    .. string.format("%x\r\n", #body - half)
                    .. body:sub(half + 1) .. "\r\n0\r\n\r\n"
                assert(sock:send(req))
                local resp = assert(sock:receive("*a"))
                sock:close()
                resp = resp:gsub("^HTTP/1%.1 100[^\r\n]*\r\n\r\n", "")
                local status = resp:match("^HTTP/1%.1 (%d+)")
                local payload = (resp:match("\r\n\r\n(.*)$") or ""):match("(%b{})")
                return status, json.decode(payload or "{}") or {}
            end

            local s1, d1 = send_raw("/ai-ka")
            local s2, d2 = send_raw("/ai-ka")
            local s3, d3 = send_raw("/ai-host")

            ngx.say(string.format(
                "1: status=%s conn_req=%s conn=%s ua_resty=%s consumer=%s "
                .. "custom=%s cl=%s leaked=[%s]",
                tostring(s1), tostring(d1.conn_req), tostring(d1.conn_hdr),
                tostring(d1.ua_resty), tostring(d1.consumer),
                tostring(d1.custom_auth), tostring(d1.cl_match),
                tostring(d1.leaked)))
            ngx.say(string.format("2: status=%s conn_req=%s",
                tostring(s2), tostring(d2.conn_req)))
            ngx.say(string.format("3: status=%s host=%s",
                tostring(s3), tostring(d3.host_hdr)))
        }
    }
--- response_body
1: status=200 conn_req=1 conn=none ua_resty=true consumer=alice custom=from-auth cl=true leaked=[]
2: status=200 conn_req=2
3: status=200 host=custom.llm.internal
--- no_error_log
[error]
failed to keepalive connection



=== TEST 5: lua-resty-http handles 1xx, Expect: 100-Continue, Connection: close, and strict chunked CRLF
--- extra_yaml_config
plugin_attr:
    ai-proxy:
        http_client: lua-resty-http
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local json = require("cjson.safe")
            local port = tonumber(ngx.var.server_port)

            local function call_path(path_and_query)
                local body = '{"ping":1}'
                local sock = assert(ngx.socket.tcp())
                sock:settimeout(5000)
                assert(sock:connect("127.0.0.1", port))
                local req = "POST " .. path_and_query .. " HTTP/1.1\r\n"
                    .. "Host: 127.0.0.1\r\n"
                    .. "Content-Type: application/json\r\n"
                    .. "Expect: 100-Continue\r\n"
                    .. "Content-Length: " .. #body .. "\r\n"
                    .. "Connection: close\r\n\r\n"
                    .. body
                assert(sock:send(req))
                local resp = assert(sock:receive("*a"))
                sock:close()
                resp = resp:gsub("^HTTP/1%.1 100[^\r\n]*\r\n\r\n", "")
                local status = tonumber(resp:match("^HTTP/1%.1 (%d+)"))
                local has_interim = resp:lower():find("x%-interim:") ~= nil
                                    and "true" or "nil"
                local payload = (resp:match("\r\n\r\n(.*)$") or ""):match("(%b{})")
                return status, has_interim, json.decode(payload or "{}") or {}
            end

            -- 1) Ordinary 1xx responses (1x100, 8x103, 2x102) reuse same connection
            local s1, x1, b1 = call_path("/ai-raw?id=a&interim=100&count=1")
            local s2, x2, b2 = call_path("/ai-raw?id=b&interim=103&count=8")
            local s3, x3, b3 = call_path("/ai-raw?id=c&interim=102&count=2")
            ngx.say(string.format("1xx: %d/%s/%s/%s %d/%s/%s/%s %d/%s/%s/%s",
                s1, x1, tostring(b1.id), tostring(b1.conn_req),
                s2, x2, tostring(b2.id), tostring(b2.conn_req),
                s3, x3, tostring(b3.id), tostring(b3.conn_req)))

            -- 2) Strict chunked CRLF: ok reuses, undeclared/declared trailers close,
            -- bare LF and bad CRLF (server stays open!) return 500 and close.
            local sc1, _, bc1 = call_path("/ai-raw?id=c1&mode=chunked_ok")
            local sc2, _, bc2 = call_path("/ai-raw?id=c2&mode=chunked_ok")
            local sct, _, bct = call_path(
                "/ai-raw?id=ct&mode=chunked_undeclared_trailer")
            local sc3, _, bc3 = call_path("/ai-raw?id=c3&mode=chunked_ok")
            local sdt, _, bdt = call_path(
                "/ai-raw?id=dt&mode=chunked_declared_trailer")
            local sc4, _, bc4 = call_path("/ai-raw?id=c4&mode=chunked_ok")
            local slf = call_path("/ai-raw?id=lf&mode=chunked_bare_lf")
            local sc5, _, bc5 = call_path("/ai-raw?id=c5&mode=chunked_ok")
            local scb = call_path("/ai-raw?id=cb&mode=chunked_bad_crlf")
            local sc6, _, bc6 = call_path("/ai-raw?id=c6&mode=chunked_ok")
            ngx.say(string.format(
                "chunked: ok=%d/%s,%d/%s utr=%d/%s->%d/%s dtr=%d/%s->%d/%s "
                .. "lf=%d->%d/%s bad=%d->%d/%s",
                sc1, tostring(bc1.conn_req), sc2, tostring(bc2.conn_req),
                sct, tostring(bct.conn_req), sc3, tostring(bc3.conn_req),
                sdt, tostring(bdt.conn_req), sc4, tostring(bc4.conn_req),
                slf, sc5, tostring(bc5.conn_req),
                scb, sc6, tostring(bc6.conn_req)))

            -- 3) Configured Connection: close & multi-header response Connection: close
            local scc1, _, bcc1 = call_path("/ai-conn-close?id=cc1&count=0")
            local scc2, _, bcc2 = call_path("/ai-conn-close?id=cc2&count=0")
            local smc, _, bmc = call_path("/ai-raw?id=mc&mode=resp_multi_conn_close")
            local smc2, _, bmc2 = call_path("/ai-raw?id=mc2&count=0")
            ngx.say(string.format("conn_close: req=%d/%s,%d/%s resp_multi=%d/%s->%d/%s",
                scc1, tostring(bcc1.conn_req), scc2, tostring(bcc2.conn_req),
                smc, tostring(bmc.conn_req), smc2, tostring(bmc2.conn_req)))

            -- 4) Mixed-case auth.header.Expect=100-Continue:
            -- 103 -> 100 -> 100 -> 200 sends body once (strict request-line check
            -- rejects any duplicate body on e2!), direct 200 without 100 closes,
            -- and 100 + 8x103 returns 502 and closes.
            local httpc = http.new()
            httpc:set_timeout(5000)
            local function call_expect(q)
                local res = assert(httpc:request_uri(
                    "http://127.0.0.1:" .. port .. "/ai-expect?" .. q, {
                        method = "POST",
                        headers = {["Content-Type"] = "application/json"},
                        body = '{"ping":1}',
                    }))
                return res.status, json.decode(res.body) or {}
            end

            local se1, be1 = call_expect("id=e1&mode=expect_103_100_100")
            local se2, be2 = call_expect("id=e2&mode=expect_100")
            local sed, bed = call_expect("id=ed&mode=expect_direct_200")
            local se3, be3 = call_expect("id=e3&mode=expect_100")
            local se9 = call_expect("id=e9&mode=expect_9_interims")
            local se4, be4 = call_expect("id=e4&mode=expect_100")
            ngx.say(string.format(
                "expect: e1=%d/%s/%s e2=%d/%s direct=%d/%s->%d/%s e9=%d->%d/%s",
                se1, tostring(be1.premature_body), tostring(be1.got_body),
                se2, tostring(be2.conn_req),
                sed, tostring(bed.got_body), se3, tostring(be3.conn_req),
                se9, se4, tostring(be4.conn_req)))
        }
    }
--- response_body
1xx: 200/nil/a/1 200/nil/b/2 200/nil/c/3
chunked: ok=200/4,200/5 utr=200/6->200/1 dtr=200/2->200/1 lf=500->200/1 bad=500->200/1
conn_close: req=200/2,200/1 resp_multi=200/1->200/1
expect: e1=200/false/true e2=200/3 direct=200/false->200/1 e9=502->200/1



=== TEST 6: lua-resty-http rejects 101, >8 interims, <100 statuses (including Timeout reason), and slow first-103 / follow-up headers
--- extra_yaml_config
plugin_attr:
    ai-proxy:
        http_client: lua-resty-http
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local json = require("cjson.safe")
            local port = tonumber(ngx.var.server_port)

            local function call_raw(route, query)
                local httpc = http.new()
                httpc:set_timeout(5000)
                local t0 = ngx.now()
                local res, err = httpc:request_uri(
                    "http://127.0.0.1:" .. port .. route .. "?" .. query, {
                        method = "POST",
                        headers = {["Content-Type"] = "application/json"},
                        body = '{"ping":1}',
                    })
                assert(res, err)
                local elapsed_ms = (ngx.now() - t0) * 1000
                return res.status, json.decode(res.body) or {}, elapsed_ms
            end

            local _, warm = call_raw("/ai-raw", "id=w&count=0")
            local s_101 = call_raw("/ai-raw", "id=u1&mode=101_keep_open")
            local s_ok1, b_ok1 = call_raw("/ai-raw", "id=u2&count=0")

            local s_9 = call_raw("/ai-raw", "id=u3&interim=100&count=9")
            local s_ok2, b_ok2 = call_raw("/ai-raw", "id=u4&count=0")

            local s_042 = call_raw("/ai-raw", "id=b1&interim=42&count=1")
            local s_99 = call_raw("/ai-raw", "id=b2&raw_status=99%20Bogus")
            local s_9to = call_raw("/ai-raw", "id=b3&raw_status=9%20Timeout")

            local s_to1, _, el_1 = call_raw("/ai-short-to",
                                            "id=to1&mode=slow_first_103")
            local s_ok_to1, b_ok_to1 = call_raw("/ai-short-to", "id=ok1&count=0")
            local s_to2 = call_raw("/ai-short-to", "id=to2&mode=slow_headers")
            local s_ok_to2, b_ok_to2 = call_raw("/ai-short-to", "id=ok2&count=0")

            -- Without per-line deadline on first 103, slow_first_103 takes >=465ms
            -- and returns 200; with per-line deadline it aborts mid-103 (<320ms).
            assert(el_1 < 320, "slow_first_103 took too long: " .. tostring(el_1))

            ngx.say("warm=", tostring(warm.conn_req),
                    " 101=", s_101,
                    " after_101=", s_ok1, "/", tostring(b_ok1.conn_req))
            ngx.say("9x100=", s_9,
                    " after_9=", s_ok2, "/", tostring(b_ok2.conn_req))
            ngx.say("sub100=", s_042, "/", s_99, "/", s_9to)
            ngx.say("timeout=", s_to1, "/", tostring(b_ok_to1.conn_req),
                    " ", s_to2, "/", tostring(b_ok_to2.conn_req))
        }
    }
--- response_body
warm=1 101=502 after_101=200/1
9x100=502 after_9=200/1
sub100=502/502/502
timeout=504/1 504/1



=== TEST 7: default FFI client also maps 101, >8 interim responses, and <100 statuses to 502
--- skip_eval: 3: system((($ENV{TEST_NGINX_BINARY} || "nginx") . " -V 2>&1 | grep -q ngx_http_ffi_client")) != 0
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local json = require("cjson.safe")
            local port = tonumber(ngx.var.server_port)

            local function call_raw(query)
                local httpc = http.new()
                httpc:set_timeout(5000)
                local res, err = httpc:request_uri(
                    "http://127.0.0.1:" .. port .. "/ai-raw?" .. query, {
                        method = "POST",
                        headers = {["Content-Type"] = "application/json"},
                        body = '{"ping":1}',
                    })
                assert(res, err)
                return res.status, json.decode(res.body) or {}
            end

            local s_8, b_8 = call_raw("id=f1&interim=103&count=8")
            local s_101 = call_raw("id=f2&mode=101_keep_open")
            local s_9 = call_raw("id=f3&interim=100&count=9")
            local s_042 = call_raw("id=f4&interim=42&count=1")
            local s_99 = call_raw("id=f5&raw_status=99%20Bogus")
            local s_9to = call_raw("id=f6&raw_status=9%20Timeout")

            ngx.say("8x103 => ", s_8, " id=", tostring(b_8.id))
            ngx.say("101 => ", s_101)
            ngx.say("9x100 => ", s_9)
            ngx.say("sub100 => ", s_042, "/", s_99, "/", s_9to)
        }
    }
--- response_body
8x103 => 200 id=f1
101 => 502
9x100 => 502
sub100 => 502/502/502



=== TEST 8: connection ownership closes and kills flush_thread on keepalive failure, request throw, sidecar error, empty SSE, and real before_proxy filter exit
--- extra_yaml_config
plugin_attr:
    ai-proxy:
        http_client: lua-resty-http
--- config
    location /run-filter-exit {
        content_by_lua_block {
            local transport = require("apisix.plugins.ai-transport.http")
            local ai_base = require("apisix.plugins.ai-proxy.base")
            local orig_req = transport.request
            local orig_kill = ngx.thread.kill
            local events = {}
            local flt_res = {
                status = 200,
                headers = {["Content-Type"] = "text/event-stream"},
                _upstream_addr = "127.0.0.1:16738",
                body_reader = function()
                    return "data: {\"choices\":[{\"delta\":{\"content\":\"hi\"}}]}\n\n"
                end,
                _httpc = {
                    close = function()
                        events[#events + 1] = "close"
                        return true
                    end,
                },
            }

            ngx.thread.kill = function(th)
                local pre = coroutine.status(th)
                local ok, err = orig_kill(th)
                events[#events + 1] = "kill:" .. pre .. "->" .. coroutine.status(th)
                ngx.thread.kill = orig_kill
                return ok, err
            end
            transport.request = function()
                return flt_res
            end

            ngx.req.set_header("Content-Type", "application/json")
            ngx.req.read_body()
            ngx.req.set_body_data(
                '{"model":"m","stream":true,"messages":[{"role":"user","content":"hi"}]}')
            local fake_ctx = {
                var = {},
                ai_client_protocol = "openai-chat",
                picked_ai_instance = {
                    name = "inst",
                    provider = "openai-compatible",
                    auth = {},
                    override = {
                        endpoint = "http://127.0.0.1:16738/v1/chat/completions",
                    },
                },
                plugins = {
                    {
                        name = "mock-mod",
                        lua_body_filter = function()
                            transport.request = orig_req
                            return 446, "blocked"
                        end,
                    },
                    {},
                },
            }
            ngx.ctx.api_ctx = fake_ctx
            package.loaded._test_flt_state = {
                res = flt_res,
                events = events,
            }
            ai_base.before_proxy({
                keepalive = true,
                ssl_verify = false,
                timeout = 1000,
                streaming_flush_interval_ms = 10,
            }, fake_ctx)
            ngx.thread.kill = orig_kill
        }
    }
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local json = require("cjson.safe")
            local http_client = require("apisix.utils.http")
            local transport = require("apisix.plugins.ai-transport.http")
            local provider = require("apisix.plugins.ai-providers.openai-compatible")
            local ai_base = require("apisix.plugins.ai-proxy.base")
            local port = tonumber(ngx.var.server_port)

            local function make_res(overrides)
                local events = {}
                local res = {
                    status = 200,
                    headers = {},
                    _upstream_addr = "127.0.0.1:16738",
                    _httpc = {
                        set_keepalive = function()
                            events[#events + 1] = "keepalive"
                            return true
                        end,
                        close = function()
                            events[#events + 1] = "close"
                            return true
                        end,
                    },
                }
                for k, v in pairs(overrides or {}) do
                    res[k] = v
                end
                return res, events
            end

            -- 1) Run empty SSE through before_proxy FIRST before any ngx.say sends headers
            local orig_req = transport.request
            local orig_ctx = ngx.ctx.api_ctx
            local orig_spawn = ngx.thread.spawn
            local empty_spawned_th
            local empty_res, empty_ev = make_res({
                headers = {["Content-Type"] = "text/event-stream"},
                body_reader = function()
                    return nil
                end,
            })
            local empty_code
            local ok_emp, emp_err = xpcall(function()
                ngx.thread.spawn = function(...)
                    local th = orig_spawn(...)
                    empty_spawned_th = th
                    return th
                end
                transport.request = function() return empty_res end
                ngx.req.set_header("Content-Type", "application/json")
                ngx.req.read_body()
                ngx.req.set_body_data(
                    '{"model":"m","stream":true,"messages":[{"role":"user","content":"hi"}]}')
                local fake_ctx = {
                    var = {},
                    ai_client_protocol = "openai-chat",
                    picked_ai_instance = {
                        name = "inst",
                        provider = "openai-compatible",
                        auth = {},
                        override = {
                            endpoint = "http://127.0.0.1:16738/v1/chat/completions",
                        },
                    },
                }
                ngx.ctx.api_ctx = fake_ctx
                empty_code = ai_base.before_proxy({
                    keepalive = true,
                    ssl_verify = false,
                    timeout = 1000,
                    streaming_flush_interval_ms = 10,
                }, fake_ctx)
            end, debug.traceback)
            ngx.thread.spawn = orig_spawn
            transport.request = orig_req
            ngx.ctx.api_ctx = orig_ctx
            ngx.header["Content-Type"] = "text/plain"
            ngx.status = 200
            assert(ok_emp, emp_err)

            local e2e_emp = assert(http.new():request_uri(
                "http://127.0.0.1:" .. port .. "/ai-empty-sse", {
                    method = "POST",
                    headers = {["Content-Type"] = "application/json"},
                    body = '{"model":"m","stream":true,'
                           .. '"messages":[{"role":"user","content":"hi"}]}',
                }))

            -- 2) E2E keepalive=false closes connection on every request
            for i = 1, 2 do
                local httpc = http.new()
                local res = assert(httpc:request_uri(
                    "http://127.0.0.1:" .. port .. "/ai-noka", {
                        method = "POST",
                        headers = {["Content-Type"] = "application/json"},
                        body = '{"model":"m","messages":[{"role":"user","content":"hi"}]}',
                    }))
                local data = json.decode(res.body) or {}
                ngx.say("noka ", i, ": ", res.status, "/", tostring(data.conn_req))
            end

            -- 3) transport.release matrix including set_keepalive failure & exception
            local r_ok, ev_ok = make_res({_body_consumed = true})
            transport.release(r_ok, {
                keepalive = true, keepalive_timeout = 60000, keepalive_pool = 30,
            }, false)

            local r_noka, ev_noka = make_res({_body_consumed = true})
            transport.release(r_noka, {keepalive = false}, false)

            local r_unc, ev_unc = make_res({_body_consumed = nil})
            transport.release(r_unc, {keepalive = true}, false)

            local r_tr, ev_tr = make_res({
                _body_consumed = true, trailer_reader = function() end,
            })
            transport.release(r_tr, {keepalive = true}, false)

            local r_skip, ev_skip = make_res({
                _body_consumed = true, _skip_keepalive = true,
            })
            transport.release(r_skip, {keepalive = true}, false)

            local r_kafail, ev_kafail = make_res({_body_consumed = true})
            r_kafail._httpc.set_keepalive = function()
                return nil, "not reusable"
            end
            transport.release(r_kafail, {keepalive = true}, false)
            transport.close(r_kafail)

            local r_kathrow, ev_kathrow = make_res({_body_consumed = true})
            r_kathrow._httpc.set_keepalive = function()
                error("keepalive boom")
            end
            transport.release(r_kathrow, {keepalive = true}, false)
            transport.close(r_kathrow)

            ngx.say(string.format(
                "release: ok=%s noka=%s unc=%s tr=%s skip=%s kafail=%s kathrow=%s",
                table.concat(ev_ok, ","), table.concat(ev_noka, ","),
                table.concat(ev_unc, ","), table.concat(ev_tr, ","),
                table.concat(ev_skip, ","), table.concat(ev_kafail, ","),
                table.concat(ev_kathrow, ",")))

            -- 4) transport.request internal throw after http_client.new closes httpc
            local orig_new = http_client.new
            local req_throw_events = {}
            local ok_rt, rt_res, rt_err = xpcall(function()
                http_client.new = function()
                    return {
                        set_timeout = function() end,
                        connect = function() return true end,
                        request = function() error("socket boom") end,
                        close = function()
                            req_throw_events[#req_throw_events + 1] = "close"
                        end,
                    }
                end
                return transport.request({
                    host = "127.0.0.1", port = 16738, path = "/chat", body = {},
                }, 1000)
            end, debug.traceback)
            http_client.new = orig_new
            assert(ok_rt, rt_res)
            assert(rt_res == nil and rt_err:find("socket boom", 1, true))
            ngx.say("req_throw => ", table.concat(req_throw_events, ","))

            -- 5) Sidecar provider:request closes on read_body nil, throw, and status 503
            local sc_actions = {}
            local ok_sc, sc_err = xpcall(function()
                for idx, mode in ipairs({"nil_err", "throw", "503"}) do
                    local r, ev = make_res({
                        status = mode == "503" and 503 or 200,
                        read_body = function()
                            if mode == "nil_err" then
                                return nil, "truncated"
                            elseif mode == "throw" then
                                error("read boom")
                            end
                            return '{"error":"busy"}'
                        end,
                    })
                    transport.request = function() return r end
                    local st = provider:request(
                        {keepalive = true, ssl_verify = false, timeout = 1000},
                        {model = "m", messages = {}},
                        {endpoint = "http://127.0.0.1:16738/chat", auth = {}})
                    sc_actions[idx] = tostring(st) .. ":" .. table.concat(ev, ",")
                end
            end, debug.traceback)
            transport.request = orig_req
            assert(ok_sc, sc_err)
            ngx.say("sidecar => ", table.concat(sc_actions, " "))

            local emp_th_state = empty_spawned_th
                                 and coroutine.status(empty_spawned_th) or "none"
            ngx.say(string.format(
                "empty_sse => code=%s e2e=%s action=%s httpc=%s th=%s",
                tostring(empty_code), tostring(e2e_emp.status),
                table.concat(empty_ev, ","),
                tostring(empty_res._httpc), emp_th_state))

            -- 6) Real before_proxy + lua_body_filter early ngx.exit closes & kills thread
            local flt_resp = assert(http.new():request_uri(
                "http://127.0.0.1:" .. port .. "/run-filter-exit"))
            local st = package.loaded._test_flt_state
            package.loaded._test_flt_state = nil
            ngx.say(string.format(
                "filter_exit => status=%d body=%s events=%s httpc=%s",
                flt_resp.status, tostring(flt_resp.body),
                table.concat(st.events, ","),
                tostring(st.res._httpc)))
        }
    }
--- response_body
noka 1: 200/1
noka 2: 200/1
release: ok=keepalive noka=close unc=close tr=close skip=close kafail=close kathrow=close
req_throw => close
sidecar => 500:close 500:close 503:close
empty_sse => code=502 e2e=502 action=close httpc=nil th=dead
filter_exit => status=446 body=blocked events=kill:running->dead,close httpc=nil
--- error_log
upstream returned an empty stream



=== TEST 9: pcall mid-parse crash inside before_proxy closes upstream connection without header-sent false green
--- extra_yaml_config
plugin_attr:
    ai-proxy:
        http_client: lua-resty-http
--- config
    location /t {
        content_by_lua_block {
            local transport = require("apisix.plugins.ai-transport.http")
            local ai_base = require("apisix.plugins.ai-proxy.base")

            local orig_req = transport.request
            local orig_ctx = ngx.ctx.api_ctx
            local events = {}
            local read_called = false
            local p_code

            local ok, err = xpcall(function()
                transport.request = function()
                    return {
                        status = 200,
                        headers = {["Content-Type"] = "application/json"},
                        _upstream_addr = "127.0.0.1:16738",
                        body_reader = function() return "{}" end,
                        read_body = function()
                            read_called = true
                            error("simulated mid-parse crash")
                        end,
                        _httpc = {
                            set_keepalive = function()
                                events[#events + 1] = "keepalive"
                                return true
                            end,
                            close = function()
                                events[#events + 1] = "close"
                                return true
                            end,
                        },
                    }
                end

                ngx.req.set_header("Content-Type", "application/json")
                ngx.req.read_body()
                ngx.req.set_body_data(
                    '{"model":"m","messages":[{"role":"user","content":"hi"}]}')
                local fake_ctx = {
                    var = {},
                    ai_client_protocol = "openai-chat",
                    picked_ai_instance = {
                        name = "inst",
                        provider = "openai-compatible",
                        auth = {},
                        override = {
                            endpoint = "http://127.0.0.1:16738/v1/chat/completions",
                        },
                    },
                }
                ngx.ctx.api_ctx = fake_ctx
                p_code = ai_base.before_proxy({
                    keepalive = true,
                    ssl_verify = false,
                    timeout = 1000,
                }, fake_ctx)
            end, debug.traceback)

            transport.request = orig_req
            ngx.ctx.api_ctx = orig_ctx

            assert(ok, err)
            assert(read_called, "read_body was never called")
            assert(p_code == 500, "unexpected status: " .. tostring(p_code))
            assert(table.concat(events, ",") == "close",
                   "unexpected events: " .. table.concat(events, ","))
            ngx.say("passed")
        }
    }
--- response_body
passed
--- error_log
simulated mid-parse crash
--- no_error_log
headers have already been sent



=== TEST 10: JSON scalars return 400 across AI plugins, preserve MCP 406/404 precedence, re-validate shaped rewrites & Content-Length cap, and bypass stale ai-cache
--- extra_yaml_config
plugin_attr:
    ai-proxy:
        http_client: lua-resty-http
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local json = require("cjson.safe")
            local ai_cache = require("apisix.plugins.ai-cache")
            local t = require("lib.test_admin").test
            local port = tonumber(ngx.var.server_port)

            local function post(uri, body, extra_headers)
                local httpc = http.new()
                local hdrs = {["Content-Type"] = "application/json"}
                for k, v in pairs(extra_headers or {}) do
                    hdrs[k] = v
                end
                local res = assert(httpc:request_uri(
                    "http://127.0.0.1:" .. port .. uri, {
                        method = "POST",
                        headers = hdrs,
                        body = body,
                    }))
                return res.status, res.body
            end

            -- 1) Scalar JSON bodies rejected with 400 across AI plugins
            local scalars = {"123", "true", "false", '"scalar"', "null"}
            for _, uri in ipairs({"/ai-ka", "/ai-tpl", "/ai-dec"}) do
                local codes = {}
                for i, payload in ipairs(scalars) do
                    codes[i] = tostring(post(uri, payload))
                end
                ngx.say(uri, " => ", table.concat(codes, ","))
            end

            -- 2) openapi-to-mcp preserves 406 (bad Accept) and 404 (bad sessionId)
            local mcp_406 = post("/mcp-streamable", "123", {Accept = "application/json"})
            local mcp_400_scalar = post("/mcp-streamable", "123", {
                Accept = "application/json, text/event-stream",
            })
            local mcp_400_syntax = post("/mcp-streamable", "{bad", {
                Accept = "application/json",
            })
            local sse_404 = post("/mcp-sse/messages?sessionId=unknown", "123")
            local sse_400_syntax = post("/mcp-sse/messages?sessionId=unknown", "{bad")
            ngx.say(string.format("mcp => %d/%d/%d sse=%d/%d",
                mcp_406, mcp_400_scalar, mcp_400_syntax, sse_404, sse_400_syntax))

            -- 3) Cross-phase post-access set_body_file with forced shaping (options.temperature)
            -- must serialize the NEW parsed file table (not stale access table), and scalar -> 400
            local rw_file_code, rw_file_raw = post(
                "/ai-rw-file",
                '{"model":"orig-m","messages":[{"role":"user","content":"stale"}]}')
            local rw_file_data = json.decode(rw_file_raw) or {}
            local rw_scalar_code = post(
                "/ai-rw-scalar",
                '{"model":"m","messages":[{"role":"user","content":"was-object"}]}')
            ngx.say(string.format("rewrite => file=%d/%s/%s/%.1f scalar=%d",
                rw_file_code, tostring(rw_file_data.first_msg),
                tostring(rw_file_data.model), tonumber(rw_file_data.temp) or 0,
                rw_scalar_code))

            -- 4) Shrunk template payload (<95B Chat JSON) passes max_req_body_size=95,
            -- while an expanded (>95B) rendered Chat JSON still returns 413.
            local tpl_shrunk_code, tpl_shrunk_raw = post(
                "/ai-tpl-cap",
                '{"template_name":"short_chat","q":"hi",'
                .. '"unused_padding":"01234567890123456789012345678901234567890123456789"}')
            local tpl_shrunk_data = json.decode(tpl_shrunk_raw) or {}
            local tpl_over_code = post(
                "/ai-tpl-cap",
                '{"template_name":"short_chat",'
                .. '"q":"012345678901234567890123456789012345678901234567890123456789"}')
            ngx.say("tpl_cap => shrunk=", tpl_shrunk_code, "/",
                    tostring(tpl_shrunk_data.first_msg), " over=", tpl_over_code)

            -- 5) Post-access body rewrite invalidates pre-computed ai-cache key -> BYPASS
            local orig_ctx = ngx.ctx.api_ctx
            local orig_timer = ngx.timer.at
            local timer_scheduled = false
            local cache_ctx = {
                ai_cache_status = "MISS",
                ai_cache_fingerprint = "fp-A",
                ai_cache_key = "key-A",
                ai_cache_embedding = {0.1, 0.2},
                ai_cache_buf = {n = 1, bytes = 2, "{}"},
                picked_ai_instance = "inst1",
                ai_cache_picked_at_access = "inst1",
            }
            ngx.ctx.api_ctx = cache_ctx
            ngx.req.read_body()
            ngx.req.set_body_data('{"rewritten":true}')
            ngx.timer.at = function()
                timer_scheduled = true
                return true
            end
            ai_cache.log({}, cache_ctx)
            ngx.timer.at = orig_timer
            ngx.ctx.api_ctx = orig_ctx
            ngx.say("cache_bypass => status=", tostring(cache_ctx.ai_cache_status),
                    " fp=", tostring(cache_ctx.ai_cache_fingerprint),
                    " scheduled=", tostring(timer_scheduled))

            -- 6) Repeated x-api-key header sent via raw TCP to Anthropic -> OpenAI route
            local body = '{"model":"claude-3-5-sonnet","max_tokens":16,'
                         .. '"messages":[{"role":"user","content":"hi"}]}'
            local sock = assert(ngx.socket.tcp())
            sock:settimeout(5000)
            assert(sock:connect("127.0.0.1", port))
            local req = "POST /anthropic/v1/messages HTTP/1.1\r\n"
                .. "Host: 127.0.0.1\r\n"
                .. "Content-Type: application/json\r\n"
                .. "anthropic-version: 2023-06-01\r\n"
                .. "x-api-key: sk-first\r\n"
                .. "x-api-key: sk-second\r\n"
                .. "Content-Length: " .. #body .. "\r\n"
                .. "Connection: close\r\n\r\n"
                .. body
            assert(sock:send(req))
            local resp = assert(sock:receive("*a"))
            sock:close()
            local status = resp:match("^HTTP/1%.1 (%d+)")
            local raw_json = (resp:match("\r\n\r\n(.*)$") or ""):match("(%b{})") or "{}"
            local data = json.decode(raw_json) or {}
            local text = data.content and data.content[1] and data.content[1].text or ""
            ngx.say("dup x-api-key => status=", tostring(status), " ", text)

            local route_ids = {
                "ai_ka", "ai_host", "ai_noka", "ai_conn_close", "ai_empty_sse",
                "ai_conv", "ai_raw", "ai_expect", "ai_short_to", "ai_rw_file",
                "ai_rw_scalar", "ai_tpl_cap", "ai_tpl", "ai_dec",
                "ai_mcp", "ai_mcp_sse",
            }
            for _, id in ipairs(route_ids) do
                t("/apisix/admin/routes/" .. id, ngx.HTTP_DELETE)
            end
        }
    }
--- response_body
/ai-ka => 400,400,400,400,400
/ai-tpl => 400,400,400,400,400
/ai-dec => 400,400,400,400,400
mcp => 406/400/400 sse=404/400
rewrite => file=200/from-file/file-m/0.5 scalar=400
tpl_cap => shrunk=200/hi over=413
cache_bypass => status=BYPASS fp=nil scheduled=false
dup x-api-key => status=200 auth=Bearer sk-first|x_api_key=none
--- error_log
greater than the maximum size 95 allowed
--- no_error_log
lua entry thread aborted
[alert]
