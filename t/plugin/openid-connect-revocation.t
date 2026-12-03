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
            local oidc = require("lib.oidc_revocation")

            local ok, err = oidc.put_route(oidc.session("oidc:revocation:"))
            if not ok then
                return oidc.fail(err)
            end

            local cookie, httpc, login_err = oidc.login()
            if login_err then
                return oidc.fail(login_err)
            end

            local authenticated = oidc.status(httpc, "/uri", cookie)
            local logout = oidc.status(httpc, "/logout", cookie)
            local replayed = oidc.status(httpc, "/uri", cookie)

            ngx.say("authenticated=", authenticated, " logout=", logout, " replayed=", replayed)
        }
    }
--- response_body
authenticated=200 logout=302 replayed=302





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
                        assert(opts.hash_storage_key == true)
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
                    name = "revocation exchanges a session once, and forwards revoke_reuse",
                    session = {
                        secret = secret,
                        revocation = "redis",
                        redis = { host = "127.0.0.1" },
                        stale_ttl = 5,
                        revoke_reuse = true,
                    },
                    check = function(opts)
                        assert(opts.exchange_once == true)
                        assert(opts.stale_ttl == 5)
                        assert(opts.revoke_reuse == true)
                    end,
                },
                {
                    name = "forwards the touch threshold, the cache size and the hashing of session ids",
                    session = {
                        secret = secret,
                        revocation = "redis",
                        redis = { host = "127.0.0.1" },
                        touch_threshold = 30,
                        hash_storage_key = true,
                        revocation_cache_size = 4096,
                    },
                    check = function(opts)
                        assert(opts.revocation_cache_size == 4096)
                        assert(opts.touch_threshold == 30)
                        assert(opts.hash_storage_key == true)
                    end,
                },
                {
                    name = "forwards the cookie attributes and the storage cache",
                    session = {
                        secret = secret,
                        storage = "redis",
                        redis = { host = "127.0.0.1" },
                        cookie_prefix = "__Host-",
                        cookie_partitioned = true,
                        storage_cache_ttl = 5,
                        storage_cache_size = 256,
                    },
                    check = function(opts)
                        assert(opts.cookie_prefix == "__Host-")
                        assert(opts.cookie_partitioned == true)
                        assert(opts.storage_cache_ttl == 5)
                        assert(opts.storage_cache_size == 256)
                    end,
                },
                {
                    name = "session ids can be stored as they are",
                    session = {
                        secret = secret,
                        revocation = "redis",
                        redis = { host = "127.0.0.1" },
                        hash_storage_key = false,
                    },
                    check = function(opts)
                        assert(opts.hash_storage_key == false)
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
                        assert(opts.revoke_reuse == nil)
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
                        revoke_reuse = true,
                    },
                    error_field = "allOf",
                },
                {
                    name = "exchange once cannot be turned off",
                    session = {
                        secret = secret,
                        revocation = "redis",
                        redis = { host = "127.0.0.1" },
                        exchange_once = false,
                    },
                    error_field = "exchange_once",
                },
                {
                    name = "invalid touch threshold",
                    session = {
                        secret = secret,
                        revocation = "redis",
                        redis = { host = "127.0.0.1" },
                        touch_threshold = -1,
                    },
                    error_field = "touch_threshold",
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
                {
                    name = "invalid cookie prefix",
                    session = { secret = secret, cookie_prefix = "__Other-" },
                    error_field = "cookie_prefix",
                },
                {
                    name = "invalid storage cache size",
                    session = { secret = secret, storage_cache_size = 0 },
                    error_field = "storage_cache_size",
                },
                {
                    name = "invalid revocation cache size",
                    session = {
                        secret = secret,
                        revocation = "redis",
                        redis = { host = "127.0.0.1" },
                        revocation_cache_size = 0,
                    },
                    error_field = "revocation_cache_size",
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
            local oidc = require("lib.oidc_revocation")

            local ok, err = oidc.put_route(oidc.session("oidc:revocation:rolling:", {
                rolling_timeout = 20,
                revocation_fail_mode = "closed",
            }))
            if not ok then
                return oidc.fail(err)
            end

            local cookie, httpc, login_err = oidc.login()
            if login_err then
                return oidc.fail(login_err)
            end

            if oidc.status(httpc, "/uri", cookie) ~= 200 then
                return oidc.fail("authenticated request failed")
            end

            -- past 75% of rolling_timeout, where opening the session with start() would
            -- save it under a new session id: this request refreshes the session, so it
            -- hands out a cookie with a new session id
            ngx.sleep(16)
            local res, get_err = oidc.get(httpc, "/uri", cookie)
            if not res or res.status ~= 200 then
                return oidc.fail("refreshing request failed: ", res and res.status or get_err)
            end
            local refreshed_cookie = oidc.cookie(res)

            -- logout opens the session without refreshing it, so it revokes the cookie that
            -- was presented, and the cookie that this was exchanged for
            local logout = oidc.status(httpc, "/logout", cookie)
            local replayed = oidc.status(httpc, "/uri", cookie)
            local refreshed = oidc.status(httpc, "/uri", refreshed_cookie)

            ngx.say("logout=", logout, " replayed=", replayed, " refreshed=", refreshed)
        }
    }
--- response_body
logout=302 replayed=302 refreshed=302



=== TEST 5: a fail-open store error is not replayed to a fail-closed configuration
--- config
    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")

            -- nothing listens on port 1, so every revocation lookup fails there
            local function put_route(fail_mode, port)
                local session = oidc.session("oidc:revocation:", {
                    revocation_fail_mode = fail_mode,
                    revocation_cache_ttl = 5,
                    revocation_error_cache_ttl = 5,
                })
                session.redis = { host = "127.0.0.1", port = port }
                return oidc.put_route(session)
            end

            -- a login saves the session in the store, so it needs a store that works
            local ok, err = put_route("open", 6379)
            if not ok then
                return oidc.fail(err)
            end

            local cookie, httpc, login_err = oidc.login()
            if login_err then
                return oidc.fail(login_err)
            end

            -- the store becomes unreachable
            ok, err = put_route("open", 1)
            if not ok then
                return oidc.fail(err)
            end

            -- replay a few times: the worker that answers has the open-mode error cached
            local function replay()
                local seen = {}
                for _ = 1, 10 do
                    seen[oidc.status(httpc, "/uri", cookie)] = true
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
            ok, err = put_route("closed", 1)
            if not ok then
                return oidc.fail(err)
            end

            ngx.say("closed=", replay())
        }
    }
--- response_body
open=200
closed=503
--- error_log
OIDC session revocation store unavailable



=== TEST 6: a logout that fails on a Redis write is reported, and a copy of the cookie can retry it
--- timeout: 60
--- config
    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")
            local redis = require("resty.redis")

            local prefix = "oidc:revocation:retry:"
            local ok, err = oidc.put_route(oidc.session(prefix, {
                rolling_timeout = 20,
                revocation_fail_mode = "closed",
            }))
            if not ok then
                return oidc.fail(err)
            end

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

            local cookie, httpc, login_err = oidc.login()
            if login_err then
                return oidc.fail(login_err)
            end

            -- past 75% of rolling_timeout, where a request refreshes the session and
            -- hands out a cookie with a new session id
            ngx.sleep(16)
            local res, get_err = oidc.get(httpc, "/uri", cookie)
            if not res or res.status ~= 200 then
                return oidc.fail("refreshing request failed: ", res and res.status or get_err)
            end
            local refreshed_cookie = oidc.cookie(res)
            assert(cookie ~= refreshed_cookie)

            -- two distinct cookies of one login, both valid
            for _, login_cookie in ipairs({ cookie, refreshed_cookie }) do
                if oidc.status(httpc, "/uri", login_cookie) ~= 200 then
                    return oidc.fail("cookie rejected before logout")
                end
            end

            -- the first logout cannot write its marks
            allow_writes(false)
            res, get_err = oidc.get(httpc, "/logout", cookie)
            allow_writes(true)
            if not res then
                return oidc.fail(get_err)
            end
            local first_status = res.status
            local cookie_cleared = res.headers["Set-Cookie"] ~= nil
            local marks_after_failure = marks()

            -- the failed logout cleared the cookie, but this browser still has a copy
            local retry_status = oidc.status(httpc, "/logout", cookie)

            -- both cookies would still be valid if the retry had not revoked them
            ngx.say("first=", first_status, " cleared=", tostring(cookie_cleared),
                    " marks_after_failure=", marks_after_failure,
                    " retry=", retry_status,
                    " marks_after_retry_ok=", tostring(marks() >= 1),
                    " cookie=", oidc.status(httpc, "/uri", cookie),
                    " refreshed=", oidc.status(httpc, "/uri", refreshed_cookie))
        }
    }
--- response_body
first=503 cleared=true marks_after_failure=0 retry=302 marks_after_retry_ok=true cookie=302 refreshed=302
--- error_log
failed to destroy session



=== TEST 7: a logout that failed part of the way through the chain of exchanges is reported, and a copy of the cookie can retry it
--- config
    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")
            local redis = require("resty.redis")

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
                -- the route connects as this user, who may write at first; its
                -- connections are reused, so it has to be the same user throughout
                assert(acl("SETUSER", "partial", "on", ">partialpw", "+@all", "~*") == "OK")
                local session = oidc.session(prefix, {
                    stale_ttl = 60,
                    revocation_fail_mode = "closed",
                })
                session.redis.username = "partial"
                session.redis.password = "partialpw"

                -- every request renews the tokens and saves the session, so every
                -- request exchanges the cookie for a new one
                local put_ok, put_err = oidc.put_route(session, {
                    access_token_expires_leeway = 3600,
                    renew_access_token_on_expiry = true,
                })
                if not put_ok then
                    return oidc.fail(put_err)
                end

                local cookie, httpc, login_err = oidc.login()
                if login_err then
                    return oidc.fail(login_err)
                end

                local cookies = { cookie }
                for i = 2, 3 do
                    local res, get_err = oidc.get(httpc, "/uri", cookies[i - 1])
                    if not res or res.status ~= 200 then
                        return oidc.fail("request ", i - 1, " failed: ", res and res.status or get_err)
                    end
                    cookies[i] = oidc.cookie(res)
                    assert(cookies[i] ~= cookies[i - 1])
                end

                -- the login exchanged the session of the authorization request for the
                -- first cookie, and each request exchanged a cookie for the next one,
                -- so there are three records: the key of each session holds the key of
                -- the one saved from it. The first cookie is the second key of the chain.
                local keys = assert(red:keys(key_prefix .. "*"))
                if #keys ~= 3 then
                    return oidc.fail("expected three exchange records, found ", #keys)
                end
                local records = {}
                local pointed_to = {}
                for _, key in ipairs(keys) do
                    records[key] = assert(red:get(key))
                    pointed_to[key_prefix .. records[key]:match("^%d+:(.+)$")] = true
                end
                local chain = {}
                for _, key in ipairs(keys) do
                    if not pointed_to[key] then
                        chain[1] = key
                    end
                end
                for i = 2, 4 do
                    chain[i] = key_prefix .. records[chain[i - 1]]:match("^%d+:(.+)$")
                end
                local first_key, second_key, leaf_key = chain[2], chain[3], chain[4]
                local first_record = records[first_key]

                -- from now on the user reads everything, but may only write the keys of
                -- the first two sessions: the logout revokes the second one, and is
                -- refused the end of the chain
                assert(acl("SETUSER", "partial", "resetkeys", "%R~*",
                           "%W~" .. first_key, "%W~" .. second_key) == "OK")

                local res, get_err = oidc.get(httpc, "/logout", cookies[1])
                if not res then
                    return oidc.fail(get_err)
                end
                local first_status = res.status
                local cookie_cleared = res.headers["Set-Cookie"] ~= nil
                local second_revoked = (assert(red:get(second_key))):find("^1:") ~= nil
                local first_still_points_on = assert(red:get(first_key)) == first_record
                local leaf_untouched = assert(red:exists(leaf_key)) == 0

                -- writes are allowed again; the browser sends the logout once more
                assert(acl("SETUSER", "partial", "%W~*") == "OK")
                local retry_status = oidc.status(httpc, "/logout", cookies[1])

                -- every cookie would still be valid if the retry had not revoked the chain
                ngx.say("first=", first_status, " cleared=", tostring(cookie_cleared),
                        " second_revoked=", tostring(second_revoked),
                        " first_still_points_on=", tostring(first_still_points_on),
                        " leaf_untouched=", tostring(leaf_untouched),
                        " retry=", retry_status,
                        " cookies=", oidc.status(httpc, "/uri", cookies[1]), ",",
                        oidc.status(httpc, "/uri", cookies[2]), ",",
                        oidc.status(httpc, "/uri", cookies[3]))
            end)
            acl("DELUSER", "partial")
            if not ok then
                oidc.fail(err)
            end
        }
    }
--- response_body
first=503 cleared=true second_revoked=true first_still_points_on=true leaf_untouched=true retry=302 cookies=302,302,302
--- error_log
failed to destroy session



=== TEST 8: a session cookie that is used again after stale_ttl revokes the cookie it was exchanged for
--- timeout: 60
--- config
    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")

            local ok, err = oidc.put_route(oidc.session("oidc:revocation:reuse:", {
                rolling_timeout = 30,
                stale_ttl = 2,
                revocation_fail_mode = "closed",
                revoke_reuse = true,
            }))
            if not ok then
                return oidc.fail(err)
            end

            local cookie, httpc, login_err = oidc.login()
            if login_err then
                return oidc.fail(login_err)
            end

            -- past 75% of rolling_timeout, where a request refreshes the session and
            -- exchanges it for a new one: this is the thief, who saves first. The cookie
            -- of the user stays valid until rolling_timeout, which is later than the end
            -- of stale_ttl
            ngx.sleep(23)
            local res, get_err = oidc.get(httpc, "/uri", cookie)
            if not res or res.status ~= 200 then
                return oidc.fail("refreshing request failed: ", res and res.status or get_err)
            end
            local thief_cookie = oidc.cookie(res)
            assert(cookie ~= thief_cookie)

            -- within stale_ttl the cookie of the user can still be read, and nothing is revoked
            local user_within = oidc.status(httpc, "/uri", cookie)
            local thief_within = oidc.status(httpc, "/uri", thief_cookie)

            -- after stale_ttl the cookie of the user is a copy, and revokes the thief's
            ngx.sleep(3)
            local user_after = oidc.status(httpc, "/uri", cookie)
            local thief_after = oidc.status(httpc, "/uri", thief_cookie)

            ngx.say("user_within=", user_within, " thief_within=", thief_within,
                    " user_after=", user_after, " thief_after=", thief_after)
        }
    }
--- response_body
user_within=200 thief_within=200 user_after=302 thief_after=302
--- error_log
an exchanged session was used again



=== TEST 9: the session ids are hashed in Redis by default
--- timeout: 60
--- config
    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")

            local redis = require("resty.redis")
            local digest = require("resty.openssl.digest")

            local prefix = "oidc:revocation:hashed:"
            local key_prefix = prefix .. ":session:"
            local ok, err = oidc.put_route(oidc.session(prefix, {
                rolling_timeout = 20,
                revocation_fail_mode = "closed",
            }))
            if not ok then
                return oidc.fail(err)
            end

            local red = redis:new()
            red:set_timeout(1000)
            assert(red:connect("127.0.0.1", 6379))
            for _, key in ipairs(assert(red:keys(key_prefix .. "*"))) do
                assert(red:del(key))
            end

            local cookie, httpc, login_err = oidc.login()
            if login_err then
                return oidc.fail(login_err)
            end

            -- the session id is in the cookie, after the 3 bytes of its header
            local function base64url(value)
                return (ngx.encode_base64(value):gsub("%+", "-"):gsub("/", "_"):gsub("=", ""))
            end
            local header = cookie:match("=([^;]+)"):sub(1, 48):gsub("%-", "+"):gsub("_", "/")
            local sid = ngx.decode_base64(header):sub(4, 35)
            local plain_key = key_prefix .. base64url(sid)
            local hashed_key = key_prefix .. base64url(assert(digest.new("sha256"):final(sid)))

            -- past 75% of rolling_timeout, where a request refreshes the session, which
            -- writes a record under the key of the session id of the cookie
            ngx.sleep(16)
            local refreshed = oidc.status(httpc, "/uri", cookie)

            local logout = oidc.status(httpc, "/logout", cookie)
            local replayed = oidc.status(httpc, "/uri", cookie)

            ngx.say("refreshed=", refreshed, " logout=", logout, " replayed=", replayed,
                    " plain=", (assert(red:exists(plain_key))),
                    " hashed=", (assert(red:exists(hashed_key))))
        }
    }
--- response_body
refreshed=200 logout=302 replayed=302 plain=0 hashed=1



=== TEST 10: a refresh that cannot write to the revocation store is rejected in closed fail mode
--- timeout: 60
--- config
    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")

            local redis = require("resty.redis")

            local ok, err = oidc.put_route(oidc.session("oidc:revocation:refresh:", {
                rolling_timeout = 20,
                revocation_fail_mode = "closed",
            }))
            if not ok then
                return oidc.fail(err)
            end

            local red = redis:new()
            red:set_timeout(1000)
            assert(red:connect("127.0.0.1", 6379))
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

            local cookie, httpc, login_err = oidc.login()
            if login_err then
                return oidc.fail(login_err)
            end

            -- past 75% of rolling_timeout, where a request refreshes the session, which
            -- needs to write the record of the exchange
            ngx.sleep(16)
            allow_writes(false)
            local res, get_err = oidc.get(httpc, "/uri", cookie)
            allow_writes(true)
            if not res then
                return oidc.fail(get_err)
            end
            local failed = res.status
            local cookie_replaced = res.headers["Set-Cookie"] ~= nil

            -- the browser kept its cookie, and the store works again
            ngx.say("failed=", failed, " cookie_replaced=", tostring(cookie_replaced),
                    " retried=", oidc.status(httpc, "/uri", cookie))
        }
    }
--- response_body
failed=503 cookie_replaced=false retried=200
--- error_log
OIDC session revocation store unavailable



=== TEST 11: a logout that fails on a Redis write is reported in open fail mode too
--- timeout: 60
--- config
    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")
            local redis = require("resty.redis")

            local prefix = "oidc:revocation:open:"
            local ok, err = oidc.put_route(oidc.session(prefix, {
                rolling_timeout = 20,
                revocation_fail_mode = "open",
            }))
            if not ok then
                return oidc.fail(err)
            end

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

            local cookie, httpc, login_err = oidc.login()
            if login_err then
                return oidc.fail(login_err)
            end

            -- past 75% of rolling_timeout, where a request refreshes the session and
            -- hands out a cookie with a new session id
            ngx.sleep(16)
            local res, get_err = oidc.get(httpc, "/uri", cookie)
            if not res or res.status ~= 200 then
                return oidc.fail("refreshing request failed: ", res and res.status or get_err)
            end
            local refreshed_cookie = oidc.cookie(res)
            assert(cookie ~= refreshed_cookie)

            -- two distinct cookies of one login, both valid
            for _, login_cookie in ipairs({ cookie, refreshed_cookie }) do
                if oidc.status(httpc, "/uri", login_cookie) ~= 200 then
                    return oidc.fail("cookie rejected before logout")
                end
            end

            -- the first logout cannot write its marks
            allow_writes(false)
            res, get_err = oidc.get(httpc, "/logout", cookie)
            allow_writes(true)
            if not res then
                return oidc.fail(get_err)
            end
            local first_status = res.status
            local cookie_cleared = res.headers["Set-Cookie"] ~= nil
            local marks_after_failure = marks()

            -- the failed logout cleared the cookie, but this browser still has a copy
            local retry_status = oidc.status(httpc, "/logout", cookie)

            -- both cookies would still be valid if the retry had not revoked them
            ngx.say("first=", first_status, " cleared=", tostring(cookie_cleared),
                    " marks_after_failure=", marks_after_failure,
                    " retry=", retry_status,
                    " marks_after_retry_ok=", tostring(marks() >= 1),
                    " cookie=", oidc.status(httpc, "/uri", cookie),
                    " refreshed=", oidc.status(httpc, "/uri", refreshed_cookie))
        }
    }
--- response_body
first=503 cleared=true marks_after_failure=0 retry=302 marks_after_retry_ok=true cookie=302 refreshed=302
--- error_log
failed to destroy session



=== TEST 12: a login needs the revocation store to be writable, in both fail modes
--- config
    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")

            -- nothing listens on port 1, so the record of the session cannot be written
            for _, fail_mode in ipairs({ "open", "closed" }) do
                local session = oidc.session("oidc:revocation:login:", {
                    revocation_fail_mode = fail_mode,
                })
                session.redis = { host = "127.0.0.1", port = 1 }
                local ok, err = oidc.put_route(session)
                if not ok then
                    return oidc.fail(err)
                end

                -- the login helper returns an error, or raises one, when the callback
                -- does not end with a redirect
                local called, cookie, _, login_err = pcall(oidc.login)
                ngx.say(fail_mode, ": logged_in=", tostring(called and cookie ~= nil
                        and login_err == nil))
            end
        }
    }
--- response_body
open: logged_in=false
closed: logged_in=false
--- error_log
OIDC session revocation store unavailable
