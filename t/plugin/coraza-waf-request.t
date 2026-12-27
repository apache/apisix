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
# apisix.plugins.coraza-waf.request: the headers and the body passed to Coraza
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
    if (!defined $block->no_error_log && !defined $block->error_log) {
        $block->set_value("no_error_log", "[error]");
    }
});

run_tests;

__DATA__

=== TEST 1: headers keep every value, in a list
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local headers, truncated = request.get_headers(100)
            local seen = {}
            for _, h in ipairs(headers) do
                if h[1]:lower() == "x-a" then
                    seen[#seen + 1] = h[2]
                end
            end
            table.sort(seen)
            ngx.say("x-a: ", table.concat(seen, ","))
            ngx.say("truncated: ", truncated)
        }
    }
--- more_headers
X-A: 1
X-A: 2
--- response_body
x-a: 1,2
truncated: false



=== TEST 2: headers past max_headers are reported
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local headers, truncated = request.get_headers(2)
            ngx.say("count: ", #headers, ", truncated: ", truncated)
        }
    }
--- more_headers
X-A: 1
X-B: 2
X-C: 3
--- response_body
count: 2, truncated: true



=== TEST 3: HTTP/2 has no Host header; it is added from $host
--- http2
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local headers = request.get_headers(100)
            local hosts = 0
            for _, h in ipairs(headers) do
                if h[1]:lower() == "host" then
                    hosts = hosts + 1
                    ngx.say("host: ", h[2])
                end
            end
            ngx.say("host headers: ", hosts)
        }
    }
--- response_body
host: localhost
host headers: 1



=== TEST 4: the values of a repeated header keep their arrival order
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local values = {}
            for _, h in ipairs(request.get_headers(100)) do
                if h[1] == "content-type" then
                    values[#values + 1] = h[2]
                end
            end
            ngx.say(table.concat(values, " | "))
        }
    }
--- more_headers
Content-Type: application/x-www-form-urlencoded
content-type: text/plain
--- response_body
application/x-www-form-urlencoded | text/plain



=== TEST 5: an HTTP/1.0 request without Host gets none
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local hosts = 0
            for _, h in ipairs(request.get_headers(100)) do
                if h[1]:lower() == "host" then
                    hosts = hosts + 1
                end
            end
            ngx.say("host headers: ", hosts)
        }
    }
--- raw_request eval
"GET /t HTTP/1.0\r\n\r\n"
--- response_body
host headers: 0



=== TEST 6: body states
--- config
    location /body {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local allowed = request.media_type_matcher({
                "application/json", "application/*+json",
                "application/x-www-form-urlencoded", "multipart/form-data",
            })
            local body, state = request.read_body({
                max_size = 16,
                media_type_allowed = allowed,
            })
            ngx.say(state, " ", body and #body or "-")
        }
    }
    location /t {
        content_by_lua_block {
            local cases = {
                { "GET, no body", "GET", nil, {} },
                { "json", "POST", '{"a":1}',
                  { ["Content-Type"] = "application/json; charset=utf-8" } },
                { "vendor json", "POST", '{"a":1}',
                  { ["Content-Type"] = "application/vnd.api+json" } },
                { "type not allowed", "POST", "<a/>",
                  { ["Content-Type"] = "text/xml" } },
                { "no type", "POST", "abc", {} },
                { "no type over max_size", "POST", '{"a":"0123456789abcdef"}', {} },
                { "gzip", "POST", "abc",
                  { ["Content-Type"] = "application/json", ["Content-Encoding"] = "gzip" } },
                { "gzip in a list", "POST", "abc",
                  { ["Content-Type"] = "application/json",
                    ["Content-Encoding"] = "identity, GZIP" } },
                { "unknown encoding", "POST", "abc",
                  { ["Content-Type"] = "application/json", ["Content-Encoding"] = "foo" } },
                { "identity", "POST", "abc",
                  { ["Content-Type"] = "application/json", ["Content-Encoding"] = "identity" } },
                { "json over max_size", "POST", '{"a":"0123456789abcdef"}',
                  { ["Content-Type"] = "application/json" } },
                { "form over max_size", "POST", "a=0123456789abcdef",
                  { ["Content-Type"] = "application/x-www-form-urlencoded" } },
                { "empty", "POST", "",
                  { ["Content-Type"] = "application/json" } },
            }
            local raw_request = require("lib.coraza_waf").raw_request
            for _, c in ipairs(cases) do
                ngx.print(c[1], ": ", raw_request(c[2], "/body", c[4], c[3]))
            end
        }
    }
--- response_body
GET, no body: none -
json: inspected 7
vendor json: inspected 7
type not allowed: skipped_type -
no type: inspected 3
no type over max_size: truncated 16
gzip: skipped_encoding -
gzip in a list: skipped_encoding -
unknown encoding: inspected 3
identity: inspected 3
json over max_size: skipped_oversize -
form over max_size: truncated 16
empty: none -



=== TEST 7: a body spooled to a file is read up to max_size + 1 bytes
--- config
    location /t {
        client_body_buffer_size 1k;
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local body, state = request.read_body({ max_size = 4096 })
            ngx.say("in file: ", ngx.req.get_body_file() ~= nil)
            ngx.say(state, " ", body and #body or "-")
        }
    }
--- request eval
"POST /t\n" . ("a=" . ("x" x 9000))
--- more_headers
Content-Type: application/x-www-form-urlencoded
--- response_body
in file: true
truncated 4096



=== TEST 8: an HTTP/2 body without Content-Length is read
--- http2
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local body, state = request.read_body({ max_size = 1024 })
            ngx.say(state, " ", body)
        }
    }
--- request
POST /t
a=1
--- more_headers
Content-Type: application/x-www-form-urlencoded
--- response_body
inspected a=1



=== TEST 9: media types a cut body cannot be parsed for
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            for _, t in ipairs({
                "multipart/form-data", "multipart/mixed", "application/json",
                "text/json", "application/xml", "text/xml", "application/vnd.api+json",
                "application/atom+xml", "application/x-www-form-urlencoded",
                "text/plain",
            }) do
                ngx.say(t, ": ", request.can_truncate(t))
            end
        }
    }
--- response_body
multipart/form-data: false
multipart/mixed: false
application/json: false
text/json: false
application/xml: false
text/xml: false
application/vnd.api+json: false
application/atom+xml: false
application/x-www-form-urlencoded: true
text/plain: true



=== TEST 10: media types Coraza picks the JSON or XML parser for by prefix
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            for _, t in ipairs({
                "application/json-seq", "application/jsonl", "application/xml-dtd",
                "application/soap+xml", "application/xml-patch+xml",
                "text/xml-external-parsed-entity", "application/vnd.a+json-seq",
                "application/x-ndjson", "text/csv",
            }) do
                ngx.say(t, ": ", request.can_truncate(t))
            end
        }
    }
--- response_body
application/json-seq: false
application/jsonl: false
application/xml-dtd: false
application/soap+xml: false
application/xml-patch+xml: false
text/xml-external-parsed-entity: false
application/vnd.a+json-seq: false
application/x-ndjson: true
text/csv: true



=== TEST 11: an HTTP/2 request without Content-Type
--- http2
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local body, state = request.read_body({ max_size = 1024 })
            ngx.say(state, " ", body)
        }
    }
--- request
POST /t
a=1
--- response_body
inspected a=1



=== TEST 12: an HTTP/2 request without Content-Type and body
--- http2
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local body, state = request.read_body({ max_size = 1024 })
            ngx.say(state, " ", body)
        }
    }
--- request
POST /t
--- response_body
none nil



=== TEST 13: repeated Content-Type headers, joined by nginx, are inspected
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local body, state = request.read_body({
                max_size = 1024,
                media_type_allowed = request.media_type_matcher({ "application/json" }),
            })
            ngx.say(state, " ", body and #body or "-")
        }
    }
--- request
POST /t
{"a":1}
--- more_headers
Content-Type: application/json
Content-Type: application/json
--- response_body
inspected 7



=== TEST 14: a repeated Content-Type does not take a body out of the allowed types
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local body, state = request.read_body({
                max_size = 1024,
                media_type_allowed = request.media_type_matcher({ "application/json" }),
            })
            ngx.say(state, " ", body and #body or "-")
        }
    }
--- request
POST /t
{"a":1}
--- more_headers
Content-Type: text/plain
Content-Type: application/json
--- response_body
inspected 7



=== TEST 15: repeated Content-Type headers with parameters are inspected
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local body, state = request.read_body({
                max_size = 1024,
                media_type_allowed = request.media_type_matcher({ "application/json" }),
            })
            ngx.say(state, " ", body and #body or "-")
        }
    }
--- request
POST /t
{"a":1}
--- more_headers
Content-Type: text/plain; charset=utf-8
Content-Type: application/json
--- response_body
inspected 7



=== TEST 16: malformed media types are inspected, and not cut
--- config
    location /body {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local body, state = request.read_body({
                max_size = 16,
                media_type_allowed = request.media_type_matcher({
                    "application/x-www-form-urlencoded",
                }),
            })
            ngx.say(state, " ", body and #body or "-")
        }
    }
    location /t {
        content_by_lua_block {
            local cases = {
                { "unicode space", '{"a":1}', "\194\160application/json" },
                { "unicode space over max_size", '{"a":"0123456789abcdef"}',
                  "\194\160text/plain" },
                { "no subtype", "abc", "application" },
                { "allowed", "a=1", "application/x-www-form-urlencoded" },
                { "not allowed", "abc", "text/plain" },
            }
            local raw_request = require("lib.coraza_waf").raw_request
            for _, c in ipairs(cases) do
                ngx.print(c[1], ": ", raw_request("POST", "/body",
                                                  { ["Content-Type"] = c[3] }, c[2]))
            end
        }
    }
--- response_body
unicode space: inspected 7
unicode space over max_size: skipped_oversize -
no subtype: inspected 3
allowed: inspected 3
not allowed: skipped_type -



=== TEST 17: the whole Content-Type value is checked before the allowed types
--- config
    location /body {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local body, state = request.read_body({
                max_size = 1024,
                media_type_allowed = request.media_type_matcher({ "application/json" }),
            })
            ngx.say(state, " ", body and #body or "-")
        }
    }
    location /t {
        content_by_lua_block {
            local cases = {
                { "trailing text", "text/plain garbage" },
                { "comma after parameters", "text/plain; charset=utf-8, application/json" },
                { "comma in a quoted parameter", 'text/plain; a="x,y"' },
                { "only parameters", "; charset=utf-8" },
                { "parameters", "text/plain; charset=utf-8" },
                { "space before parameters", "text/plain ; charset=utf-8" },
                { "trailing semicolon", "text/plain;" },
                { "allowed with parameters", "application/json; charset=utf-8" },
                { "parameter without a value", "text/plain; charset" },
                { "parameter with an empty value", "text/plain; charset=" },
                { "parameter without a name", "text/plain; =utf-8" },
                { "parameter after one without a value", "text/plain; a; charset=utf-8" },
                { "quoted parameter", 'text/plain; charset="utf-8"' },
                { "empty quoted parameter", 'text/plain; a=""' },
                { "escaped quote in a quoted parameter", 'text/plain; a="x\\",y"' },
                { "unterminated quoted parameter", 'text/plain; a="x,y' },
                { "comma after a quoted parameter", 'text/plain; a="x", application/json' },
                { "empty parameters", "text/plain;; charset=utf-8 ;" },
                { "text after a token value", "text/plain; charset=utf-8 x" },
            }
            local raw_request = require("lib.coraza_waf").raw_request
            for _, c in ipairs(cases) do
                ngx.print(c[1], ": ", raw_request("POST", "/body",
                                                  { ["Content-Type"] = c[2] }, "abc"))
            end
        }
    }
--- response_body
trailing text: inspected 3
comma after parameters: inspected 3
comma in a quoted parameter: skipped_type -
only parameters: inspected 3
parameters: skipped_type -
space before parameters: skipped_type -
trailing semicolon: skipped_type -
allowed with parameters: inspected 3
parameter without a value: inspected 3
parameter with an empty value: inspected 3
parameter without a name: inspected 3
parameter after one without a value: inspected 3
quoted parameter: skipped_type -
empty quoted parameter: skipped_type -
escaped quote in a quoted parameter: skipped_type -
unterminated quoted parameter: inspected 3
comma after a quoted parameter: inspected 3
empty parameters: skipped_type -
text after a token value: inspected 3



=== TEST 18: an HTTP/2 request without body but with a type not allowed has none
--- http2
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local body, state = request.read_body({
                max_size = 1024,
                media_type_allowed = request.media_type_matcher({ "application/json" }),
            })
            ngx.say(state, " ", body)
        }
    }
--- more_headers
Content-Type: text/plain
--- response_body
none nil



=== TEST 19: an HTTP/2 request without body but with Content-Encoding has none
--- http2
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local body, state = request.read_body({ max_size = 1024 })
            ngx.say(state, " ", body)
        }
    }
--- more_headers
Content-Type: application/json
Content-Encoding: gzip
--- response_body
none nil



=== TEST 20: an HTTP/2 body of a type not allowed is still skipped
--- http2
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local body, state = request.read_body({
                max_size = 1024,
                media_type_allowed = request.media_type_matcher({ "application/json" }),
            })
            ngx.say(state, " ", body)
        }
    }
--- request
POST /t
abc
--- more_headers
Content-Type: text/plain
--- response_body
skipped_type nil



=== TEST 21: an empty chunked body has none
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local body, state = request.read_body({
                max_size = 1024,
                media_type_allowed = request.media_type_matcher({ "application/json" }),
            })
            ngx.say(state, " ", body)
        }
    }
--- raw_request eval
"POST /t HTTP/1.1\r
Host: localhost\r
Connection: close\r
Content-Type: text/plain\r
Transfer-Encoding: chunked\r
\r
0\r
\r
"
--- response_body
none nil



=== TEST 22: a body file that cannot be read is an error, not none
--- config
    location /t {
        client_body_buffer_size 1k;
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            ngx.req.read_body()
            os.remove(ngx.req.get_body_file())
            local body, state, err = request.read_body({ max_size = 4096 })
            ngx.say(state, " ", body)
            ngx.say(err:find("failed to read the request body file", 1, true) ~= nil)
        }
    }
--- request eval
"POST /t\n" . ("a=" . ("x" x 9000))
--- more_headers
Content-Type: application/x-www-form-urlencoded
--- response_body
error nil
true



=== TEST 23: repeated Content-Type headers joined into one quoted value are inspected
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            ngx.say("joined: ", ngx.var.http_content_type)
            local body, state = request.read_body({
                max_size = 1024,
                media_type_allowed = request.media_type_matcher({ "application/json" }),
            })
            ngx.say(state, " ", body and #body or "-")
        }
    }
--- request
POST /t
abc
--- more_headers
Content-Type: text/plain; a="x
Content-Type: application/json; b="
--- response_body
joined: text/plain; a="x, application/json; b="
inspected 3



=== TEST 24: a quoted comma with more headers than max_headers is inspected
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local function state(max_headers)
                local _, st = request.read_body({
                    max_size = 1024,
                    max_headers = max_headers,
                    media_type_allowed = request.media_type_matcher({ "application/json" }),
                })
                return st
            end
            ngx.say("within max_headers: ", state(100))
            ngx.say("over max_headers: ", state(2))
        }
    }
--- request
POST /t
abc
--- more_headers
Content-Type: text/plain; a="x,y"
X-A: 1
X-B: 2
--- response_body
within max_headers: skipped_type
over max_headers: inspected



=== TEST 25: a body over max_size is cut by its media type, whatever its parameters
--- config
    location /body {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local body, state = request.read_body({
                max_size = 16,
                media_type_allowed = request.media_type_matcher({ "application/json" }),
            })
            ngx.say(state, " ", body and #body or "-")
        }
    }
    location /t {
        content_by_lua_block {
            local cases = {
                { "parameter value with a slash", "text/plain; foo=a/b" },
                { "parameter without a value", "text/plain; charset" },
                { "well-formed parameters", "text/plain; charset=utf-8" },
                { "JSON with a parameter value with a slash", "application/json; foo=a/b" },
                { "JSON", "application/json; charset=utf-8" },
            }
            local raw_request = require("lib.coraza_waf").raw_request
            for _, c in ipairs(cases) do
                ngx.print(c[1], ": ", raw_request("POST", "/body",
                                                  { ["Content-Type"] = c[2] }, string.rep("a", 32)))
            end
        }
    }
--- response_body
parameter value with a slash: truncated 16
parameter without a value: truncated 16
well-formed parameters: skipped_type -
JSON with a parameter value with a slash: skipped_oversize -
JSON: skipped_oversize -



=== TEST 26: repeated Content-Type headers joined into a quoted-pair are inspected
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            ngx.say("joined: ", ngx.var.http_content_type)
            local body, state = request.read_body({
                max_size = 1024,
                media_type_allowed = request.media_type_matcher({ "application/json" }),
            })
            ngx.say(state, " ", body and #body or "-")
        }
    }
--- request
POST /t
abc
--- more_headers
Content-Type: text/plain; a="x\
Content-Type: application/json; b="
--- response_body
joined: text/plain; a="x\, application/json; b="
inspected 3



=== TEST 27: an escaped comma in a quoted value of a single Content-Type takes the allowed types
--- config
    location /t {
        content_by_lua_block {
            local request = require("apisix.plugins.coraza-waf.request")
            local body, state = request.read_body({
                max_size = 1024,
                media_type_allowed = request.media_type_matcher({ "application/json" }),
            })
            ngx.say(state, " ", body and #body or "-")
        }
    }
--- request
POST /t
abc
--- more_headers
Content-Type: text/plain; a="x\,y"
--- response_body
skipped_type -



=== TEST 28: a chunked body is read once, up to max_size + 1 bytes
--- config
    location /body {
        client_body_buffer_size 2m;
        client_max_body_size 4m;
        content_by_lua_block {
            local get_body_data = ngx.req.get_body_data
            local calls = {}
            ngx.req.get_body_data = function(max_bytes)
                calls[#calls + 1] = tostring(max_bytes)
                if max_bytes then
                    return get_body_data(max_bytes)
                end
                return get_body_data()
            end
            package.loaded["apisix.plugins.coraza-waf.request"] = nil
            local request = require("apisix.plugins.coraza-waf.request")
            package.loaded["apisix.plugins.coraza-waf.request"] = nil
            ngx.req.get_body_data = get_body_data
            local body, state = request.read_body({ max_size = 1024 })
            local out = state .. " " .. (body and #body or "-") .. " reads: "
                        .. table.concat(calls, ",") .. "\n"
            ngx.header["Content-Length"] = #out
            ngx.print(out)
        }
    }
    location /t {
        content_by_lua_block {
            local function send(content_type)
                local sock = ngx.socket.tcp()
                assert(sock:connect("127.0.0.1", tonumber(ngx.var.server_port)))
                local chunk = string.rep("a", 65536)
                local parts = { "POST /body HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n"
                                .. "Content-Type: " .. content_type .. "\r\n"
                                .. "Transfer-Encoding: chunked\r\n\r\n" }
                for _ = 1, 16 do
                    parts[#parts + 1] = string.format("%x\r\n", #chunk) .. chunk .. "\r\n"
                end
                parts[#parts + 1] = "0\r\n\r\n"
                assert(sock:send(table.concat(parts)))
                local data = assert(sock:receive("*a"))
                sock:close()
                ngx.print(content_type, ": ", data:match("\r\n\r\n(.*)$"))
            end
            send("application/x-www-form-urlencoded")
            send("application/json")
        }
    }
--- response_body
application/x-www-form-urlencoded: truncated 1024 reads: 1025
application/json: skipped_oversize - reads: 1025
