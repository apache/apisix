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
    $ENV{CORAZA_WAF_REMOVE} = "SecRuleRemoveById 10901";
    $ENV{CORAZA_WAF_RULE} = 'SecRule REQUEST_HEADERS:X-Test "@streq v1" "id:10931,phase:1,pass,log"';
    $ENV{CORAZA_WAF_BAD_RULE} = "SecRuleEngine On";
    $ENV{CORAZA_WAF_BAD_REGEX} = 'SecRule ARGS "@rx (" "id:10932,phase:1,pass"';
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
            local waf = require("lib.coraza_waf")
            local rule = [[SecRule ARGS:a "@streq x" "id:1001,phase:1,pass,log"]]
            local cases = {
                {},
                {mode = "block", rejected_code = 418, rejected_msg = "blocked"},
                {mode = "On"},
                {directives = {}},
                {directives = {"SecRuleEngine On"}},
                {directives = {"secrequestbodyaccess Off"}},
                {directives = {"SecRequestBodyJsonDepthLimit 3", "SecArgumentsLimit 10", rule}},
                {directives = {"SecAuditLog /tmp/audit.log", rule}},
                {directives = {"Include /etc/passwd"}},
                {directives = {"Include @owasp_crs/REQUEST-942-APPLICATION-ATTACK-SQLI.conf"}},
                {directives = {"SecRuleRemoveById 920350"}},
                {directives = {rule, "SecRuleRemoveById 1001"}},
                {directives = waf.crs("SecRuleRemoveById 920350")},
                {directives = waf.crs("SecRuleRemoveByTag attack-sqli")},
                {directives = {
                    "Include @coraza.conf-recommended",
                    "Include @crs-setup.conf.example",
                    [[SecAction "id:900000,phase:1,pass,nolog,setvar:tx.blocking_paranoia_level=2"]],
                    "Include @owasp_crs/*.conf",
                    "SecRuleRemoveById 920350 942000-942099",
                    "SecRuleRemoveByTag attack-lfi",
                    [[SecRuleUpdateTargetById 942100 "!ARGS:q"]],
                }},
                {directives = {[[SecRule ARGS "@rx x" "id:1003,phase:1,pass,ctl:ruleEngine=On"]]}},
                {directives = {[[SecRule ARGS "@rx x" "id:1004,phase:1,pass,ctl:ruleEngine=Off"]]}},
                {directives = {[[SecRule ARGS "@rx x" "id:1005,phase:1,pass,CTL: requestBodyAccess=Off"]]}},
                {directives = {"SecRule ARGS \"@rx x\" \"id:1006,phase:1,pass\"\nSecRuleEngine On"}},
                {directives = {[[SecRuleUpdateTargetById 942100 "!ARGS:q"]]}},
                {directives = {"# rules", [[SecRule ARGS "@rx (" "id:1007,phase:1,pass"]]}},
                {rejected_code = 100},
                {max_body_size = 0, timeout = 50, allow_degradation = false},
                {timeout = 0},
                {unknown = true},
                {custom_rules = {rule}},
                {directives = {"$env://CORAZA_WAF_BAD_RULE"}},
                {directives = {
                    "Include @owasp_crs/REQUEST-901-INITIALIZATION.conf",
                    "SecRuleRemoveById 942100",
                    "Include @owasp_crs/REQUEST-942-APPLICATION-ATTACK-SQLI.conf",
                }},
                {directives = {[[SecRule ARGS "@rx x" "id:1008,phase:1,deny,ctl:'ruleEngine=On'"]]}},
                {directives = {rule, [[SecRuleUpdateActionById 1001 "ctl: 'requestBodyAccess=Off'"]]}},
                {directives = {[[SecRule ARGS:a "@streq x" "id:950001,phase:1,pass,log"]],
                               "SecRuleRemoveById 950001"}},
            }
            for i, conf in ipairs(cases) do
                local ok, err = plugin.check_schema(conf)
                -- the compile error comes from Coraza
                ngx.say(i, ": ", ok and "ok" or err:match("^(failed to build the rule set): ") or err)
            end
        }
    }
--- response_body
1: ok
2: ok
3: property "mode" validation failed: matches none of the enum values
4: property "directives" validation failed: expect array to have at least 1 items
5: directives[1] must not set the rule engine, see mode
6: directives[1] must not set the request body handling, see max_body_size
7: ok
8: directives[1] SecAuditLog is not allowed
9: directives[1] must include @coraza.conf-recommended, @crs-setup.conf.example or @owasp_crs/<file>.conf
10: ok
11: directives load no rules: add SecRule, SecAction or Include
12: ok
13: directives[3] must follow the last Include @owasp_crs/..., the CRS rules it removes are not loaded before it
14: directives[3] must follow the last Include @owasp_crs/..., the CRS rules it removes are not loaded before it
15: ok
16: directives[1] must not turn on the rule engine nor change the request body handling
17: ok
18: directives[1] must not turn on the rule engine nor change the request body handling
19: directives[1] must not contain line breaks
20: directives load no rules: add SecRule, SecAction or Include
21: failed to build the rule set
22: property "rejected_code" validation failed: expected 100 to be at least 200
23: ok
24: property "timeout" validation failed: expected 0 to be at least 1
25: additional properties forbidden, found unknown
26: additional properties forbidden, found custom_rules
27: ok
28: directives[2] must follow the last Include @owasp_crs/..., the CRS rules it removes are not loaded before it
29: directives[1] must not turn on the rule engine nor change the request body handling
30: directives[2] must not turn on the rule engine nor change the request body handling
31: ok



=== TEST 2: generated directives
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.coraza-waf")
            local directives = require("apisix.plugins.coraza-waf.directives")
            local waf = require("lib.coraza_waf")
            local conf = {
                mode = "block",
                directives = waf.crs([[SecRule ARGS:a "@streq x" "id:1001,phase:1,pass,log"]]),
                max_body_size = 1024,
            }
            assert(plugin.check_schema(conf))
            ngx.say(directives.build(conf))
            ngx.say("---")
            conf = {max_body_size = 0}
            assert(plugin.check_schema(conf))
            ngx.say(directives.build(conf))
            ngx.say("---")
            -- the budget checkpoints need the exact include line
            conf = {directives = {"include   @owasp_crs/*.conf  "}}
            assert(plugin.check_schema(conf))
            ngx.say((directives.build(conf):match("^[^\n]*")))
        }
    }
--- response_body
Include @coraza.conf-recommended
Include @crs-setup.conf.example
SecRule ARGS:a "@streq x" "id:1001,phase:1,pass,log"
Include @owasp_crs/*.conf
SecRequestBodyAccess On
SecRequestBodyLimit 1025
SecRequestBodyInMemoryLimit 1025
SecRequestBodyLimitAction ProcessPartial
SecResponseBodyAccess Off
SecAuditEngine Off
SecRuleEngine On
---
Include @coraza.conf-recommended
Include @crs-setup.conf.example
Include @owasp_crs/*.conf
SecRequestBodyAccess Off
SecRequestBodyLimit 1
SecRequestBodyInMemoryLimit 1
SecRequestBodyLimitAction ProcessPartial
SecResponseBodyAccess Off
SecAuditEngine Off
SecRuleEngine DetectionOnly
---
Include @owasp_crs/*.conf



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
            local waf = require("lib.coraza_waf")
            code, body = waf.route(1, {
                directives = waf.crs(
                    [[SecRule REMOTE_ADDR "@ipMatch 10.1.2.3" "id:10001,phase:1,pass,log,msg:'trusted client ip'"]],
                    [[SecRule UNIQUE_ID "@streq req-0001" "id:10002,phase:1,pass,log,msg:'request id'"]]
                ),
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
            local code, body = require("lib.coraza_waf").route(1, {max_body_size = 256})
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



=== TEST 12: JSON over max_body_size is skipped
--- request eval
"POST /hello
{\"q\":\"" . ("a" x 300) . "<script>alert(1)</script>\"}"
--- more_headers
Content-Type: application/json
--- response_headers
X-WAF-status: pass
X-WAF-body: skipped_oversize



=== TEST 13: form over max_body_size is cut to max_body_size
--- request eval
"POST /hello
name=<script>alert(1)</script>&pad=" . ("a" x 300) . "&late=<script>alert(2)</script>"
--- more_headers
Content-Type: application/x-www-form-urlencoded
--- response_headers
X-WAF-status: detected
X-WAF-body: truncated



=== TEST 14: a media type Coraza does not parse is skipped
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



=== TEST 16: body spooled to a file (over client_body_buffer_size 8k) is read up to max_body_size
--- request eval
"POST /hello
name=<script>alert(1)</script>&pad=" . ("a" x 9000)
--- more_headers
Content-Type: application/x-www-form-urlencoded
--- response_headers
X-WAF-status: detected
X-WAF-body: truncated



=== TEST 17: argument limit and a custom deny rule
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {
                directives = waf.crs(
                    "SecArgumentsLimit 3",
                    [[SecRule REQUEST_HEADERS:X-Test "@streq deny" "id:10003,phase:1,deny,status:403,log,msg:'custom deny'"]]
                ),
            })
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 18: arguments past SecArgumentsLimit are reported
--- request
GET /hello?a=1&b=2&c=3&d=4
--- response_headers
X-WAF-limits: args



=== TEST 19: deny in monitor mode is recorded, not enforced
--- request
GET /hello
--- more_headers
X-Test: deny
--- error_code: 200
--- response_headers_like
X-WAF-status: detected
X-WAF-rule_ids: 10003
X-WAF-matches: .*"id":10003,"severity":"[a-z]+","msg":"custom deny".*



=== TEST 20: too many request headers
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



=== TEST 21: the Admin API rejects rules that do not compile, and a sync worker does not load them
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: sync
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local waf = require("lib.coraza_waf")
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            local conf = {directives = waf.crs([[SecRule ARGS "@rx (" "id:10004,phase:1,pass,log"]])}
            local code, body = waf.route(1, conf)
            ngx.say(code, " ", body:match("failed to build the rule set") or body)
            -- rules written by another node
            waf.etcd_route(1, conf)
            ngx.sleep(0.5)
            local res = waf.request("/hello")
            ngx.say(res.status, " ", res.headers["X-WAF-status"])
        }
    }
--- response_body
400 failed to build the rule set
404 nil
--- error_log
failed to check item data of [/apisix/routes]
failed to build the rule set:



=== TEST 22: nor is it loaded when the worker starts
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: sync
--- request
GET /hello
--- error_code: 404
--- response_headers
X-WAF-status:
--- error_log
failed to build the rule set



=== TEST 23: the library missing fails closed without allow_degradation
--- extra_init_by_lua
    local coraza = require("resty.coraza")
    local load = coraza.load
    coraza.load = function() return load("/no/such/coraza_waf.so") end
--- config
    location /t {
        content_by_lua_block {
            local code, body = require("lib.coraza_waf").route(1, {allow_degradation = false})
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



=== TEST 24: binding the plugin is enough, no plugin_attr is needed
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



=== TEST 25: library missing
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



=== TEST 26: the rule sets alive per worker are not limited
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            -- each route has its own rule set; the per-worker limit is gone
            for i, uri in ipairs({"/hello", "/hello1", "/hello2"}) do
                local code, body = waf.route(i, waf.distinct(i * 10), {uri = uri})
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



=== TEST 27: routes with the same configuration share one rule set
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            for i = 1, 3 do
                local code, body = waf.route(i, waf.distinct(77), {uri = "/hello" .. (i == 1 and "" or i - 1)})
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



=== TEST 28: the rule set of a deleted route is freed once collected
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local code, body = waf.route(1, waf.distinct(4100))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            code, body = waf.route(2, waf.distinct(4200), {uri = "/hello1"})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            require("lib.test_admin").wait_config_sync("/routes")
            waf.wait_builds()
            waf.full_gc()
            ngx.say("rule sets: ", waf.stats().rule_sets)
            local route2 = waf.prepared("SecArgumentsLimit 4200")
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
            require("lib.test_admin").wait_config_sync("/routes")
            waf.wait_builds()
            waf.full_gc()
            -- the etcd watcher of APISIX can keep the configuration table of
            -- route 2 alive a while; the rule set must not outlive it
            local conf_alive = waf.conf_alive("SecArgumentsLimit 4200")
            ngx.say("after the delete: rule set freed unless its configuration is alive: ",
                    conf_alive or route2.rule_set == nil,
                    ", rule sets: ", waf.stats().rule_sets == (conf_alive and 2 or 1))
        }
    }
--- response_body
rule sets: 2
after the delete: rule set freed unless its configuration is alive: true, rule sets: true



=== TEST 29: a route merged with its service shares the rule set of the same configuration
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local json = require("toolkit.json")
            local code, body = t("/apisix/admin/services/1", ngx.HTTP_PUT, json.encode({
                plugins = waf.plugins(waf.distinct(88)),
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
            code, body = waf.route(1, waf.distinct(88))
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            require("lib.test_admin").wait_config_sync("/routes")
            waf.wait_builds()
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



=== TEST 30: global rule inspects requests that match no route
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



=== TEST 31: the library is loaded in HTTP workers once a configuration needs it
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



=== TEST 32: plain route for HTTP/2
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



=== TEST 33: HTTP/2 request headers reach Coraza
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



=== TEST 34: HTTP/2 request body reaches Coraza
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



=== TEST 35: route with an argument limit and an excluded rule range
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local directives = waf.crs("SecArgumentsLimit 3")
            directives[#directives + 1] = [[SecRuleUpdateTargetById 942000-942999 "!ARGS:q"]]
            local code, body = waf.route(1, {directives = directives})
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 36: body arguments past the argument limit are reported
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



=== TEST 37: a target exclusion on a rule range applies to every rule in it
--- request
GET /hello?q=1%27%20OR%20%271%27=%271
--- more_headers
User-Agent: curl/8.0
Accept: */*
--- response_headers
X-WAF-status: pass
--- raw_response_headers_unlike eval
qr/x-waf-rule.ids: [^\r\n]*942/i



=== TEST 38: deeply nested JSON at max_body_size does not stall the worker
--- request eval
"POST /hello\n" . ("[" x 65536) . ("]" x 65536)
--- more_headers
Content-Type: application/json
User-Agent: curl/8.0
Accept: */*
--- timeout: 5
--- response_headers
X-WAF-body: inspected



=== TEST 39: a dotted JSON property does not hide a nested one (GHSA-5gj4-9gm7-2fx2)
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



=== TEST 40: route with a custom deny rule
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {
                directives = waf.crs(
                    [[SecRule REQUEST_HEADERS:X-Test "@streq deny" "id:10041,phase:1,deny,status:403,log,msg:'custom deny'"]]
                ),
            })
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 41: a custom deny that would interrupt is recorded as suppressed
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



=== TEST 42: an anomaly score over the threshold is recorded as suppressed
--- request
GET /hello?id=1%27%20OR%20%271%27=%271
--- more_headers
User-Agent: curl/8.0
Accept: */*
--- error_code: 200
--- response_headers
X-WAF-status: detected
X-WAF-error: interruption_suppressed



=== TEST 43: a clean request records no suppressed interruption
--- request
GET /hello?name=alice
--- more_headers
User-Agent: curl/8.0
Accept: */*
--- response_headers
X-WAF-status: pass
X-WAF-error:



=== TEST 44: a body without Content-Type is inspected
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



=== TEST 45: a body with an unknown Content-Encoding is inspected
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



=== TEST 46: repeated Content-Type headers do not take the body out of inspection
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



=== TEST 47: a request body that cannot be read is an inspection error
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



=== TEST 48: a rule set is built when the configuration reaches the worker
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
            -- written by another node: no test build of the Admin API
            waf.etcd_route(1, waf.distinct(4949))
            require("lib.test_admin").wait_config_sync("/routes")
            waf.wait_builds()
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



=== TEST 49: sync: an update whose rules do not compile keeps the previous rules detecting
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: sync
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local rule = [[SecRule REQUEST_HEADERS:X-Test "@streq v1" "id:10053,phase:1,pass,log"]]
            local code, body = waf.route(1, {directives = waf.crs(rule)})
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
            -- rules written by another node
            waf.etcd_route(1, {directives = waf.crs(rule, [[SecRule ARGS "@rx (" "id:10054,phase:1,pass"]])})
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



=== TEST 50: route with a timeout
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {timeout = 1, max_body_size = 262144})
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            code, body = waf.route(2, {timeout = 1, max_body_size = 262144,
                                       allow_degradation = false}, {uri = "/hello1"})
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



=== TEST 51: an inspection over the timeout skips the remaining rules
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
coraza-waf: budget_exhausted: timeout ran out in phase



=== TEST 52: directives must not read files or the network, nor use the reserved names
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
                [[SecRuleRemoveById 1 2147483000-2147483647]],
                [[SecRuleUpdateActionById 2147483001 "pass"]],
                [[SecRule ARGS "@rx x" "id:1006,phase:1,pass,ctl:ruleRemoveById=2147483001"]],
                [[SecRule ARGS "@rx x" "id:+2147483001,phase:1,pass"]],
                [[SecAction "id:1007,phase:1,pass,nolog,setvar:tx.coraza_waf_budget=0"]],
                [[SecRule ARGS "@rx x" "id:1008,phase:1,pass,ctl:'auditEngine=On'"]],
            }) do
                local ok, err = plugin.check_schema({directives = {rule}})
                ngx.say(i, ": ", ok and "ok" or err)
            end
        }
    }
--- response_body
1: directives[1] must not use operators that read files or the network
2: directives[1] must not use operators that read files or the network
3: directives[1] must not use operators that read files or the network
4: directives[1] must not change the audit or debug log
5: directives[1] must not use the rule IDs from 2147483000, reserved
6: directives[1] must not use the reserved name CORAZA_WAF_BUDGET
7: ok
8: directives[1] must not use the rule IDs from 2147483000, reserved
9: directives[1] must not use the rule IDs from 2147483000, reserved
10: directives[1] must not use the rule IDs from 2147483000, reserved
11: directives[1] must not use the rule IDs from 2147483000, reserved
12: directives[1] must not use the reserved name CORAZA_WAF_BUDGET
13: directives[1] must not change the audit or debug log



=== TEST 53: route with a JSON depth limit
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {directives = waf.crs("SecRequestBodyJsonDepthLimit 3")})
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 54: JSON nested deeper than SecRequestBodyJsonDepthLimit fails to parse
--- request
POST /hello
{"a":{"b":{"c":{"d":{"e":1}}}}}
--- more_headers
Content-Type: application/json
--- response_body
hello world
--- response_headers_like
X-WAF-rule_ids: ^200002



=== TEST 55: the stats of the Control API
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



=== TEST 56: an invalid plugin_attr keeps the default async build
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
async
--- error_log
failed to check the plugin_attr[coraza-waf]



=== TEST 57: async by default: the first request waits for the first build
--- extra_init_by_lua
    require("lib.coraza_waf").slow_builds(1)
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            waf.etcd_route(1, {directives = waf.crs("SecArgumentsLimit 5801", waf.SLOW_RULE)})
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



=== TEST 58: async: with build_timeout 0 a request goes on uninspected while the rule set builds
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build_timeout: 0
--- extra_init_by_lua
    require("lib.coraza_waf").slow_builds(1)
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            waf.etcd_route(1, {directives = waf.crs("SecArgumentsLimit 5901", waf.SLOW_RULE)})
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



=== TEST 59: async: with build_timeout 0, without allow_degradation a request gets 503 while the rule set builds
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build_timeout: 0
--- extra_init_by_lua
    require("lib.coraza_waf").slow_builds(1)
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            waf.etcd_route(1, {directives = waf.crs("SecArgumentsLimit 6001", waf.SLOW_RULE),
                                             allow_degradation = false})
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



=== TEST 60: async: a wait over build_timeout follows allow_degradation
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build_timeout: 200
--- extra_init_by_lua
    require("lib.coraza_waf").slow_builds(2)
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local conf = {directives = waf.crs("SecArgumentsLimit 6101", waf.SLOW_RULE)}
            waf.etcd_route(1, conf)
            conf.allow_degradation = false
            waf.etcd_route(2, conf, {uri = "/hello1"})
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



=== TEST 61: async: an update waits for its rule set
--- extra_init_by_lua
    require("lib.coraza_waf").slow_builds(1)
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local function put(conf)
                waf.etcd_route(1, conf)
            end
            put({directives = waf.crs(waf.rule(10061))})
            ngx.sleep(0.5)
            waf.show("before", waf.hit("/hello"))

            put({directives = waf.crs(waf.rule(10062), waf.SLOW_RULE)})
            ngx.sleep(0.3)
            ngx.update_time()
            local start = ngx.now()
            local res = waf.hit("/hello")
            ngx.update_time()
            waf.show("update", res)
            ngx.say("waited: ", ngx.now() - start > 0.3)
        }
    }
--- response_body
before: 200 detected 10061 nil
update: 200 detected 10062 nil
waited: true



=== TEST 62: async: an update whose rules do not compile gets configure_failed
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local function put(conf, etcd)
                if etcd then
                    -- rules written by another node
                    waf.etcd_route(1, conf)
                else
                    local code, body = waf.route(1, conf)
                    assert(code < 300, body)
                end
                ngx.sleep(0.5)
            end
            local invalid = [[SecRule ARGS "@rx (" "id:10064,phase:1,pass"]]
            put({directives = waf.crs(waf.rule(10063))})
            waf.show("before", waf.hit("/hello"))
            put({directives = waf.crs(waf.rule(10063), invalid)}, true)
            waf.show("failed update", waf.hit("/hello"))
            put({directives = waf.crs(waf.rule(10063), invalid), allow_degradation = false}, true)
            waf.show("failed update, no degradation", waf.hit("/hello"))
        }
    }
--- response_body
before: 200 detected 10063 nil
failed update: 200 error nil configure_failed
failed update, no degradation: 503 error nil configure_failed
--- error_log
coraza-waf: configure_failed:
--- no_error_log
failed to check item data of [/apisix/routes]



=== TEST 63: async: the rule set of a deleted route is freed once collected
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
                local code, body = waf.route(i, waf.distinct(6400 + i), {uri = uri})
                if code >= 300 then
                    ngx.status = code
                    ngx.say(body)
                    return
                end
            end
            require("lib.test_admin").wait_config_sync("/routes")
            waf.wait_builds()
            waf.request("/hello")
            waf.request("/hello1")
            waf.full_gc()
            ngx.say("in use: rule sets ", waf.stats().rule_sets)
            -- the configuration table of route 2 and its rule set
            local route2 = waf.prepared("SecArgumentsLimit 6402")
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
            require("lib.test_admin").wait_config_sync("/routes")
            waf.wait_builds()
            -- rebuilds the router, which caches the matched routes
            waf.request("/hello")
            waf.full_gc()
            -- The etcd watcher of APISIX can keep the configuration table of
            -- route 2 alive a while (a stale stack slot of its coroutine, as
            -- it waits for the next event). The plugin must keep the rule set
            -- only as long as that table.
            local conf_alive = waf.conf_alive("SecArgumentsLimit 6402")
            ngx.say("route 2 deleted: rule set freed unless its configuration is alive: ",
                    conf_alive or route2.rule_set == nil,
                    ", rule sets: ", waf.stats().rule_sets == (conf_alive and 2 or 1))
        }
    }
--- response_body
in use: rule sets 2
route 2 deleted: rule set freed unless its configuration is alive: true, rule sets: true



=== TEST 64: async: the worker serves other requests while a rule set builds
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

            -- the build runs, its result is only collected after the release
            waf.hold_builds("hold-65")
            -- the build starts on the worker, which must not wait for it
            local coraza = require("resty.coraza")
            local build_start, longest_start = coraza.build_start, 0
            coraza.build_start = function(...)
                ngx.update_time()
                local start = ngx.now()
                local job, err = build_start(...)
                ngx.update_time()
                longest_start = math.max(longest_start, ngx.now() - start)
                return job, err
            end
            rules[#rules + 1] = waf.marker_rule("hold-65", 10065)
            waf.etcd_route(2, {directives = waf.crs(unpack(rules))}, {uri = "/hello1"})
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
            -- Measure from when /hello1 waits for the rule set. Before that the
            -- worker validates the directives, about 1 MB, in either build
            -- mode: when the route syncs, and again for the copy of the route
            -- that the route cache hands to the request.
            local refs = waf.prepared("hold-65")
            local waiting
            for _ = 1, 200 do
                waiting = refs.rule_set and refs.rule_set.waiters > 0
                if waiting then
                    break
                end
                ngx.sleep(0.01)
            end
            assert(waiting, "/hello1 does not wait for the rule set")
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
            local res = waf.request("/hello?id=1%27%20OR%20%271%27=%271")
            ngx.say("/hello ", res.status, " ", res.headers["X-WAF-status"],
                    ", /hello1 still waiting: ", not done1)
            waf.release("hold-65")
            local _, res1 = ngx.thread.wait(building)
            ngx.say("/hello1 ", res1.status, " ", res1.headers["X-WAF-status"])
            running = false
            ngx.thread.wait(ticker)
            ngx.say("build started under 0.2 s: ", longest_start < 0.2)
            ngx.say("longest stall under 0.2 s: ", max_gap < 0.2)
            require("lib.test_admin").test("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
/hello 200 detected, /hello1 still waiting: true
/hello1 200 detected
build started under 0.2 s: true
longest stall under 0.2 s: true



=== TEST 65: sync: the same build stalls the worker
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: sync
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
            rules[#rules + 1] = waf.marker_rule("delay-66", 10066)
            waf.etcd_route(2, {directives = waf.crs(unpack(rules))}, {uri = "/hello1"})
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



=== TEST 66: the rule set of a deleted route is freed once collected, and a new route builds
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            for i, uri in ipairs({"/hello", "/hello1"}) do
                local code, body = waf.route(i, waf.distinct(6700 + i), {uri = uri})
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
            local code, body = waf.route(3, waf.distinct(6703), {uri = "/hello2"})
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
            local conf_alive = waf.conf_alive("SecArgumentsLimit 6702")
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



=== TEST 67: without resty.coraza the plugin and its schema load, and requests get module_unavailable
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
            local ok, err = plugin.check_schema({directives = {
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



=== TEST 68: an inspection over the timeout keeps its matches and follows allow_degradation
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
                timeout = 60000,
                directives = waf.crs(
                    [[SecRule REQUEST_HEADERS:X-Test "@streq v1" "id:10069,phase:1,pass,log"]]
                ),
            }
            local code, body = waf.route(1, conf)
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            conf.allow_degradation = false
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
coraza-waf: budget_exhausted: timeout ran out in phase 2 after



=== TEST 69: async: a request that waited for an old version inspects with it, the next ones follow their version
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build_timeout: 10000
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local function put(conf)
                waf.etcd_route(1, conf)
            end

            -- version A builds, held; a request waits for it
            waf.hold_builds("hold-70a")
            put({directives = waf.crs(waf.rule(10091), waf.marker_rule("hold-70a", 10094))})
            for _ = 1, 200 do
                if waf.build_started("hold-70a") then
                    break
                end
                ngx.sleep(0.01)
            end
            local waiting = ngx.thread.spawn(waf.hit, "/hello")
            ngx.sleep(0.2)

            -- version B replaces A
            put({directives = waf.crs(waf.rule(10092))})
            ngx.sleep(0.5)
            waf.show("newer version", waf.hit("/hello"))

            -- the build of A finishes and the waiting request goes on with it
            waf.release("hold-70a")
            local _, res = ngx.thread.wait(waiting)
            waf.show("request that waited for the old version", res)
        }
    }
--- response_body
newer version: 200 detected 10092 nil
request that waited for the old version: 200 detected 10091 nil
--- no_error_log
[error]



=== TEST 70: more configurations than rule_sets_warning all build and inspect, with a warning
--- timeout: 30
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local n = require("apisix.plugins.coraza-waf").rule_sets_warning + 1
            for i = 1, n do
                local code, body = waf.route(i, waf.distinct(6900 + i), {uri = "/r" .. i})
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



=== TEST 71: a plugin reload keeps the library and the rule sets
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
            local code, body = waf.route(1, waf.distinct(7001))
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



=== TEST 72: async: a request held on an older configuration table inspects with its rule set
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build_timeout: 0
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local function put(id, conf, uri)
                waf.etcd_route(id, conf, {uri = uri})
            end
            waf.sleep_global_rule()

            -- the rule set of B is already live through route 2
            local conf_b = {directives = waf.crs(waf.rule(10102))}
            put(2, conf_b, "/hello1")
            ngx.sleep(0.5)

            -- version A of route 1 builds, held; a request on it is held too
            waf.hold_builds("hold-73a")
            put(1, {directives = waf.crs(waf.rule(10101), waf.marker_rule("hold-73a", 10104))}, "/hello")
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

            -- version C rejects while it builds
            waf.hold_builds("hold-73c")
            put(1, {directives = waf.crs(waf.rule(10103), waf.marker_rule("hold-73c", 10105)),
                    allow_degradation = false}, "/hello")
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



=== TEST 73: a plugin reload retries a library that could not be loaded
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
            local code, body = waf.route(1, waf.distinct(7401))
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



=== TEST 74: async: requests waiting for two versions each inspect with their version
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build_timeout: 10000
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local function put(conf)
                waf.etcd_route(1, conf)
            end
            local function building(marker, id)
                waf.hold_builds(marker)
                put({directives = waf.crs(waf.rule(id), waf.marker_rule(marker, id + 10))})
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



=== TEST 75: dead rule sets are collected before the rule set warning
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
                local code, body = waf.route(1, waf.distinct(7600 + i))
                assert(code < 300, body)
                ngx.sleep(0.3)
            end
            local code, body = waf.route(2, waf.distinct(7610), {uri = "/hello1"})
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



=== TEST 76: async: a version whose directives are live is ready at once
--- timeout: 15
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build_timeout: 0
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local function put(conf)
                waf.etcd_route(1, conf)
            end
            waf.sleep_global_rule()

            -- version A builds rule set X; the 503 never applies to it once built
            local conf_x = {directives = waf.crs(waf.rule(10771)), allow_degradation = false}
            put(conf_x)
            ngx.sleep(0.5)
            waf.show("A", waf.hit("/hello"))

            -- version B builds Y, held; a request on B is held too
            waf.hold_builds("hold-77b")
            put({directives = waf.crs(waf.rule(10772), waf.marker_rule("hold-77b", 10782))})
            for _ = 1, 200 do
                if waf.build_started("hold-77b") then
                    break
                end
                ngx.sleep(0.01)
            end
            ngx.sleep(0.3)
            local old = ngx.thread.spawn(waf.hit, "/hello", {headers = {["X-Sleep"] = "3"}})
            ngx.sleep(0.2)

            -- version C has the directives of A: X is live, so C does not reject
            put(conf_x)
            ngx.sleep(0.5)
            waf.show("C", waf.hit("/hello"))

            -- B becomes ready, then the held request on it goes on
            waf.release("hold-77b")
            local _, res = ngx.thread.wait(old)
            waf.show("request on B", res)

            -- version D rejects while it builds
            waf.hold_builds("hold-77d")
            put({directives = waf.crs(waf.rule(10773), waf.marker_rule("hold-77d", 10783)),
                 allow_degradation = false})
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



=== TEST 77: a repeated request ID inspects with its first value
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {directives = waf.crs(
                [[SecRule UNIQUE_ID "@streq id-a" "id:10781,phase:1,pass,log"]]
            )}, {request_id = true})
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



=== TEST 78: async: routes sharing a plugin_config both follow allow_degradation during an update
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build_timeout: 0
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local json = require("toolkit.json")
            -- written by another node: no test build of the Admin API
            local function plugin_config(conf)
                local res, err = require("apisix.core").etcd.set("/plugin_configs/1",
                                                                 {id = "1", plugins = waf.plugins(conf)})
                assert(res and res.status < 300, err)
            end
            plugin_config({directives = waf.crs(waf.rule(10791)), allow_degradation = false})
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
            plugin_config({directives = waf.crs(waf.rule(10792), waf.marker_rule("hold-79", 10793)),
                           allow_degradation = false})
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



=== TEST 79: async: a route recreated with failing rules gets not_ready, then configure_failed
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build_timeout: 0
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local code, body = waf.route(1, {directives = waf.crs(waf.rule(10811))})
            assert(code < 300, body)
            ngx.sleep(0.5)
            waf.show("before", waf.hit("/hello"))
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            ngx.sleep(0.5)

            waf.hold_builds("hold-81")
            -- rules written by another node
            waf.etcd_route(1, {directives = waf.crs(waf.rule(10812), waf.marker_rule("hold-81", 10813),
                                                    [[SecRule ARGS "@rx (" "id:10814,phase:1,pass"]]),
                               allow_degradation = false})
            ngx.sleep(0.5)
            waf.show("recreated, building", waf.hit("/hello"))
            waf.release("hold-81")
            waf.show("recreated, failed", waf.hit("/hello"))
        }
    }
--- response_body
before: 200 detected 10811 nil
recreated, building: 503 error nil not_ready
recreated, failed: 503 error nil configure_failed
--- error_log
coraza-waf: not_ready: the rule set of route#1
coraza-waf: configure_failed:



=== TEST 80: a plugin reload from async to sync takes over a build in flight
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
    build_timeout: 10000
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            waf.hold_builds("hold-82")
            waf.etcd_route(1, {directives = waf.crs(waf.rule(10821), waf.marker_rule("hold-82", 10822))})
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
            local code, body = t("/apisix/admin/plugins/reload", ngx.HTTP_PUT)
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



=== TEST 81: after a reload from async to sync, an update does not take a build in flight for valid rules
--- timeout: 15
--- extra_yaml_config
plugin_attr:
  coraza-waf:
    build: async
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local t = require("lib.test_admin").test
            local code, body = waf.route(2, {directives = waf.crs(waf.rule(10831))}, {uri = "/hello1"})
            assert(code < 300, body)
            ngx.sleep(1)
            waf.show("route 2 before", waf.hit("/hello1"))

            -- route 1 starts an async build of rules that do not compile
            local bad = {directives = waf.crs([[SecRule ARGS "@rx (" "id:10832,phase:1,pass,log"]],
                                              waf.marker_rule("hold-83", 10833))}
            waf.hold_builds("hold-83")
            -- rules written by another node
            waf.etcd_route(1, bad)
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
            waf.etcd_route(2, bad, {uri = "/hello1"})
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



=== TEST 82: after a reload from async to sync, an update with the same valid rules does not wait for the build in flight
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
            local good = {directives = waf.crs(waf.rule(10842), waf.marker_rule("hold-84", 10843))}
            waf.hold_builds("hold-84")
            waf.etcd_route(1, good)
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
            local code, body = t("/apisix/admin/plugins/reload", ngx.HTTP_PUT)
            assert(code < 300, body)
            ngx.sleep(1)

            -- a new route 2 takes the same rules while the build is held: the sync
            -- check compiles them instead of waiting in the config sync, so the
            -- update is applied at once, and route 1 moves to that rule set
            waf.etcd_route(2, good, {uri = "/hello1"})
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



=== TEST 83: coraza-waf on a consumer is rejected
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



=== TEST 84: coraza-waf on a consumer group, the route has key-auth only
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local json = require("toolkit.json")
            local waf = require("lib.coraza_waf")
            local code, body = t('/apisix/admin/consumer_groups/waf', ngx.HTTP_PUT, json.encode({
                plugins = {
                    ["coraza-waf"] = {
                        directives = waf.crs(waf.rule(10861)),
                        allow_degradation = false,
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



=== TEST 85: a request of the group gets consumer_scope and follows allow_degradation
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



=== TEST 86: with coraza-waf on the route as well, the route's configuration inspects the request
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {directives = waf.crs(waf.rule(10881))},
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



=== TEST 87: a consumer group configuration with a secret reference, which requests get resolved in a copy
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local json = require("toolkit.json")
            local waf = require("lib.coraza_waf")
            local code, body = t('/apisix/admin/consumer_groups/waf', ngx.HTTP_PUT, json.encode({
                plugins = {
                    ["coraza-waf"] = {
                        directives = waf.crs(waf.rule(10881), "$env://CORAZA_WAF_RULE"),
                        allow_degradation = false,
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



=== TEST 88: a consumer loaded while the plugin was disabled is not inspected once it is enabled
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
            consumer.plugins["coraza-waf"] = {directives = waf.crs(waf.rule(10891))}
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



=== TEST 89: a route loaded while the plugin was disabled is checked at its first request once it is enabled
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
                {directives = {"SecRuleEngine On"}},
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
coraza-waf: configure_failed: invalid configuration: directives[1] must not set the rule engine, see mode
--- no_error_log
attempt to index



=== TEST 90: directives from environment variables are checked once resolved
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {
                directives = waf.crs(waf.rule(10901), waf.rule(10902), "$env://CORAZA_WAF_REMOVE"),
            })
            assert(code < 300, body)
            code, body = waf.route(2, {
                directives = waf.crs(waf.rule(10903), "$env://CORAZA_WAF_BAD_RULE"),
            }, {uri = "/hello1"})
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
resolved: 200 detected 10902 nil
not allowed: 200 error nil configure_failed
--- error_log
invalid configuration: directives[4] must not set the rule engine, see mode



=== TEST 91: a reference that does not resolve gets configure_failed and follows allow_degradation
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            for i, degrade in ipairs({true, false}) do
                local code, body = waf.route(i, {
                    directives = waf.crs(waf.rule(10921), "$env://CORAZA_WAF_MISSING"),
                    allow_degradation = degrade,
                }, {uri = i == 1 and "/hello" or "/hello1"})
                assert(code < 300, body)
            end
            ngx.sleep(0.5)
            waf.show("degradation", waf.hit("/hello"))
            waf.show("no degradation", waf.hit("/hello1"))
            local t = require("lib.test_admin").test
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
degradation: 200 error nil configure_failed
no degradation: 503 error nil configure_failed
--- error_log
coraza-waf: configure_failed: invalid configuration: unresolved $secret:// or $env:// reference
--- no_error_log
attempt to concatenate



=== TEST 92: rules from environment variables that do not compile get configure_failed
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {directives = waf.crs("$env://CORAZA_WAF_RULE")})
            assert(code < 300, body)
            code, body = waf.route(2, {directives = waf.crs("$env://CORAZA_WAF_BAD_REGEX")},
                                   {uri = "/hello1"})
            assert(code < 300, body)
            ngx.sleep(0.5)
            waf.show("resolved", waf.hit("/hello"))
            waf.show("does not compile", waf.hit("/hello1"))
            local t = require("lib.test_admin").test
            t("/apisix/admin/routes/1", ngx.HTTP_DELETE)
            t("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
resolved: 200 detected 10931 nil
does not compile: 200 error nil configure_failed
--- error_log
coraza-waf: configure_failed:



=== TEST 93: block mode rejects the requests a rule interrupts
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local deny = [[SecRule REQUEST_HEADERS:User-Agent "@contains sqlmap" "id:10941,phase:1,deny,log,msg:'scanner'"]]
            local code, body = waf.route(1, {
                mode = "block",
                directives = waf.crs(deny),
                rejected_msg = "blocked by WAF",
            })
            assert(code < 300, body)
            code, body = waf.route(2, {mode = "block", rejected_code = 418, directives = waf.crs(deny)},
                                   {uri = "/hello1"})
            assert(code < 300, body)
            ngx.sleep(0.5)
            local function show(label, res)
                local line = label .. ": " .. res.status .. " " .. tostring(res.headers["X-WAF-status"])
                             .. " " .. tostring(res.headers["X-WAF-rule-ids"]) .. " "
                             .. tostring(res.headers["X-WAF-error"])
                if res.status ~= 200 and res.body ~= "" then
                    line = line .. " " .. res.body:gsub("%s+$", ""):sub(1, 40)
                end
                ngx.say(line)
            end
            local plain = {["User-Agent"] = "curl/8.0", Accept = "*/*", Host = "localhost"}
            show("clean", waf.request("/hello", {headers = plain}))
            show("scanner", waf.request("/hello", {headers = {["User-Agent"] = "sqlmap/1.8",
                                                              Accept = "*/*", Host = "localhost"}}))
            local res = waf.request("/hello?id=1%27%20OR%20%271%27=%271", {headers = plain})
            ngx.say("SQL injection: ", res.status, " ", res.headers["X-WAF-status"], " ",
                    (res.headers["X-WAF-rule-ids"] or ""):find("942100", 1, true) ~= nil, " ",
                    (res.headers["X-WAF-rule-ids"] or ""):find("949110", 1, true) ~= nil, " ",
                    res.headers["X-WAF-anomaly-score"] ~= nil)
            show("rejected_code", waf.request("/hello1", {headers = {["User-Agent"] = "sqlmap/1.8",
                                                                     Accept = "*/*", Host = "localhost"}}))
            require("lib.test_admin").test("/apisix/admin/routes/2", ngx.HTTP_DELETE)
        }
    }
--- response_body
clean: 200 pass nil nil
scanner: 403 blocked 10941 nil {"error_msg":"blocked by WAF"}
SQL injection: 403 blocked true true true
rejected_code: 418 blocked 10941 nil
--- no_error_log
[error]



=== TEST 94: the worker of the Admin API takes the rule set its check built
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
            local code, body = waf.route(1, waf.distinct(9595))
            assert(code < 300, body)
            ngx.sleep(0.5)
            local res = waf.request("/hello")
            ngx.say(res.headers["X-WAF-tx-id"] and "inspected")
        }
    }
--- response_body
inspected
--- error_log
coraza new in phase content
--- no_error_log
coraza new in phase timer
coraza new in phase rewrite



=== TEST 95: monitor mode does not reject a request a rule interrupts
--- extra_init_worker_by_lua
    -- let a rule turn the rule engine on, as if the checks missed it
    require("apisix.plugins.coraza-waf.directives").check = function() end
--- config
    location /t {
        content_by_lua_block {
            local waf = require("lib.coraza_waf")
            local code, body = waf.route(1, {directives = waf.no_crs(
                [[SecRule ARGS:a "@streq attack" "id:10951,phase:1,deny,log,ctl:ruleEngine=On"]])})
            assert(code < 300, body)
            ngx.sleep(0.5)
            local res = waf.request("/hello?a=attack")
            ngx.say(res.status, " ", res.headers["X-WAF-status"], " ", res.headers["X-WAF-rule-ids"],
                    " ", res.headers["X-WAF-error"])
            require("lib.test_admin").test("/apisix/admin/routes/1", ngx.HTTP_DELETE)
        }
    }
--- response_body
200 detected 10951 interruption_suppressed
