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

our $yaml_config = <<_EOC_;
apisix:
    node_listen: 1984
    match_uri_encoded_slash: true
    router:
        http: 'radixtree_uri_with_parameter'
_EOC_

# mock decision services: everyone may read "/<plugin>/public/*", "admin" may read all
our $http_config = <<'_EOC_';
    server {
        listen 10421;

        location /v1/data/example {
            content_by_lua_block {
                local json = require("toolkit.json")
                ngx.req.read_body()
                local req = json.decode(ngx.req.get_body_data()).input.request
                ngx.log(ngx.WARN, "opa path: ", req.path)
                local allow = req.headers["x-role"] == "admin"
                              or req.path:find("^/opa/public/") ~= nil
                ngx.say(json.encode({result = {
                    allow = allow,
                    headers = {["x-checked-path"] = req.path},
                }}))
            }
        }

        location /check {
            content_by_lua_block {
                local headers = ngx.req.get_headers()
                local uri = headers["x-forwarded-uri"]
                ngx.log(ngx.WARN, "auth uri: ", uri, ", extra: ", headers["x-original-uri"])
                if headers["x-role"] ~= "admin" and not uri:find("/fwd/public/", 1, true) then
                    return ngx.exit(403)
                end
                ngx.say("ok")
            }
        }

        location /wolf/rbac/access_check {
            content_by_lua_block {
                local json = require("toolkit.json")
                local name = ngx.req.get_uri_args().resName
                local admin = ngx.req.get_headers()["x-rbac-token"] == "admin"
                if admin or name:find("^/wolf/public/") then
                    return ngx.say(json.encode({ok = true, data = {
                        userInfo = {id = 1, username = "u", nickname = "n"}}}))
                end
                ngx.status = 401
                ngx.say(json.encode({ok = false, reason = "no permission"}))
            }
        }

        location /resource_set {
            content_by_lua_block {
                -- Keycloak decodes the parsed query argument once more
                local uri = ngx.unescape_uri(ngx.req.get_uri_args().uri)
                ngx.log(ngx.WARN, "resource uri: ", uri)
                if uri:find("^/kc/public/") then
                    return ngx.say('["public"]')
                elseif uri:find("^/kc/[^/]+$") and not uri:find("unregistered") then
                    return ngx.say('["records"]')
                end
                ngx.say('[]')
            }
        }

        location /token {
            content_by_lua_block {
                local json = require("toolkit.json")
                ngx.req.read_body()
                local args = ngx.req.get_post_args()
                if args.grant_type == "client_credentials" then
                    return ngx.say('{"access_token":"sa","expires_in":300}')
                end

                local admin = ngx.req.get_headers()["authorization"] == "Bearer admin"
                local asked = args.permission
                if type(asked) ~= "table" then
                    asked = {asked}
                end
                local granted = {}
                for _, name in ipairs(asked) do
                    if admin or name == "public" then
                        table.insert(granted, {rsid = name, rsname = name})
                    end
                end
                if #granted == 0 then
                    ngx.status = 403
                    return ngx.say('{"error":"access_denied"}')
                end
                ngx.say(json.encode(granted))
            }
        }
    }
_EOC_

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->yaml_config) {
        $block->set_value("yaml_config", $yaml_config);
    }

    if (!$block->http_config) {
        $block->set_value("http_config", $http_config);
    }

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }
});

run_tests;

__DATA__

=== TEST 1: set a public and a parameter route per plugin
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local json = require("toolkit.json")
            local mock = "http://127.0.0.1:10421"

            local code, body = t('/apisix/admin/consumers', ngx.HTTP_PUT, json.encode({
                username = "wolf_encoded_slash",
                plugins = {["wolf-rbac"] = {appid = "encoded-slash", server = mock}},
            }))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local plugins = {
                opa = {["opa"] = {
                    host = mock, policy = "example",
                    send_headers_upstream = {"x-checked-path"},
                }},
                fwd = {["forward-auth"] = {
                    uri = mock .. "/check",
                    request_headers = {"x-role"},
                    extra_headers = {["x-original-uri"] = "$uri"},
                }},
                wolf = {["wolf-rbac"] = {_meta = {disable = false}}},
                kc = {["authz-keycloak"] = {
                    client_id = "apisix", client_secret = "secret",
                    token_endpoint = mock .. "/token",
                    resource_registration_endpoint = mock .. "/resource_set",
                    lazy_load_paths = true,
                }},
                block = {["uri-blocker"] = {
                    block_rules = {"^/block/[^/?]+(\\?.*)?$"},
                }},
            }

            for prefix, conf in pairs(plugins) do
                conf["proxy-rewrite"] = {uri = "/print_request_received"}
                for name, uri in pairs({public = "/public/:name", id = "/:id"}) do
                    local code, body = t('/apisix/admin/routes/' .. prefix .. "-" .. name,
                        ngx.HTTP_PUT,
                        json.encode({
                            uri = "/" .. prefix .. uri,
                            plugins = conf,
                            upstream = {
                                type = "roundrobin",
                                nodes = {["127.0.0.1:1980"] = 1},
                            },
                        })
                    )
                    if code >= 300 then
                        ngx.status = code
                        ngx.say(body)
                        return
                    end
                end
            end
            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 2: allowed paths and denied paths without an encoded slash
--- pipelined_requests eval
["GET /opa/public/item", "GET /opa/secret",
 "GET /fwd/public/item", "GET /fwd/secret",
 "GET /block/public/item", "GET /block/secret"]
--- error_code eval
[200, 403, 200, 403, 200, 403]



=== TEST 3: encoded slash routed to the parameter route is checked in its encoded form
--- pipelined_requests eval
["GET /opa/public%2Fitem", "GET /opa/public%2fitem",
 "GET /fwd/public%2Fitem", "GET /fwd/public%2fitem",
 "GET /block/public%2Fitem", "GET /block/public%2Fitem?a=1"]
--- error_code eval
[403, 403, 403, 403, 403, 403]



=== TEST 4: encoded slash allowed when both forms are allowed
--- pipelined_requests eval
["GET /opa/public%2Fitem", "GET /fwd/public%2Fitem"]
--- more_headers
x-role: admin
--- error_code eval
[200, 200]



=== TEST 5: opa is asked for both forms and the last decision sets the headers
--- request
GET /opa/public%2Fitem
--- more_headers
x-role: admin
--- response_body_like eval
qr/x-checked-path: \/opa\/public%2Fitem/
--- error_log
opa path: /opa/public/item
opa path: /opa/public%2Fitem



=== TEST 6: forward-auth sends both forms with the query string and in extra_headers
--- request
GET /fwd/public%2Fitem?a=1
--- more_headers
x-role: admin
--- error_code: 200
--- error_log
auth uri: /fwd/public/item?a=1, extra: /fwd/public/item
auth uri: /fwd/public%2Fitem?a=1, extra: /fwd/public%2Fitem



=== TEST 7: authz-keycloak without an encoded slash
--- request
GET /kc/public/item
--- more_headers
Authorization: Bearer user
--- error_code: 200



=== TEST 8: authz-keycloak resolves both forms and needs both granted
--- request
GET /kc/public%2Fitem
--- more_headers
Authorization: Bearer user
--- error_code: 403
--- error_log
resource uri: /kc/public/item
resource uri: /kc/public%2Fitem



=== TEST 9: authz-keycloak allows an encoded slash when both are granted
--- request
GET /kc/public%2Fitem
--- more_headers
Authorization: Bearer admin
--- error_code: 200



=== TEST 10: wolf-rbac without an encoded slash
--- request
GET /wolf/public/item?rbac_token=V1%23encoded-slash%23user
--- error_code: 200



=== TEST 11: wolf-rbac checks the encoded form
--- request
GET /wolf/public%2Fitem?rbac_token=V1%23encoded-slash%23user
--- error_code: 401
--- error_log
url: /wolf/public%2Fitem



=== TEST 12: wolf-rbac allows an encoded slash when both forms are allowed
--- request
GET /wolf/public%2Fitem?rbac_token=V1%23encoded-slash%23admin
--- error_code: 200



=== TEST 13: only the decoded form is checked when match_uri_encoded_slash is off
--- yaml_config
apisix:
    node_listen: 1984
    match_uri_encoded_slash: false
    router:
        http: 'radixtree_uri_with_parameter'
--- pipelined_requests eval
["GET /opa/public%2Fitem", "GET /fwd/public%2Fitem",
 "GET /wolf/public%2Fitem?rbac_token=V1%23encoded-slash%23user",
 "GET /block/public%2Fitem"]
--- error_code eval
[200, 200, 200, 200]



=== TEST 14: authz-keycloak rejects when only one form resolves to a resource
--- pipelined_requests eval
["GET /kc/other%2Fitem", "GET /kc/public%2Funregistered"]
--- more_headers
Authorization: Bearer admin
--- error_code eval
[403, 403]



=== TEST 15: authz-keycloak keeps a double encoded slash in the lookup
--- request
GET /kc/public%252Fitem
--- more_headers
Authorization: Bearer user
--- error_code: 403
--- error_log
resource uri: /kc/public%2Fitem
