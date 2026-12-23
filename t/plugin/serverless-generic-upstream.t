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

# aws-lambda, azure-functions and openfunction share the module
# apisix/plugins/serverless/generic-upstream.lua, which is tested here.
use t::APISIX 'no_plan';

repeat_each(1);
no_long_string();
no_root_location();
no_shuffle();

add_block_preprocessor(sub {
    my ($block) = @_;

    my $http_config = $block->http_config // <<'_EOC_';

    # an ordinary function, nginx answers "Expect: 100-continue" by itself
    server {
        listen 8765;

        location / {
            content_by_lua_block {
                ngx.req.read_body()
                ngx.sleep(tonumber(ngx.var.arg_delay) or 0)
                ngx.print("reply to ", ngx.var.arg_id)
            }
        }

        location /headers {
            content_by_lua_block {
                local names = {}
                local headers = ngx.req.get_headers()
                for name in pairs(headers) do
                    if not name:find("x-forwarded-", 1, true) then
                        table.insert(names, name)
                    end
                end
                table.sort(names)
                for _, name in ipairs(names) do
                    ngx.say(name, ": ", headers[name])
                end
            }
        }
    }

    # a function that sends $arg_count responses with the status $arg_interim
    # before the final one
    server {
        listen 8766;
        lua_socket_log_errors off;

        location / {
            content_by_lua_block {
                local sock = assert(ngx.req.socket(true))
                local args = ngx.req.get_uri_args()
                local served = 0
                while args do
                    for _ = 1, tonumber(args.count) or 0 do
                        sock:send("HTTP/1.1 " .. args.interim .. " Interim\r\n"
                                  .. "X-Interim: true\r\n\r\n")
                    end

                    ngx.sleep(tonumber(args.delay) or 0)
                    served = served + 1
                    local body = "reply to " .. args.id .. ", request " .. served
                                 .. " on this connection"
                    sock:send("HTTP/1.1 200 OK\r\nContent-Length: " .. #body .. "\r\n\r\n"
                              .. body)

                    -- the next request on this connection
                    local line = sock:receive("*l")
                    args = line and ngx.decode_args(line:match("%?(%S*)"))
                    while line and line ~= "" do
                        line = sock:receive("*l")
                    end
                end
            }
        }
    }
_EOC_

    $block->set_value("http_config", $http_config);

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }
    if (!$block->no_error_log && !$block->error_log) {
        $block->set_value("no_error_log", "[error]\n[alert]");
    }
});

run_tests;

__DATA__

=== TEST 1: create routes
--- config
    location /t {
        content_by_lua_block {
            local json = require("toolkit.json")
            local t = require("lib.test_admin").test

            local routes = {}
            for _, name in ipairs({"aws-lambda", "azure-functions", "openfunction"}) do
                routes["/" .. name] = {
                    [name] = {function_uri = "http://127.0.0.1:8765/"},
                }
                routes["/headers/" .. name] = {
                    ["key-auth"] = {},
                    [name] = {function_uri = "http://127.0.0.1:8765/headers"},
                }
                routes["/interim/" .. name] = {
                    [name] = {function_uri = "http://127.0.0.1:8766/"},
                }
            end
            routes["/interim/no-keepalive"] = {
                ["aws-lambda"] = {function_uri = "http://127.0.0.1:8766/", keepalive = false},
            }

            local id = 0
            for uri, plugins in pairs(routes) do
                id = id + 1
                local code, body = t("/apisix/admin/routes/" .. id, ngx.HTTP_PUT,
                                     json.encode({uri = uri, plugins = plugins}))
                if code >= 300 then
                    ngx.say("failed to create route ", uri, ": ", body)
                    return
                end
            end

            local code, body = t("/apisix/admin/consumers", ngx.HTTP_PUT,
                [[{"username": "jack", "plugins": {"key-auth": {"key": "auth-one"}}}]])
            if code >= 300 then
                ngx.say("failed to create consumer: ", body)
                return
            end
            ngx.say("done")
        }
    }
--- response_body
done



=== TEST 2: Expect is not forwarded, concurrent requests get their own response
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")

            local function call(uri, headers)
                local httpc = http.new()
                httpc:set_timeout(2000)
                local res, err = httpc:request_uri("http://127.0.0.1:1984" .. uri, {
                    -- the gateway sends no "100 Continue" to an HTTP/1.0 client
                    version = 1.0,
                    method = "POST",
                    body = "hello",
                    headers = headers,
                })
                return res and res.status .. " " .. res.body or err
            end

            for _, names in ipairs({
                {"aws-lambda", "azure-functions"},
                {"azure-functions", "openfunction"},
                {"openfunction", "aws-lambda"},
            }) do
                local first = ngx.thread.spawn(call, "/" .. names[1] .. "?id=1&delay=0.4",
                                               {Expect = "100-Continue"})
                ngx.sleep(0.1)
                ngx.say(names[2], ": ", call("/" .. names[2] .. "?id=2"))
                local _, res = ngx.thread.wait(first)
                ngx.say(names[1], ": ", res)
            end
        }
    }
--- response_body
azure-functions: 200 reply to 2
aws-lambda: 200 reply to 1
openfunction: 200 reply to 2
azure-functions: 200 reply to 1
aws-lambda: 200 reply to 2
openfunction: 200 reply to 1
--- timeout: 15



=== TEST 3: interim responses are skipped, and the connection is reused after the final one
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")

            local function call(uri)
                local httpc = http.new()
                httpc:set_timeout(2000)
                local res, err = httpc:request_uri("http://127.0.0.1:1984/interim" .. uri)
                if not res then
                    return err
                end
                if res.headers["X-Interim"] then
                    return "got a header of the interim response"
                end
                return res.status .. " " .. res.body
            end

            ngx.say(call("/aws-lambda?id=1&interim=103&count=1"))
            ngx.say(call("/azure-functions?id=2&interim=100&count=10"))

            local first = ngx.thread.spawn(call, "/openfunction?id=3&interim=103&count=2&delay=0.4")
            ngx.sleep(0.1)
            ngx.say(call("/aws-lambda?id=4"))
            local _, res = ngx.thread.wait(first)
            ngx.say(res)
        }
    }
--- response_body
200 reply to 1, request 1 on this connection
200 reply to 2, request 2 on this connection
200 reply to 4, request 1 on this connection
200 reply to 3, request 3 on this connection
--- timeout: 15



=== TEST 4: the connection is not reused when keepalive is false
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            for id = 1, 2 do
                local _, _, body = t("/interim/no-keepalive?interim=103&count=1&id=" .. id, "GET")
                ngx.say(body)
            end
        }
    }
--- response_body
reply to 1, request 1 on this connection
reply to 2, request 1 on this connection



=== TEST 5: 101 from the function is answered with 502 and the connection is closed
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code = t("/interim/aws-lambda?id=1&interim=101&count=1", "GET")
            ngx.say(code)
            local _, _, body = t("/interim/aws-lambda?id=2", "GET")
            ngx.say(body)
        }
    }
--- response_body
502
reply to 2, request 1 on this connection
--- error_log
failed to process aws-lambda, err: no final response after status 101



=== TEST 6: too many interim responses are answered with 502 and the connection is closed
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code = t("/interim/aws-lambda?id=1&interim=102&count=11", "GET")
            ngx.say(code)
            local _, _, body = t("/interim/aws-lambda?id=2", "GET")
            ngx.say(body)
        }
    }
--- response_body
502
reply to 2, request 1 on this connection
--- error_log
failed to process aws-lambda, err: no final response after status 102



=== TEST 7: headers of the client connection are not forwarded
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            for _, name in ipairs({"aws-lambda", "azure-functions", "openfunction"}) do
                local _, _, body = t("/headers/" .. name, "GET", nil, nil, {
                    ["apikey"] = "auth-one",
                    ["Connection"] = "Upgrade, HTTP2-Settings, X-Consumer-Username",
                    ["Upgrade"] = "h2c",
                    ["HTTP2-Settings"] = "AAMAAABkAAQAAP__",
                    ["Keep-Alive"] = "timeout=5",
                    ["Proxy-Connection"] = "keep-alive",
                    -- a proxy in front of the function may require it
                    ["Proxy-Authorization"] = "Basic dGVzdDp0ZXN0",
                    ["TE"] = "trailers",
                    ["Trailer"] = "X-Checksum",
                    ["User-Agent"] = "test",
                    ["X-App"] = "app",
                    -- key-auth sets this one too, so it has to reach the function
                    ["X-Consumer-Username"] = "jack",
                })
                ngx.say(name)
                ngx.print(body)
            end
        }
    }
--- response_body
aws-lambda
apikey: auth-one
content-type: application/x-www-form-urlencoded
host: 127.0.0.1
proxy-authorization: Basic dGVzdDp0ZXN0
user-agent: test
x-app: app
x-consumer-username: jack
azure-functions
apikey: auth-one
content-type: application/x-www-form-urlencoded
host: 127.0.0.1
proxy-authorization: Basic dGVzdDp0ZXN0
user-agent: test
x-app: app
x-consumer-username: jack
openfunction
apikey: auth-one
content-type: application/x-www-form-urlencoded
host: 127.0.0.1
proxy-authorization: Basic dGVzdDp0ZXN0
user-agent: test
x-app: app
x-consumer-username: jack
