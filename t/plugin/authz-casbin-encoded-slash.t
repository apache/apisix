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
BEGIN {
    # /v1/ is taken by the test control api
    $ENV{TEST_ENABLE_CONTROL_API_V1} = "0";
}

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

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->yaml_config) {
        $block->set_value("yaml_config", $yaml_config);
    }

    if (!$block->request && !$block->exec) {
        $block->set_value("request", "GET /t");
    }
});

run_tests;

__DATA__

=== TEST 1: set routes sharing one path based policy
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local json = require("toolkit.json")

            local casbin = {
                model = [[
[request_definition]
r = sub, obj, act

[policy_definition]
p = sub, obj, act

[policy_effect]
e = some(where (p.eft == allow))

[matchers]
m = keyMatch(r.sub, p.sub) && keyMatch(r.obj, p.obj) && keyMatch(r.act, p.act)]],
                policy = [[
p, anonymous, /v1/public/*, GET
p, alice, /v1/*, GET]],
                username = "user",
            }

            local routes = {
                {id = 1, uri = "/v1/public/:name"},
                {id = 2, uri = "/v1/:id"},
            }
            for _, r in ipairs(routes) do
                local code, body = t('/apisix/admin/routes/' .. r.id,
                    ngx.HTTP_PUT,
                    json.encode({
                        uri = r.uri,
                        plugins = {
                            ["authz-casbin"] = casbin,
                            ["proxy-rewrite"] = {uri = "/hello"},
                        },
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
            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 2: allowed path on its own route
--- request
GET /v1/public/item
--- response_body
hello world



=== TEST 3: denied path
--- request
GET /v1/secret
--- error_code: 403
--- response_body
{"message":"Access Denied"}



=== TEST 4: encoded slash routed to /v1/:id is checked in its encoded form
--- request
GET /v1/public%2Fitem
--- error_code: 403
--- response_body
{"message":"Access Denied"}



=== TEST 5: lower case encoded slash is checked in its encoded form
--- request
GET /v1/public%2fitem
--- error_code: 403
--- response_body
{"message":"Access Denied"}



=== TEST 6: encoded slash allowed when the policy covers both forms
--- request
GET /v1/public%2Fitem
--- more_headers
user: alice
--- response_body
hello world



=== TEST 7: encoded slash with a dot segment matches on the normalized uri
--- request
GET /v1/public%2F..%2Fsecret
--- error_code: 403
--- response_body
{"message":"Access Denied"}



=== TEST 8: encoded slash is decoded as before when match_uri_encoded_slash is off
--- yaml_config
apisix:
    node_listen: 1984
    match_uri_encoded_slash: false
    router:
        http: 'radixtree_uri_with_parameter'
--- request
GET /v1/public%2Fitem
--- response_body
hello world
