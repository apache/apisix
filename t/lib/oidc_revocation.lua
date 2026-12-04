--
-- Licensed to the Apache Software Foundation (ASF) under one or more
-- contributor license agreements.  See the NOTICE file distributed with
-- this work for additional information regarding copyright ownership.
-- The ASF licenses this file to You under the Apache License, Version 2.0
-- (the "License"); you may not use this file except in compliance with
-- the License.  You may obtain a copy of the License at
--
--     http://www.apache.org/licenses/LICENSE-2.0
--
-- Unless required by applicable law or agreed to in writing, software
-- distributed under the License is distributed on an "AS IS" BASIS,
-- WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
-- See the License for the specific language governing permissions and
-- limitations under the License.
--

-- Helpers of t/plugin/openid-connect-revocation.t: a route with the openid-connect
-- Plugin and a revoked cookie session, a login with Keycloak, and requests with a cookie.
local http = require("resty.http")
local json = require("cjson.safe")
local keycloak = require("lib.keycloak")
local test_admin = require("lib.test_admin").test

local _M = {}


-- the session of a route with revocation in Redis, with `overrides` applied on top
function _M.session(prefix, overrides)
    local session = {
        secret = "jwcE5v3pM9VhqLxmxFOH9uZaLo8u7KQK",
        storage = "cookie",
        revocation = "redis",
        revocation_cache_ttl = 0,
        revocation_error_cache_ttl = 0,
        redis = {
            host = "127.0.0.1",
            port = 6379,
            prefix = prefix,
        },
    }
    for key, value in pairs(overrides or {}) do
        session[key] = value
    end
    return session
end


-- puts route 1, with the openid-connect Plugin and the given session, and the settings
-- of the Plugin in `extra`
function _M.put_route(session, extra)
    local conf = {
        plugins = {
            ["openid-connect"] = {
                discovery = "http://127.0.0.1:8080/realms/University/.well-known/"
                            .. "openid-configuration",
                realm = "University",
                client_id = "course_management",
                client_secret = "d1ec69e9-55d2-4109-a3ea-befa071579d5",
                redirect_uri = "http://127.0.0.1:" .. ngx.var.server_port .. "/authenticated",
                ssl_verify = false,
                session = session,
            },
        },
        upstream = {
            nodes = {
                ["127.0.0.1:1980"] = 1,
            },
            type = "roundrobin",
        },
        uri = "/*",
    }

    for key, value in pairs(extra or {}) do
        conf.plugins["openid-connect"][key] = value
    end

    local code, body = test_admin("/apisix/admin/routes/1", ngx.HTTP_PUT, json.encode(conf))
    if code >= 300 then
        return nil, "failed to put the route: " .. tostring(body)
    end

    ngx.sleep(0.1)
    return true
end


function _M.url(path)
    return "http://127.0.0.1:" .. ngx.var.server_port .. path
end


-- logs in with Keycloak, returns the cookie of the login and an HTTP client
function _M.login()
    local res, err = keycloak.login_keycloak(_M.url("/uri"), "teacher@gmail.com", "123456")
    if err then
        return nil, nil, err
    end

    return keycloak.concatenate_cookies(res.headers["Set-Cookie"]), http.new()
end


-- the cookie that a response sets
function _M.cookie(res)
    return keycloak.concatenate_cookies(res.headers["Set-Cookie"])
end


-- requests a path with the cookie, returns the response, or nil and an error
function _M.get(httpc, path, cookie)
    local res, err = httpc:request_uri(_M.url(path), {
        method = "GET",
        headers = { Cookie = cookie },
    })
    if not res then
        return nil, "request to " .. path .. " failed: " .. tostring(err)
    end

    return res
end


-- the status of a request with the cookie
function _M.status(httpc, path, cookie)
    local res, err = _M.get(httpc, path, cookie)
    if not res then
        return err
    end

    return res.status
end


-- ends the test with an error
function _M.fail(...)
    ngx.status = 500
    ngx.say(...)
end


return _M
