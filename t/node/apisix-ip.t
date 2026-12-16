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
# loaded, and apisix-ip parses and matches the IP addresses of
# apisix.native.ip, core.ip, core.utils and the remote_addrs of routes. The
# cases compare it with lua-resty-ipmatcher, which APISIX 3.x uses.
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

=== TEST 1: apisix-ip parses addresses as lua-resty-ipmatcher does
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local native_ip = require("apisix.native.ip")
            local ipmatcher = require("resty.ipmatcher")
            ngx.say("apisix-ip: ", native_ip.active())
            ngx.say("core.utils: ", core.utils.parse_ipv4 == native_ip.parse_ipv4
                                    and core.utils.parse_ipv6 == native_ip.parse_ipv6)

            local differences = 0
            for _, ip in ipairs({
                "0.0.0.0", "127.0.0.1", "255.255.255.255", "256.0.0.0", "01.2.3.4",
                "1.2.3.4 ", "[1.2.3.4]", "1.2.3.4/24", "::", "::1", "[::1]", "[::1",
                "fe80::1%eth0", "2001:db8::ff00:42:8329", "::ffff:1.2.3.4",
                "1:2:3:4:5:6:7::", "::1::", "", "localhost",
            }) do
                local v4, want_v4 = native_ip.parse_ipv4(ip), ipmatcher.parse_ipv4(ip)
                local v6, want_v6 = native_ip.parse_ipv6(ip), ipmatcher.parse_ipv6(ip)
                if v4 ~= want_v4 or core.json.encode(v6) ~= core.json.encode(want_v6) then
                    differences = differences + 1
                    ngx.say("differs: ", core.json.encode(ip))
                end
            end
            ngx.say("differences: ", differences)

            ngx.say(native_ip.parse_ipv4("192.168.1.1"), " ",
                    core.json.encode(native_ip.parse_ipv6("[2001:db8::1]")))
            ngx.say(native_ip.parse_ipv4(nil), " ", native_ip.parse_ipv6(false))
            -- lua-resty-ipmatcher reads an address up to a NUL byte
            ngx.say(native_ip.parse_ipv4("1.2.3.4\0x"), " ", ipmatcher.parse_ipv4("1.2.3.4\0x"))
        }
    }
--- response_body
apisix-ip: true
core.utils: true
differences: 0
3232235777 [536939960,0,0,1]
false false
false 16909060



=== TEST 2: apisix-ip matches addresses as lua-resty-ipmatcher does
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local native_ip = require("apisix.native.ip")
            local ipmatcher = require("resty.ipmatcher")

            local subjects = {
                "127.0.0.1", "127.0.0.3", "192.168.1.1", "10.255.0.1", "200.1.1.1",
                "1.2.3.200", "::1", "[::1]", "0:0:0:0:0:0:0:1", "::2", "fe80::1", "fe81::",
                "2001:db8:7fff::", "2001:db8:8000::", "2409:8928:a100::", "::ffff:1.2.3.200",
                "192.168.200.7", "", "localhost", "1.2.3.4/24",
            }
            local bins = {
                "\127\0\0\1", "\192\168\1\1", string.rep("\0", 15) .. "\1",
                "\254\128" .. string.rep("\0", 13) .. "\1", "abc", "",
            }
            local differences = 0
            for _, entries in ipairs({
                {"127.0.0.1", "127.0.0.2", "192.168.0.0/16"}, {"::1", "fe80::/32"},
                {"fe80::/8"}, {"::/0", "0.0.0.0/0"}, {"192.168.1.1/16"}, {"1.2.3.0/25"},
                {"1.2.3.128/25", "10.0.0.0/8"}, {"2001:db8::/33"}, {"[::1]/127"},
                {"2409:8928:6a00::/39", "2409:8928:a000::/39"}, {"::ffff:1.2.3.4/120"}, {},
            }) do
                local m, want = native_ip.new(entries), ipmatcher.new(entries)
                for _, ip in ipairs(subjects) do
                    local got = core.json.encode({m:match(ip)})
                    if got ~= core.json.encode({want:match(ip)}) then
                        differences = differences + 1
                        ngx.say("differs: ", core.json.encode(entries), " ",
                                core.json.encode(ip), " ", got)
                    end
                end
                for i, bin in ipairs(bins) do
                    local got = core.json.encode({m:match_bin(bin)})
                    if got ~= core.json.encode({want:match_bin(bin)}) then
                        differences = differences + 1
                        ngx.say("differs: ", core.json.encode(entries), " binary ", i, " ", got)
                    end
                end
            end
            ngx.say("differences: ", differences)

            local m = native_ip.new({"10.0.0.0/8", "::1"})
            ngx.say(m:match("10.1.2.3"), " ", m:match("11.1.2.3"), " ", m:match("::1"))
            ngx.say(core.json.encode({m:match("localhost")}))
            ngx.say(core.json.encode({m:match(nil)}))
            ngx.say(core.json.encode({m:match_bin("\10\0\0\1")}))
            ngx.say(core.json.encode({m:match_bin("10.0.0.1")}))
        }
    }
--- response_body
differences: 0
true false true
[false,"invalid ip address, not ipv4 and ipv6"]
[false,"invalid ip address, not ipv4 and ipv6"]
[true]
[false,"invalid ip address, not ipv4 and ipv6"]



=== TEST 3: invalid entries are errors, and prefix lengths must be standard
--- config
    location /t {
        content_by_lua_block {
            local native_ip = require("apisix.native.ip")
            local ipmatcher = require("resty.ipmatcher")

            local function outcome(new, ips)
                local ok, m, err = pcall(new, ips)
                if not ok then
                    return "raises"
                end
                if not m then
                    return "nil, " .. require("apisix.core").json.encode(err)
                end
                return "ok"
            end

            for _, case in ipairs({
                {"1.2.3.400"}, {"1.2.3.4", "1.2.3.4.5/8"}, {"1.2.3.400", 5}, {""},
                {"1.2.3.4", 5}, {5, "1.2.3.400"}, {"1.2.3.4", {}}, {"1.2.3.4/nan"},
                {"::1/NaN"}, {"10.0.0.0/33"}, {"1.2.3.4/24.5"}, {"2001:db8::/129"},
                {"1.2.3.4/08"}, {"1.2.3.4", nil, "1.2.3.400"}, "1.2.3.4",
            }) do
                local got = outcome(native_ip.new, case)
                local want = outcome(ipmatcher.new, case)
                ngx.say(got, got == want and "" or " (lua-resty-ipmatcher: " .. want .. ")")
            end
            ngx.say(outcome(native_ip.new))
        }
    }
--- response_body
nil, "invalid ip address: 1.2.3.400"
nil, "invalid ip address: 1.2.3.4.5"
nil, "invalid ip address: 1.2.3.400"
nil, "invalid ip address: "
raises
raises
raises
nil, "invalid ip mask: 1.2.3.4/nan" (lua-resty-ipmatcher: raises)
nil, "invalid ip mask: ::1/NaN" (lua-resty-ipmatcher: raises)
nil, "invalid ip mask: 10.0.0.0/33" (lua-resty-ipmatcher: ok)
nil, "invalid ip mask: 1.2.3.4/24.5" (lua-resty-ipmatcher: ok)
nil, "invalid ip mask: 2001:db8::/129" (lua-resty-ipmatcher: ok)
nil, "invalid ip mask: 1.2.3.4/08" (lua-resty-ipmatcher: ok)
ok
raises
raises



=== TEST 4: core.ip
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local m = core.ip.create_ip_matcher({"10.0.0.0/8", "fe80::/10"})
            ngx.say(m:match("10.20.30.40"), " ", m:match("11.0.0.1"), " ",
                    m:match("fe80::1"))
            ngx.say(core.ip.create_ip_matcher({"10.0.0.0/8", "10.0.0.256"}))
            ngx.say(core.ip.create_ip_matcher({"10.0.0.0/33"}))

            for _, ip in ipairs({
                "127.0.0.1", "113.74.26.106/24", "113.74.26.666", "1.2.3.4/33",
                "1.2.3.4/0", "1.2.3.4/24.5", "1.2.3.4/ 24", "1.2.3.4/08", "1.2.3.4/abc",
                "::1", "::1/128", "::1/129", "::1/0128", "fe80::/10", "localhost",
            }) do
                ngx.say(ip, ": ", not not core.ip.validate_cidr_or_ip(ip))
            end
        }
    }
--- response_body
true false true
nil
nil
127.0.0.1: true
113.74.26.106/24: true
113.74.26.666: false
1.2.3.4/33: false
1.2.3.4/0: true
1.2.3.4/24.5: false
1.2.3.4/ 24: false
1.2.3.4/08: false
1.2.3.4/abc: false
::1: true
::1/128: true
::1/129: false
::1/0128: false
fe80::/10: true
localhost: false
--- error_log
failed to create ip matcher: invalid ip address: 10.0.0.256
failed to create ip matcher: invalid ip mask: 10.0.0.0/33



=== TEST 5: routes match their remote_addrs with apisix-ip
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local http = require("resty.http")
            local uri = "http://127.0.0.1:" .. ngx.var.server_port

            for _, remote_addrs in ipairs({
                {"10.0.0.0/8", "::1"},
                {"10.0.0.0/8", "127.0.0.0/24"},
                {"127.0.0.2"},
            }) do
                local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, {
                    uri = "/hello",
                    remote_addrs = remote_addrs,
                    vars = {{"arg_k", "~=", "no"}},
                    upstream = {nodes = {["127.0.0.1:1980"] = 1}, type = "roundrobin"},
                })
                if code >= 300 then
                    ngx.say(body)
                    return
                end
                ngx.sleep(0.5)

                local res, err = http.new():request_uri(uri .. "/hello")
                if not res then
                    ngx.say(err)
                    return
                end
                local res2 = http.new():request_uri(uri .. "/hello?k=no")
                ngx.say(table.concat(remote_addrs, ","), ": ", res.status, " ", res2.status)
            end
        }
    }
--- response_body
10.0.0.0/8,::1: 404 404
10.0.0.0/8,127.0.0.0/24: 200 404
127.0.0.2: 404 404



=== TEST 6: a route with an address that apisix-ip refuses is not loaded
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            -- ":/8" passes the schema of IPv6 networks, but is not an address
            assert(core.etcd.set("/routes/1", {
                uri = "/hello",
                remote_addrs = {"127.0.0.1", ":/8"},
                upstream = {nodes = {["127.0.0.1:1980"] = 1}, type = "roundrobin"},
            }))
            assert(core.etcd.set("/routes/2", {
                uri = "/hello1",
                remote_addr = "127.0.0.0/8",
                upstream = {nodes = {["127.0.0.1:1980"] = 1}, type = "roundrobin"},
            }))
            ngx.sleep(0.5)

            local http = require("resty.http")
            local uri = "http://127.0.0.1:" .. ngx.var.server_port
            for _, path in ipairs({"/hello", "/hello1"}) do
                local res = assert(http.new():request_uri(uri .. path))
                ngx.say(path, ": ", res.status)
            end
        }
    }
--- response_body
/hello: 404
/hello1: 200
--- error_log
failed to create the 'remote_addrs' matcher: invalid ip address: : route id: 1



=== TEST 7: radixtree_uri: remote_addrs, then vars, after the hosts
--- yaml_config
apisix:
    node_listen: 1984
    router:
        http: radixtree_uri
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            assert(core.etcd.set("/routes/1", {
                uri = "/hello",
                hosts = {"foo.com"},
                remote_addrs = {"10.0.0.0/8"},
                priority = 1,
                upstream = {nodes = {["127.0.0.1:1980"] = 1}, type = "roundrobin"},
            }))
            assert(core.etcd.set("/routes/2", {
                uri = "/hello",
                hosts = {"foo.com", "bar.com"},
                remote_addrs = {"127.0.0.1"},
                vars = {{"arg_k", "~=", "no"}},
                upstream = {nodes = {["127.0.0.1:1980"] = 1}, type = "roundrobin"},
            }))
            ngx.sleep(0.5)

            local http = require("resty.http")
            local uri = "http://127.0.0.1:" .. ngx.var.server_port
            for _, case in ipairs({
                {"/hello", "foo.com"}, {"/hello", "bar.com"}, {"/hello?k=no", "foo.com"},
                {"/hello", "baz.com"},
            }) do
                local res = assert(http.new():request_uri(uri .. case[1],
                                                          {headers = {Host = case[2]}}))
                ngx.say(case[2], case[1], ": ", res.status)
            end
        }
    }
--- response_body
foo.com/hello: 200
bar.com/hello: 200
foo.com/hello?k=no: 404
baz.com/hello: 404



=== TEST 8: with apisix.enable_rust_module false, lua-resty-ipmatcher matches them
--- yaml_config
apisix:
    node_listen: 1984
    enable_rust_module: false
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local native_ip = require("apisix.native.ip")
            local ipmatcher = require("resty.ipmatcher")
            ngx.say("apisix-ip: ", native_ip.active())
            ngx.say("lua-resty-ipmatcher: ", native_ip.new == ipmatcher.new
                    and core.utils.parse_ipv4 == ipmatcher.parse_ipv4
                    and core.utils.parse_ipv6 == ipmatcher.parse_ipv6)

            assert(core.etcd.set("/routes/1", {
                uri = "/hello",
                remote_addrs = {"127.0.0.0/24"},
                upstream = {nodes = {["127.0.0.1:1980"] = 1}, type = "roundrobin"},
            }))
            assert(core.etcd.delete("/routes/2"))
            ngx.sleep(0.5)

            local http = require("resty.http")
            local res = assert(http.new():request_uri("http://127.0.0.1:"
                                                      .. ngx.var.server_port .. "/hello"))
            ngx.print(res.status, " ", res.body)
        }
    }
--- response_body
apisix-ip: false
lua-resty-ipmatcher: true
200 hello world



=== TEST 9: the Admin API rejects prefix lengths that are not standard
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            for _, route in ipairs({
                {remote_addrs = {"2001:db8::/129"}},
                {remote_addrs = {"10.0.0.0/08"}},
                {vars = {{"remote_addr", "ipmatch", "10.0.0.0/33"}}},
                {vars = {{"remote_addr", "ipmatch", {"10.0.0.0/8", "::1/64.5"}}}},
            }) do
                route.uri = "/hello"
                route.upstream = {nodes = {["127.0.0.1:1980"] = 1}, type = "roundrobin"}
                local code, body = t('/apisix/admin/routes/3', ngx.HTTP_PUT, route)
                ngx.say(code, " ", core.json.decode(body).error_msg)
            end
        }
    }
--- response_body
400 invalid configuration: property "remote_addrs" validation failed: failed to validate item 1: object matches none of the required
400 invalid configuration: property "remote_addrs" validation failed: failed to validate item 1: object matches none of the required
400 failed to validate the 'vars' expression: invalid ip mask: 10.0.0.0/33
400 failed to validate the 'vars' expression: invalid ip mask: ::1/64.5
