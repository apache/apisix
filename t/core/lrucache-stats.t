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
use Cwd qw(cwd);
use Test::Nginx::Socket::Lua -Base;

plan 'no_plan';

my $root = cwd();
add_block_preprocessor(sub {
    my ($block) = @_;
    my $extra = $block->http_config // "";
    $block->set_value("http_config", qq{
        lua_package_path "$root/?.lua;$root/t/?.lua;;";
        lua_shared_dict lrucache-lock 1m;
        $extra
    });
});

$ENV{TEST_NGINX_FAST_SHUTDOWN} ||= 1;
master_on();
no_shuffle();
repeat_each(1);
no_long_string();
no_root_location();
run_tests;

__DATA__

=== TEST 1: disabled
--- config
    location /t {
        content_by_lua_block {
            require("lib.test_lrucache_stats").disabled()
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]



=== TEST 2: counts
--- config
    location /t {
        content_by_lua_block {
            require("lib.test_lrucache_stats").counts()
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]



=== TEST 3: capacity
--- config
    location /t {
        content_by_lua_block {
            require("lib.test_lrucache_stats").capacity()
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]



=== TEST 4: snapshot
--- config
    location /t {
        content_by_lua_block {
            require("lib.test_lrucache_stats").snapshot()
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]



=== TEST 5: same name
--- config
    location /t {
        content_by_lua_block {
            require("lib.test_lrucache_stats").same_name()
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]



=== TEST 6: expiry and versions
--- config
    location /t {
        content_by_lua_block {
            require("lib.test_lrucache_stats").expiry_and_versions()
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]



=== TEST 7: delete
--- config
    location /t {
        content_by_lua_block {
            require("lib.test_lrucache_stats").delete()
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]



=== TEST 8: negative cache
--- config
    location /t {
        content_by_lua_block {
            require("lib.test_lrucache_stats").negative_cache()
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]



=== TEST 9: serial
--- config
    location /t {
        content_by_lua_block {
            require("lib.test_lrucache_stats").serial()
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]



=== TEST 10: inactive and refresh
--- config
    location /t {
        content_by_lua_block {
            require("lib.test_lrucache_stats").inactive_and_refresh()
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]



=== TEST 11: validation
--- config
    location /t {
        content_by_lua_block {
            require("lib.test_lrucache_stats").validation()
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]



=== TEST 12: collection
--- config
    location /t {
        content_by_lua_block {
            require("lib.test_lrucache_stats").collection()
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]



=== TEST 13: reuse
--- config
    location /t {
        content_by_lua_block {
            require("lib.test_lrucache_stats").reuse()
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]



=== TEST 14: queue parity
--- config
    location /t {
        content_by_lua_block {
            require("lib.test_lrucache_stats").queue_parity()
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]



=== TEST 15: old counts leave the sampling window and collected caches disappear
--- http_config
    lua_shared_dict lrucache-stats 1m;
--- config
    location /t {
        content_by_lua_block {
            local lru = require("apisix.core.lrucache")
            local stats = require("apisix.core.lrucache_stats")
            local every = ngx.timer.every
            local publish
            ngx.timer.every = function(interval, fn)
                assert(interval == 2)
                publish = fn
                return true
            end
            stats.init_worker()
            ngx.timer.every = every
            local function find()
                for _, row in ipairs(stats.read().processes[1].caches) do
                    if row.name == "window" then
                        return row
                    end
                end
            end
            local get = lru.new({stats = {name = "window"}})
            get("a", 1, function() return true end)
            publish()
            assert(find().loads_missing == 1)
            get("a", 1)
            for _ = 1, 29 do
                publish()
            end
            assert(find().hits == 1 and find().misses == 1)
            publish()
            assert(find().hits == 1 and find().misses == 0)
            assert(lru.get_stats(get).misses == 1)
            get = nil
            collectgarbage("collect")
            collectgarbage("collect")
            publish()
            assert(not find())
            ngx.say("passed")
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]
[alert]
