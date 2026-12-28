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
log_level('debug');
no_long_string();
no_root_location();

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }

    if (!$block->response_body) {
        $block->set_value("response_body", "passed\n");
    }

    if (!$block->no_error_log && !$block->error_log) {
        $block->set_value("no_error_log", "[error]\n[alert]");
    }
});

run_tests;

__DATA__

=== TEST 1: parse graphql only once and use subsequent from cache
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [=[{
                        "methods": ["POST"],
                        "upstream": {
                            "nodes": {
                                "127.0.0.1:1980": 1
                            },
                            "type": "roundrobin"
                        },
                        "plugins": {
                            "serverless-pre-function": {
                                "phase": "header_filter",
                                "functions" : ["return function(conf, ctx)
                                                ngx.log(ngx.WARN, 'find ctx._graphql: ', ctx.var.graphql_name == \"repo\");
                                                ngx.log(ngx.WARN, 'find ctx._graphql: ', ctx.var.graphql_name == \"repo\");
                                                ngx.log(ngx.WARN, 'find ctx._graphql: ', ctx.var.graphql_name == \"repo\");
                                                end"]
                            }
                        },
                        "uri": "/hello",
                        "vars": [["graphql_name", "==", "repo"]]
                }]=]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 2: hit
--- request
POST /hello
query repo {
    owner {
        name
    }
}
--- response_body
hello world
--- error_log
--- grep_error_log eval
qr/serving ctx value from cache for key: graphql_name/
--- grep_error_log_out
serving ctx value from cache for key: graphql_name
serving ctx value from cache for key: graphql_name
serving ctx value from cache for key: graphql_name



=== TEST 3: parse post body only once when multiple different post_arg.* keys are accessed
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [=[{
                        "methods": ["POST"],
                        "upstream": {
                            "nodes": {
                                "127.0.0.1:1980": 1
                            },
                            "type": "roundrobin"
                        },
                        "plugins": {
                            "serverless-post-function": {
                                "phase": "rewrite",
                                "functions" : ["return function(conf, ctx)
                                                ngx.log(ngx.WARN, 'model: ', ctx.var['post_arg.model']);
                                                ngx.log(ngx.WARN, 'stream: ', ctx.var['post_arg.stream']);
                                                ngx.log(ngx.WARN, 'temperature: ', tostring(ctx.var['post_arg.temperature']));
                                                end"]
                            }
                        },
                        "uri": "/hello",
                        "vars": [
                            ["post_arg.model", "==", "gpt-4"]
                        ]
                }]=]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 4: send request with multiple post_arg fields - body parsed only once
--- request
POST /hello
{"model":"gpt-4","stream":true,"temperature":0.7}
--- more_headers
Content-Type: application/json
--- response_body
hello world
--- error_code: 200
--- error_log
model: gpt-4
stream: true
temperature: 0.7
--- grep_error_log eval
qr/reuse parsed request body from ctx cache/
--- grep_error_log_out
reuse parsed request body from ctx cache
reuse parsed request body from ctx cache



=== TEST 5: set_body_data invalidates both body-level cache and post_arg.* variable cache
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [=[{
                        "methods": ["POST"],
                        "upstream": {
                            "nodes": {
                                "127.0.0.1:1980": 1
                            },
                            "type": "roundrobin"
                        },
                        "plugins": {
                            "serverless-pre-function": {
                                "phase": "rewrite",
                                "functions" : ["return function(conf, ctx)
                                                -- first access: parse and cache body
                                                local v1 = ctx.var['post_arg.model']
                                                ngx.log(ngx.WARN, 'before rewrite model: ', tostring(v1));
                                                -- rewrite body: must invalidate both caches
                                                ngx.req.set_body_data('{\"model\":\"claude\",\"temperature\":0.9}')
                                                -- same key: must reflect new body, not stale cache
                                                local v2 = ctx.var['post_arg.model']
                                                ngx.log(ngx.WARN, 'after rewrite model: ', tostring(v2));
                                                -- different key: must also reflect new body
                                                local v3 = ctx.var['post_arg.temperature']
                                                ngx.log(ngx.WARN, 'after rewrite temperature: ', tostring(v3));
                                                end"]
                            }
                        },
                        "uri": "/hello"
                }]=]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 6: send request - set_body_data invalidation is reflected in post_arg.* access
--- request
POST /hello
{"model":"gpt-4","temperature":0.1}
--- more_headers
Content-Type: application/json
--- response_body
hello world
--- error_code: 200
--- error_log
before rewrite model: gpt-4
after rewrite model: claude
after rewrite temperature: 0.9



=== TEST 7: set route matching on post_arg.model
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [=[{
                        "methods": ["POST"],
                        "upstream": {
                            "nodes": {
                                "127.0.0.1:1980": 1
                            },
                            "type": "roundrobin"
                        },
                        "uri": "/hello",
                        "vars": [
                            ["post_arg.model", "==", "gpt-4"]
                        ]
                }]=]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 8: body over max_post_args_readable_size is not read, route not matched
--- yaml_config
apisix:
    node_listen: 1984
    max_post_args_readable_size: 1
--- request eval
"POST /hello
{\"model\":\"gpt-4\",\"pad\":\"" . ("a" x (2 * 1024 * 1024)) . "\"}"
--- more_headers
Content-Type: application/json
--- error_code: 404
--- response_body
{"error_msg":"404 Route Not Found"}
--- error_log
is greater than the maximum size
--- no_error_log
[alert]



=== TEST 9: body within max_post_args_readable_size still matches
--- yaml_config
apisix:
    node_listen: 1984
    max_post_args_readable_size: 1
--- request
POST /hello
{"model":"gpt-4"}
--- more_headers
Content-Type: application/json
--- response_body
hello world
--- error_code: 200



=== TEST 10: body exactly at max_post_args_readable_size still matches (boundary)
--- yaml_config
apisix:
    node_listen: 1984
    max_post_args_readable_size: 1
--- request eval
"POST /hello
{\"model\":\"gpt-4\",\"pad\":\"" . ("a" x (1024 * 1024 - 26)) . "\"}"
--- more_headers
Content-Type: application/json
--- response_body
hello world
--- error_code: 200



=== TEST 11: oversized multipart body is not read, route not matched
--- yaml_config
apisix:
    node_listen: 1984
    max_post_args_readable_size: 1
--- request eval
"POST /hello\n" . "--boundary\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\ngpt-4\r\n--boundary\r\nContent-Disposition: form-data; name=\"pad\"\r\n\r\n" . ("a" x (2 * 1024 * 1024)) . "\r\n--boundary--\r\n"
--- more_headers
Content-Type: multipart/form-data; boundary=boundary
--- error_code: 404
--- response_body
{"error_msg":"404 Route Not Found"}
--- error_log
is greater than the maximum size
--- no_error_log
[alert]



=== TEST 12: within-limit multipart body still matches
--- yaml_config
apisix:
    node_listen: 1984
    max_post_args_readable_size: 1
--- request eval
"POST /hello\n" . "--boundary\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\ngpt-4\r\n--boundary--\r\n"
--- more_headers
Content-Type: multipart/form-data; boundary=boundary
--- response_body
hello world
--- error_code: 200



=== TEST 13: multipart body with a padded part name is not parsed, route not matched
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/hello"
            local padded = "Content-Disposition: form-data; name=\"a" .. (" "):rep(128 * 1024) .. "b\""
            local model = "--x\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\ngpt-4\r\n--x\r\n"

            local start = os.clock()
            for _, body in ipairs({
                model .. padded .. "\r\n\r\nv\r\n--x--\r\n",
                -- file content
                model .. "Content-Disposition: form-data; name=\"file\"\r\n\r\n" .. padded .. "\r\n--x--\r\n",
            }) do
                local httpc = http.new()
                httpc:set_timeout(50000)
                local res, err = httpc:request_uri(uri, {
                    method = "POST",
                    headers = {["Content-Type"] = "multipart/form-data; boundary=x"},
                    body = body,
                })
                assert(res, err)
                ngx.say(res.status)
            end
            local elapsed = os.clock() - start
            assert(elapsed < 2, "took " .. elapsed .. "s")
        }
    }
--- request
GET /t
--- timeout: 60
--- response_body
404
200
--- error_log
invalid Content-Disposition header
