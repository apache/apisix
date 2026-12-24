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
log_level("debug");

add_block_preprocessor(sub {
    my ($block) = @_;

    my $extra_yaml_config = <<_EOC_;
plugins:
    - public-api
    - batch-requests
    - ip-restriction
_EOC_

    $block->set_value("extra_yaml_config", $extra_yaml_config);
});

run_tests;

__DATA__

=== TEST 1: pre-create public API route
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                        "plugins": {
                            "public-api": {}
                        },
                        "uri": "/apisix/batch-requests"
                 }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 2: sanity
--- config
    location = /aggregate {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                 ngx.HTTP_POST,
                 [=[{
                    "query": {
                        "base": "base_query",
                        "conflict": "query_value"
                    },
                    "headers": {
                        "Base-Header": "base",
                        "ConflictHeader": "header_value",
                        "OuterConflict": "common_value"
                    },
                    "pipeline":[
                    {
                        "path": "/b",
                        "headers": {
                            "Header1": "hello",
                            "Header2": "world",
                            "ConflictHeader": "b-header-value"
                        }
                    },{
                        "path": "/c",
                        "method": "PUT"
                    },{
                        "path": "/d",
                        "query": {
                            "one": "thing",
                            "conflict": "d_value"
                        }
                    }]
                }]=],
                [=[[
                {
                    "status": 200,
                    "body":"B",
                    "headers": {
                        "Client-IP": "127.0.0.1",
                        "Base-Header": "base",
                        "Base-Query": "base_query",
                        "X-Res": "B",
                        "X-Header1": "hello",
                        "X-Header2": "world",
                        "X-Conflict-Header": "b-header-value",
                        "X-OuterConflict": "common_value"
                    }
                },
                {
                    "status": 201,
                    "body":"C",
                    "headers": {
                        "Client-IP-From-Hdr": "127.0.0.1",
                        "Base-Header": "base",
                        "Base-Query": "base_query",
                        "X-Res": "C",
                        "X-Method": "PUT"
                    }
                },
                {
                    "status": 202,
                    "body":"D",
                    "headers": {
                        "Base-Header": "base",
                        "Base-Query": "base_query",
                        "X-Res": "D",
                        "X-Query-One": "thing",
                        "X-Query-Conflict": "d_value"
                    }
                }
                ]]=],
                {
                    ConflictHeader = "outer_header",
                    OuterConflict = "outer_conflict"
                })

            ngx.status = code
            ngx.say(body)
        }
    }

    location = /b {
        content_by_lua_block {
            ngx.status = 200
            ngx.header["Client-IP"] = ngx.var.remote_addr
            ngx.header["Base-Header"] = ngx.req.get_headers()["Base-Header"]
            ngx.header["Base-Query"] = ngx.var.arg_base
            ngx.header["X-Header1"] = ngx.req.get_headers()["Header1"]
            ngx.header["X-Header2"] = ngx.req.get_headers()["Header2"]
            ngx.header["X-Conflict-Header"] = ngx.req.get_headers()["ConflictHeader"]
            ngx.header["X-OuterConflict"] = ngx.req.get_headers()["OuterConflict"]
            ngx.header["X-Res"] = "B"
            ngx.print("B")
        }
    }
    location = /c {
        content_by_lua_block {
            ngx.status = 201
            ngx.header["Client-IP-From-Hdr"] = ngx.req.get_headers()["X-Real-IP"]
            ngx.header["Base-Header"] = ngx.req.get_headers()["Base-Header"]
            ngx.header["Base-Query"] = ngx.var.arg_base
            ngx.header["X-Res"] = "C"
            ngx.header["X-Method"] = ngx.req.get_method()
            ngx.print("C")
        }
    }
    location = /d {
        content_by_lua_block {
            ngx.status = 202
            ngx.header["Base-Header"] = ngx.req.get_headers()["Base-Header"]
            ngx.header["Base-Query"] = ngx.var.arg_base
            ngx.header["X-Query-One"] = ngx.var.arg_one
            ngx.header["X-Query-Conflict"] = ngx.var.arg_conflict
            ngx.header["X-Res"] = "D"
            ngx.print("D")
        }
    }
--- request
GET /aggregate
--- response_body
passed



=== TEST 3: missing pipeline
--- config
    location = /aggregate {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                ngx.HTTP_POST,
                [=[{
                    "pipeline1":[
                    {
                        "path": "/b",
                        "headers": {
                            "Header1": "hello",
                            "Header2": "world"
                        }
                    },{
                        "path": "/c",
                        "method": "PUT"
                    },{
                        "path": "/d"
                    }]
                }]=]
                )

            ngx.status = code
            ngx.print(body)
        }
    }
--- request
GET /aggregate
--- error_code: 400
--- response_body
{"error_msg":"bad request body: object matches none of the required: [\"pipeline\"]"}



=== TEST 4: timeout is not number
--- config
    location = /aggregate {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                ngx.HTTP_POST,
                [=[{
                    "timeout": "200",
                    "pipeline":[
                    {
                        "path": "/b",
                        "headers": {
                            "Header1": "hello",
                            "Header2": "world"
                        }
                    },{
                        "path": "/c",
                        "method": "PUT"
                    },{
                        "path": "/d"
                    }]
                }]=]
                )

            ngx.status = code
            ngx.print(body)
        }
    }
--- request
GET /aggregate
--- error_code: 400
--- response_body
{"error_msg":"bad request body: property \"timeout\" validation failed: wrong type: expected integer, got string"}



=== TEST 5: different response time
--- config
    location = /aggregate {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                ngx.HTTP_POST,
                [=[{
                    "timeout": 2000,
                    "pipeline":[
                    {
                        "path": "/b",
                        "headers": {
                            "Header1": "hello",
                            "Header2": "world"
                        }
                    },{
                        "path": "/c",
                        "method": "PUT"
                    },{
                        "path": "/d"
                    }]
                }]=],
                [=[[
                {
                    "status": 200
                },
                {
                    "status": 201
                },
                {
                    "status": 202
                }
                ]]=]
                )

            ngx.status = code
            ngx.say(body)
        }
    }

    location = /b {
        content_by_lua_block {
            ngx.sleep(0.02)
            ngx.status = 200
        }
    }
    location = /c {
        content_by_lua_block {
            ngx.sleep(0.05)
            ngx.status = 201
        }
    }
    location = /d {
        content_by_lua_block {
            ngx.sleep(1)
            ngx.status = 202
        }
    }
--- request
GET /aggregate
--- response_body
passed



=== TEST 6: last request timeout
--- config
    location = /aggregate {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                ngx.HTTP_POST,
                [=[{
                    "timeout": 100,
                    "pipeline":[
                    {
                        "path": "/b",
                        "headers": {
                            "Header1": "hello",
                            "Header2": "world"
                        }
                    },{
                        "path": "/c",
                        "method": "PUT"
                    },{
                        "path": "/d"
                    }]
                }]=],
                [=[[
                {
                    "status": 200
                },
                {
                    "status": 201
                },
                {
                    "status": 504,
                    "reason": "upstream timeout"
                }
                ]]=]
                )

            ngx.status = code
            ngx.say(body)
        }
    }

    location = /b {
        content_by_lua_block {
            ngx.status = 200
        }
    }
    location = /c {
        content_by_lua_block {
            ngx.status = 201
        }
    }
    location = /d {
        content_by_lua_block {
            ngx.sleep(1)
            ngx.status = 202
        }
    }
--- request
GET /aggregate
--- response_body
passed
--- error_log
timeout



=== TEST 7: first request timeout
--- config
    location = /aggregate {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                ngx.HTTP_POST,
                [=[{
                    "timeout": 100,
                    "pipeline":[
                    {
                        "path": "/b",
                        "headers": {
                            "Header1": "hello",
                            "Header2": "world"
                        }
                    },{
                        "path": "/c",
                        "method": "PUT"
                    },{
                        "path": "/d"
                    }]
                }]=],
                [=[[
                {
                    "status": 504,
                    "reason": "upstream timeout"
                }
                ]]=]
                )

            ngx.status = code
            ngx.say(body)
        }
    }

    location = /b {
        content_by_lua_block {
            ngx.sleep(1)
            ngx.status = 200
        }
    }
    location = /c {
        content_by_lua_block {
            ngx.status = 201
        }
    }
    location = /d {
        content_by_lua_block {
            ngx.status = 202
        }
    }
--- request
GET /aggregate
--- response_body
passed
--- error_log
timeout



=== TEST 8: no body in request
--- config
    location = /aggregate {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                ngx.HTTP_POST,
                nil,
                nil
                )

            ngx.status = code
            ngx.print(body)
        }
    }
--- request
GET /aggregate
--- error_code: 400
--- response_body
{"error_msg":"no request body, you should give at least one pipeline setting"}



=== TEST 9: invalid body
--- config
    location = /aggregate {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                ngx.HTTP_POST,
                "invalid json string"
                )

            ngx.status = code
            ngx.print(body)
        }
    }
--- request
GET /aggregate
--- error_code: 400
--- response_body
{"error_msg":"invalid request body: invalid json string, err: Expected value but found invalid token at character 1"}



=== TEST 10: invalid pipeline's path
--- config
    location = /aggregate {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                ngx.HTTP_POST,
                [=[{
                    "pipeline":[
                    {
                        "path": ""
                    }]
                }]=]
                )

            ngx.status = code
            ngx.print(body)
        }
    }
--- request
GET /aggregate
--- error_code: 400
--- response_body
{"error_msg":"bad request body: property \"pipeline\" validation failed: failed to validate item 1: property \"path\" validation failed: string too short, expected at least 1, got 0"}



=== TEST 11: invalid pipeline's method
--- config
    location = /aggregate {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                ngx.HTTP_POST,
                [=[{
                    "pipeline":[{
                        "path": "/c",
                        "method": "put"
                    }]
                }]=]
                )

            ngx.status = code
            ngx.print(body)
        }
    }
--- request
GET /aggregate
--- error_code: 400
--- response_body
{"error_msg":"bad request body: property \"pipeline\" validation failed: failed to validate item 1: property \"method\" validation failed: matches none of the enum values"}



=== TEST 12: invalid pipeline's version
--- config
    location = /aggregate {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                ngx.HTTP_POST,
                [=[{
                    "pipeline":[{
                        "path": "/d",
                        "version":1.2
                    }]
                }]=]
                )

            ngx.status = code
            ngx.print(body)
        }
    }
--- request
GET /aggregate
--- error_code: 400
--- response_body
{"error_msg":"bad request body: property \"pipeline\" validation failed: failed to validate item 1: property \"version\" validation failed: matches none of the enum values"}



=== TEST 13: invalid pipeline's ssl
--- config
    location = /aggregate {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                ngx.HTTP_POST,
                [=[{
                    "pipeline":[{
                        "path": "/d",
                        "ssl_verify":1.2
                    }]
                }]=]
                )

            ngx.status = code
            ngx.print(body)
        }
    }
--- request
GET /aggregate
--- error_code: 400
--- response_body
{"error_msg":"bad request body: property \"pipeline\" validation failed: failed to validate item 1: property \"ssl_verify\" validation failed: wrong type: expected boolean, got number"}



=== TEST 14: invalid pipeline's number
--- config
    location = /aggregate {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                ngx.HTTP_POST,
                [=[{
                    "pipeline":[]
                }]=]
                )
            ngx.status = code
            ngx.print(body)
        }
    }
--- request
GET /aggregate
--- error_code: 400
--- response_body
{"error_msg":"bad request body: property \"pipeline\" validation failed: expect array to have at least 1 items"}



=== TEST 15: when client body has been wrote to temp file
--- config
    client_body_in_file_only on;
    location = /aggregate {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                ngx.HTTP_POST,
                [=[{
                    "timeout": 100,
                    "pipeline":[
                    {
                        "path": "/b",
                        "headers": {
                            "Header1": "hello",
                            "Header2": "world"
                        }
                    },{
                        "path": "/c",
                        "method": "PUT"
                    },{
                        "path": "/d"
                    }]
                }]=],
                [=[[
                    {
                        "status": 200
                    },
                    {
                        "status": 201
                    },
                    {
                        "status": 202
                    }
                ]]=]
                )

            ngx.status = code
            ngx.say(body)
        }
    }

    location = /b {
        content_by_lua_block {
            ngx.status = 200
        }
    }
    location = /c {
        content_by_lua_block {
            ngx.status = 201
        }
    }
    location = /d {
        content_by_lua_block {
            ngx.status = 202
        }
    }
--- request
GET /aggregate
--- response_body
passed



=== TEST 16: copy all header to every request except content
--- config
    client_body_in_file_only on;
    location = /aggregate {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                ngx.HTTP_POST,
                [=[{
                    "timeout": 1000,
                    "pipeline":[
                    {
                        "path": "/b",
                        "headers": {
                            "Header1": "hello",
                            "Header2": "world"
                        }
                    },{
                        "path": "/c",
                        "method": "PUT"
                    },{
                        "path": "/d"
                    }]
                }]=],
                [=[[
                    {
                        "status": 200,
                        "headers": {
                            "X-Cookie": "request-cookies-b",
                            "X-HeaderB": "request-header-b"
                        }
                    },
                    {
                        "status": 201,
                        "headers": {
                            "X-Cookie": "request-cookies-c",
                            "X-HeaderC": "request-header-c"
                        }
                    },
                    {
                        "status": 202,
                        "headers": {
                            "X-Cookie": "request-cookies-d",
                            "X-HeaderD": "request-header-d"
                        }
                    }
                ]]=],
                {
                    Cookie = "request-cookies",
                    OuterHeader = "request-header"
                })

            ngx.status = code
            ngx.say(body)
        }
    }

    location = /b {
        content_by_lua_block {
            ngx.status = 200
            ngx.header["X-Cookie"] = ngx.req.get_headers()["Cookie"] .. "-b"
            ngx.header["X-HeaderB"] = ngx.req.get_headers()["OuterHeader"] .. "-b"
        }
    }
    location = /c {
        content_by_lua_block {
            ngx.status = 201
            ngx.header["X-Cookie"] = ngx.req.get_headers()["Cookie"] .. "-c"
            ngx.header["X-HeaderC"] = ngx.req.get_headers()["OuterHeader"] .. "-c"
        }
    }
    location = /d {
        content_by_lua_block {
            ngx.status = 202
            ngx.header["X-Cookie"] = ngx.req.get_headers()["Cookie"] .. "-d"
            ngx.header["X-HeaderD"] = ngx.req.get_headers()["OuterHeader"] .. "-d"
        }
    }
--- request
GET /aggregate
--- response_body
passed



=== TEST 17: exceed default body limit size (check header)
--- config
    location = /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                 ngx.HTTP_POST,
                 ("1234"):rep(1024 * 1024)
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_code: 413
--- response_body eval
qr/\{"error_msg":"request size 4194304 is greater than the maximum size 1048576 allowed"\}/



=== TEST 18: exceed default body limit size (check file size)
--- request eval
"POST /apisix/batch-requests
" . ("1000\r
" . ("11111111" x 512) . "\r
") x 257 . "0\r
\r
"
--- more_headers
Transfer-Encoding: chunked
--- error_code: 413
--- response_body eval
qr/\{"error_msg":"request size 1052672 is greater than the maximum size 1048576 allowed"\}/
--- error_log
attempt to read body from file



=== TEST 19: add plugin metadata
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/plugin_metadata/batch-requests',
                ngx.HTTP_PUT,
                [[{
                    "max_body_size": 2048
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 20: exceed body limit size
--- config
    location = /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                 ngx.HTTP_POST,
                 ("1234"):rep(1024)
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_code: 413
--- response_body eval
qr/\{"error_msg":"request size 4096 is greater than the maximum size 2048 allowed"\}/



=== TEST 21: exceed body limit size (expected)
--- config
    location = /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body, res_data = t('/apisix/batch-requests',
                 ngx.HTTP_POST,
                 ("1234"):rep(1024),
                 nil,
                 {EXPECT = "100-CONTINUE", ["content-length"] = 4096}
            )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_code: 413
--- response_body eval
qr/\{"error_msg":"request size 4096 is greater than the maximum size 2048 allowed"\}/



=== TEST 22: don't exceed body limit size
--- config
    location = /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                 ngx.HTTP_POST,
                 [=[{
                    "headers": {
                        "Base-Header": "base"
                    },
                    "pipeline":[
                    {
                        "path": "/a",
                        "headers": {
                            "Header1": "hello",
                            "Header2": "world"
                        }
                    }
                    ]
                }]=],
                [=[[
                {
                    "status": 200,
                    "body":"A",
                    "headers": {
                        "Base-Header": "base",
                        "X-Res": "a",
                        "X-Header1": "hello",
                        "X-Header2": "world"
                    }
                }
                ]]=])

            ngx.status = code
            ngx.say(body)
        }
    }
    location = /a {
        content_by_lua_block {
            ngx.status = 200
            ngx.header["Base-Header"] = ngx.req.get_headers()["Base-Header"]
            ngx.header["X-Header1"] = ngx.req.get_headers()["Header1"]
            ngx.header["X-Header2"] = ngx.req.get_headers()["Header2"]
            ngx.header["X-Res"] = "a"
            ngx.print("A")
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 23: invalid body size
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/plugin_metadata/batch-requests',
                ngx.HTTP_PUT,
                [[{
                    "max_body_size": 0
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_code: 400
--- response_body eval
qr/\{"error_msg":"invalid configuration: property \\"max_body_size\\" validation failed: expected 0 to be greater than 0"\}/



=== TEST 24: reject unknown field in a pipeline request
--- config
    location = /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                 ngx.HTTP_POST,
                 [=[{
                    "pipeline":[
                    {
                        "path": "/b",
                        "unknown_field": "x"
                    }
                    ]
                }]=]
            )

            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_code: 400
--- response_body eval
qr/bad request body/



=== TEST 25: accept and forward a request body in a pipeline request
--- config
    location = /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, message, res_body = t('/apisix/batch-requests',
                 ngx.HTTP_POST,
                 [=[{
                    "pipeline":[
                    {
                        "method": "POST",
                        "path": "/echo",
                        "body": "hello"
                    }
                    ]
                }]=]
            )

            ngx.status = code
            ngx.say(res_body)
        }
    }
    location = /echo {
        content_by_lua_block {
            ngx.req.read_body()
            ngx.status = 200
            ngx.print(ngx.req.get_body_data() or "")
        }
    }
--- request
GET /t
--- response_body eval
qr/"body":"hello"/



=== TEST 26: reject timeout below the minimum
--- config
    location = /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                 ngx.HTTP_POST,
                 [=[{
                    "timeout": 0,
                    "pipeline":[
                    {
                        "path": "/b"
                    }
                    ]
                }]=]
            )

            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_code: 400
--- response_body eval
qr/bad request body/



=== TEST 27: set a small max_pipeline_items
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/plugin_metadata/batch-requests',
                ngx.HTTP_PUT,
                [[{
                    "max_pipeline_items": 2
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 28: reject a pipeline with too many requests
--- config
    location = /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                 ngx.HTTP_POST,
                 [=[{
                    "pipeline":[
                    {"path": "/b"},
                    {"path": "/b"},
                    {"path": "/b"}
                    ]
                }]=]
            )

            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_code: 400
--- response_body eval
qr/too many pipeline requests, 3 exceeds the maximum of 2/



=== TEST 29: reject a pipeline entry missing path
--- config
    location = /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/batch-requests',
                 ngx.HTTP_POST,
                 [=[{
                    "pipeline":[
                    {
                        "method": "GET"
                    }
                    ]
                }]=]
            )

            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_code: 400
--- response_body eval
qr/property \\"path\\" is required/



=== TEST 30: keep environment clean
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/plugin_metadata/batch-requests',
                ngx.HTTP_PUT,
                [[{
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 31: configure response body limits
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/plugin_metadata/batch-requests',
                ngx.HTTP_PUT,
                [[{
                    "max_response_body_size": 5,
                    "max_response_body_size_total": 8
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 32: reject a subresponse body over its limit
--- config
    location = /six-bytes {
        content_by_lua_block {
            ngx.header.content_length = 6
            ngx.print("123456")
        }
    }
--- request
POST /apisix/batch-requests
{"pipeline":[{"path":"/six-bytes"}]}
--- error_code: 502
--- response_body
{"error_msg":"response body of pipeline request 1 exceeds max_response_body_size"}



=== TEST 33: reject aggregate response bodies over their limit
--- config
    location = /five-bytes {
        content_by_lua_block {
            ngx.print("12")
            ngx.flush(true)
            ngx.print("345")
        }
    }
    location = /four-bytes {
        content_by_lua_block {
            ngx.print("12")
            ngx.flush(true)
            ngx.print("34")
        }
    }
--- request
POST /apisix/batch-requests
{"headers":{"Connection":"keep-alive"},"pipeline":[{"path":"/five-bytes"},{"path":"/four-bytes"}]}
--- error_code: 502
--- response_body
{"error_msg":"response body of pipeline request 2 exceeds max_response_body_size_total"}



=== TEST 34: allow response bodies at the per-item and aggregate limits
--- config
    location = /five-bytes {
        content_by_lua_block {
            ngx.print("12")
            ngx.flush(true)
            ngx.print("345")
        }
    }
    location = /three-bytes {
        content_by_lua_block {
            ngx.print("1")
            ngx.flush(true)
            ngx.print("23")
        }
    }
--- request
POST /apisix/batch-requests
{"headers":{"Connection":"keep-alive"},"pipeline":[{"path":"/five-bytes"},{"path":"/three-bytes"}]}
--- error_code: 200
--- response_body eval
qr/^\[.*"body":"12345".*"body":"123".*\]$/



=== TEST 35: accept a close-delimited response at the per-item limit
--- config
    location = /close-delimited-five-bytes {
        chunked_transfer_encoding off;
        content_by_lua_block {
            ngx.print("12345")
        }
    }
--- request
POST /apisix/batch-requests
{"pipeline":[{"path":"/close-delimited-five-bytes","headers":{"Connection":"close"}}]}
--- error_code: 200
--- response_body eval
qr/^\[.*"body":"12345".*\]$/
--- no_error_log
read pipeline response body failed



=== TEST 36: reject a close-delimited response over the per-item limit
--- config
    location = /close-delimited-six-bytes {
        chunked_transfer_encoding off;
        content_by_lua_block {
            ngx.print("123456")
        }
    }
--- request
POST /apisix/batch-requests
{"pipeline":[{"path":"/close-delimited-six-bytes","headers":{"Connection":"close"}}]}
--- error_code: 502
--- response_body
{"error_msg":"response body of pipeline request 1 exceeds max_response_body_size"}



=== TEST 37: count a close-delimited response toward the aggregate limit
--- config
    location = /four-bytes-with-length {
        content_by_lua_block {
            ngx.header.content_length = 4
            ngx.print("1234")
        }
    }
    location = /close-delimited-five-bytes {
        chunked_transfer_encoding off;
        content_by_lua_block {
            ngx.print("12345")
        }
    }
--- request
POST /apisix/batch-requests
{"headers":{"Connection":"keep-alive"},"pipeline":[{"path":"/four-bytes-with-length"},{"path":"/close-delimited-five-bytes","headers":{"Connection":"close"}}]}
--- error_code: 502
--- response_body
{"error_msg":"response body of pipeline request 2 exceeds max_response_body_size_total"}



=== TEST 38: report a timeout while reading a close-delimited response
--- config
    location = /close-delimited-timeout {
        chunked_transfer_encoding off;
        content_by_lua_block {
            ngx.print("partial")
            ngx.flush(true)
            ngx.sleep(0.3)
            ngx.print("body")
        }
    }
--- request
POST /apisix/batch-requests
{"timeout":100,"pipeline":[{"path":"/close-delimited-timeout","headers":{"Connection":"close"}}]}
--- error_code: 200
--- response_body_like eval
qr/"read_body_err":"timeout"/
--- response_body_unlike eval
qr/"body":/
--- error_log
read pipeline response body failed: timeout



=== TEST 39: reject an invalid response body limit
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/plugin_metadata/batch-requests',
                ngx.HTTP_PUT,
                [[{
                    "max_response_body_size_total": 0
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_code: 400
--- response_body eval
qr/property \\"max_response_body_size_total\\" validation failed/



=== TEST 40: reset plugin metadata
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/plugin_metadata/batch-requests',
                ngx.HTTP_PUT,
                [[{
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 41: reject a response body over the default per-item limit
--- config
    location = /over-one-mib {
        content_by_lua_block {
            ngx.header.content_length = 1048577
            ngx.print(("x"):rep(1048577))
        }
    }
--- request
POST /apisix/batch-requests
{"pipeline":[{"path":"/over-one-mib"}]}
--- error_code: 502
--- response_body
{"error_msg":"response body of pipeline request 1 exceeds max_response_body_size"}



=== TEST 42: accept the default boundaries and reject the next aggregate byte
--- config
    location = /one-mib {
        content_by_lua_block {
            ngx.header.content_length = 1048576
            ngx.print(("x"):rep(1048576))
        }
    }
    location = /one-byte {
        content_by_lua_block {
            ngx.header.content_length = 1
            ngx.print("x")
        }
    }
--- request
POST /apisix/batch-requests
{"headers":{"Connection":"keep-alive"},"pipeline":[{"path":"/one-mib"},{"path":"/one-mib"},{"path":"/one-mib"},{"path":"/one-mib"},{"path":"/one-mib"},{"path":"/one-mib"},{"path":"/one-mib"},{"path":"/one-mib"},{"path":"/one-mib"},{"path":"/one-mib"},{"path":"/one-byte"}]}
--- error_code: 502
--- response_body
{"error_msg":"response body of pipeline request 11 exceeds max_response_body_size_total"}



=== TEST 43: frame each batch item independently of the chunked outer request
--- config
    location = /echo-body {
        content_by_lua_block {
            ngx.req.read_body()
            ngx.print(ngx.var.http_content_length, ":", ngx.req.get_body_data())
        }
    }
--- request eval
my $body = '{
    "headers": {"Content-Length": "003", "Connection": "keep-alive"},
    "pipeline": [
        {"method": "POST", "path": "/echo-body", "body": "one"},
        {"method": "POST", "path": "/echo-body", "body": "three",
         "headers": {"cOnTeNt-LeNgTh": "005"}}
    ]
}';
"POST /apisix/batch-requests\n" . sprintf("%x\r\n%s\r\n0\r\n\r\n", length($body), $body)
--- more_headers
Transfer-Encoding: chunked
--- response_body_like: "body":"3:one".*"body":"5:three"



=== TEST 44: enforce the destination route's IP allowlist for a chunked batch
--- yaml_config
deployment:
    role: data_plane
    role_data_plane:
        config_provider: yaml
--- apisix_yaml
routes:
  - id: batch
    uri: /apisix/batch-requests
    plugins:
      public-api: {}
  - id: restricted
    uri: /restricted
    plugins:
      ip-restriction:
        whitelist:
          - 192.0.2.10
    upstream:
      type: roundrobin
      nodes:
        "127.0.0.1:1980": 1
#END
--- http_config
set_real_ip_from 127.0.0.1;
real_ip_header X-Real-IP;
--- config
    location = /upstream-hits {
        content_by_lua_block {
            ngx.print(ngx.shared.test:get("restricted-hits") or 0)
        }
    }
--- upstream_server_config
    location = /restricted {
        content_by_lua_block {
            assert(ngx.shared.test:incr("restricted-hits", 1, 0))
            ngx.req.read_body()
            ngx.print(ngx.req.get_body_data())
        }
    }
--- request eval
my $body = '{"pipeline":[{"method":"POST","path":"/restricted","body":"hello"}]}';
my $batch = "POST /apisix/batch-requests\n" . sprintf("%x\r\n%s\r\n0\r\n\r\n", length($body), $body);
[$batch, "GET /upstream-hits", $batch, "GET /upstream-hits"]
--- more_headers eval
[
    "Transfer-Encoding: chunked\nX-Real-IP: 192.0.2.20",
    "",
    "Transfer-Encoding: chunked\nX-Real-IP: 192.0.2.10",
    ""
]
--- error_code eval
[200, 200, 200, 200]
--- response_body_like eval
[qr/"status":403/, qr/^0$/, qr/(?=.*"status":200)(?=.*"body":"hello")/s, qr/^1$/]



=== TEST 45: do not propagate Expect to generated requests
--- config
    location = /t {
        content_by_lua_block {
            local json = require("apisix.core").json
            local t = require("lib.test_admin").test

            for _, source in ipairs({"outer", "batch", "item"}) do
                local item = {method = "POST", path = "/echo-body", body = "hello"}
                local batch = {pipeline = {item}, timeout = 500}
                local headers = {}
                if source == "outer" then
                    headers.Expect = "100-continue"
                elseif source == "batch" then
                    batch.headers = {Expect = "100-continue"}
                else
                    item.headers = {eXpEcT = "100-continue"}
                end

                local code, message, response = t("/apisix/batch-requests",
                    ngx.HTTP_POST, batch, nil, headers)
                if code ~= 200 then
                    ngx.say(source, ": ", code, " ", message)
                else
                    local result = json.decode(response)[1]
                    ngx.say(source, ": ", result.status, " ", result.body)
                end
            end
        }
    }
    location = /echo-body {
        content_by_lua_block {
            ngx.req.read_body()
            ngx.print(ngx.var.http_expect or "no expectation", ": ",
                      ngx.req.get_body_data())
        }
    }
--- request
GET /t
--- response_body
outer: 200 no expectation: hello
batch: 200 no expectation: hello
item: 200 no expectation: hello



=== TEST 46: set a small max_request_header_size_total
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/plugin_metadata/batch-requests',
                ngx.HTTP_PUT,
                [[{
                    "max_request_header_size_total": 4096
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 47: limit the headers and query strings that the pipeline requests end up with
--- config
    location = /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local hits = ngx.shared.test
            local value = ("x"):rep(1000)

            local function send(case, batch, item, count)
                batch.pipeline = {}
                for i = 1, count do
                    batch.pipeline[i] = item
                end

                hits:set("batch-hits", 0)
                local code, body = t("/apisix/batch-requests", ngx.HTTP_POST, batch)
                ngx.say(case, ": ", code, ", requests sent: ", hits:get("batch-hits"))
                if code ~= 200 then
                    ngx.print(body)
                end
            end

            local item = {path = "/hit"}
            send("3 x common headers", {headers = {["X-Common"] = value}}, item, 3)
            send("5 x common headers", {headers = {["X-Common"] = value}}, item, 5)
            send("3 x common query", {query = {common = value}}, item, 3)
            send("5 x common query", {query = {common = value}}, item, 5)

            -- the common entries that a request overrides are not sent
            send("5 x overridden", {headers = {["X-Common"] = value}, query = {common = value}},
                 {path = "/hit", headers = {["x-common"] = "x"}, query = {common = "x"}}, 5)

            -- the name of a header is sent once for each of its values
            local name = ("n"):rep(1000)
            send("3 values", {}, {path = "/hit", headers = {[name] = {1, 2, 3}}}, 1)
            send("5 values", {}, {path = "/hit", headers = {[name] = {1, 2, 3, 4, 5}}}, 1)
        }
    }
    location = /hit {
        content_by_lua_block {
            ngx.shared.test:incr("batch-hits", 1)
        }
    }
--- request
GET /t
--- response_body
3 x common headers: 200, requests sent: 3
5 x common headers: 400, requests sent: 0
{"error_msg":"headers and query strings of pipeline requests exceed max_request_header_size_total"}
3 x common query: 200, requests sent: 3
5 x common query: 400, requests sent: 0
{"error_msg":"headers and query strings of pipeline requests exceed max_request_header_size_total"}
5 x overridden: 200, requests sent: 5
3 values: 200, requests sent: 1
5 values: 400, requests sent: 0
{"error_msg":"headers and query strings of pipeline requests exceed max_request_header_size_total"}



=== TEST 48: reject an invalid max_request_header_size_total
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/plugin_metadata/batch-requests',
                ngx.HTTP_PUT,
                [[{
                    "max_request_header_size_total": 0
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_code: 400
--- response_body eval
qr/property \\"max_request_header_size_total\\" validation failed/



=== TEST 49: reset plugin metadata
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/plugin_metadata/batch-requests',
                ngx.HTTP_PUT,
                [[{
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed
