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

    # as in a default installation, where the Plugin has this dictionary
    if (!defined $block->http_config) {
        $block->set_value("http_config", "lua_shared_dict refresh 1m;");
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

            local cookie, httpc, err = oidc.start(oidc.session("oidc:revocation:"))
            if err then
                return oidc.fail(err)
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
                        assert(opts.revocation_error_cache_ttl == 0)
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
                        revocation_cache_ttl = 5,
                        revocation_error_cache_ttl = 30,
                    },
                    check = function(opts)
                        assert(opts.revocation == "redis")
                        assert(opts.revocation_fail_mode == "open")
                        assert(opts.revocation_cache_ttl == 5)
                        assert(opts.revocation_error_cache_ttl == 0)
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
                    name = "exchange once without revocation",
                    session = {
                        secret = secret,
                        exchange_once = true,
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

            local cookie, httpc, err = oidc.start(oidc.session("oidc:revocation:rolling:", {
                rolling_timeout = 20,
                revocation_fail_mode = "closed",
            }))
            if err then
                return oidc.fail(err)
            end

            if oidc.status(httpc, "/uri", cookie) ~= 200 then
                return oidc.fail("authenticated request failed")
            end

            -- past 75% of rolling_timeout, a request that opens the session saves it under
            -- a new session id: this request refreshes the session
            local refreshed_cookie, refresh_err = oidc.refresh(httpc, cookie, 16)
            if refresh_err then
                return oidc.fail(refresh_err)
            end

            -- logout opens the session without refreshing it: it revokes the cookie that was
            -- presented, and the cookie that was saved from it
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

            -- repeated read failures must follow the current fail mode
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



=== TEST 6: a logout that fails on a Redis write is reported in both fail modes, and a copy of the cookie can retry it
--- timeout: 90
--- config
    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")

            for _, fail_mode in ipairs({ "closed", "open" }) do
                local prefix = "oidc:revocation:retry:" .. fail_mode .. ":"
                local cookie, httpc, err = oidc.start(oidc.session(prefix, {
                    rolling_timeout = 20,
                    revocation_fail_mode = fail_mode,
                }))
                if err then
                    return oidc.fail(err)
                end

                local red = oidc.redis()
                local allow_writes = oidc.writes(red)

                -- past 75% of rolling_timeout, where a request refreshes the session
                local refreshed_cookie, refresh_err = oidc.refresh(httpc, cookie, 16)
                if refresh_err then
                    return oidc.fail(refresh_err)
                end

                -- two distinct cookies of one login, both valid
                for _, login_cookie in ipairs({ cookie, refreshed_cookie }) do
                    if oidc.status(httpc, "/uri", login_cookie) ~= 200 then
                        return oidc.fail("cookie rejected before logout")
                    end
                end

                -- the first logout cannot write its marks
                allow_writes(false)
                local res, get_err = oidc.get(httpc, "/logout", cookie)
                allow_writes(true)
                if not res then
                    return oidc.fail(get_err)
                end
                local first_status = res.status
                local cookie_cleared = oidc.cleared(res)
                local marks_after_failure = oidc.marks(red, prefix)

                -- Retry with the original cookie retained by the test client.
                local retry_status = oidc.status(httpc, "/logout", cookie)

                -- both cookies would still be valid if the retry did not revoke them
                ngx.say(fail_mode, ": first=", first_status, " cleared=", tostring(cookie_cleared),
                        " marks_after_failure=", marks_after_failure,
                        " retry=", retry_status,
                        " marks_after_retry_ok=", tostring(oidc.marks(red, prefix) >= 1),
                        " cookie=", oidc.status(httpc, "/uri", cookie),
                        " refreshed=", oidc.status(httpc, "/uri", refreshed_cookie))
            end
        }
    }
--- response_body
closed: first=503 cleared=true marks_after_failure=0 retry=302 marks_after_retry_ok=true cookie=302 refreshed=302
open: first=503 cleared=true marks_after_failure=0 retry=302 marks_after_retry_ok=true cookie=302 refreshed=302
--- error_log
failed to destroy session



=== TEST 7: a logout that failed part of the way through the chain of exchanges is reported, and a copy of the cookie can retry it
--- config
    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")

            -- resty.redis does not know the ACL commands, add them
            require("resty.redis").add_commands("acl")
            local red = oidc.redis()
            local function acl(...)
                return assert(red:acl(...))
            end

            -- keys are "<prefix>:<cookie name>:<session id key>", and the cookie name is "session"
            local prefix = "oidc:revocation:partial:"
            local key_prefix = prefix .. ":session:"
            oidc.clear(red, key_prefix)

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
                local cookie, httpc, start_err = oidc.start(session, {
                    access_token_expires_leeway = 3600,
                    renew_access_token_on_expiry = true,
                })
                if start_err then
                    return oidc.fail(start_err)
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

                -- from now on the user can read every key, but write only those of the first
                -- two sessions: the logout revokes the second one, and cannot write the key
                -- at the end of the chain
                assert(acl("SETUSER", "partial", "resetkeys", "%R~*",
                           "%W~" .. first_key, "%W~" .. second_key) == "OK")

                local res, get_err = oidc.get(httpc, "/logout", cookies[1])
                if not res then
                    return oidc.fail(get_err)
                end
                local first_status = res.status
                local cookie_cleared = oidc.cleared(res)
                local second_revoked = (assert(red:get(second_key))):find("^1:") ~= nil
                local first_still_points_on = assert(red:get(first_key)) == first_record
                local leaf_untouched = assert(red:exists(leaf_key)) == 0

                -- Retry with the original cookie after Redis accepts writes again.
                assert(acl("SETUSER", "partial", "%W~*") == "OK")
                local retry_status = oidc.status(httpc, "/logout", cookies[1])

                -- every cookie would still be valid if the retry did not revoke the rest of
                -- the chain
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

            local cookie, httpc, err = oidc.start(oidc.session("oidc:revocation:reuse:", {
                rolling_timeout = 30,
                stale_ttl = 2,
                revocation_fail_mode = "closed",
                revoke_reuse = true,
            }))
            if err then
                return oidc.fail(err)
            end

            -- past 75% of rolling_timeout, where a request refreshes the session and
            -- exchanges it for a new one: this is the thief, who saves first. The cookie
            -- of the user stays valid until rolling_timeout, which is later than the end
            -- of stale_ttl
            local thief_cookie, refresh_err = oidc.refresh(httpc, cookie, 23)
            if refresh_err then
                return oidc.fail(refresh_err)
            end

            -- within stale_ttl the cookie of the user can still be read and nothing is revoked
            local user_within = oidc.status(httpc, "/uri", cookie)
            local thief_within = oidc.status(httpc, "/uri", thief_cookie)

            -- after stale_ttl the cookie of the user counts as a copy, and revokes the thief's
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
            local digest = require("resty.openssl.digest")

            local prefix = "oidc:revocation:hashed:"
            local key_prefix = prefix .. ":session:"
            local red = oidc.redis()
            oidc.clear(red, key_prefix)

            local cookie, httpc, err = oidc.start(oidc.session(prefix, {
                rolling_timeout = 20,
                revocation_fail_mode = "closed",
            }))
            if err then
                return oidc.fail(err)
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



=== TEST 10: a refresh that cannot write to the revocation store is rejected in closed fail mode and skipped in open fail mode
--- timeout: 90
--- config
    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")

            for _, fail_mode in ipairs({ "closed", "open" }) do
                local cookie, httpc, err = oidc.start(oidc.session("oidc:revocation:refresh:" .. fail_mode .. ":", {
                    rolling_timeout = 20,
                    revocation_fail_mode = fail_mode,
                }))
                if err then
                    return oidc.fail(err)
                end

                local allow_writes = oidc.writes(oidc.redis())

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

                -- the browser keeps its cookie, and the store works again
                ngx.say(fail_mode, ": status=", failed, " cookie_replaced=", tostring(cookie_replaced),
                        " retried=", oidc.status(httpc, "/uri", cookie))
            end
        }
    }
--- response_body
closed: status=503 cookie_replaced=false retried=200
open: status=200 cookie_replaced=false retried=200
--- error_log
OIDC session revocation store unavailable



=== TEST 11: a login needs the revocation store to be writable, in both fail modes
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
                -- does not end with a redirect; the error holds the status of the callback
                local called, cookie, _, login_err = pcall(oidc.login)
                local callback_status = type(login_err) == "string"
                                        and login_err:match("status (%d+)$")
                ngx.say(fail_mode, ": logged_in=", tostring(called and cookie ~= nil
                        and login_err == nil), " callback=", tostring(callback_status))
            end
        }
    }
--- response_body
open: logged_in=false callback=503
closed: logged_in=false callback=503
--- error_log
OIDC session revocation store unavailable



=== TEST 12: stateful sessions with Redis down, and with Redis that rejects writes
--- timeout: 90
--- config
    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")
            local function sess(port)
                return {
                    secret = "jwcE5v3pM9VhqLxmxFOH9uZaLo8u7KQK",
                    storage = "redis",
                    rolling_timeout = 20,
                    redis = { host = "127.0.0.1", port = port, prefix = "oidc:stateful:" },
                }
            end
            oidc.clear(oidc.redis(), "oidc:stateful:")
            local out = {}
            local function say(k, v) out[#out + 1] = k .. "=" .. tostring(v) end
            assert(oidc.put_route(sess(6379)))
            local cookie, httpc, err = oidc.login()
            if err then return oidc.fail("login failed: ", err) end
            say("valid", oidc.status(httpc, "/uri", cookie))

            assert(oidc.put_route(sess(1)))
            say("down_existing", oidc.status(httpc, "/uri", cookie))
            local res = httpc:request_uri(oidc.url("/uri"), { method = "GET" })
            say("down_nocookie", res and res.status or "err")
            assert(oidc.put_route(sess(6379)))

            local red = oidc.redis()
            local allow = oidc.writes(red)
            allow(false)
            local ok, c2 = pcall(oidc.login)
            allow(true)
            say("unwritable_login_ok", tostring(ok and c2 ~= nil))

            ngx.sleep(16)
            allow(false)
            res = oidc.get(httpc, "/uri", cookie)
            allow(true)
            say("unwritable_refresh", res and res.status or "err")

            allow(false)
            res = oidc.get(httpc, "/logout", cookie)
            allow(true)
            say("unwritable_logout", res and res.status or "err")
            say("logout_cookie_cleared", res and tostring(oidc.cleared(res)) or "err")
            say("copy_after_failed_logout", oidc.status(httpc, "/uri", cookie))

            -- a session that still exists, logout with Redis down
            local cookie4, httpc4, err4 = oidc.login()
            if err4 then return oidc.fail("login4 failed: ", err4) end
            assert(oidc.put_route(sess(1)))
            res = oidc.get(httpc4, "/logout", cookie4)
            say("down_logout", res and res.status or "err")
            say("down_logout_cookie_cleared", res and tostring(oidc.cleared(res)) or "err")
            assert(oidc.put_route(sess(6379)))
            say("copy_after_down_logout", oidc.status(httpc4, "/uri", cookie4))

            local cookie3, httpc3, err3 = oidc.login()
            if err3 then return oidc.fail("login3 failed: ", err3) end
            say("logout", oidc.status(httpc3, "/logout", cookie3))
            say("copy_after_logout", oidc.status(httpc3, "/uri", cookie3))
            ngx.say(table.concat(out, " "))
        }
    }
--- response_body
valid=200 down_existing=500 down_nocookie=500 unwritable_login_ok=false unwritable_refresh=200 unwritable_logout=302 logout_cookie_cleared=true copy_after_failed_logout=302 down_logout=302 down_logout_cookie_cleared=false copy_after_down_logout=200 logout=302 copy_after_logout=302
--- no_error_log
[crit]



=== TEST 13: a refresh that cannot go on is a retry, or a request of a session that is logged out
--- config
    location /t {
        content_by_lua_block {
            local status = require("apisix.plugins.openid-connect")._refresh_failure_status
            ngx.say(status("the session is logged out"), " ",
                    status("unable to coordinate the refresh: timeout"), " ",
                    status("cached access token expired; retry with the latest session cookie"), " ",
                    tostring((status("something else"))))
        }
    }
--- response_body
401 503 503 nil



=== TEST 14: concurrent requests of a session without revocation share one refresh of the tokens
--- timeout: 60
--- config
    # Forward the OIDC requests to Keycloak, counting only refresh grants.
    location /realms/University/ {
        access_log off;
        access_by_lua_block {
            if ngx.var.uri == "/realms/University/protocol/openid-connect/token" then
                ngx.req.read_body()
                if ngx.req.get_post_args().grant_type == "refresh_token" then
                    assert(ngx.shared.test:incr("refresh_grants", 1))
                end
            end
        }
        proxy_pass http://127.0.0.1:8080;
    }

    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")

            -- no revocation: a plain cookie session, which is what a route has by default. With
            -- the leeway every request finds the access token about to expire, so every request
            -- wants to refresh
            local cookie, httpc, err = oidc.start({
                secret = "jwcE5v3pM9VhqLxmxFOH9uZaLo8u7KQK",
                storage = "cookie",
            }, {
                access_token_expires_leeway = 3600,
                renew_access_token_on_expiry = true,
                proxy_opts = { http_proxy = oidc.url("") },
            })
            if err then
                return oidc.fail(err)
            end

            local refresh = ngx.shared.refresh
            refresh:flush_all()
            assert(ngx.shared.test:set("refresh_grants", 0))

            local threads = {}
            for i = 1, 5 do
                threads[i] = ngx.thread.spawn(function()
                    return oidc.status(require("resty.http").new(), "/uri", cookie)
                end)
            end

            local statuses = {}
            for i = 1, 5 do
                local ok, status = ngx.thread.wait(threads[i])
                statuses[i] = ok and status or "error"
            end
            table.sort(statuses)

            -- the refresh dictionary holds the tokens that the requests share
            ngx.say("statuses=", table.concat(statuses, ","),
                    " shared=", tostring(#refresh:get_keys() > 0),
                    " refresh_grants=", ngx.shared.test:get("refresh_grants"))
        }
    }
--- response_body
statuses=200,200,200,200,200 shared=true refresh_grants=1



=== TEST 15: a successful logout outlives a previous fail-open lookup on the same worker
--- timeout: 30
--- config
    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")
            local session = oidc.session("oidc:revocation:recovery:", {
                revocation_fail_mode = "open",
                revocation_cache_ttl = 5,
                revocation_error_cache_ttl = 30,
            })
            local cookie, httpc, err = oidc.start(session)
            if err then
                return oidc.fail(err)
            end

            session.redis.port = 1
            assert(oidc.put_route(session))
            ngx.say("unavailable=", oidc.status(httpc, "/uri", cookie))

            session.redis.port = 6379
            assert(oidc.put_route(session))
            ngx.say("logout=", oidc.status(httpc, "/logout", cookie))
            ngx.say("immediate=", oidc.status(httpc, "/uri", cookie))

            -- Past the normal lookup TTL, but within the configured error TTL.
            ngx.sleep(6)
            ngx.say("after expiry=", oidc.status(httpc, "/uri", cookie))
        }
    }
--- response_body
unavailable=200
logout=302
immediate=302
after expiry=302
--- error_log
unable to check session revocation



=== TEST 16: disable revocation on a route read back from the Admin API
--- config
    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")
            local test_admin = require("lib.test_admin").test
            local json = require("cjson.safe")
            local path = "/apisix/admin/routes/1"

            local function disable(field, replacement)
                local original = oidc.session("oidc:revocation:disable:", {
                    revocation_fail_mode = "closed",
                    [field] = true,
                })
                assert(oidc.put_route(original))
                local status, _, body = test_admin(path, "GET")
                assert(status == 200)
                local route = assert(json.decode(body)).value
                route.create_time = nil
                route.update_time = nil
                local session = route.plugins["openid-connect"].session
                assert(session.revocation == "redis")
                assert(session[field] == true)
                -- The Admin API only returns exchange_once when explicitly configured.
                assert(session.exchange_once == original.exchange_once)

                session.revocation = nil
                local code, err = test_admin(path, "PUT", json.encode(route))
                assert(code == 400 and err:find("allOf", 1, true))

                session[field] = replacement
                local updated = test_admin(path, "PUT", json.encode(route))
                ngx.say(field, "=", tostring(replacement), " status=", updated)
            end

            disable("revoke_reuse", nil)
            disable("revoke_reuse", false)
            disable("exchange_once", nil)
        }
    }
--- response_body
revoke_reuse=nil status=200
revoke_reuse=false status=200
exchange_once=nil status=200



=== TEST 17: logout expires the browser cookie even when Redis cannot be read
--- timeout: 45
--- config
    location /t {
        content_by_lua_block {
            local oidc = require("lib.oidc_revocation")
            local opts = { logout_path = "/sign-out" }
            for _, mode in ipairs({ "closed", "open" }) do
                local session = oidc.session("oidc:revocation:down:" .. mode .. ":", {
                    revocation_fail_mode = mode,
                    revoke_reuse = true,
                    -- This name also looks like a chunk of the default cookie.
                    cookie_name = "session2",
                })
                local cookie, httpc, err = oidc.start(session, opts)
                assert(cookie, err)
                assert(oidc.status(httpc, "/uri", cookie) == 200)

                session.redis.port = 1
                assert(oidc.put_route(session, opts))
                local request = assert(oidc.get(httpc, "/uri", cookie))
                assert(not oidc.cleared(request, session.cookie_name))
                if mode == "closed" then
                    -- A callback takes precedence even if its path matches logout_path.
                    assert(oidc.put_route(session, { logout_path = "/authenticated" }))
                    local callback = assert(oidc.get(httpc, "/authenticated", cookie))
                    assert(callback.status == 503)
                    assert(not oidc.cleared(callback, session.cookie_name))
                    assert(oidc.put_route(session, opts))
                end
                local logout = assert(oidc.get(httpc, "/sign-out?from=app", cookie))
                assert(not logout.headers["Location"])
                ngx.say(mode, ": request=", request.status, " logout=", logout.status,
                        " cleared=", tostring(oidc.cleared(logout, session.cookie_name)),
                        " default=", tostring(oidc.cleared(logout)))

                -- Only a client that still has the original cookie can retry revocation.
                session.redis.port = 6379
                assert(oidc.put_route(session, opts))
                assert(oidc.status(httpc, "/uri", cookie) == 200)
                assert(oidc.status(httpc, opts.logout_path, cookie) == 302)
                assert(oidc.status(httpc, "/uri", cookie) == 302)
            end
        }
    }
--- response_body
closed: request=503 logout=503 cleared=true default=false
open: request=200 logout=503 cleared=true default=false
--- error_log
unable to check session revocation
failed to destroy session
