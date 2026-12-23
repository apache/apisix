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
no_shuffle();
no_root_location();

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }

    if (!$block->no_error_log && !$block->error_log) {
        $block->set_value("no_error_log", "[error]\n[alert]");
    }

    # allow a single header to be larger than the limit on repeated headers
    $block->set_value("http_config", "large_client_header_buffers 4 256k;");
});

run_tests;

__DATA__

=== TEST 1: add a consumer and a route with hmac-auth
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/consumers',
                ngx.HTTP_PUT,
                [[{
                    "username": "jack",
                    "plugins": {
                        "hmac-auth": {
                            "key_id": "my-access-key",
                            "secret_key": "my-secret-key"
                        }
                    }
                }]]
                )
            if code >= 300 then
                ngx.status = code
                return ngx.say(body)
            end

            code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "hmac-auth": {}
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



=== TEST 2: headers can be repeated in signing up to a limit
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local hmac = require("resty.hmac")

            local date = ngx.http_time(ngx.time())
            local values = {
                ["date"] = date,
                ["x-small"] = "small",
                ["x-large"] = ("v"):rep(100 * 1024),
            }

            -- sign every listed item, in the order in which they are listed
            local function sign(list, uri)
                local items = {"my-access-key"}
                for name in list:gmatch("%S+") do
                    local value = values[(name:lower():gsub("_", "-"))]
                    items[#items + 1] = name == "@request-target" and "GET " .. uri
                                        or name .. ": " .. value
                end
                local signing_string = table.concat(items, "\n") .. "\n"
                local signature = hmac:new("my-secret-key", hmac.ALGOS.SHA256)
                                      :final(signing_string)
                return ngx.encode_base64(signature)
            end

            local long_uri = "/hello?" .. ("q"):rep(40 * 1024)
            for _, case in ipairs({
                {"listed once", "@request-target date x-small"},
                {"large, listed once", "date x-large"},
                {"repeated", "date x-small x-small X-Small x_small date"},
                {"repeated target", "date @request-target @request-target"},
                {"large, repeated", "date x-large x-large"},
                {"large, repeated in upper case", "date x-large X-LARGE"},
                {"large, repeated with underscore", "date x-large x_large"},
                {"large target, repeated", "date" .. (" @request-target"):rep(3), long_uri},
                {"large, repeated, bad signature", "date x-large x-large", nil, "!"},
            }) do
                local name, list, uri, signature = unpack(case, 1, 4)
                uri = uri or "/hello"
                local code = t(uri, ngx.HTTP_GET, nil, nil, {
                    ["Date"] = date,
                    ["X-Small"] = values["x-small"],
                    ["X-Large"] = values["x-large"],
                    ["Authorization"] = 'Signature keyId="my-access-key",algorithm="hmac-sha256",'
                        .. 'headers="' .. list .. '",signature="'
                        .. (signature or sign(list, uri)) .. '"',
                })
                ngx.say(name, ": ", code)
            end
        }
    }
--- response_body
listed once: 200
large, listed once: 200
repeated: 200
repeated target: 200
large, repeated: 401
large, repeated in upper case: 401
large, repeated with underscore: 401
large target, repeated: 401
large, repeated, bad signature: 401
--- grep_error_log eval
qr/client request can't be validated: [^,]+/
--- grep_error_log_out
client request can't be validated: too many repeated headers in signing
client request can't be validated: too many repeated headers in signing
client request can't be validated: too many repeated headers in signing
client request can't be validated: too many repeated headers in signing
client request can't be validated: too many repeated headers in signing
