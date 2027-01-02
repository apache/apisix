#
# Licensed to the Apache Software Foundation (ASF) under one
# or more contributor license agreements.  See the NOTICE file
# distributed with this work for additional information
# regarding copyright ownership.  The ASF licenses this file
# to you under the Apache License, Version 2.0 (the
# "License"); you may not use this file except in compliance
# with the License.  You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing,
# software distributed under the License is distributed on an
# "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
# KIND, either express or implied.  See the License for the
# specific language governing permissions and limitations
# under the License.
#
use t::APISIX 'no_plan';

repeat_each(1);
log_level('info');
no_root_location();
no_shuffle();

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }

    my $extra_yaml_config = <<_EOC_;
plugins:
    - zstd
_EOC_

    $block->set_value("extra_yaml_config", $extra_yaml_config);
});

run_tests();

__DATA__

=== TEST 1: sanity
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/echo",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "zstd": {
                        }
                    }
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



=== TEST 2: hit, single Accept-Encoding
--- request
POST /echo
0123456789
012345678
--- more_headers
Accept-Encoding: zstd
Content-Type: text/html
--- response_headers
Content-Encoding: zstd
Vary:



=== TEST 3: hit, single wildcard Accept-Encoding
--- request
POST /echo
0123456789
012345678
--- more_headers
Accept-Encoding: *
Content-Type: text/html
--- response_headers
Content-Encoding: zstd
Vary:



=== TEST 4: not hit, single Accept-Encoding
--- request
POST /echo
0123456789
012345678
--- more_headers
Accept-Encoding: gzip
Content-Type: text/html
--- response_headers
Content-Encoding:
Vary:



=== TEST 5: hit, zstd in multi Accept-Encoding
--- request
POST /echo
0123456789
012345678
--- more_headers
Accept-Encoding: gzip, zstd
Content-Type: text/html
--- response_headers
Content-Encoding: zstd
Vary:



=== TEST 6: hit, no zstd in multi Accept-Encoding, but wildcard
--- request
POST /echo
0123456789
012345678
--- more_headers
Accept-Encoding: gzip, *
Content-Type: text/html
--- response_headers
Content-Encoding: zstd
Vary:



=== TEST 7: not hit, no zstd in multi Accept-Encoding
--- request
POST /echo
0123456789
012345678
--- more_headers
Accept-Encoding: gzip, deflate
Content-Type: text/html
--- response_headers
Content-Encoding:
Vary:



=== TEST 8: hit, multi Accept-Encoding with quality
--- request
POST /echo
0123456789
012345678
--- more_headers
Accept-Encoding: gzip;q=0.5, zstd;q=0.6
Content-Type: text/html
--- response_headers
Content-Encoding: zstd
Vary:



=== TEST 9: not hit, multi Accept-Encoding with quality and disable zstd
--- request
POST /echo
0123456789
012345678
--- more_headers
Accept-Encoding: gzip;q=0.5, zstd;q=0
Content-Type: text/html
--- response_headers
Content-Encoding:
Vary:



=== TEST 10: hit, multi Accept-Encoding with quality and wildcard
--- request
POST /echo
0123456789
012345678
--- more_headers
Accept-Encoding: gzip;q=0.8, deflate, sdch;q=0.6, *;q=0.1
Content-Type: text/html
--- response_headers
Content-Encoding: zstd
Vary:



=== TEST 11: default compression level and attributes
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.zstd")
            local core = require("apisix.core")
            local json = require("toolkit.json")

            for _, conf in ipairs({
                {},
                {comp_level = 5},
                {comp_level = 19},
                {comp_level = 5, vary = true},
            }) do
                local ok, err = plugin.check_schema(conf)
                if not ok then
                    ngx.say(err)
                    return
                end
                ngx.say(json.encode(conf))
            end
        }
    }
--- response_body
{"comp_level":3,"http_version":1.1,"min_length":20,"types":["text/html"]}
{"comp_level":5,"http_version":1.1,"min_length":20,"types":["text/html"]}
{"comp_level":19,"http_version":1.1,"min_length":20,"types":["text/html"]}
{"comp_level":5,"http_version":1.1,"min_length":20,"types":["text/html"],"vary":true}



=== TEST 12: invalid attributes
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.zstd")

            for _, conf in ipairs({
                {types = {}},
                {min_length = 0},
                {comp_level = 0},
                {comp_level = 20},
                {http_version = 2},
                {types = {"", "text/html"}},
            }) do
                local ok = plugin.check_schema(conf)
                ngx.say(ok)
            end
        }
    }
--- response_body
false
false
false
false
false
false



=== TEST 13: compression level
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [=[{
                    "uri": "/echo",
                    "vars": [["http_x", "==", "1"]],
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "zstd": {
                            "comp_level": 1
                        }
                    }
                }]=]
            )

            if code >= 300 then
                ngx.status = code
                return
            end
            ngx.say(body)

            local code, body = t('/apisix/admin/routes/2',
                ngx.HTTP_PUT,
                [=[{
                    "uri": "/echo",
                    "vars": [["http_x", "==", "2"]],
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "zstd": {
                            "comp_level": 19
                        }
                    }
                }]=]
            )

            if code >= 300 then
                ngx.status = code
                return
            end
            ngx.say(body)
        }
    }
--- response_body
passed
passed




=== TEST 14: hit, each route compresses with its configured level
--- config
    location /t {
        content_by_lua_block {
            local http = require "resty.http"
            local zstd = require "apisix.plugins.zstd.binding"
            local uri = "http://127.0.0.1:" .. ngx.var.server_port
                        .. "/echo"
            local body = ("0123"):rep(1024)
            -- the window a frame declares for the level (RFC 8878 section
            -- 3.1.1.1.2); both levels compress this body to the same size
            for _, case in ipairs({
                {x = "1", window = 512 * 1024},
                {x = "2", window = 8 * 1024 * 1024},
            }) do
                local httpc = http.new()
                local res, err = httpc:request_uri(uri,
                    {method = "POST", headers = {x = case.x,
                     ["Accept-Encoding"] = "zstd",
                     ["Content-Type"] = "text/html"}, body = body})
                if not res then
                    ngx.say(err)
                    return
                end
                assert(res.status == 200, "status " .. res.status)
                assert(res.headers["Content-Encoding"] == "zstd", "not compressed")
                -- magic number 28 B5 2F FD and a descriptor of 0 (no content
                -- size, checksum or dictionary), then the window descriptor
                assert(res.body:sub(1, 5) == "(\181/\253\0", "unexpected frame header")
                local wd = res.body:byte(6)
                local base = 2 ^ (10 + math.floor(wd / 8))
                local window = base + (wd % 8) * base / 8
                assert(window == case.window, "window " .. window)
                local decompressor = zstd.decompressor:new()
                local plain, derr = decompressor:decompress(res.body)
                assert(plain, derr)
                assert(plain .. decompressor:finish() == body, "body differs")
            end
            ngx.say("passed")
        }
    }
--- response_body
passed




=== TEST 15: min length
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/echo",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "zstd": {
                            "min_length": 21
                        }
                    }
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



=== TEST 16: not hit
--- request
POST /echo
0123456789
012345678
--- more_headers
Accept-Encoding: zstd
Content-Type: text/html
--- response_headers
Content-Encoding:



=== TEST 17: http version
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/echo",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "zstd": {
                            "http_version": 1.1
                        }
                    }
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



=== TEST 18: not hit
--- request
POST /echo HTTP/1.0
0123456789
012345678
--- more_headers
Accept-Encoding: zstd
Content-Type: text/html
--- response_headers
Content-Encoding:



=== TEST 19: hit again
--- request
POST /echo HTTP/1.1
0123456789
012345678
--- more_headers
Accept-Encoding: zstd
Content-Type: text/html
--- response_headers
Content-Encoding: zstd



=== TEST 20: types
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/echo",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "zstd": {
                            "types": ["text/plain", "text/xml"]
                        }
                    }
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



=== TEST 21: not hit
--- request
POST /echo
0123456789
012345678
--- more_headers
Accept-Encoding: zstd
Content-Type: text/html
--- response_headers
Content-Encoding:



=== TEST 22: hit, type in list
--- request
POST /echo
0123456789
012345678
--- more_headers
Accept-Encoding: zstd
Content-Type: text/xml
--- response_headers
Content-Encoding: zstd



=== TEST 23: match all types
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/echo",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "zstd": {
                            "types": "*"
                        }
                    }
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



=== TEST 24: hit
--- request
POST /echo
0123456789
012345678
--- more_headers
Accept-Encoding: zstd
Content-Type: video/3gpp
--- response_headers
Content-Encoding: zstd



=== TEST 25: vary
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "uri": "/echo",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {
                            "127.0.0.1:1980": 1
                        }
                    },
                    "plugins": {
                        "zstd": {
                            "vary": true
                        }
                    }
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



=== TEST 26: hit
--- request
POST /echo
0123456789
012345678
--- more_headers
Accept-Encoding: zstd
Vary: upstream
Content-Type: text/html
--- response_headers
Content-Encoding: zstd
Vary: upstream, Accept-Encoding



=== TEST 27: hit - decompressed response body same as request body
--- config
    location /t {
        content_by_lua_block {
            local http = require "resty.http"
            local uri = "http://127.0.0.1:" .. ngx.var.server_port
                        .. "/echo"
            local httpc = http.new()
            local req_body = ("abcdf01234"):rep(1024)
            local res, err = httpc:request_uri(uri,
                {method = "POST", headers = {["Accept-Encoding"] = "zstd",
                 ["Content-Type"] = "text/html"}, body = req_body})
            if not res then
                ngx.say(err)
                return
            end

            local zstd = require "apisix.plugins.zstd.binding"
            local decompressor = zstd.decompressor:new()
            local chunk, derr = decompressor:decompress(res.body)
            if not chunk then
                ngx.say("decompress err: ", derr)
                return
            end
            local chunk_fin = decompressor:finish()
            local chunks = chunk .. chunk_fin
            if #chunks == #req_body then
                ngx.say("ok")
            end
        }
    }
--- response_body
ok



=== TEST 28: explicit zero quality and wildcard precedence in Accept-Encoding
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local zstd = require("apisix.plugins.zstd.binding")
            local status = t("/apisix/admin/routes/1", ngx.HTTP_PUT, {
                uri = "/echo",
                upstream = {type = "roundrobin", nodes = {["127.0.0.1:1980"] = 1}},
                plugins = {zstd = {types = "*"}},
            })
            assert(status < 300)

            local plain = ("0123456789abcd"):rep(64)
            for _, case in ipairs({
                {"zstd;q=0.1", "zstd"},
                {"zstd; q=0.5", "zstd"},
                {"gzip, *;q=0.9", "zstd"},
                {"zstd;q=0.0", nil},
                {"zstd;q=0.000", nil},
                {"zstd; q=0", nil},
                {"zstd;q=0, *;q=1", nil},
                {"*;q=0.9, zstd;q=0", nil},
                {"*;q=0.0", nil},
            }) do
                local code, _, data, headers = t("/echo", ngx.HTTP_POST, plain, nil,
                                                 {["Accept-Encoding"] = case[1]})
                assert(code == 200)
                assert(headers["Content-Encoding"] == case[2], case[1])
                if case[2] == "zstd" then
                    local decompressor = zstd.decompressor:new()
                    assert(decompressor:decompress(data) .. decompressor:finish() == plain)
                else
                    assert(data == plain)
                end
            end
            ngx.say("ok")
        }
    }
--- response_body
ok



=== TEST 29: explicit zero quality on a repeated Accept-Encoding header
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local status = t("/apisix/admin/routes/1", ngx.HTTP_PUT, {
                uri = "/echo",
                upstream = {type = "roundrobin", nodes = {["127.0.0.1:1980"] = 1}},
                plugins = {zstd = {types = "*"}},
            })
            assert(status < 300)

            local plain = ("0123456789abcd"):rep(64)
            for _, case in ipairs({
                {"zstd;q=0", "*;q=0.9", false},
                {"*;q=0.9", "zstd;q=0", false},
                {"gzip", "*;q=0.9", true},
            }) do
                local sock = ngx.socket.tcp()
                local ok, err = sock:connect("127.0.0.1", ngx.var.server_port)
                assert(ok, err)
                local _, err = sock:send({
                    "POST /echo HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n",
                    "Content-Type: text/html\r\nContent-Length: ", #plain, "\r\n",
                    "Accept-Encoding: ", case[1], "\r\n",
                    "Accept-Encoding: ", case[2], "\r\n\r\n",
                    plain,
                })
                assert(not err, err)
                local reader = sock:receiveuntil("\r\n\r\n")
                local head, err = reader()
                assert(head, err)
                local body, err = sock:receive("*a")
                sock:close()
                assert(body, err)

                assert(head:find(" 200 ", 1, true), head)
                local found = head:find("\nContent-Encoding: zstd", 1, true)
                local compressed = found ~= nil
                assert(compressed == case[3], head)
                if not compressed then
                    assert(body == plain)
                end
            end
            ngx.say("ok")
        }
    }
--- response_body
ok



=== TEST 30: contexts are released without an explicit free
--- config
    location /t {
        content_by_lua_block {
            local ffi = require("ffi")
            local zstd = require "apisix.plugins.zstd.binding"
            local plain = ("0123456789abcd"):rep(64)

            -- bytes the allocator holds right now (glibc: mallinfo2 counts
            -- only heap allocations, so raise the mmap threshold first).
            -- Elsewhere the scenarios still run and skip the measurement
            ffi.cdef[[
            typedef struct {
                size_t arena, ordblks, smblks, hblks, hblkhd, usmblks,
                       fsmblks, uordblks, fordblks, keepcost;
            } mallinfo2_t;
            mallinfo2_t mallinfo2(void);
            int mallopt(int param, int value);
            ]]
            local has_mallinfo2 = pcall(function() return ffi.C.mallinfo2 end)
            if has_mallinfo2 then
                local M_MMAP_THRESHOLD = -3
                ffi.C.mallopt(M_MMAP_THRESHOLD, 16 * 1024 * 1024)
            end
            local function in_use()
                if not has_mallinfo2 then
                    return 0
                end
                return tonumber(ffi.C.mallinfo2().uordblks)
            end
            local function collect()
                collectgarbage("collect")
                collectgarbage("collect")
            end

            local scenarios = {
                -- normal completion: compress, flush and finish, no free()
                function()
                    local compressor = assert(zstd.compressor:new({level = 3}))
                    local decompressor = assert(zstd.decompressor:new())
                    local data = compressor:compress(plain) .. compressor:flush()
                                   .. compressor:finish()
                    assert(decompressor:decompress(data) .. decompressor:finish() == plain)
                end,
                -- explicit release, after which the GC must not release again
                function()
                    local compressor = assert(zstd.compressor:new({level = 3}))
                    local decompressor = assert(zstd.decompressor:new())
                    local data = compressor:compress(plain) .. compressor:flush()
                                   .. compressor:finish()
                    assert(decompressor:decompress(data) .. decompressor:finish() == plain)
                    compressor:free()
                    decompressor:free()
                end,
                -- early termination: one chunk in, never finished
                function()
                    local compressor = assert(zstd.compressor:new({level = 3}))
                    compressor:compress(plain)
                end,
                -- an error in the middle of a stream
                function()
                    local decompressor = assert(zstd.decompressor:new())
                    local chunk, err = decompressor:decompress("not a frame" .. plain)
                    assert(chunk == nil, "corrupt frame accepted")
                    assert(err, "no error for a corrupt frame")
                end,
            }

            for _, scenario in ipairs(scenarios) do
                collect()
                local before = in_use()
                for _ = 1, 8 do
                    scenario()
                end
                collect()
                -- each context used here is larger than this
                assert(in_use() - before < 64 * 1024, "context still in use")
            end

            -- free() can be repeated and a freed object refuses to work
            local compressor = assert(zstd.compressor:new({level = 3}))
            compressor:free()
            compressor:free()
            local chunk, err = compressor:compress(plain)
            assert(chunk == nil and err, "freed compressor still compresses")

            ngx.say("passed")
        }
    }
--- response_body
passed
