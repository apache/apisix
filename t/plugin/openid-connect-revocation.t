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

add_block_preprocessor(sub {
    my ($block) = @_;

    if ((!defined $block->error_log) && (!defined $block->no_error_log)) {
        $block->set_value("no_error_log", "[error]");
    }

    if (!defined $block->request) {
        $block->set_value("request", "GET /t");
    }
});

run_tests();

__DATA__

=== TEST 1: cookie session is revoked after logout
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local keycloak = require("lib.keycloak")
            local test_admin = require("lib.test_admin").test

            local code, body = test_admin("/apisix/admin/routes/1",
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "openid-connect": {
                            "discovery": "http://127.0.0.1:8080/realms/University/.well-known/openid-configuration",
                            "realm": "University",
                            "client_id": "course_management",
                            "client_secret": "d1ec69e9-55d2-4109-a3ea-befa071579d5",
                            "redirect_uri": "http://127.0.0.1:]] .. ngx.var.server_port
                                .. [[/authenticated",
                            "ssl_verify": false,
                            "session": {
                                "secret": "jwcE5v3pM9VhqLxmxFOH9uZaLo8u7KQK",
                                "storage": "cookie",
                                "revocation": "redis",
                                "redis": {
                                    "host": "127.0.0.1",
                                    "port": 6379,
                                    "prefix": "oidc:revocation:"
                                }
                            }
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/*"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            ngx.sleep(0.1)

            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/uri"
            local res, err = keycloak.login_keycloak(
                uri, "teacher@gmail.com", "123456")
            if err then
                ngx.status = 500
                ngx.say(err)
                return
            end

            local cookie = keycloak.concatenate_cookies(res.headers["Set-Cookie"])
            local httpc = http.new()

            res, err = httpc:request_uri(uri, {
                method = "GET",
                headers = { Cookie = cookie },
            })
            if not res or res.status ~= 200 then
                ngx.status = 500
                ngx.say("authenticated request failed: ",
                        res and res.status or err)
                return
            end

            local logout_uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/logout"
            res, err = httpc:request_uri(logout_uri, {
                method = "GET",
                headers = { Cookie = cookie },
            })
            if not res or res.status ~= 302 then
                ngx.status = 500
                ngx.say("logout failed: ", res and res.status or err)
                return
            end

            res, err = httpc:request_uri(uri, {
                method = "GET",
                headers = { Cookie = cookie },
            })
            if not res then
                ngx.status = 500
                ngx.say(err)
                return
            end
            if res.status ~= 302 then
                ngx.status = 500
                ngx.say("replayed request was not redirected: ", res.status)
                return
            end

            ngx.say("authenticated=", 200)
            ngx.say("replayed=", res.status)
        }
    }
--- response_body
authenticated=200
replayed=302



=== TEST 2: forwarded and optional session revocation paths
--- config
    location /t {
        content_by_lua_block {
            local secret = "jwcE5v3pM9VhqLxmxFOH9uZaLo8u7KQK"
            local test_cases = {
                {
                    name = "revocation uses library fail-open default",
                    session = {
                        secret = secret,
                        storage = "cookie",
                        revocation = "redis",
                        redis = {
                            host = "127.0.0.1",
                            prefix = "oidc:session:",
                        },
                    },
                    check = function(opts)
                        assert(opts.revocation == "redis")
                        assert(opts.revocation_fail_mode == nil)
                        assert(opts.redis.host == "127.0.0.1")
                        assert(opts.redis.prefix == "oidc:session:")
                    end,
                },
                {
                    name = "explicit fail open",
                    session = {
                        secret = secret,
                        revocation = "redis",
                        redis = { host = "127.0.0.1" },
                        revocation_fail_mode = "open",
                    },
                    check = function(opts)
                        assert(opts.revocation == "redis")
                        assert(opts.revocation_fail_mode == "open")
                    end,
                },
                {
                    name = "fail closed with default cookie storage",
                    session = {
                        secret = secret,
                        revocation = "redis",
                        redis = { host = "127.0.0.1" },
                        revocation_fail_mode = "closed",
                    },
                    check = function(opts)
                        assert(opts.revocation == "redis")
                        assert(opts.revocation_fail_mode == "closed")
                    end,
                },
                {
                    name = "forwards revocation cache ttls",
                    session = {
                        secret = secret,
                        revocation = "redis",
                        redis = { host = "127.0.0.1" },
                        revocation_fail_mode = "closed",
                        revocation_cache_ttl = 5,
                        revocation_error_cache_ttl = 1,
                    },
                    check = function(opts)
                        assert(opts.revocation_cache_ttl == 5)
                        assert(opts.revocation_error_cache_ttl == 1)
                    end,
                },
                {
                    name = "revocation exchanges a session once, and forwards reuse detection",
                    session = {
                        secret = secret,
                        revocation = "redis",
                        redis = { host = "127.0.0.1" },
                        stale_ttl = 5,
                        reuse_detection = true,
                    },
                    check = function(opts)
                        assert(opts.exchange_once == true)
                        assert(opts.stale_ttl == 5)
                        assert(opts.reuse_detection == true)
                    end,
                },
                {
                    name = "omitting revocation leaves it disabled",
                    session = {
                        secret = secret,
                        storage = "cookie",
                        redis = { host = "127.0.0.1" },
                    },
                    check = function(opts)
                        assert(opts.revocation == nil)
                        assert(opts.revocation_fail_mode == nil)
                        assert(opts.exchange_once == nil)
                        assert(opts.reuse_detection == nil)
                    end,
                },
                {
                    name = "redis session storage remains unchanged",
                    session = {
                        secret = secret,
                        storage = "redis",
                        redis = { host = "127.0.0.1" },
                    },
                    check = function(opts)
                        assert(opts.storage == "redis")
                        assert(opts.revocation == nil)
                        assert(opts.revocation_fail_mode == nil)
                        assert(opts.redis.host == "127.0.0.1")
                    end,
                },
            }

            local plugin = require("apisix.plugins.openid-connect")
            for _, case in ipairs(test_cases) do
                local ok, err = plugin.check_schema({
                    client_id = "a",
                    client_secret = "b",
                    discovery = "c",
                    session = case.session,
                })
                assert(ok, case.name .. ": " .. tostring(err))
                case.check(plugin._build_session_opts(case.session))
            end

            ngx.say("done")
        }
    }
--- response_body
done



=== TEST 3: session revocation schema failure paths
--- config
    location /t {
        content_by_lua_block {
            local secret = "jwcE5v3pM9VhqLxmxFOH9uZaLo8u7KQK"
            local test_cases = {
                {
                    name = "invalid revocation backend",
                    session = {
                        secret = secret,
                        revocation = "invalid",
                        redis = { host = "127.0.0.1" },
                    },
                    error_field = "revocation",
                },
                {
                    name = "invalid fail mode",
                    session = {
                        secret = secret,
                        revocation = "redis",
                        redis = { host = "127.0.0.1" },
                        revocation_fail_mode = "invalid",
                    },
                    error_field = "revocation_fail_mode",
                },
                {
                    name = "missing redis",
                    session = {
                        secret = secret,
                        revocation = "redis",
                    },
                    error_field = "allOf",
                },
                {
                    name = "redis session storage",
                    session = {
                        secret = secret,
                        storage = "redis",
                        revocation = "redis",
                        redis = { host = "127.0.0.1" },
                    },
                    error_field = "allOf",
                },
                {
                    name = "reuse detection without revocation",
                    session = {
                        secret = secret,
                        reuse_detection = true,
                    },
                    error_field = "allOf",
                },
                {
                    name = "invalid stale ttl",
                    session = {
                        secret = secret,
                        revocation = "redis",
                        redis = { host = "127.0.0.1" },
                        stale_ttl = 0,
                    },
                    error_field = "stale_ttl",
                },
            }

            local plugin = require("apisix.plugins.openid-connect")
            for _, case in ipairs(test_cases) do
                local ok, err = plugin.check_schema({
                    client_id = "a",
                    client_secret = "b",
                    discovery = "c",
                    session = case.session,
                })
                assert(not ok, case.name)
                assert(string.find(err, case.error_field, 1, true),
                       case.name .. ": " .. tostring(err))
            end

            ngx.say("done")
        }
    }
--- response_body
done



=== TEST 4: logout revokes the presented cookie and the cookie it was exchanged for, even when the session is due for a rolling refresh
--- timeout: 50
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local keycloak = require("lib.keycloak")
            local test_admin = require("lib.test_admin").test

            local code, body = test_admin("/apisix/admin/routes/1",
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "openid-connect": {
                            "discovery": "http://127.0.0.1:8080/realms/University/.well-known/openid-configuration",
                            "realm": "University",
                            "client_id": "course_management",
                            "client_secret": "d1ec69e9-55d2-4109-a3ea-befa071579d5",
                            "redirect_uri": "http://127.0.0.1:]] .. ngx.var.server_port
                                .. [[/authenticated",
                            "ssl_verify": false,
                            "session": {
                                "secret": "jwcE5v3pM9VhqLxmxFOH9uZaLo8u7KQK",
                                "storage": "cookie",
                                "rolling_timeout": 20,
                                "revocation": "redis",
                                "revocation_fail_mode": "closed",
                                "redis": {
                                    "host": "127.0.0.1",
                                    "port": 6379,
                                    "prefix": "oidc:revocation:rolling:"
                                }
                            }
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/*"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            ngx.sleep(0.1)

            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/uri"
            local res, err = keycloak.login_keycloak(
                uri, "teacher@gmail.com", "123456")
            if err then
                ngx.status = 500
                ngx.say(err)
                return
            end

            local cookie = keycloak.concatenate_cookies(res.headers["Set-Cookie"])
            local httpc = http.new()

            res, err = httpc:request_uri(uri, {
                method = "GET",
                headers = { Cookie = cookie },
            })
            if not res or res.status ~= 200 then
                ngx.status = 500
                ngx.say("authenticated request failed: ",
                        res and res.status or err)
                return
            end

            -- past 75% of rolling_timeout, where opening the session with
            -- start() would save it under a new session id
            ngx.sleep(16)

            -- this request refreshes the session, so it hands out a cookie
            -- with a new session id
            res, err = httpc:request_uri(uri, {
                method = "GET",
                headers = { Cookie = cookie },
            })
            if not res or res.status ~= 200 then
                ngx.status = 500
                ngx.say("refreshing request failed: ", res and res.status or err)
                return
            end
            local refreshed_cookie = keycloak.concatenate_cookies(res.headers["Set-Cookie"])

            local logout_uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/logout"
            res, err = httpc:request_uri(logout_uri, {
                method = "GET",
                headers = { Cookie = cookie },
            })
            if not res or res.status ~= 302 then
                ngx.status = 500
                ngx.say("logout failed: ", res and res.status or err)
                return
            end

            res, err = httpc:request_uri(uri, {
                method = "GET",
                headers = { Cookie = cookie },
            })
            if not res then
                ngx.status = 500
                ngx.say(err)
                return
            end

            local replayed = res.status

            -- the cookie that the presented one was exchanged for
            res, err = httpc:request_uri(uri, {
                method = "GET",
                headers = { Cookie = refreshed_cookie },
            })
            if not res then
                ngx.status = 500
                ngx.say(err)
                return
            end

            local refreshed = res.status

            ngx.say("replayed=", replayed, " refreshed=", refreshed)
        }
    }
--- response_body
replayed=302 refreshed=302



=== TEST 5: a fail-open store error is not replayed to a fail-closed configuration
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local keycloak = require("lib.keycloak")
            local test_admin = require("lib.test_admin").test

            -- nothing listens on port 1, so every revocation lookup fails
            local function put_route(fail_mode)
                return test_admin("/apisix/admin/routes/1",
                    ngx.HTTP_PUT,
                    [[{
                        "plugins": {
                            "openid-connect": {
                                "discovery": "http://127.0.0.1:8080/realms/University/.well-known/openid-configuration",
                                "realm": "University",
                                "client_id": "course_management",
                                "client_secret": "d1ec69e9-55d2-4109-a3ea-befa071579d5",
                                "redirect_uri": "http://127.0.0.1:]] .. ngx.var.server_port
                                    .. [[/authenticated",
                                "ssl_verify": false,
                                "session": {
                                    "secret": "jwcE5v3pM9VhqLxmxFOH9uZaLo8u7KQK",
                                    "storage": "cookie",
                                    "revocation": "redis",
                                    "revocation_fail_mode": "]] .. fail_mode .. [[",
                                    "redis": {
                                        "host": "127.0.0.1",
                                        "port": 1
                                    }
                                }
                            }
                        },
                        "upstream": {
                            "nodes": {
                                "127.0.0.1:1980": 1
                            },
                            "type": "roundrobin"
                        },
                        "uri": "/*"
                    }]]
                )
            end

            local code, body = put_route("open")
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.1)

            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/uri"
            local res, err = keycloak.login_keycloak(
                uri, "teacher@gmail.com", "123456")
            if err then
                ngx.status = 500
                ngx.say(err)
                return
            end

            local cookie = keycloak.concatenate_cookies(res.headers["Set-Cookie"])
            local httpc = http.new()

            -- replay a few times: the worker that answers has the open-mode error cached
            local function replay()
                local seen = {}
                for _ = 1, 10 do
                    local res, err = httpc:request_uri(uri, {
                        method = "GET",
                        headers = { Cookie = cookie },
                    })
                    if not res then
                        return "error: " .. tostring(err)
                    end
                    seen[res.status] = true
                end
                local statuses = {}
                for status in pairs(seen) do
                    statuses[#statuses + 1] = status
                end
                table.sort(statuses)
                return table.concat(statuses, ",")
            end

            ngx.say("open=", replay())

            -- same cookie name and secret, now rejecting on store errors
            code, body = put_route("closed")
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end
            ngx.sleep(0.1)

            ngx.say("closed=", replay())
        }
    }
--- response_body
open=200
closed=503
--- error_log
OIDC session revocation store unavailable



=== TEST 6: a logout that fails on a Redis write can be retried with the same cookie
--- timeout: 60
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local redis = require("resty.redis")
            local keycloak = require("lib.keycloak")
            local test_admin = require("lib.test_admin").test

            local prefix = "oidc:revocation:retry:"
            local code, body = test_admin("/apisix/admin/routes/1",
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "openid-connect": {
                            "discovery": "http://127.0.0.1:8080/realms/University/.well-known/openid-configuration",
                            "realm": "University",
                            "client_id": "course_management",
                            "client_secret": "d1ec69e9-55d2-4109-a3ea-befa071579d5",
                            "redirect_uri": "http://127.0.0.1:]] .. ngx.var.server_port
                                .. [[/authenticated",
                            "ssl_verify": false,
                            "session": {
                                "secret": "jwcE5v3pM9VhqLxmxFOH9uZaLo8u7KQK",
                                "storage": "cookie",
                                "rolling_timeout": 20,
                                "revocation": "redis",
                                "revocation_fail_mode": "closed",
                                "revocation_cache_ttl": 0,
                                "revocation_error_cache_ttl": 0,
                                "redis": {
                                    "host": "127.0.0.1",
                                    "port": 6379,
                                    "prefix": "]] .. prefix .. [["
                                }
                            }
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/*"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            ngx.sleep(0.1)

            local red = redis:new()
            red:set_timeout(1000)
            assert(red:connect("127.0.0.1", 6379))
            -- the keys also hold the records of the exchanges, which are
            -- "<time>:<key of the new session>", not the mark "1"
            local function marks()
                local count = 0
                for _, key in ipairs(assert(red:keys(prefix .. "*"))) do
                    if assert(red:get(key)) == "1" then
                        count = count + 1
                    end
                end
                return count
            end
            -- a Redis that is over its memory limit and does not evict still
            -- answers reads but rejects writes
            local maxmemory = assert(red:config("get", "maxmemory"))[2]
            local policy = assert(red:config("get", "maxmemory-policy"))[2]
            local function allow_writes(allowed)
                if allowed then
                    assert(red:config("set", "maxmemory", maxmemory))
                    assert(red:config("set", "maxmemory-policy", policy))
                else
                    assert(red:config("set", "maxmemory-policy", "noeviction"))
                    assert(red:config("set", "maxmemory", 1))
                end
            end

            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/uri"
            local res, err = keycloak.login_keycloak(
                uri, "teacher@gmail.com", "123456")
            if err then
                ngx.status = 500
                ngx.say(err)
                return
            end

            local cookie = keycloak.concatenate_cookies(res.headers["Set-Cookie"])
            local httpc = http.new()

            -- past 75% of rolling_timeout, where a request refreshes the
            -- session and hands out a cookie with a new session id
            ngx.sleep(16)
            res, err = httpc:request_uri(uri, {
                method = "GET",
                headers = { Cookie = cookie },
            })
            if not res or res.status ~= 200 then
                ngx.status = 500
                ngx.say("refreshing request failed: ", res and res.status or err)
                return
            end
            local refreshed_cookie = keycloak.concatenate_cookies(res.headers["Set-Cookie"])

            -- two distinct cookies of one login, both valid
            for _, login_cookie in ipairs({ cookie, refreshed_cookie }) do
                res, err = httpc:request_uri(uri, {
                    method = "GET",
                    headers = { Cookie = login_cookie },
                })
                if not res or res.status ~= 200 then
                    allow_writes(true)
                    ngx.status = 500
                    ngx.say("cookie rejected before logout: ", res and res.status or err)
                    return
                end
            end
            assert(cookie ~= refreshed_cookie)

            local logout_uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/logout"

            -- the first logout cannot write its marks
            allow_writes(false)
            res, err = httpc:request_uri(logout_uri, {
                method = "GET",
                headers = { Cookie = cookie },
            })
            allow_writes(true)
            if not res then
                ngx.status = 500
                ngx.say(err)
                return
            end
            local first_status = res.status
            local cookie_cleared = res.headers["Set-Cookie"] ~= nil
            local marks_after_failure = marks()

            -- the browser kept its cookie, so it sends the logout again
            res, err = httpc:request_uri(logout_uri, {
                method = "GET",
                headers = { Cookie = cookie },
            })
            if not res then
                ngx.status = 500
                ngx.say(err)
                return
            end
            local retry_status = res.status

            -- both cookies would still be valid if the retry had not revoked them
            local statuses = {}
            for _, login_cookie in ipairs({ cookie, refreshed_cookie }) do
                res, err = httpc:request_uri(uri, {
                    method = "GET",
                    headers = { Cookie = login_cookie },
                })
                if not res then
                    ngx.status = 500
                    ngx.say(err)
                    return
                end
                statuses[#statuses + 1] = res.status
            end

            ngx.say("first=", first_status, " cleared=", tostring(cookie_cleared),
                    " marks_after_failure=", marks_after_failure,
                    " retry=", retry_status,
                    " marks_after_retry_ok=", tostring(marks() >= 1),
                    " cookie=", statuses[1], " refreshed=", statuses[2])
        }
    }
--- response_body
first=503 cleared=false marks_after_failure=0 retry=302 marks_after_retry_ok=true cookie=302 refreshed=302
--- error_log
failed to destroy session



=== TEST 7: a logout that failed part of the way through the chain of exchanges can be retried
--- timeout: 60
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local redis = require("resty.redis")
            local keycloak = require("lib.keycloak")
            local test_admin = require("lib.test_admin").test

            -- resty.redis does not know the ACL commands, add them
            redis.add_commands("acl")
            local red = redis:new()
            red:set_timeout(1000)
            assert(red:connect("127.0.0.1", 6379))
            local function acl(...)
                return assert(red:acl(...))
            end

            -- keys are "<prefix>:<cookie name>:<session id key>"
            local prefix = "oidc:revocation:partial:"
            local key_prefix = prefix .. ":session:"
            -- the records of an earlier run may not have expired yet
            for _, key in ipairs(assert(red:keys(key_prefix .. "*"))) do
                assert(red:del(key))
            end
            acl("DELUSER", "partial")
            -- run the scenario in a function, so the user is deleted even when an
            -- assertion fails
            local ok, err = pcall(function()
                local function fail(...)
                    ngx.status = 500
                    ngx.say(...)
                end

                local function put_route(user)
                    return test_admin("/apisix/admin/routes/1",
                        ngx.HTTP_PUT,
                        [[{
                            "plugins": {
                                "openid-connect": {
                                    "discovery": "http://127.0.0.1:8080/realms/University/.well-known/openid-configuration",
                                    "realm": "University",
                                    "client_id": "course_management",
                                    "client_secret": "d1ec69e9-55d2-4109-a3ea-befa071579d5",
                                    "redirect_uri": "http://127.0.0.1:]] .. ngx.var.server_port
                                        .. [[/authenticated",
                                    "ssl_verify": false,
                                    "session": {
                                        "secret": "jwcE5v3pM9VhqLxmxFOH9uZaLo8u7KQK",
                                        "storage": "cookie",
                                        "rolling_timeout": 20,
                                        "stale_ttl": 60,
                                        "revocation": "redis",
                                        "revocation_fail_mode": "closed",
                                        "revocation_cache_ttl": 0,
                                        "revocation_error_cache_ttl": 0,
                                        "redis": {
                                            "host": "127.0.0.1",
                                            "port": 6379,]] .. user .. [[
                                            "prefix": "]] .. prefix .. [["
                                        }
                                    }
                                }
                            },
                            "upstream": {
                                "nodes": {
                                    "127.0.0.1:1980": 1
                                },
                                "type": "roundrobin"
                            },
                            "uri": "/*"
                        }]]
                    )
                end

                -- the route connects as this user, who may write at first; its
                -- connections are reused, so it has to be the same user throughout
                assert(acl("SETUSER", "partial", "on", ">partialpw", "+@all", "~*") == "OK")
                local code, body = put_route([[
                                            "username": "partial",
                                            "password": "partialpw",]])
                if code >= 300 then
                    return fail(body)
                end
                ngx.sleep(0.1)

                local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/uri"
                local res, login_err = keycloak.login_keycloak(
                    uri, "teacher@gmail.com", "123456")
                if login_err then
                    return fail(login_err)
                end

                local cookie = keycloak.concatenate_cookies(res.headers["Set-Cookie"])
                local httpc = http.new()

                -- past 75% of rolling_timeout, where a request refreshes the
                -- session and exchanges it for a new one
                ngx.sleep(16)
                res, login_err = httpc:request_uri(uri, {
                    method = "GET",
                    headers = { Cookie = cookie },
                })
                if not res or res.status ~= 200 then
                    return fail("refreshing request failed: ", res and res.status or login_err)
                end
                local refreshed_cookie = keycloak.concatenate_cookies(res.headers["Set-Cookie"])
                assert(cookie ~= refreshed_cookie)

                -- the login exchanged the session of the authorization request for the
                -- cookie of the login, and the refresh exchanged that one for the second
                -- cookie. The record of the first cookie is the one the other points to,
                -- and it holds the key of the second.
                local keys = assert(red:keys(key_prefix .. "*"))
                if #keys ~= 2 then
                    return fail("expected two exchange records, found ", #keys)
                end
                local records = {}
                local pointed_to = {}
                for _, key in ipairs(keys) do
                    records[key] = assert(red:get(key))
                    pointed_to[key_prefix .. records[key]:match("^%d+:(.+)$")] = true
                end
                local first_key
                for _, key in ipairs(keys) do
                    if pointed_to[key] then
                        first_key = key
                    end
                end
                local record = records[first_key]
                local second_key = key_prefix .. record:match("^%d+:(.+)$")

                for _, login_cookie in ipairs({ cookie, refreshed_cookie }) do
                    res, login_err = httpc:request_uri(uri, {
                        method = "GET",
                        headers = { Cookie = login_cookie },
                    })
                    if not res or res.status ~= 200 then
                        return fail("cookie rejected before logout: ", res and res.status or login_err)
                    end
                end

                -- from now on the user reads everything, but may only write the key of
                -- the second cookie: the logout revokes the end of the chain, and is
                -- refused the record of the first cookie
                assert(acl("SETUSER", "partial", "resetkeys", "%R~*",
                           "%W~" .. second_key) == "OK")

                local logout_uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/logout"
                res, login_err = httpc:request_uri(logout_uri, {
                    method = "GET",
                    headers = { Cookie = cookie },
                })
                if not res then
                    return fail(login_err)
                end
                local first_status = res.status
                local cookie_cleared = res.headers["Set-Cookie"] ~= nil
                local end_of_chain_revoked = assert(red:get(second_key)) == "1"
                local first_still_points_on = assert(red:get(first_key)) == record

                -- writes are allowed again; the browser sends the logout once more
                assert(acl("SETUSER", "partial", "%W~*") == "OK")
                res, login_err = httpc:request_uri(logout_uri, {
                    method = "GET",
                    headers = { Cookie = cookie },
                })
                if not res then
                    return fail(login_err)
                end
                local retry_status = res.status

                -- both cookies would still be valid if the retry had not revoked them
                local statuses = {}
                for _, login_cookie in ipairs({ cookie, refreshed_cookie }) do
                    res, login_err = httpc:request_uri(uri, {
                        method = "GET",
                        headers = { Cookie = login_cookie },
                    })
                    if not res then
                        return fail(login_err)
                    end
                    statuses[#statuses + 1] = res.status
                end

                ngx.say("first=", first_status, " cleared=", tostring(cookie_cleared),
                        " end_of_chain_revoked=", tostring(end_of_chain_revoked),
                        " first_still_points_on=", tostring(first_still_points_on),
                        " retry=", retry_status,
                        " cookie=", statuses[1], " refreshed=", statuses[2])
            end)
            acl("DELUSER", "partial")
            if not ok then
                ngx.status = 500
                ngx.say(err)
            end
        }
    }
--- response_body
first=503 cleared=false end_of_chain_revoked=true first_still_points_on=true retry=302 cookie=302 refreshed=302
--- error_log
failed to destroy session



=== TEST 8: a session cookie that is used again after stale_ttl revokes the cookie it was exchanged for
--- timeout: 60
--- config
    location /t {
        content_by_lua_block {
            local http = require("resty.http")
            local keycloak = require("lib.keycloak")
            local test_admin = require("lib.test_admin").test

            local code, body = test_admin("/apisix/admin/routes/1",
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "openid-connect": {
                            "discovery": "http://127.0.0.1:8080/realms/University/.well-known/openid-configuration",
                            "realm": "University",
                            "client_id": "course_management",
                            "client_secret": "d1ec69e9-55d2-4109-a3ea-befa071579d5",
                            "redirect_uri": "http://127.0.0.1:]] .. ngx.var.server_port
                                .. [[/authenticated",
                            "ssl_verify": false,
                            "session": {
                                "secret": "jwcE5v3pM9VhqLxmxFOH9uZaLo8u7KQK",
                                "storage": "cookie",
                                "rolling_timeout": 30,
                                "stale_ttl": 2,
                                "revocation": "redis",
                                "revocation_fail_mode": "closed",
                                "revocation_cache_ttl": 0,
                                "revocation_error_cache_ttl": 0,
                                "reuse_detection": true,
                                "redis": {
                                    "host": "127.0.0.1",
                                    "port": 6379,
                                    "prefix": "oidc:revocation:reuse:"
                                }
                            }
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/*"
                }]]
            )
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            ngx.sleep(0.1)

            local uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/uri"
            local res, err = keycloak.login_keycloak(
                uri, "teacher@gmail.com", "123456")
            if err then
                ngx.status = 500
                ngx.say(err)
                return
            end

            local cookie = keycloak.concatenate_cookies(res.headers["Set-Cookie"])
            local httpc = http.new()

            local function status(request_cookie)
                local resp, request_err = httpc:request_uri(uri, {
                    method = "GET",
                    headers = { Cookie = request_cookie },
                })
                return resp and resp.status or request_err, resp
            end

            -- past 75% of rolling_timeout, where a request refreshes the session
            -- and exchanges it for a new one: this is the thief, who saves first
            -- (the user's cookie stays valid until rolling_timeout, which is later
            -- than the end of stale_ttl)
            ngx.sleep(23)
            local thief_status, resp = status(cookie)
            if thief_status ~= 200 then
                ngx.status = 500
                ngx.say("refreshing request failed: ", thief_status)
                return
            end
            local thief_cookie = keycloak.concatenate_cookies(resp.headers["Set-Cookie"])
            assert(cookie ~= thief_cookie)

            -- within stale_ttl the user's cookie can still be read, and nothing is revoked
            local user_within = status(cookie)
            local thief_within = status(thief_cookie)

            -- after stale_ttl the user's cookie is a copy, and revokes the thief's
            ngx.sleep(3)
            local user_after = status(cookie)
            local thief_after = status(thief_cookie)

            ngx.say("user_within=", user_within, " thief_within=", thief_within,
                    " user_after=", user_after, " thief_after=", thief_after)
        }
    }
--- response_body
user_within=200 thief_within=200 user_after=302 thief_after=302
--- error_log
an exchanged session was used again
