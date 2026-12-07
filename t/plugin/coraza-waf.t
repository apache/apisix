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
    $ENV{CORAZA_WAF_TAG} = "attack-sqli";
    $ENV{CORAZA_WAF_RULE_ID} = "10901";
    $ENV{CORAZA_WAF_BAD_RANGE} = "10903-10902";
    $ENV{CORAZA_WAF_RULE} = 'SecRule REQUEST_HEADERS:X-Test "@streq v1" "id:10931,phase:1,pass,log"';
    $ENV{CORAZA_WAF_BAD_RULE} = "SecRuleEngine On";
}

use t::APISIX 'no_plan';

repeat_each(1);
no_long_string();
no_shuffle();
no_root_location();

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!defined $block->request) {
        $block->set_value("request", "GET /t");
    }
});

run_tests;

__DATA__

=== TEST 1: schema
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.coraza-waf")
            local cases = {
                {},
                {mode = "On"},
                {crs = {paranoia_level = 2, detection_paranoia_level = 1}},
                {crs = {paranoia_level = 2, detection_paranoia_level = 3}},
                {crs = {disabled_rule_ids = {"942100", "920000-920999"}}},
                {crs = {disabled_rule_ids = {"942999-942100"}}},
                {crs = {disabled_rule_ids = {"abc"}}},
                {crs = {target_exclusions = {{rule_ids = {"942100"}, target = "ARGS:password"}}}},
                {crs = {target_exclusions = {{rule_ids = {"942100"}, target = "ARGS:/^pass/"}}}},
                {crs = {target_exclusions = {{rule_ids = {"942100"}, target = 'ARGS:a" "id:1'}}}},
                {crs = {target_exclusions = {{rule_ids = {"942100"}, target = "RESPONSE_BODY"}}}},
                {custom_rules = {[[SecRule ARGS:a "@streq x" "id:1001,phase:1,pass,log"]]}},
                {custom_rules = {[[secaction "id:1002,phase:1,pass,nolog"]]}},
                {custom_rules = {[[Include @owasp_crs/*.conf]]}},
                {custom_rules = {[[SecRuleEngine On]]}},
                {custom_rules = {[[SecRule ARGS "@rx x" "id:1003,phase:1,pass,ctl:ruleEngine=On"]]}},
                {custom_rules = {[[SecRule ARGS "@rx x" "id:1004,phase:1,pass,CTL: requestBodyAccess=Off"]]}},
                {custom_rules = {[[SecRule ARGS "@rx x" "id: 949110,phase:1,pass"]]}},
                {custom_rules = {"SecRule ARGS \"@rx x\" \"id:1005,phase:1,pass\"\nSecRuleEngine On"}},
                {custom_rules = {[[SecRule REQUEST_URI "@beginsWith /a" "id:1006,phase:1,pass,nolog,ctl:ruleRemoveById=942100"]]}},
                {request_body = {content_types = {"application/*+json"}}},
                {request_body = {content_types = {"Application/JSON"}}},
                {on_inspection_error = "block"},
                {unknown = true},
                {on_build_pending = "deny", build_wait_timeout = 0.5},
                {on_build_pending = "queue"},
                {build_wait_timeout = 0},
                {build_wait_timeout = 601},
                {crs = {disabled_rule_ids = {"$env://CORAZA_WAF_RULE_ID"}}},
                {crs = {target_exclusions = {{rule_ids = {"$env://CORAZA_WAF_RULE_ID"}, target = "ARGS"}}}},
                {custom_rules = {"$env://CORAZA_WAF_BAD_RULE"}},
            }
            for i, conf in ipairs(cases) do
                local ok, err = plugin.check_schema(conf)
                ngx.say(i, ": ", ok and "ok" or err)
            end
        }
    }
--- response_body
1: ok
2: property "mode" validation failed: matches none of the enum values
3: crs.detection_paranoia_level must not be lower than crs.paranoia_level
4: ok
5: ok
6: invalid range 942999-942100 in crs.disabled_rule_ids
7: property "crs" validation failed: property "disabled_rule_ids" validation failed: failed to validate item 1: failed to match pattern "^[0-9]{1,7}(-[0-9]{1,7})?$" with "abc"
8: ok
9: ok
10: property "crs" validation failed: property "target_exclusions" validation failed: failed to validate item 1: property "target" validation failed: failed to match pattern "^(ARGS|ARGS_GET|ARGS_POST|ARGS_NAMES|ARGS_GET_NAMES|ARGS_POST_NAMES|REQUEST_COOKIES|REQUEST_COOKIES_NAMES|REQUEST_HEADERS|REQUEST_HEADERS_NAMES|FILES|FILES_NAMES|XML)(:[A-Za-z0-9_.\\[\\]-]{1,256}|:/[^/\"\\\\\\s]{1,256}/)?$" with "ARGS:a\" \"id:1"
11: property "crs" validation failed: property "target_exclusions" validation failed: failed to validate item 1: property "target" validation failed: failed to match pattern "^(ARGS|ARGS_GET|ARGS_POST|ARGS_NAMES|ARGS_GET_NAMES|ARGS_POST_NAMES|REQUEST_COOKIES|REQUEST_COOKIES_NAMES|REQUEST_HEADERS|REQUEST_HEADERS_NAMES|FILES|FILES_NAMES|XML)(:[A-Za-z0-9_.\\[\\]-]{1,256}|:/[^/\"\\\\\\s]{1,256}/)?$" with "RESPONSE_BODY"
12: ok
13: ok
14: custom_rules[1] must start with SecRule, SecAction or SecMarker
15: custom_rules[1] must start with SecRule, SecAction or SecMarker
16: custom_rules[1] must not change the rule engine or the request body handling
17: custom_rules[1] must not change the rule engine or the request body handling
18: custom_rules[1] rule id 949110 is reserved for the OWASP CRS
19: custom_rules[1] must not contain line breaks
20: ok
21: ok
22: property "request_body" validation failed: property "content_types" validation failed: failed to validate item 1: failed to match pattern "^[a-z0-9!#$&^_.+*-]+/[a-z0-9!#$&^_.+*-]+$" with "Application/JSON"
23: property "on_inspection_error" validation failed: matches none of the enum values
24: additional properties forbidden, found unknown
25: ok
26: property "on_build_pending" validation failed: matches none of the enum values
27: property "build_wait_timeout" validation failed: expected 0 to be greater than 0
28: property "build_wait_timeout" validation failed: expected 601 to be at most 600
29: ok
30: ok
31: ok



=== TEST 2: generated directives
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.coraza-waf")
            local directives = require("apisix.plugins.coraza-waf.directives")
            local conf = {
                crs = {
                    paranoia_level = 2,
                    inbound_anomaly_score_threshold = 10,
                    disabled_rule_ids = {"920350", "942100-942199"},
                    disabled_rule_tags = {"attack-lfi"},
                    target_exclusions = {
                        {rule_ids = {"942200", "941100-941199", "932100-932100"},
                         target = "ARGS:password"},
                    },
                },
                custom_rules = {[[SecRule ARGS:a "@streq x" "id:1001,phase:1,pass,log"]]},
                request_body = {max_size = 1024},
                max_args = 50,
            }
            assert(plugin.check_schema(conf))
            ngx.say(directives.build(conf))
            ngx.say("---")
            conf = {crs = {enable = false}, request_body = {inspect = false}}
            assert(plugin.check_schema(conf))
            ngx.say(directives.build(conf))
        }
    }
--- response_body
Include @coraza.conf-recommended
SecRequestBodyAccess On
SecRequestBodyLimit 1025
SecRequestBodyInMemoryLimit 1025
SecRequestBodyLimitAction ProcessPartial
SecResponseBodyAccess Off
SecAuditEngine Off
SecArgumentsLimit 50
SecRequestBodyJsonDepthLimit 1024
Include @crs-setup.conf.example
SecAction "id:900000,phase:1,pass,nolog,t:none,setvar:tx.blocking_paranoia_level=2"
SecAction "id:900001,phase:1,pass,nolog,t:none,setvar:tx.detection_paranoia_level=2"
SecAction "id:900110,phase:1,pass,nolog,t:none,setvar:tx.inbound_anomaly_score_threshold=10"
SecRule ARGS:a "@streq x" "id:1001,phase:1,pass,log"
Include @owasp_crs/*.conf
SecRuleRemoveById 920350 942100-942199
SecRuleRemoveByTag attack-lfi
SecRuleUpdateTargetById 942200 "!ARGS:password"
SecRuleUpdateTargetById 941100-941199 "!ARGS:password"
SecRuleUpdateTargetById 932100 "!ARGS:password"
SecRuleEngine DetectionOnly
---
Include @coraza.conf-recommended
SecRequestBodyAccess Off
SecRequestBodyLimit 131073
SecRequestBodyInMemoryLimit 131073
SecRequestBodyLimitAction ProcessPartial
SecResponseBodyAccess Off
SecAuditEngine Off
SecArgumentsLimit 1000
SecRequestBodyJsonDepthLimit 1024
SecRuleEngine DetectionOnly



=== TEST 3: route with real-ip, coraza-waf and key-auth
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/consumers', ngx.HTTP_PUT,
                [[{"username":"jack","plugins":{"key-auth":{"key":"auth-one"}}}]])
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            code, body = require("lib.coraza_waf").route(1, {
                custom_rules = {
                    [[SecRule REMOTE_ADDR "@ipMatch 10.1.2.3" "id:10001,phase:1,pass,log,msg:'trusted client ip'"]],
                    [[SecRule UNIQUE_ID "@streq req-0001" "id:10002,phase:1,pass,log,msg:'request id'"]],
                },
            }, {key_auth = true, request_id = true})
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 4: SQL injection without credentials is detected, then rejected by key-auth
--- request
GET /hello?id=1%27%20OR%20%271%27=%271
--- more_headers
X-Forwarded-For: 10.1.2.3
X-Request-Id: req-0001
--- error_code: 401
--- response_headers_like
X-WAF-status: detected
X-WAF-body: none
X-WAF-tx_id: req-0001
X-WAF-rule_ids: ^10001,10002,.*942100.*,949110,980170$
X-WAF-anomaly_score: ^\d+$
X-WAF-matches: ^\[\{"id":10001,"severity":"[a-z]*","msg":"trusted client ip".*"id":942100,"severity":"critical".*"ver":"OWASP_CRS/4\.\d+\.\d+".*
--- no_error_log
[error]



=== TEST 5: clean request with credentials
--- request
GET /hello?id=1
--- more_headers
apikey: auth-one
X-Forwarded-For: 10.9.9.9
--- response_body
hello world
--- response_headers
X-WAF-status: pass
X-WAF-body: none
X-WAF-rule_ids:
X-WAF-error:
--- no_error_log
[error]



=== TEST 6: the transaction ID is the one request-id generates
--- request
GET /hello
--- more_headers
apikey: auth-one
--- response_headers_like
X-WAF-tx_id: [0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}



=== TEST 7: plain route for the body cases
--- config
    location /t {
        content_by_lua_block {
            local code, body = require("lib.coraza_waf").route(1, {
                request_body = {max_size = 256},
            })
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 8: JSON body is inspected
--- request
POST /hello
{"q":"1' UNION SELECT password FROM users--"}
--- more_headers
Content-Type: application/json
--- response_body
hello world
--- response_headers_like
X-WAF-status: detected
X-WAF-body: inspected
X-WAF-rule_ids: .*942\d{3}.*
--- no_error_log
[error]



=== TEST 9: vendor JSON type matches application/*+json
--- request
POST /hello
{"q":"<script>alert(1)</script>"}
--- more_headers
Content-Type: application/vnd.api+json; charset=utf-8
--- response_headers_like
X-WAF-status: detected
X-WAF-body: inspected
X-WAF-rule_ids: .*941100.*



=== TEST 10: urlencoded form is inspected
--- request
POST /hello
name=<script>alert(1)</script>
--- more_headers
Content-Type: application/x-www-form-urlencoded
--- response_headers_like
X-WAF-status: detected
X-WAF-body: inspected
X-WAF-rule_ids: .*941100.*



=== TEST 11: multipart field is inspected
--- request eval
"POST /hello
--b0\r
Content-Disposition: form-data; name=\"comment\"\r
\r
1' UNION SELECT password FROM users--\r
--b0--\r
"
--- more_headers
Content-Type: multipart/form-data; boundary=b0
--- response_headers_like
X-WAF-status: detected
X-WAF-body: inspected
X-WAF-rule_ids: .*942\d{3}.*



=== TEST 12: JSON over max_size is skipped
--- request eval
"POST /hello
{\"q\":\"" . ("a" x 300) . "<script>alert(1)</script>\"}"
--- more_headers
Content-Type: application/json
--- response_headers
X-WAF-status: pass
X-WAF-body: skipped_oversize



=== TEST 13: form over max_size is cut to max_size
--- request eval
"POST /hello
name=<script>alert(1)</script>&pad=" . ("a" x 300) . "&late=<script>alert(2)</script>"
--- more_headers
Content-Type: application/x-www-form-urlencoded
--- response_headers
X-WAF-status: detected
X-WAF-body: truncated



=== TEST 14: content type outside content_types is skipped
--- request
POST /hello
<script>alert(1)</script>
--- more_headers
Content-Type: application/octet-stream
--- response_headers
X-WAF-body: skipped_type
--- raw_response_headers_unlike
X-WAF-rule_ids: [^\r\n]*941



=== TEST 15: compressed body is skipped
--- request
POST /hello
name=<script>alert(1)</script>
--- more_headers
Content-Type: application/x-www-form-urlencoded
Content-Encoding: gzip
--- response_headers
X-WAF-body: skipped_encoding
--- raw_response_headers_unlike
X-WAF-rule_ids: [^\r\n]*941



=== TEST 16: body spooled to a file (over client_body_buffer_size 8k) is read up to max_size
--- request eval
"POST /hello
name=<script>alert(1)</script>&pad=" . ("a" x 9000)
--- more_headers
Content-Type: application/x-www-form-urlencoded
--- response_headers
X-WAF-status: detected
X-WAF-body: truncated



=== TEST 17: argument limit, matched data and a custom deny rule
--- config
    location /t {
        content_by_lua_block {
            local code, body = require("lib.coraza_waf").route(1, {
                max_args = 3,
                log_matched_data = true,
                custom_rules = {
                    [[SecRule REQUEST_HEADERS:X-Test "@streq deny" "id:10003,phase:1,deny,status:403,log,msg:'custom deny'"]],
                },
            })
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 18: arguments past max_args are reported
--- request
GET /hello?a=1&b=2&c=3&d=4
--- response_headers
X-WAF-limits: args



=== TEST 19: deny in DetectionOnly is recorded, not enforced
--- request
GET /hello
--- more_headers
X-Test: deny
--- error_code: 200
--- response_headers_like
X-WAF-status: detected
X-WAF-rule_ids: 10003
X-WAF-matches: .*"id":10003,.*"data":"".*



=== TEST 20: matched data is recorded when log_matched_data is on
--- request
GET /hello?id=1%27%20OR%20%271%27=%271
--- response_headers_like
X-WAF-matches: .*"id":942100,.*"data":"Matched Data: .* found within ARGS_GET:id: 1' OR '1'='1".*



=== TEST 21: too many request headers
--- yaml_config
apisix:
  node_listen: 1984
  max_request_headers_readable: 3
plugin_attr:
  coraza-waf:
    enable: true
--- request
GET /hello
--- more_headers
X-A: 1
X-B: 2
X-C: 3
X-D: 4
--- response_headers
X-WAF-limits: headers



=== TEST 22: a route whose rules do not compile is not loaded
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            local code, body = require("lib.coraza_waf").route(1, {
                custom_rules = {[[SecRule ARGS "@rx (" "id:10004,phase:1,pass,log"]]},
            })
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            -- the Admin API does not build the rule set, the worker does
            ngx.sleep(0.5)
            local http = require("resty.http")
            local res = assert(http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port .. "/hello"))
            ngx.say(res.status, " ", res.headers["X-WAF-status"])
        }
    }
--- response_body
404 nil
--- error_log
failed to check item data of [/apisix/routes]
failed to build the rule set:



=== TEST 23: nor is it loaded when the worker starts
--- request
GET /hello
--- error_code: 404
--- response_headers
X-WAF-status:
--- error_log
failed to build the rule set



=== TEST 24: the library missing fails closed with on_inspection_error reject
--- extra_init_by_lua
    local coraza = require("resty.coraza")
    local load = coraza.load
    coraza.load = function() return load("/no/such/coraza_waf.so") end
--- config
    location /t {
        content_by_lua_block {
            local code, body = require("lib.coraza_waf").route(1, {on_inspection_error = "reject"})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.5)
            local http = require("resty.http")
            local res = assert(http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port .. "/hello"))
            ngx.say(res.status, " ", res.headers["X-WAF-status"], " ", res.headers["X-WAF-error"])
        }
    }
--- response_body
503 error module_unavailable
--- error_log
coraza-waf: module_unavailable: failed to load /no/such/coraza_waf.so



=== TEST 25: binding the plugin is enough, no plugin_attr is needed
--- config
    location /t {
        content_by_lua_block {
            local code, body = require("lib.coraza_waf").route(1, {})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            local http = require("resty.http")
            local httpc = http.new()
            local res = assert(httpc:request_uri("http://127.0.0.1:" .. ngx.var.server_port .. "/hello"))
            ngx.say(res.status, " ", res.headers["X-WAF-status"], " ", res.headers["X-WAF-error"])
        }
    }
--- response_body
200 detected nil
--- no_error_log
[alert]



=== TEST 26: library missing
--- extra_init_by_lua
    local coraza = require("resty.coraza")
    local load = coraza.load
    coraza.load = function() return load("/no/such/coraza_waf.so") end
--- config
    location /t {
        content_by_lua_block {
            local code, body = require("lib.coraza_waf").route(1, {})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            local http = require("resty.http")
            local httpc = http.new()
            local res = assert(httpc:request_uri("http://127.0.0.1:" .. ngx.var.server_port .. "/hello"))
            ngx.say(res.status, " ", res.headers["X-WAF-status"], " ", res.headers["X-WAF-error"])
        }
    }
--- response_body
200 error module_unavailable
--- error_log
failed to load /no/such/coraza_waf.so



=== TEST 27: the rule sets alive per worker are not limited
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            -- each route has its own rule set; the per-worker limit is gone
            for i, uri in ipairs({"/hello", "/hello1", "/hello2"}) do
                local code, body = waf.route(i, {max_args = i * 10}, {uri = uri})
                if code >= 300 then
                    ngx.status = code
                    ngx.say(body)
                    return
                end
                ngx.sleep(0.5)
            end
            local http = require("resty.http")
            for _, uri in ipairs({"/hello", "/hello1", "/hello2"}) do
                local res = assert(http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port .. uri))
                ngx.say(uri, " ", res.headers["X-WAF-tx-id"] and "inspected", " ", res.headers["X-WAF-error"])
            end
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
            t("/apisix/admin/routes/3", ngx.HTTP_DELETE)
        }
    }
--- response_body
/hello inspected nil
/hello1 inspected nil
/hello2 inspected nil
--- no_error_log
config_limit



=== TEST 28: routes with the same configuration share one rule set
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            for i = 1, 3 do
                local code, body = waf.route(i, {max_args = 77}, {uri = "/hello" .. (i == 1 and "" or i - 1)})
                if code >= 300 then
                    ngx.status = code
                    ngx.say(body)
                    return
                end
            end
            ngx.sleep(0.5)
            local http = require("resty.http")
            for _, uri in ipairs({"/hello", "/hello1", "/hello2"}) do
                local res = assert(http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port .. uri))
                ngx.say(uri, " ", res.headers["X-WAF-tx-id"] and "inspected")
            end
            -- frees the rule set of the configuration of route 1 replaced here
            waf.full_gc()
            ngx.say("rule sets: ", waf.stats().rule_sets)
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
            t("/apisix/admin/routes/3", ngx.HTTP_DELETE)
        }
    }
--- response_body
/hello inspected
/hello1 inspected
/hello2 inspected
rule sets: 1



=== TEST 29: the rule set of a deleted route is freed once collected
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local code, body = waf.route(1, {max_args = 4100})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            code, body = waf.route(2, {max_args = 4200}, {uri = "/hello1"})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.5)
            waf.full_gc()
            ngx.say("rule sets: ", waf.stats().rule_sets)
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
            ngx.sleep(0.5)
            waf.full_gc()
            ngx.say("after the delete: ", waf.stats().rule_sets)
        }
    }
--- response_body
rule sets: 2
after the delete: 1



=== TEST 30: a route merged with its service shares the rule set of the same configuration
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local json = require("toolkit.json")
            local code, body = t("/apisix/admin/services/1", ngx.HTTP_PUT, json.encode({
                plugins = waf.plugins({max_args = 88}),
                upstream = {type = "roundrobin", nodes = {["127.0.0.1:1980"] = 1}},
            }))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            code, body = t("/apisix/admin/routes/2", ngx.HTTP_PUT,
                           json.encode({uri = "/hello1", priority = 10, service_id = "1"}))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            code, body = waf.route(1, {max_args = 88})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.5)
            waf.full_gc()
            ngx.say("rule sets: ", waf.stats().rule_sets)
            -- the merged route holds a copy of the service configuration,
            -- which gets the live rule set of the same directives
            local http = require("resty.http")
            for _, uri in ipairs({"/hello1", "/hello"}) do
                local res = assert(http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                                          .. uri .. "?id=1%27%20OR%20%271%27=%271"))
                ngx.say(uri, " ", res.status, " ", res.headers["X-WAF-status"])
            end
            ngx.say("rule sets: ", waf.stats().rule_sets)
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
            t("/apisix/admin/services/1", ngx.HTTP_DELETE)
        }
    }
--- response_body
rule sets: 1
/hello1 200 detected
/hello 200 detected
rule sets: 1



=== TEST 31: global rule inspects requests that match no route
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local json = require("toolkit.json")
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            local code, body = t("/apisix/admin/global_rules/1", ngx.HTTP_PUT,
                json.encode({plugins = waf.plugins({})}))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.5)
            local http = require("resty.http")
            local httpc = http.new()
            local res = assert(httpc:request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                                 .. "/no-route?id=1%27%20OR%20%271%27=%271"))
            ngx.say(res.status, " ", res.headers["X-WAF-status"])
            t("/apisix/admin/global_rules/1", ngx.HTTP_DELETE)
        }
    }
--- response_body
404 detected



=== TEST 32: the library is loaded in HTTP workers once a configuration needs it
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            ngx.say(require("ngx.process").type(), " ", waf.stats().loaded)
            local code, body = waf.route(1, {})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.5)
            ngx.say(require("ngx.process").type(), " ", waf.stats().loaded)
        }
    }
--- response_body
worker false
worker true
--- no_error_log
[error]



=== TEST 33: plain route for HTTP/2
--- config
    location /t {
        content_by_lua_block {
            local code, body = require("lib.coraza_waf").route(1, {})
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 34: HTTP/2 request headers reach Coraza
--- http2
--- request
GET /hello?id=1%27%20OR%20%271%27=%271
--- more_headers
User-Agent: curl/8.0
Accept: */*
--- response_body
hello world
--- response_headers_like
X-WAF-status: detected
X-WAF-body: none
X-WAF-rule_ids: ^942100,949110,980170$



=== TEST 35: HTTP/2 request body reaches Coraza
--- http2
--- request
POST /hello
{"q":"1' UNION SELECT password FROM users--"}
--- more_headers
Content-Type: application/json
User-Agent: curl/8.0
Accept: */*
--- response_body
hello world
--- response_headers_like
X-WAF-status: detected
X-WAF-body: inspected
X-WAF-rule_ids: .*942\d{3}.*



=== TEST 36: route with max_args and an excluded rule range
--- config
    location /t {
        content_by_lua_block {
            local code, body = require("lib.coraza_waf").route(1, {
                max_args = 3,
                crs = {
                    target_exclusions = {
                        { rule_ids = { "942000-942999" }, target = "ARGS:q" },
                    },
                },
            })
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 37: body arguments past max_args are reported
--- request
POST /hello
a=1&b=2&c=3&d=4
--- more_headers
Content-Type: application/x-www-form-urlencoded
User-Agent: curl/8.0
Accept: */*
--- response_headers
X-WAF-body: inspected
X-WAF-limits: args



=== TEST 38: a target exclusion on a rule range applies to every rule in it
--- request
GET /hello?q=1%27%20OR%20%271%27=%271
--- more_headers
User-Agent: curl/8.0
Accept: */*
--- response_headers
X-WAF-status: pass
--- raw_response_headers_unlike eval
qr/x-waf-rule.ids: [^\r\n]*942/i



=== TEST 39: deeply nested JSON at max_size does not stall the worker
--- request eval
"POST /hello\n" . ("[" x 65536) . ("]" x 65536)
--- more_headers
Content-Type: application/json
User-Agent: curl/8.0
Accept: */*
--- timeout: 5
--- response_headers
X-WAF-body: inspected



=== TEST 40: a dotted JSON property does not hide a nested one (GHSA-5gj4-9gm7-2fx2)
--- request
POST /hello
{"account":{"role":"1' OR '1'='1"},"account.role":"safe"}
--- more_headers
Content-Type: application/json
User-Agent: curl/8.0
Accept: */*
--- response_headers_like
X-WAF-status: detected
X-WAF-body: inspected
X-WAF-rule_ids: .*942.*



=== TEST 41: route with a custom deny rule
--- config
    location /t {
        content_by_lua_block {
            local code, body = require("lib.coraza_waf").route(1, {
                custom_rules = {
                    [[SecRule REQUEST_HEADERS:X-Test "@streq deny" "id:10041,phase:1,deny,status:403,log,msg:'custom deny'"]],
                },
            })
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 42: a custom deny that would interrupt is recorded as suppressed
--- request
GET /hello
--- more_headers
X-Test: deny
User-Agent: curl/8.0
Accept: */*
--- error_code: 200
--- response_headers
X-WAF-status: detected
X-WAF-rule_ids: 10041
X-WAF-error: interruption_suppressed



=== TEST 43: an anomaly score over the threshold is recorded as suppressed
--- request
GET /hello?id=1%27%20OR%20%271%27=%271
--- more_headers
User-Agent: curl/8.0
Accept: */*
--- error_code: 200
--- response_headers
X-WAF-status: detected
X-WAF-error: interruption_suppressed



=== TEST 44: a clean request records no suppressed interruption
--- request
GET /hello?name=alice
--- more_headers
User-Agent: curl/8.0
Accept: */*
--- response_headers
X-WAF-status: pass
X-WAF-error:



=== TEST 45: a body without Content-Type is inspected
--- request
POST /hello
id=1' OR '1'='1
--- more_headers
User-Agent: curl/8.0
Accept: */*
--- response_headers_like
X-WAF-status: detected
X-WAF-body: inspected
X-WAF-rule_ids: .*942100.*



=== TEST 46: a body with an unknown Content-Encoding is inspected
--- request
POST /hello
id=1' OR '1'='1
--- more_headers
Content-Type: application/x-www-form-urlencoded
Content-Encoding: foo
User-Agent: curl/8.0
Accept: */*
--- response_headers_like
X-WAF-body: inspected
X-WAF-rule_ids: .*942100.*



=== TEST 47: repeated Content-Type headers do not take the body out of inspection
--- request
POST /hello
{"q": "<script>alert(1)</script>"}
--- more_headers
Content-Type: text/plain
Content-Type: application/json
User-Agent: curl/8.0
Accept: */*
--- response_headers_like
X-WAF-status: detected
X-WAF-body: inspected
X-WAF-rule_ids: .*920620.*941100.*



=== TEST 48: a request body that cannot be read is an inspection error
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local read_body = request.read_body
            request.read_body = function()
                return nil, "error", "failed to read the request body file: gone"
            end
            local http = require("resty.http")
            local httpc = http.new()
            local res = assert(httpc:request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                                 .. "/hello", { method = "POST", body = "a=1" }))
            request.read_body = read_body
            ngx.say(res.status, " ", res.headers["X-WAF-status"], " ",
                    res.headers["X-WAF-error"], " ", res.headers["X-WAF-body"])
        }
    }
--- response_body
200 error runtime_error error
--- error_log
coraza-waf: runtime_error: failed to read the request body file: gone



=== TEST 49: a rule set is built when the configuration reaches the worker
--- extra_init_by_lua
    local coraza = require("resty.coraza")
    local new = coraza.new
    coraza.new = function(directives, opts)
        ngx.log(ngx.WARN, "coraza new in phase ", ngx.get_phase())
        return new(directives, opts)
    end
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {max_args = 4949})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.5)
            waf.full_gc()
            ngx.say("before a request: ", waf.stats().rule_sets)
            local res = waf.request("/hello")
            ngx.say(res.headers["X-WAF-tx-id"] and "inspected", ", after it: ", waf.stats().rule_sets)
        }
    }
--- response_body
before a request: 1
inspected, after it: 1
--- error_log
coraza new in phase timer
--- no_error_log
coraza new in phase rewrite



=== TEST 50: an update whose rules do not compile keeps the previous rules detecting
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local rule = [[SecRule REQUEST_HEADERS:X-Test "@streq v1" "id:10053,phase:1,pass,log"]]
            local code, body = waf.route(1, {custom_rules = {rule}})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.5)
            local http = require("resty.http")
            local function hit()
                local res = assert(http.new():request_uri(
                    "http://127.0.0.1:" .. ngx.var.server_port .. "/hello",
                    {headers = {["X-Test"] = "v1", Host = "localhost",
                                ["User-Agent"] = "curl/8.0", Accept = "*/*"}}))
                ngx.say(res.status, " ", res.headers["X-WAF-status"], " ",
                        res.headers["X-WAF-rule-ids"], " ", res.headers["X-WAF-error"])
            end
            hit()
            code, body = waf.route(1, {custom_rules = {rule, [[SecRule ARGS "@rx (" "id:10054,phase:1,pass"]]}})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.5)
            hit()
        }
    }
--- response_body
200 detected 10053 nil
200 detected 10053 nil
--- error_log
failed to check item data of [/apisix/routes]
failed to build the rule set:



=== TEST 51: route with an inspection budget
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {inspection_budget_ms = 1, request_body = {max_size = 262144}})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            code, body = waf.route(2, {inspection_budget_ms = 1, request_body = {max_size = 262144},
                                       on_inspection_error = "reject"}, {uri = "/hello1"})
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed
--- no_error_log
[alert]



=== TEST 52: an inspection over the budget skips the remaining rules
--- config
    location /t {
        content_by_lua_block {
            -- parsing and inspecting 5000 arguments takes far longer than
            -- 1 ms; what matched before the budget ran out is not asserted
            local fields = {}
            for i = 1, 5000 do
                fields[i] = string.format('"field%d":"value number %d"', i, i)
            end
            local body = "{" .. table.concat(fields, ",") .. "}"
            local http = require("resty.http")
            for _, uri in ipairs({"/hello", "/hello1"}) do
                local res = assert(http.new():request_uri(
                    "http://127.0.0.1:" .. ngx.var.server_port .. uri,
                    {method = "POST", body = body,
                     headers = {["Content-Type"] = "application/json"}}))
                local status = res.headers["X-WAF-status"]
                -- the argument limit may be reached too, before the budget
                -- runs out or not
                local limits = res.headers["X-WAF-limits"] or ""
                ngx.say(uri, " ", res.status, " ", status == "error" and "error" or "inspected",
                        " ", limits:find("budget", 1, true) and "budget" or limits,
                        " ", res.headers["X-WAF-error"])
            end
            require("lib.test_admin").test("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
/hello 200 inspected budget budget_exhausted
/hello1 503 error budget budget_exhausted
--- error_log
coraza-waf: budget_exhausted: inspection_budget_ms ran out in phase



=== TEST 53: custom rules must not read files or the network, nor use the reserved names
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.coraza-waf")
            for i, rule in ipairs({
                [[SecRule REMOTE_ADDR "@rbl bl.example.com" "id:1001,phase:1,pass"]],
                [[SecRule FILES_TMPNAMES "@inspectFile /bin/check" "id:1002,phase:2,pass"]],
                [[SecRule ARGS "@pmFromFile words.txt" "id:1003,phase:2,pass"]],
                [[SecRule ARGS "@rx x" "id:1004,phase:1,pass,ctl:auditEngine=On"]],
                [[SecRule ARGS "@rx x" "id:2147483001,phase:1,pass"]],
                [[SecMarker CORAZA_WAF_BUDGET_END]],
                [[SecRule ARGS "@pm rbl" "id:1005,phase:1,pass"]],
            }) do
                local ok, err = plugin.check_schema({custom_rules = {rule}})
                ngx.say(i, ": ", ok and "ok" or err)
            end
        }
    }
--- response_body
1: custom_rules[1] must not use operators that read files or the network
2: custom_rules[1] must not use operators that read files or the network
3: custom_rules[1] must not use operators that read files or the network
4: custom_rules[1] must not change the audit or debug log
5: custom_rules[1] rule id 2147483001 is reserved
6: custom_rules[1] must not use the reserved name CORAZA_WAF_BUDGET
7: ok



=== TEST 54: route with a JSON depth limit
--- config
    location /t {
        content_by_lua_block {
            local code, body = require("lib.coraza_waf").route(1, {max_json_depth = 3})
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 55: JSON nested deeper than max_json_depth fails to parse
--- request
POST /hello
{"a":{"b":{"c":{"d":{"e":1}}}}}
--- more_headers
Content-Type: application/json
--- response_body
hello world
--- response_headers_like
X-WAF-rule_ids: ^200002



=== TEST 56: the stats of the Control API
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            assert(http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port .. "/hello"))
            local api = require("apisix.plugins.coraza-waf").control_api()[1]
            local status, s = api.handler()
            ngx.say(status, " loaded ", s.loaded, " rule_sets ", s.rule_sets,
                    " close_errors ", s.close_errors, " panics ", s.panics)
            ngx.say("threads ", s.threads > 1, " max_procs ", s.max_procs > 0,
                    " affinity_mismatch ", s.affinity_mismatch, " heap ", s.heap_bytes > 0)
        }
    }
--- response_body
200 loaded true rule_sets 1 close_errors 0 panics 0
threads true max_procs true affinity_mismatch 0 heap true



=== TEST 57: an invalid plugin_attr keeps the sync build
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: queue
--- config
    location /t {
        content_by_lua_block {
            ngx.say(require("lib.coraza_waf").stats().build)
        }
    }
--- response_body
sync
--- error_log
failed to check the plugin_attr[coraza-waf]



=== TEST 58: async: the first request waits for the first build
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- extra_init_by_lua
    require("lib.coraza_waf").slow_builds(1)
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {max_args = 5801, custom_rules = {waf.SLOW_RULE}})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.3)
            ngx.update_time()
            local start = ngx.now()
            local res = waf.request("/hello?id=1%27%20OR%20%271%27=%271")
            ngx.update_time()
            ngx.say(res.status, " ", res.headers["X-WAF-status"], " ", res.headers["X-WAF-error"],
                    ", waited: ", ngx.now() - start > 0.3)
            ngx.say("build: ", waf.stats().build)
        }
    }
--- response_body
200 detected interruption_suppressed, waited: true
build: async



=== TEST 59: async: on_build_pending pass goes on uninspected
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- extra_init_by_lua
    require("lib.coraza_waf").slow_builds(1)
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {max_args = 5901, custom_rules = {waf.SLOW_RULE},
                                             on_build_pending = "pass"})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.3)
            local function hit()
                local res = waf.request("/hello?id=1%27%20OR%20%271%27=%271")
                ngx.say(res.status, " ", res.headers["X-WAF-status"], " ", res.headers["X-WAF-error"])
            end
            hit()
            ngx.sleep(1)
            hit()
        }
    }
--- response_body
200 error not_ready
200 detected interruption_suppressed
--- error_log
coraza-waf: not_ready: the rule set of route#1 is being built



=== TEST 60: async: on_build_pending deny returns 503
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- extra_init_by_lua
    require("lib.coraza_waf").slow_builds(1)
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {max_args = 6001, custom_rules = {waf.SLOW_RULE},
                                             on_build_pending = "deny"})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.3)
            local function hit()
                local res = waf.request("/hello?id=1%27%20OR%20%271%27=%271")
                ngx.say(res.status, " ", res.headers["X-WAF-status"], " ", res.headers["X-WAF-error"])
            end
            hit()
            ngx.sleep(1)
            hit()
        }
    }
--- response_body
503 error not_ready
200 detected interruption_suppressed
--- error_log
coraza-waf: not_ready: the rule set of route#1 is being built



=== TEST 61: async: a wait that times out follows on_inspection_error
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- extra_init_by_lua
    require("lib.coraza_waf").slow_builds(2)
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local conf = {max_args = 6101, custom_rules = {waf.SLOW_RULE}, build_wait_timeout = 0.2}
            local code, body = waf.route(1, conf)
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            conf.on_inspection_error = "reject"
            code, body = waf.route(2, conf, {uri = "/hello1"})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.3)
            for _, uri in ipairs({"/hello", "/hello1"}) do
                local res = waf.request(uri)
                ngx.say(uri, " ", res.status, " ", res.headers["X-WAF-status"], " ",
                        res.headers["X-WAF-error"])
            end
            require("lib.test_admin").test("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
/hello 200 error not_ready
/hello1 503 error not_ready
--- error_log
coraza-waf: not_ready: timed out waiting for the rule set to build



=== TEST 62: async: an update follows on_build_pending while its rule set builds
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- extra_init_by_lua
    require("lib.coraza_waf").slow_builds(1)
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local function put(conf)
                local code, body = waf.route(1, conf)
                assert(code < 300, body)
            end
            put({custom_rules = {waf.rule(10061)}})
            ngx.sleep(0.5)
            waf.show("before", waf.hit("/hello"))

            -- wait: the request waits for the rule set of the update
            put({custom_rules = {waf.rule(10062), waf.SLOW_RULE}})
            ngx.sleep(0.3)
            ngx.update_time()
            local start = ngx.now()
            local res = waf.hit("/hello")
            ngx.update_time()
            waf.show("update, wait", res)
            ngx.say("waited: ", ngx.now() - start > 0.3)

            -- pass: the request goes on uninspected until it is built
            put({custom_rules = {waf.rule(10065), waf.SLOW_RULE}, on_build_pending = "pass"})
            ngx.sleep(0.3)
            waf.show("update, pass", waf.hit("/hello"))
            ngx.sleep(1)
            waf.show("update, pass, built", waf.hit("/hello"))
        }
    }
--- response_body
before: 200 detected 10061 nil
update, wait: 200 detected 10062 nil
waited: true
update, pass: 200 error nil not_ready
update, pass, built: 200 detected 10065 nil
--- error_log
coraza-waf: not_ready: the rule set of route#1 is being built



=== TEST 63: async: an update whose rules do not compile gets configure_failed
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local function put(conf)
                local code, body = waf.route(1, conf)
                assert(code < 300, body)
                ngx.sleep(0.5)
            end
            local invalid = [[SecRule ARGS "@rx (" "id:10064,phase:1,pass"]]
            put({custom_rules = {waf.rule(10063)}})
            waf.show("before", waf.hit("/hello"))
            put({custom_rules = {waf.rule(10063), invalid}})
            waf.show("failed update", waf.hit("/hello"))
            put({custom_rules = {waf.rule(10063), invalid}, on_inspection_error = "reject"})
            waf.show("failed update, reject", waf.hit("/hello"))
        }
    }
--- response_body
before: 200 detected 10063 nil
failed update: 200 error nil configure_failed
failed update, reject: 503 error nil configure_failed
--- error_log
coraza-waf: configure_failed:
--- no_error_log
failed to check item data of [/apisix/routes]



=== TEST 64: async: the rule set of a deleted route is freed once collected
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            for i, uri in ipairs({"/hello", "/hello1"}) do
                local code, body = waf.route(i, {max_args = 6400 + i}, {uri = uri})
                if code >= 300 then
                    ngx.status = code
                    ngx.say(body)
                    return
                end
            end
            ngx.sleep(0.5)
            waf.request("/hello")
            waf.request("/hello1")
            waf.full_gc()
            ngx.say("in use: rule sets ", waf.stats().rule_sets)
            -- the configuration table of route 2 and its rule set
            local route2 = waf.prepared("SecArgumentsLimit 6402")
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
            ngx.sleep(0.5)
            -- rebuilds the router, which caches the matched routes
            waf.request("/hello")
            waf.full_gc()
            -- The etcd watcher of APISIX can keep the configuration table of
            -- route 2 alive a while (a stale stack slot of its coroutine, as
            -- it waits for the next event). The plugin must keep the rule set
            -- only as long as that table.
            local conf_alive = route2.conf ~= nil
            ngx.say("route 2 deleted: rule set freed unless its configuration is alive: ",
                    conf_alive or route2.rule_set == nil,
                    ", rule sets: ", waf.stats().rule_sets == (conf_alive and 2 or 1))
        }
    }
--- response_body
in use: rule sets 2
route 2 deleted: rule set freed unless its configuration is alive: true, rule sets: true



=== TEST 65: async: the worker serves other requests while a rule set builds
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.5)
            waf.request("/hello")

            -- about 0.5 s to build
            local rules = {}
            for i = 1, 200 do
                local alts = {}
                for j = 1, 400 do
                    alts[j] = string.format("w%dx%dy[a-z]{2,5}", i, j)
                end
                rules[i] = string.format([[SecRule ARGS "@rx (%s)" "id:%d,phase:2,pass,nolog"]],
                                         table.concat(alts, "|"), 20000 + i)
            end

            local max_gap, running = 0, true
            local ticker = ngx.thread.spawn(function()
                ngx.update_time()
                local last = ngx.now()
                while running do
                    ngx.sleep(0.01)
                    ngx.update_time()
                    local now = ngx.now()
                    if now - last > max_gap then
                        max_gap = now - last
                    end
                    last = now
                end
            end)

            -- the build runs, its result is only collected after the release
            waf.hold_builds("hold-65")
            -- custom_rules takes 200 rules at most
            rules[#rules] = waf.marker_rule("hold-65", 10065)
            code, body = waf.route(2, {custom_rules = rules}, {uri = "/hello1"})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            for _ = 1, 200 do
                if waf.build_started("hold-65") then
                    break
                end
                ngx.sleep(0.01)
            end
            local done1 = false
            local building = ngx.thread.spawn(function()
                local res1 = waf.request("/hello1?id=1%27%20OR%20%271%27=%271")
                done1 = true
                return res1
            end)
            local res = waf.request("/hello?id=1%27%20OR%20%271%27=%271")
            ngx.say("/hello ", res.status, " ", res.headers["X-WAF-status"],
                    ", /hello1 still waiting: ", not done1)
            waf.release("hold-65")
            local _, res1 = ngx.thread.wait(building)
            ngx.say("/hello1 ", res1.status, " ", res1.headers["X-WAF-status"])
            running = false
            ngx.thread.wait(ticker)
            ngx.say("longest stall under 0.2 s: ", max_gap < 0.2)
            require("lib.test_admin").test("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
/hello 200 detected, /hello1 still waiting: true
/hello1 200 detected
longest stall under 0.2 s: true



=== TEST 66: sync: the same build stalls the worker
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            -- blocks inside the build call for 0.3 s, whatever the compile
            -- time, so that the stall does not depend on the machine
            waf.delay_sync_builds("delay-66", 0.3)
            local rules = {}
            for i = 1, 200 do
                local alts = {}
                for j = 1, 400 do
                    alts[j] = string.format("w%dx%dy[a-z]{2,5}", i, j)
                end
                rules[i] = string.format([[SecRule ARGS "@rx (%s)" "id:%d,phase:2,pass,nolog"]],
                                         table.concat(alts, "|"), 20000 + i)
            end

            local max_gap, running = 0, true
            local ticker = ngx.thread.spawn(function()
                ngx.update_time()
                local last = ngx.now()
                while running do
                    ngx.sleep(0.01)
                    ngx.update_time()
                    local now = ngx.now()
                    if now - last > max_gap then
                        max_gap = now - last
                    end
                    last = now
                end
            end)
            -- custom_rules takes 200 rules at most
            rules[#rules] = waf.marker_rule("delay-66", 10066)
            local code, body = waf.route(2, {custom_rules = rules}, {uri = "/hello1"})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(1.5)
            running = false
            ngx.thread.wait(ticker)
            -- a measurement only: the real compile time adds to the delay
            ngx.log(ngx.WARN, "longest stall during the sync build: ", max_gap, " s")
            ngx.say("longest stall over 0.25 s: ", max_gap > 0.25)
            local res = waf.request("/hello1")
            ngx.say("built: ", res.headers["X-WAF-tx-id"] ~= nil)
            require("lib.test_admin").test("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
longest stall over 0.25 s: true
built: true



=== TEST 67: the rule set of a deleted route is freed once collected, and a new route builds
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            for i, uri in ipairs({"/hello", "/hello1"}) do
                local code, body = waf.route(i, {max_args = 6700 + i}, {uri = uri})
                if code >= 300 then
                    ngx.status = code
                    ngx.say(body)
                    return
                end
            end
            ngx.sleep(0.5)
            local route2 = waf.prepared("SecArgumentsLimit 6702")
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
            ngx.sleep(0.5)
            local code, body = waf.route(3, {max_args = 6703}, {uri = "/hello2"})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.5)
            for _, uri in ipairs({"/hello", "/hello2"}) do
                local res = waf.request(uri)
                ngx.say(uri, " ", res.headers["X-WAF-tx-id"] and "inspected", " ",
                        res.headers["X-WAF-error"])
            end
            waf.full_gc()
            -- the etcd watcher of APISIX can keep the configuration table of
            -- route 2 alive a while; the rule set must not outlive it
            local conf_alive = route2.conf ~= nil
            ngx.say("rule set freed unless its configuration is alive: ",
                    conf_alive or route2.rule_set == nil,
                    ", rule sets: ", waf.stats().rule_sets == (conf_alive and 3 or 2))
            t("/apisix/admin/routes/3", ngx.HTTP_DELETE)
        }
    }
--- response_body
/hello inspected nil
/hello2 inspected nil
rule set freed unless its configuration is alive: true, rule sets: true
--- no_error_log
config_limit



=== TEST 68: without resty.coraza the plugin and its schema load, and requests get module_unavailable
--- extra_init_by_lua_start
    package.loaded["resty.coraza"] = nil
    package.preload["resty.coraza"] = function()
        error("module 'resty.coraza' not found")
    end
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local plugin = require("apisix.plugins.coraza-waf")
            ngx.say("enabled: ", require("apisix.plugin").get("coraza-waf") == plugin)
            local ok, err = plugin.check_schema({custom_rules = {
                [[SecRule ARGS:a "@streq x" "id:10068,phase:1,pass,log"]],
            }})
            ngx.say("check_schema: ", ok and "ok" or err)
            local code, body = waf.route(1, {})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.5)
            local res = waf.request("/hello")
            ngx.say(res.status, " ", res.headers["X-WAF-status"], " ", res.headers["X-WAF-error"])
            ngx.say("loaded: ", waf.stats().loaded, ", resty.coraza loaded: ",
                    type(package.loaded["resty.coraza"]) == "table")
        }
    }
--- response_body
enabled: true
check_schema: ok
200 error module_unavailable
loaded: false, resty.coraza loaded: false
--- error_log
coraza-waf: module_unavailable:
module 'resty.coraza' not found



=== TEST 69: an inspection over the budget keeps its matches and follows on_inspection_error
--- extra_init_by_lua
    -- every inspection reports the budget run out in phase 2, after what
    -- matched before it
    local coraza = require("resty.coraza")
    local eval = coraza.eval
    coraza.eval = function(waf, req)
        local res, err = eval(waf, req)
        if res then
            res.status = "budget"
            res.budget_phase = 2
        end
        return res, err
    end
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local conf = {
                inspection_budget_ms = 60000,
                custom_rules = {
                    [[SecRule REQUEST_HEADERS:X-Test "@streq v1" "id:10069,phase:1,pass,log"]],
                },
            }
            local code, body = waf.route(1, conf)
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            conf.on_inspection_error = "reject"
            code, body = waf.route(2, conf, {uri = "/hello1"})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.5)
            for _, uri in ipairs({"/hello", "/hello1"}) do
                local res = waf.request(uri, {headers = {["X-Test"] = "v1", Host = "localhost",
                                                         ["User-Agent"] = "curl/8.0", Accept = "*/*"}})
                ngx.say(uri, " ", res.status, " ", res.headers["X-WAF-status"], " ",
                        res.headers["X-WAF-rule-ids"], " ", res.headers["X-WAF-limits"], " ",
                        res.headers["X-WAF-error"])
            end
            require("lib.test_admin").test("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
/hello 200 detected 10069 budget budget_exhausted
/hello1 503 error 10069 budget budget_exhausted
--- error_log
coraza-waf: budget_exhausted: inspection_budget_ms ran out in phase 2 after



=== TEST 70: async: a request that waited for an old version inspects with it, the next ones follow their version
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local function put(conf)
                local code, body = waf.route(1, conf)
                assert(code < 300, body)
            end

            -- version A builds, held; a request waits for it
            waf.hold_builds("hold-70a")
            put({custom_rules = {waf.rule(10091), waf.marker_rule("hold-70a", 10094)},
                 build_wait_timeout = 10})
            for _ = 1, 200 do
                if waf.build_started("hold-70a") then
                    break
                end
                ngx.sleep(0.01)
            end
            local waiting = ngx.thread.spawn(waf.hit, "/hello")
            ngx.sleep(0.2)

            -- version B replaces A
            put({custom_rules = {waf.rule(10092)}})
            ngx.sleep(0.5)
            waf.show("newer version", waf.hit("/hello"))

            -- the build of A finishes and the waiting request goes on with it
            waf.release("hold-70a")
            local _, res = ngx.thread.wait(waiting)
            waf.show("request that waited for the old version", res)

            -- version C follows its own on_build_pending while it builds
            waf.hold_builds("hold-70c")
            put({custom_rules = {waf.rule(10093), waf.marker_rule("hold-70c", 10095)},
                 on_build_pending = "pass"})
            ngx.sleep(0.5)
            waf.show("next version building", waf.hit("/hello"))
            waf.release("hold-70c")
            waf.show("next version built", waf.hit("/hello"))
        }
    }
--- response_body
newer version: 200 detected 10092 nil
request that waited for the old version: 200 detected 10091 nil
next version building: 200 error nil not_ready
next version built: 200 detected 10093 nil
--- error_log
coraza-waf: not_ready: the rule set of route#1 is being built



=== TEST 71: more configurations than rule_sets_warning all build and inspect, with a warning
--- timeout: 30
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local n = require("apisix.plugins.coraza-waf").rule_sets_warning + 1
            for i = 1, n do
                local code, body = waf.route(i, {max_args = 6900 + i}, {uri = "/r" .. i})
                if code >= 300 then
                    ngx.status = code
                    ngx.say(body)
                    return
                end
            end
            ngx.sleep(3)
            local inspected = 0
            for i = 1, n do
                local res = waf.request("/r" .. i)
                if res.headers["X-WAF-tx-id"] then
                    inspected = inspected + 1
                end
            end
            ngx.say("inspected: ", inspected == n, ", held: ", waf.stats().held >= n)
            for i = 2, n do
                t("/apisix/admin/routes/" .. i, ngx.HTTP_DELETE)
            end
        }
    }
--- response_body
inspected: true, held: true
--- error_log eval
qr{coraza-waf: rule_sets: \d+ rule sets are alive in this worker; their memory is heap_bytes of /v1/plugin/coraza-waf/stats}
--- no_error_log
[error]



=== TEST 72: a plugin reload keeps the library and the rule sets
--- extra_init_by_lua
    local coraza = require("resty.coraza")
    local new, load = coraza.new, coraza.load
    coraza.counts = {new = 0, load = 0}
    coraza.new = function(...)
        coraza.counts.new = coraza.counts.new + 1
        return new(...)
    end
    coraza.load = function(...)
        coraza.counts.load = coraza.counts.load + 1
        return load(...)
    end
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local counts = require("resty.coraza").counts
            local code, body = waf.route(1, {max_args = 7001})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.5)
            local res = waf.request("/hello")
            ngx.say("before: ", res.headers["X-WAF-tx-id"] ~= nil)
            local builds, loads = counts.new, counts.load
            local before = package.loaded["apisix.plugins.coraza-waf"]

            code, body = t("/apisix/admin/plugins/reload", ngx.HTTP_PUT)
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(1)
            ngx.say("reloaded: ", package.loaded["apisix.plugins.coraza-waf"] ~= before)
            res = waf.request("/hello")
            ngx.say("after: ", res.headers["X-WAF-tx-id"] ~= nil,
                    ", builds: ", counts.new - builds, ", loads: ", counts.load - loads)
        }
    }
--- response_body
before: true
reloaded: true
after: true, builds: 0, loads: 0
--- error_log
start to hot reload plugins
--- no_error_log
[error]



=== TEST 73: async: a request held on an older configuration table inspects with its rule set
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local function put(id, conf, uri)
                local code, body = waf.route(id, conf, {uri = uri})
                assert(code < 300, body)
            end
            waf.sleep_global_rule()

            -- the rule set of B is already live through route 2
            local conf_b = {custom_rules = {waf.rule(10102)}}
            put(2, conf_b, "/hello1")
            ngx.sleep(0.5)

            -- version A of route 1 builds, held; a request on it is held too
            waf.hold_builds("hold-73a")
            put(1, {custom_rules = {waf.rule(10101), waf.marker_rule("hold-73a", 10104)}}, "/hello")
            for _ = 1, 200 do
                if waf.build_started("hold-73a") then
                    break
                end
                ngx.sleep(0.01)
            end
            ngx.sleep(0.3)
            local old = ngx.thread.spawn(waf.hit, "/hello", {headers = {["X-Sleep"] = "1.5"}})
            ngx.sleep(0.2)

            -- version B is ready at once
            put(1, conf_b, "/hello")
            ngx.sleep(0.5)
            waf.show("newer version", waf.hit("/hello"))

            -- A becomes ready, then the held request on it goes on
            waf.release("hold-73a")
            local _, res = ngx.thread.wait(old)
            waf.show("request on the older version", res)

            -- version C denies while it builds
            waf.hold_builds("hold-73c")
            put(1, {custom_rules = {waf.rule(10103), waf.marker_rule("hold-73c", 10105)},
                    on_build_pending = "deny"}, "/hello")
            ngx.sleep(0.5)
            waf.show("next version building", waf.hit("/hello"))
            waf.release("hold-73c")
            waf.show("next version built", waf.hit("/hello"))

            t("/apisix/admin/global_rules/1", ngx.HTTP_DELETE)
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
newer version: 200 detected 10102 nil
request on the older version: 200 detected 10101 nil
next version building: 503 error nil not_ready
next version built: 200 detected 10103 nil
--- error_log
coraza-waf: not_ready: the rule set of route#1 is being built



=== TEST 74: a plugin reload retries a library that could not be loaded
--- extra_init_by_lua_start
    package.loaded["resty.coraza"] = nil
    package.preload["resty.coraza"] = function()
        error("module 'resty.coraza' not found")
    end
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local code, body = waf.route(1, {max_args = 7401})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.5)
            local res = waf.request("/hello")
            ngx.say("missing: ", res.headers["X-WAF-status"], " ", res.headers["X-WAF-error"])

            -- the library is installed, then the plugins are reloaded
            package.preload["resty.coraza"] = nil
            code, body = t("/apisix/admin/plugins/reload", ngx.HTTP_PUT)
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(1)
            res = waf.request("/hello")
            ngx.say("after the reload: ", res.headers["X-WAF-tx-id"] ~= nil, " ",
                    res.headers["X-WAF-error"], ", loaded: ", waf.stats().loaded)
        }
    }
--- response_body
missing: error module_unavailable
after the reload: true nil, loaded: true
--- error_log
start to hot reload plugins
module 'resty.coraza' not found



=== TEST 75: async: requests waiting for two versions each inspect with their version
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local function put(conf)
                local code, body = waf.route(1, conf)
                assert(code < 300, body)
            end
            local function building(marker, id)
                waf.hold_builds(marker)
                put({custom_rules = {waf.rule(id), waf.marker_rule(marker, id + 10)},
                     build_wait_timeout = 10})
                for _ = 1, 200 do
                    if waf.build_started(marker) then
                        break
                    end
                    ngx.sleep(0.01)
                end
                ngx.sleep(0.3)
                local th = ngx.thread.spawn(waf.hit, "/hello")
                ngx.sleep(0.2)
                return th
            end

            -- v1 builds with request A waiting, then v2 with request B
            local a = building("hold-75a", 10751)
            local b = building("hold-75b", 10752)
            waf.release("hold-75a")
            local _, res = ngx.thread.wait(a)
            waf.show("A", res)
            waf.release("hold-75b")
            _, res = ngx.thread.wait(b)
            waf.show("B", res)

            -- a request on v3 waits for v3
            local c = building("hold-75c", 10753)
            waf.release("hold-75c")
            _, res = ngx.thread.wait(c)
            waf.show("C", res)
        }
    }
--- response_body
A: 200 detected 10751 nil
B: 200 detected 10752 nil
C: 200 detected 10753 nil
--- no_error_log
[error]



=== TEST 76: dead rule sets are collected before the rule set warning
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            -- route 1 of the previous test and three versions of it here reach
            -- the warning only with route 2, so that the collection runs then
            require("apisix.plugins.coraza-waf").rule_sets_warning = 4
            -- without automatic collections, the replaced versions of route 1
            -- stay alive until the plugin collects
            collectgarbage("stop")
            for i = 1, 3 do
                local code, body = waf.route(1, {max_args = 7600 + i})
                assert(code < 300, body)
                ngx.sleep(0.3)
            end
            local code, body = waf.route(2, {max_args = 7610}, {uri = "/hello1"})
            assert(code < 300, body)
            ngx.sleep(0.5)
            local held = waf.stats().held
            collectgarbage("restart")
            for _, uri in ipairs({"/hello", "/hello1"}) do
                local res = waf.request(uri)
                ngx.say(uri, " ", res.headers["X-WAF-tx-id"] and "inspected")
            end
            ngx.say("held at most the warning: ", held <= 4)
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
/hello inspected
/hello1 inspected
held at most the warning: true
--- no_error_log
coraza-waf: rule_sets:



=== TEST 77: async: a version whose directives are live is ready at once
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local function put(conf)
                local code, body = waf.route(1, conf)
                assert(code < 300, body)
            end
            waf.sleep_global_rule()

            -- version A builds rule set X; deny never applies to it once built
            local conf_x = {custom_rules = {waf.rule(10771)}, on_build_pending = "deny"}
            put(conf_x)
            ngx.sleep(0.5)
            waf.show("A", waf.hit("/hello"))

            -- version B builds Y, held; a request on B is held too
            waf.hold_builds("hold-77b")
            put({custom_rules = {waf.rule(10772), waf.marker_rule("hold-77b", 10782)}})
            for _ = 1, 200 do
                if waf.build_started("hold-77b") then
                    break
                end
                ngx.sleep(0.01)
            end
            ngx.sleep(0.3)
            local old = ngx.thread.spawn(waf.hit, "/hello", {headers = {["X-Sleep"] = "1.5"}})
            ngx.sleep(0.2)

            -- version C has the directives of A: X is live, so C does not deny
            put(conf_x)
            ngx.sleep(0.5)
            waf.show("C", waf.hit("/hello"))

            -- B becomes ready, then the held request on it goes on
            waf.release("hold-77b")
            local _, res = ngx.thread.wait(old)
            waf.show("request on B", res)

            -- version D denies while it builds
            waf.hold_builds("hold-77d")
            put({custom_rules = {waf.rule(10773), waf.marker_rule("hold-77d", 10783)},
                 on_build_pending = "deny"})
            ngx.sleep(0.5)
            waf.show("D building", waf.hit("/hello"))
            waf.release("hold-77d")
            waf.show("D built", waf.hit("/hello"))

            t("/apisix/admin/global_rules/1", ngx.HTTP_DELETE)
        }
    }
--- response_body
A: 200 detected 10771 nil
C: 200 detected 10771 nil
request on B: 200 detected 10772 nil
D building: 503 error nil not_ready
D built: 200 detected 10773 nil
--- error_log
coraza-waf: not_ready: the rule set of route#1 is being built



=== TEST 78: a repeated request ID inspects with its first value
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {custom_rules = {
                [[SecRule UNIQUE_ID "@streq id-a" "id:10781,phase:1,pass,log"]],
            }}, {request_id = true})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.5)
            local res = waf.request("/hello", {headers = {["X-Request-Id"] = {"id-a", "id-b"},
                                                          ["User-Agent"] = "curl/8.0", Accept = "*/*"}})
            ngx.say(res.status, " ", res.headers["X-WAF-status"], " ",
                    (res.headers["X-WAF-rule-ids"] or ""):find("10781", 1, true) ~= nil,
                    " ", res.headers["X-WAF-tx-id"], " ", res.headers["X-WAF-error"])
        }
    }
--- response_body
200 detected true id-a nil
--- no_error_log
[error]



=== TEST 79: async: routes sharing a plugin_config both follow on_build_pending during an update
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local json = require("toolkit.json")
            local function plugin_config(conf)
                local code, body = t("/apisix/admin/plugin_configs/1", ngx.HTTP_PUT,
                                     json.encode({plugins = waf.plugins(conf)}))
                assert(code < 300, body)
            end
            plugin_config({custom_rules = {waf.rule(10791)}, on_build_pending = "deny"})
            for i, uri in ipairs({"/hello", "/hello1"}) do
                local code, body = t("/apisix/admin/routes/" .. i, ngx.HTTP_PUT, json.encode({
                    uri = uri, priority = 10, plugin_config_id = "1",
                    upstream = {type = "roundrobin", nodes = {["127.0.0.1:1980"] = 1}},
                }))
                assert(code < 300, body)
            end
            ngx.sleep(0.5)
            waf.show("/hello", waf.hit("/hello"))
            waf.show("/hello1", waf.hit("/hello1"))

            waf.hold_builds("hold-79")
            plugin_config({custom_rules = {waf.rule(10792), waf.marker_rule("hold-79", 10793)},
                           on_build_pending = "deny"})
            ngx.sleep(0.5)
            waf.show("/hello building", waf.hit("/hello"))
            waf.show("/hello1 building", waf.hit("/hello1"))
            waf.release("hold-79")
            waf.show("/hello built", waf.hit("/hello"))
            waf.show("/hello1 built", waf.hit("/hello1"))

            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            t("/apisix/admin/plugin_configs/1", ngx.HTTP_DELETE)
        }
    }
--- response_body
/hello: 200 detected 10791 nil
/hello1: 200 detected 10791 nil
/hello building: 503 error nil not_ready
/hello1 building: 503 error nil not_ready
/hello built: 200 detected 10792 nil
/hello1 built: 200 detected 10792 nil
--- error_log
coraza-waf: not_ready: the rule set of route#



=== TEST 80: async: a route recreated with failing rules follows on_build_pending, then gets configure_failed
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local code, body = waf.route(1, {custom_rules = {waf.rule(10811)}})
            assert(code < 300, body)
            ngx.sleep(0.5)
            waf.show("before", waf.hit("/hello"))
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            ngx.sleep(0.5)

            waf.hold_builds("hold-81")
            code, body = waf.route(1, {custom_rules = {waf.rule(10812), waf.marker_rule("hold-81", 10813),
                                                       [[SecRule ARGS "@rx (" "id:10814,phase:1,pass"]]},
                                       on_build_pending = "deny"})
            assert(code < 300, body)
            ngx.sleep(0.5)
            waf.show("recreated, building", waf.hit("/hello"))
            waf.release("hold-81")
            waf.show("recreated, failed", waf.hit("/hello"))
        }
    }
--- response_body
before: 200 detected 10811 nil
recreated, building: 503 error nil not_ready
recreated, failed: 200 error nil configure_failed
--- error_log
coraza-waf: not_ready: the rule set of route#1
coraza-waf: configure_failed:



=== TEST 81: a plugin reload from async to sync takes over a build in flight
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            waf.hold_builds("hold-82")
            local code, body = waf.route(1, {custom_rules = {waf.rule(10821), waf.marker_rule("hold-82", 10822)},
                                             build_wait_timeout = 10})
            assert(code < 300, body)
            for _ = 1, 200 do
                if waf.build_started("hold-82") then
                    break
                end
                ngx.sleep(0.01)
            end

            -- the reload reads the configuration file again
            local path = require("apisix.core.profile"):yaml_path("config")
            local f = assert(io.open(path))
            local yaml = f:read("*a"):gsub("build: async", "build: sync")
            f:close()
            f = assert(io.open(path, "w"))
            f:write(yaml)
            f:close()
            code, body = t("/apisix/admin/plugins/reload", ngx.HTTP_PUT)
            assert(code < 300, body)
            ngx.sleep(1)
            local _, s = package.loaded["apisix.plugins.coraza-waf"].control_api()[1].handler()
            ngx.say("build: ", s.build)

            local th = ngx.thread.spawn(waf.hit, "/hello")
            ngx.sleep(0.2)
            waf.release("hold-82")
            local _, res = ngx.thread.wait(th)
            waf.show("waited for the inherited build", res)
        }
    }
--- response_body
build: sync
waited for the inherited build: 200 detected 10821 nil
--- no_error_log
[error]



=== TEST 82: after a reload from async to sync, an update does not take a build in flight for valid rules
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local code, body = waf.route(2, {custom_rules = {waf.rule(10831)}}, {uri = "/hello1"})
            assert(code < 300, body)
            ngx.sleep(1)
            waf.show("route 2 before", waf.hit("/hello1"))

            -- route 1 starts an async build of rules that do not compile
            local bad = {custom_rules = {[[SecRule ARGS "@rx (" "id:10832,phase:1,pass,log"]],
                                         waf.marker_rule("hold-83", 10833)}}
            waf.hold_builds("hold-83")
            code, body = waf.route(1, bad)
            assert(code < 300, body)
            for _ = 1, 200 do
                if waf.build_started("hold-83") then
                    break
                end
                ngx.sleep(0.01)
            end

            local path = require("apisix.core.profile"):yaml_path("config")
            local f = assert(io.open(path))
            local yaml = f:read("*a"):gsub("build: async", "build: sync")
            f:close()
            f = assert(io.open(path, "w"))
            f:write(yaml)
            f:close()
            code, body = t("/apisix/admin/plugins/reload", ngx.HTTP_PUT)
            assert(code < 300, body)
            ngx.sleep(1)

            -- route 2 takes the same rules while that build is still held:
            -- the sync check compiles them and rejects the update
            code, body = waf.route(2, bad, {uri = "/hello1"})
            assert(code < 300, body)
            ngx.sleep(1)
            waf.release("hold-83")
            ngx.sleep(0.5)
            waf.show("route 2 after", waf.hit("/hello1"))
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
route 2 before: 200 detected 10831 nil
route 2 after: 200 detected 10831 nil
--- error_log
failed to build the rule set



=== TEST 83: after a reload from async to sync, an update with the same valid rules does not wait for the build in flight
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            -- route 1 starts an async build of valid rules
            local good = {custom_rules = {waf.rule(10842), waf.marker_rule("hold-84", 10843)}}
            waf.hold_builds("hold-84")
            local code, body = waf.route(1, good)
            assert(code < 300, body)
            for _ = 1, 200 do
                if waf.build_started("hold-84") then
                    break
                end
                ngx.sleep(0.01)
            end

            local path = require("apisix.core.profile"):yaml_path("config")
            local f = assert(io.open(path))
            local yaml = f:read("*a"):gsub("build: async", "build: sync")
            f:close()
            f = assert(io.open(path, "w"))
            f:write(yaml)
            f:close()
            code, body = t("/apisix/admin/plugins/reload", ngx.HTTP_PUT)
            assert(code < 300, body)
            ngx.sleep(1)

            -- a new route 2 takes the same rules while the build is held: the sync
            -- check compiles them instead of waiting in the config sync, so the
            -- update is applied at once, and route 1 moves to that rule set
            code, body = waf.route(2, good, {uri = "/hello1"})
            assert(code < 300, body)
            ngx.sleep(0.3)
            waf.show("route 2 while held", waf.hit("/hello1"))
            waf.show("route 1 while held", waf.hit("/hello"))
            waf.release("hold-84")
            ngx.sleep(1)
            waf.show("route 1", waf.hit("/hello"))
            waf.show("route 2", waf.hit("/hello1"))
            waf.full_gc()
            ngx.say("rule sets: ", waf.stats().rule_sets)
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
route 2 while held: 200 detected 10842 nil
route 1 while held: 200 detected 10842 nil
route 1: 200 detected 10842 nil
route 2: 200 detected 10842 nil
rule sets: 1
--- no_error_log
[error]



=== TEST 84: coraza-waf on a consumer is rejected
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/consumers', ngx.HTTP_PUT,
                [[{"username":"jack","plugins":{"key-auth":{"key":"auth-one"},"coraza-waf":{}}}]])
            ngx.status = code
            ngx.print(body)
        }
    }
--- error_code: 400
--- response_body
{"error_msg":"invalid plugins configuration: failed to check the configuration of plugin coraza-waf err: coraza-waf is not supported on consumers"}



=== TEST 85: coraza-waf on a consumer group, the route has key-auth only
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local json = require("toolkit.json")
            local waf = require("lib.coraza_waf")
            local code, body = t('/apisix/admin/consumer_groups/waf', ngx.HTTP_PUT, json.encode({
                plugins = {
                    ["coraza-waf"] = {
                        custom_rules = {waf.rule(10861)},
                        on_inspection_error = "reject",
                    },
                },
            }))
            assert(code < 300, body)
            code, body = t('/apisix/admin/consumers', ngx.HTTP_PUT,
                [[{"username":"jack","group_id":"waf","plugins":{"key-auth":{"key":"auth-one"}}}]])
            assert(code < 300, body)
            local route = {
                uri = "/hello",
                plugins = waf.plugins(nil, {key_auth = true}),
                upstream = {type = "roundrobin", nodes = {["127.0.0.1:1980"] = 1}},
            }
            code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, json.encode(route))
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 86: a request of the group gets consumer_scope and on_inspection_error
--- request
GET /hello
--- more_headers
apikey: auth-one
X-Test: v1
--- error_code: 503
--- response_headers
X-WAF-status: error
X-WAF-error: consumer_scope
X-WAF-rule_ids:
--- error_log
coraza-waf: consumer_scope: coraza-waf is not supported on consumers or consumer groups



=== TEST 87: with coraza-waf on the route as well, the route's configuration inspects the request
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {custom_rules = {waf.rule(10881)}},
                                         {key_auth = true})
            assert(code < 300, body)
            ngx.sleep(0.5)
            local res = waf.hit("/hello", {headers = {apikey = "auth-one", ["X-Test"] = "v1"}})
            waf.show("route and group", res)
            local t = require("lib.test_admin").test
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            t("/apisix/admin/consumers/jack", ngx.HTTP_DELETE)
            t("/apisix/admin/consumer_groups/waf", ngx.HTTP_DELETE)
        }
    }
--- response_body
route and group: 200 detected 10881 nil
--- no_error_log
consumer_scope



=== TEST 88: a consumer group configuration with a secret reference, which requests get resolved in a copy
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local json = require("toolkit.json")
            local waf = require("lib.coraza_waf")
            local code, body = t('/apisix/admin/consumer_groups/waf', ngx.HTTP_PUT, json.encode({
                plugins = {
                    ["coraza-waf"] = {
                        crs = {disabled_rule_tags = {"$env://CORAZA_WAF_TAG"}},
                        custom_rules = {waf.rule(10881)},
                        on_inspection_error = "reject",
                    },
                },
            }))
            assert(code < 300, body)
            code, body = t('/apisix/admin/consumers', ngx.HTTP_PUT,
                [[{"username":"jack","group_id":"waf","plugins":{"key-auth":{"key":"auth-one"}}}]])
            assert(code < 300, body)
            code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, json.encode({
                uri = "/hello",
                plugins = waf.plugins(nil, {key_auth = true}),
                upstream = {type = "roundrobin", nodes = {["127.0.0.1:1980"] = 1}},
            }))
            assert(code < 300, body)
            ngx.sleep(0.5)
            waf.show("group", waf.hit("/hello", {headers = {apikey = "auth-one"}}))
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            t("/apisix/admin/consumers/jack", ngx.HTTP_DELETE)
            t("/apisix/admin/consumer_groups/waf", ngx.HTTP_DELETE)
        }
    }
--- response_body
group: 503 error nil consumer_scope
--- error_log
coraza-waf: consumer_scope



=== TEST 89: a consumer loaded while the plugin was disabled is not inspected once it is enabled
--- extra_yaml_config
plugins:
  - real-ip
  - key-auth
  - serverless-post-function
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local json = require("toolkit.json")
            local waf = require("lib.coraza_waf")
            local code, body = t('/apisix/admin/consumers', ngx.HTTP_PUT,
                [[{"username":"jack","plugins":{"key-auth":{"key":"auth-one"}}}]])
            assert(code < 300, body)
            -- the Admin API does not take a disabled plugin: add it in etcd,
            -- where another node may have written it
            local res = assert(core.etcd.get("/consumers/jack"))
            local consumer = res.body.node.value
            consumer.plugins["coraza-waf"] = {custom_rules = {waf.rule(10891)}}
            assert(core.etcd.set("/consumers/jack", consumer))
            code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, json.encode({
                uri = "/hello",
                plugins = waf.plugins(nil, {key_auth = true}),
                upstream = {type = "roundrobin", nodes = {["127.0.0.1:1980"] = 1}},
            }))
            assert(code < 300, body)
            ngx.sleep(0.5)
            waf.show("disabled", waf.hit("/hello", {headers = {apikey = "auth-one"}}))

            local path = require("apisix.core.profile"):yaml_path("config")
            local f = assert(io.open(path))
            local yaml = f:read("*a"):gsub("  %- serverless%-post%-function",
                                           "  - serverless-post-function\n  - coraza-waf")
            f:close()
            f = assert(io.open(path, "w"))
            f:write(yaml)
            f:close()
            code, body = t("/apisix/admin/plugins/reload", ngx.HTTP_PUT)
            assert(code < 300, body)
            ngx.sleep(1)
            waf.show("enabled", waf.hit("/hello", {headers = {apikey = "auth-one"}}))
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            t("/apisix/admin/consumers/jack", ngx.HTTP_DELETE)
        }
    }
--- response_body
disabled: 200 nil nil nil
enabled: 200 error nil consumer_scope
--- error_log
coraza-waf: consumer_scope
--- no_error_log
attempt to index



=== TEST 90: a route loaded while the plugin was disabled is checked at its first request once it is enabled
--- extra_yaml_config
plugins:
  - real-ip
  - serverless-post-function
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local waf = require("lib.coraza_waf")
            local confs = {
                {},
                {crs = {disabled_rule_ids = {"10999-10901"}}},
            }
            for i, conf in ipairs(confs) do
                local code, body = waf.route(i, nil, {uri = "/hello" .. (i == 1 and "" or "1")})
                assert(code < 300, body)
                -- the Admin API does not take a disabled plugin: add it in
                -- etcd, where another node may have written it
                local res = assert(core.etcd.get("/routes/" .. i))
                local route = res.body.node.value
                route.plugins["coraza-waf"] = conf
                assert(core.etcd.set("/routes/" .. i, route))
            end
            ngx.sleep(0.5)

            local path = require("apisix.core.profile"):yaml_path("config")
            local f = assert(io.open(path))
            local yaml = f:read("*a"):gsub("  %- serverless%-post%-function",
                                           "  - serverless-post-function\n  - coraza-waf")
            f:close()
            f = assert(io.open(path, "w"))
            f:write(yaml)
            f:close()
            local code, body = t("/apisix/admin/plugins/reload", ngx.HTTP_PUT)
            assert(code < 300, body)
            ngx.sleep(1)
            waf.show("empty", waf.hit("/hello"))
            waf.show("invalid", waf.hit("/hello1"))
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
empty: 200 pass nil nil
invalid: 200 error nil configure_failed
--- error_log
coraza-waf: configure_failed: invalid configuration: invalid range 10999-10901 in crs.disabled_rule_ids
--- no_error_log
attempt to index



=== TEST 91: rule IDs from environment variables are checked once resolved
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {
                crs = {disabled_rule_ids = {"$env://CORAZA_WAF_RULE_ID"}},
                custom_rules = {waf.rule(10901), waf.rule(10902)},
            })
            assert(code < 300, body)
            code, body = waf.route(2, {
                crs = {target_exclusions = {{rule_ids = {"$env://CORAZA_WAF_BAD_RANGE"},
                                             target = "ARGS"}}},
                custom_rules = {waf.rule(10903)},
            }, {uri = "/hello1"})
            assert(code < 300, body)
            ngx.sleep(0.5)
            waf.show("resolved", waf.hit("/hello"))
            waf.show("invalid range", waf.hit("/hello1"))
            local t = require("lib.test_admin").test
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
resolved: 200 detected 10902 nil
invalid range: 200 error nil configure_failed
--- error_log
invalid range 10903-10902 in crs.target_exclusions[1].rule_ids
--- no_error_log
attempt to compare



=== TEST 92: a reference that does not resolve gets configure_failed and follows on_inspection_error
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            for i, on_error in ipairs({"pass", "reject"}) do
                local code, body = waf.route(i, {
                    crs = {target_exclusions = {{rule_ids = {"$env://CORAZA_WAF_MISSING"},
                                                 target = "ARGS"}}},
                    custom_rules = {waf.rule(10921)},
                    on_inspection_error = on_error,
                }, {uri = i == 1 and "/hello" or "/hello1"})
                assert(code < 300, body)
            end
            ngx.sleep(0.5)
            waf.show("pass", waf.hit("/hello"))
            waf.show("reject", waf.hit("/hello1"))
            local t = require("lib.test_admin").test
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
pass: 200 error nil configure_failed
reject: 503 error nil configure_failed
--- error_log
coraza-waf: configure_failed: invalid configuration: unresolved $secret:// or $env:// reference
--- no_error_log
attempt to concatenate



=== TEST 93: custom rules from environment variables are checked once resolved
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {custom_rules = {"$env://CORAZA_WAF_RULE"}})
            assert(code < 300, body)
            code, body = waf.route(2, {custom_rules = {"$env://CORAZA_WAF_BAD_RULE"}},
                                   {uri = "/hello1"})
            assert(code < 300, body)
            ngx.sleep(0.5)
            waf.show("resolved", waf.hit("/hello"))
            waf.show("not allowed", waf.hit("/hello1"))
            local t = require("lib.test_admin").test
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
resolved: 200 detected 10931 nil
not allowed: 200 error nil configure_failed
--- error_log
invalid configuration: custom_rules[1] must start with SecRule, SecAction or SecMarker
