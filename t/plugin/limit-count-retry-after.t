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

add_block_preprocessor(sub {
    my ($block) = @_;
    $block->set_value("request", "GET /t");
    $block->set_value("no_error_log", "[error]\n[alert]");
});

run_tests;

__DATA__

=== TEST 1: Retry-After is opt-in and must be boolean
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.limit-count")
            local conf = {count = 1, time_window = 60}
            assert(plugin.check_schema(conf))
            assert(conf.show_retry_after_header == false)
            conf.show_retry_after_header = true
            assert(plugin.check_schema(conf))
            conf.show_retry_after_header = "true"
            assert(not plugin.check_schema(conf))
            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 2: rules use the rejecting rule's reset time
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.limit-count")
            local limiter = require("apisix.plugins.limit-count.limit-count-local")
            local incoming = limiter.incoming
            limiter.incoming = function(self)
                if self.limit == 10 then
                    return 0, 9, 59.5
                end
                return nil, "rejected", 1.001
            end
            local conf = {
                rules = {
                    {count = 10, time_window = 60, key = "$remote_addr"},
                    {count = 1, time_window = 10, key = "$host"},
                },
                rejected_code = 429,
                show_retry_after_header = true,
            }
            assert(plugin.check_schema(conf))
            conf._meta = {_parent = {resource_key = "/routes/retry-after"}}
            local ctx = {var = {remote_addr = "127.0.0.1", host = "localhost"}}
            assert(plugin.access(conf, ctx) == 429)
            assert(ngx.header["Retry-After"] == "2")
            assert(ngx.header["X-1-RateLimit-Remaining"] == "9")
            assert(ngx.header["X-2-RateLimit-Remaining"] == "0")
            assert(ngx.header["X-2-RateLimit-Reset"] == "1")
            limiter.incoming = incoming
            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 3: Retry-After uses the raw reset time only on rejection
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.limit-count")
            local limiter = require("apisix.plugins.limit-count.limit-count-local")
            local incoming = limiter.incoming
            -- Mock only the backend result so rounding is deterministic, including
            -- values which the existing quota header truncates to an integer.
            local cases = {
                {reset = 1.001, enabled = true, expected = "2"},
                {reset = 1, enabled = true, expected = "1"},
                {reset = 0.001, enabled = true, expected = "1"},
                {reset = 0, enabled = true, expected = "0"},
                {reset = 1.25, enabled = true, quota = false, expected = "2"},
                {reset = 1.25, enabled = true, allowed = true},
                {reset = 1.25, enabled = false},
                {reset = 1.25},
                {enabled = true},
            }
            for i, case in ipairs(cases) do
                limiter.incoming = function()
                    if case.allowed then
                        return 0, 0, case.reset
                    end
                    return nil, "rejected", case.reset
                end
                local conf = {
                    count = 1,
                    time_window = 60,
                    group = "retry-after-" .. i,
                    rejected_code = 429,
                    rejected_msg = "too many requests",
                    show_retry_after_header = case.enabled,
                    show_limit_quota_header = case.quota ~= false,
                }
                assert(plugin.check_schema(conf))
                local ctx = {var = {remote_addr = "127.0.0.1"}}
                local code, body = plugin.access(conf, ctx)
                assert(ngx.header["Retry-After"] == case.expected, "case " .. i)
                if case.allowed then
                    assert(code == nil)
                else
                    assert(code == 429)
                    assert(body.error_msg == "too many requests")
                end
                if case.quota == false then
                    assert(ngx.header["X-RateLimit-Reset"] == nil)
                end
                ngx.header["Retry-After"] = nil
                ngx.header["X-RateLimit-Limit"] = nil
                ngx.header["X-RateLimit-Remaining"] = nil
                ngx.header["X-RateLimit-Reset"] = nil
            end
            limiter.incoming = incoming
            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 4: real fixed and sliding windows send Retry-After on rejection
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.limit-count")
            for _, window_type in ipairs({"fixed", "sliding"}) do
                local conf = {
                    count = 1,
                    time_window = 60,
                    window_type = window_type,
                    group = "retry-after-real-" .. window_type .. ngx.now(),
                    rejected_code = 429,
                    show_retry_after_header = true,
                }
                assert(plugin.check_schema(conf))
                local ctx = {var = {remote_addr = "127.0.0.1"}}
                assert(plugin.access(conf, ctx) == nil)
                assert(ngx.header["Retry-After"] == nil)
                assert(plugin.access(conf, ctx) == 429)
                local retry_after = ngx.header["Retry-After"]
                assert(retry_after:match("^%d+$"))
                assert(tonumber(retry_after) > 0 and tonumber(retry_after) <= 60)
                ngx.header["Retry-After"] = nil
            end
            ngx.say("passed")
        }
    }
--- response_body
passed
