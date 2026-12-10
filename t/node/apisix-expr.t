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
# apisix.enable_rust_module is true by default: ngx_http_apisix_rs_module is
# loaded, and apisix-expr evaluates the route vars and _meta.filter.
use t::APISIX 'no_plan';

repeat_each(1);
no_long_string();
no_root_location();
no_shuffle();
log_level("info");

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }
});

run_tests;

__DATA__

=== TEST 1: the Admin API rejects vars that apisix-expr does not support
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            for _, vars in ipairs({
                {{"uri", "~~", "^(?!/admin)"}},
                {{"arg_name", "~~", "(a)\\1"}},
                {{"arg_name", "~~", "("}},
            }) do
                local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, {
                    uri = "/hello",
                    vars = vars,
                    upstream = {nodes = {["127.0.0.1:1980"] = 1}, type = "roundrobin"},
                })
                ngx.say(code, " ", core.json.decode(body).error_msg)
            end
        }
    }
--- response_body
400 failed to validate the 'vars' expression: unsupported regex '^(?!/admin)': lookahead assertions
400 failed to validate the 'vars' expression: unsupported regex '(a)\1': back references
400 failed to validate the 'vars' expression: invalid regex '(': missing )



=== TEST 2: the Admin API rejects a _meta.filter that apisix-expr does not support
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/plugin_configs/1', ngx.HTTP_PUT, {
                plugins = {
                    ["response-rewrite"] = {
                        headers = {set = {["X-Filtered"] = "yes"}},
                        _meta = {filter = {{"http_user_agent", "~~", "^(?=curl)"}}},
                    },
                },
            })
            ngx.say(code, " ", core.json.decode(body).error_msg)
        }
    }
--- response_body
400 failed to validate the 'vars' expression: unsupported regex '^(?=curl)': lookahead assertions



=== TEST 3: vars of several variables and a _meta.filter
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, {
                uri = "/hello",
                vars = {
                    {"arg_name", "==", "json"},
                    {"http_x_version", "~~", "^v[0-9]+$"},
                    {"arg_k", "~=", "bad"},
                },
                plugins = {
                    ["response-rewrite"] = {
                        headers = {set = {["X-Filtered"] = "yes"}},
                        _meta = {filter = {{"arg_tag", "in", {"a", "b"}}}},
                    },
                },
                upstream = {nodes = {["127.0.0.1:1980"] = 1}, type = "roundrobin"},
            })
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 4: apisix-expr decides the route and the filter
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local uri = "http://127.0.0.1:" .. ngx.var.server_port
            for _, case in ipairs({
                {"/hello?name=json&k=ok&tag=a", "v2"},
                {"/hello?name=json&k=ok&tag=c", "v2"},
                {"/hello?name=json&k=bad&tag=a", "v2"},
                {"/hello?name=json&k=ok&tag=a", "x2"},
                {"/hello?name=other&k=ok&tag=a", "v2"},
            }) do
                local res, err = http.new():request_uri(uri .. case[1],
                                                        {headers = {["X-Version"] = case[2]}})
                if not res then
                    ngx.say(err)
                    return
                end
                ngx.say(case[1], " ", case[2], ": ", res.status, " ",
                        res.headers["X-Filtered"] or "-")
            end
        }
    }
--- response_body
/hello?name=json&k=ok&tag=a v2: 200 yes
/hello?name=json&k=ok&tag=c v2: 200 -
/hello?name=json&k=bad&tag=a v2: 404 -
/hello?name=json&k=ok&tag=a x2: 404 -
/hello?name=other&k=ok&tag=a v2: 404 -



=== TEST 5: a route synced without the Admin API is rejected too
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            assert(core.etcd.set("/routes/2", {
                uri = "/hello1",
                vars = {{"uri", "~~", "^(?!/admin)"}},
                upstream = {nodes = {["127.0.0.1:1980"] = 1}, type = "roundrobin"},
            }))
            ngx.sleep(0.5)

            local http = require("resty.http")
            local res = assert(http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                                      .. "/hello1"))
            ngx.say(res.status)
        }
    }
--- response_body
404
--- error_log
failed to validate the 'vars' expression: unsupported regex '^(?!/admin)': lookahead assertions



=== TEST 6: with apisix.enable_rust_module false, lua-resty-expr evaluates them
--- yaml_config
apisix:
    node_listen: 1984
    enable_rust_module: false
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/3', ngx.HTTP_PUT, {
                uri = "/hello",
                vars = {{"uri", "~~", "^(?!/admin)"}},
                upstream = {nodes = {["127.0.0.1:1980"] = 1}, type = "roundrobin"},
            })
            ngx.say(code < 300 and "accepted" or body)

            -- route 2, which TEST 5 wrote without the Admin API
            local http = require("resty.http")
            local res = assert(http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                                      .. "/hello1"))
            ngx.print(res.status, " ", res.body)
        }
    }
--- response_body
accepted
200 hello1 world
