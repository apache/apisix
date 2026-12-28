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

no_long_string();
no_shuffle();
no_root_location();

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }
});

run_tests;

__DATA__

=== TEST 1: body transformer with decoded body (keyword: context)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin")
            local core = require("apisix.core")

            local req_template = ngx.encode_base64[[
                {%
                    local core = require 'apisix.core'
                    local cjson = require 'cjson'
                    context.name = "bar"
                    context.address = nil
                    context.age = context.age + 1
                    local body = core.json.encode(context)
                %}{* body *}
            ]]

            local code, body = t.test('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                string.format([[{
                    "uri": "/echo",
                    "plugins": {
                        "body-transformer": {
                            "request": {
                                "template": "%s"
                            }
                        }
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    }
                }]], req_template)
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 2: verify the transformed body
--- request
POST /echo
{"name": "foo", "address":"LA", "age": 18}
-- response_body
{"name": "bar", "age": 19}



=== TEST 3: body transformer plugin with key-auth that fails
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin")
            local core = require("apisix.core")
            local code, body = t.test('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/foobar",
                    "plugins": {
                        "body-transformer": {
                            "request": {
                                "template": "some-template"
                            }
                        },
                        "key-auth": {}
                    },
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    }
                }]]
            )
            if code >= 300 then
                ngx.status = code
                return
            end
            ngx.sleep(0.5)
            local http = require("resty.http")
            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/foobar"
            local opt = {method = "POST", body = "body", headers = {["Content-Type"] = "application/json"}}
            local httpc = http.new()
            local res = httpc:request_uri(uri, opt)
            assert(res.status == 401)
            ngx.say(res.reason)
        }
    }
--- response_body
Unauthorized



=== TEST 4: response.input_format is kept per request when request and response are both configured
--- config
    location /r1_upstream {
        content_by_lua_block {
            local delay = tonumber(ngx.var.arg_delay)
            if delay and delay > 0 then
                ngx.sleep(delay)
            end
            if ngx.var.arg_fmt == "xml" then
                ngx.header["Content-Type"] = "text/xml"
                ngx.print('<root><msg>world-' .. (ngx.var.arg_id or "0") .. '</msg></root>')
            else
                ngx.header["Content-Type"] = "application/json"
                ngx.print('{"msg":"hello-' .. (ngx.var.arg_id or "0") .. '"}')
            end
        }
    }
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin")
            local http = require("resty.http")
            local router = require("apisix.router")
            local bt = require("apisix.plugins.body-transformer")
            -- base64("GOT={{ msg or (root and root.msg) }}")
            local resp_tmpl = "R09UPXt7IG1zZyBvciAocm9vdCBhbmQgcm9vdC5tc2cpIH19"

            local function create_route(id, uri)
                local code, body = t.test('/apisix/admin/routes/' .. id,
                    ngx.HTTP_PUT,
                    string.format([[{
                        "uri": "%s",
                        "plugins": {
                            "proxy-rewrite": {
                                "uri": "/r1_upstream"
                            },
                            "body-transformer": {
                                "request": {
                                    "input_format": "json",
                                    "template": "b2s="
                                },
                                "response": {
                                    "template": "%s",
                                    "template_is_base64": true
                                }
                            }
                        },
                        "upstream": {
                            "type": "roundrobin",
                            "nodes": {
                                "127.0.0.1:%d": 1
                            }
                        }
                    }]], uri, resp_tmpl, ngx.var.server_port)
                )
                assert(code < 300, body)
            end

            local function send_req(uri)
                local httpc = http.new()
                local scheme = "http"
                local res, err = httpc:request_uri(scheme .. "://127.0.0.1:" .. ngx.var.server_port .. uri, {
                    method = "POST",
                    headers = {["Content-Type"] = "application/json"},
                    body = '{"a":1}',
                })
                assert(res, err)
                return res.status .. ":" .. (res.body or "")
            end

            local orig_hf = bt.header_filter
            local shared_conf_mutated = false
            bt.header_filter = function(conf, ctx)
                orig_hf(conf, ctx)
                if conf.response and conf.response.input_format ~= nil then
                    shared_conf_mutated = true
                end
            end

            create_route(1, "/r1_a")
            create_route(2, "/r1_b")
            ngx.sleep(0.5)

            -- JSON followed by XML on the same route
            ngx.say(send_req("/r1_a?fmt=json&id=1"))
            ngx.say(send_req("/r1_a?fmt=xml&id=2"))

            -- XML followed by JSON on a separate route
            ngx.say(send_req("/r1_b?fmt=xml&id=1"))
            ngx.say(send_req("/r1_b?fmt=json&id=2"))

            -- Concurrent interleaved JSON and XML requests on the same route
            local threads = {}
            for i = 1, 4 do
                local fmt = (i % 2 == 1) and "json" or "xml"
                local delay = (i % 2 == 1) and "0.05" or "0.02"
                threads[i] = ngx.thread.spawn(function()
                    return send_req("/r1_a?fmt=" .. fmt .. "&id=" .. i .. "&delay=" .. delay)
                end)
            end
            for i = 1, 4 do
                local ok, res = ngx.thread.wait(threads[i])
                assert(ok)
                ngx.say(res)
            end

            bt.header_filter = orig_hf

            -- Assert shared route config and cached plugin conf stayed immutable
            local route_conf_mutated = false
            for _, r in ipairs(router.http_routes() or {}) do
                if r and r.value and (tostring(r.value.id) == "1" or tostring(r.value.id) == "2") then
                    if r.value.plugins["body-transformer"].response.input_format ~= nil then
                        route_conf_mutated = true
                    end
                end
            end
            ngx.say("shared_conf_mutated=", tostring(shared_conf_mutated),
                    " route_conf_mutated=", tostring(route_conf_mutated))
        }
    }
--- response_body
200:GOT=hello-1
200:GOT=world-2
200:GOT=world-1
200:GOT=hello-2
200:GOT=hello-1
200:GOT=world-2
200:GOT=hello-3
200:GOT=world-4
shared_conf_mutated=false route_conf_mutated=false
--- no_error_log
[error]
