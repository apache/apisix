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
local t = require("lib.test_admin").test
local json = require("toolkit.json")
local core = require("apisix.core")
local test_etcd = require("lib.test_etcd")

local _M = {}

-- the directives of the plugin's default, with rules loaded before the CRS
-- rules
function _M.crs(...)
    local d = { "Include @coraza.conf-recommended", "Include @crs-setup.conf.example" }
    for _, rule in ipairs({...}) do
        d[#d + 1] = rule
    end
    d[#d + 1] = "Include @owasp_crs/*.conf"
    return d
end


-- the recommended Coraza settings and rules, without the CRS
function _M.no_crs(...)
    local d = { "Include @coraza.conf-recommended" }
    for _, rule in ipairs({...}) do
        d[#d + 1] = rule
    end
    return d
end


-- a configuration of the CRS with its own directives, through its argument
-- limit
function _M.distinct(n)
    return { directives = _M.crs("SecArgumentsLimit " .. n) }
end


-- copies the non-empty $coraza_waf_* variables into X-WAF-* response headers
local echo = [[
return function(conf, ctx)
    for _, k in ipairs({"status", "rule_ids", "anomaly_score", "body", "limits",
                        "error", "tx_id", "matches"}) do
        local v = ngx.var["coraza_waf_" .. k]
        if v and v ~= "" then
            ngx.header["X-WAF-" .. k] = v
        end
    end
end
]]


function _M.plugins(waf_conf, opts)
    opts = opts or {}
    local plugins = {
        ["real-ip"] = {
            source = "http_x_forwarded_for",
            trusted_addresses = { "127.0.0.0/24" },
        },
        ["coraza-waf"] = waf_conf,
        ["serverless-post-function"] = {
            phase = "header_filter",
            functions = { echo },
        },
    }
    if opts.key_auth then
        plugins["key-auth"] = {}
    end
    if opts.request_id then
        plugins["request-id"] = {}
    end
    return plugins
end


function _M.route(id, waf_conf, opts)
    opts = opts or {}
    local route = {
        uri = opts.uri or "/hello",
        priority = 10,
        plugins = _M.plugins(waf_conf, opts),
        upstream = {
            type = "roundrobin",
            nodes = { ["127.0.0.1:1980"] = 1 },
        },
    }
    return t("/apisix/admin/routes/" .. id, ngx.HTTP_PUT, json.encode(route))
end


-- Writes route id in etcd, past the checks of the Admin API, as another
-- node may have written it.
function _M.etcd_route(id, waf_conf, opts)
    opts = opts or {}
    local route = {
        uri = opts.uri or "/hello",
        priority = 10,
        plugins = _M.plugins(waf_conf, opts),
        upstream = {
            type = "roundrobin",
            nodes = { ["127.0.0.1:1980"] = 1 },
        },
    }
    local res, err = test_etcd.set("/routes/" .. id, route)
    assert(res and res.status < 300, err)
end


-- Waits until no rule set of the configurations in this worker is being
-- built, as an async build finishes a while after its configuration reaches
-- the worker. Raises an error after timeout seconds, by default 1.5: with
-- wait_config_sync() of lib.test_admin, inside the 5s a test block gets by
-- default.
function _M.wait_builds(timeout)
    ngx.update_time()
    local deadline = ngx.now() + (timeout or 1.5)
    local prepared = package.loaded["apisix.plugins.coraza-waf.state"].prepared
    while true do
        local building
        for _, p in pairs(prepared) do
            if p.rule_set and p.rule_set.state == "building" then
                building = true
                break
            end
        end
        if not building then
            return
        end
        ngx.update_time()
        if ngx.now() >= deadline then
            error("the rule sets of this worker were not built")
        end
        ngx.sleep(0.01)
    end
end


-- the coraza-waf stats of the Control API, from the worker of this test
function _M.stats()
    local http = require("resty.http")
    local res = assert(http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                              .. "/v1/plugin/coraza-waf/stats"))
    assert(res.status == 200, res.body)
    return json.decode(res.body)
end


-- frees the rule sets of dead configurations: the plugin keeps a rule set in
-- a weak-keyed table, whose value outlives its key by one cycle, and a
-- configuration can itself outlive a cycle
function _M.full_gc()
    -- core.json keeps the last arguments of delay_encode and of a forced
    -- encode, among them the matched routes that requests log
    for _ = 1, 64 do
        core.json.delay_encode("")
    end
    core.json.encode({}, true)
    for _ = 1, 4 do
        collectgarbage()
    end
end


-- a custom rule that matches the requests of hit()
function _M.rule(id)
    return string.format([[SecRule REQUEST_HEADERS:X-Test "@streq v1" ]]
                         .. [["id:%d,phase:1,pass,log"]], id)
end


-- Sends a request with X-Test: v1 and the headers of a plain client, so
-- that only the rules of rule() match.
function _M.hit(uri, opts)
    opts = opts or {}
    local headers = opts.headers or {}
    headers["X-Test"] = "v1"
    headers.Host = "localhost"
    headers["User-Agent"] = "curl/8.0"
    headers.Accept = "*/*"
    opts.headers = headers
    return _M.request(uri, opts)
end


-- Prints the status and the inspection result of res.
function _M.show(label, res)
    ngx.say(label, ": ", res.status, " ", res.headers["X-WAF-status"], " ",
            res.headers["X-WAF-rule-ids"], " ", res.headers["X-WAF-error"])
end


-- Puts global rule 1, which holds a request with X-Sleep: <seconds> after
-- it matched its route, before coraza-waf runs.
function _M.sleep_global_rule()
    local code, body = t("/apisix/admin/global_rules/1", ngx.HTTP_PUT, json.encode({
        plugins = { ["serverless-pre-function"] = { phase = "rewrite", functions = {
            [[return function() local s = ngx.var.http_x_sleep
              if s then ngx.sleep(tonumber(s)) end end]],
        } } },
    }))
    assert(code < 300, body)
end


-- Weak references to the configuration table whose directives contain
-- pattern and to its rule set, from the state of the plugin.
function _M.prepared(pattern)
    local refs = setmetatable({}, { __mode = "v" })
    for conf, p in pairs(package.loaded["apisix.plugins.coraza-waf.state"].prepared) do
        if p.directives:find(pattern, 1, true) then
            refs.conf, refs.rule_set = conf, p.rule_set
        end
    end
    return refs
end


-- Whether a configuration table whose directives contain pattern is alive,
-- from the state of the plugin. A route can have more than one such table
-- (prepared() returns one of them), and each keeps the rule set alive.
function _M.conf_alive(pattern)
    for _, p in pairs(package.loaded["apisix.plugins.coraza-waf.state"].prepared) do
        if p.directives and p.directives:find(pattern, 1, true) then
            return true
        end
    end
    return false
end


-- Sends a request to this server and returns the response.
function _M.request(path, opts)
    local http = require("resty.http")
    return assert(http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port .. path, opts))
end


-- a custom rule that marks a configuration for slow_builds
_M.SLOW_RULE = [[SecRule REQUEST_HEADERS:X-Slow "@streq slow-build" "id:10090,phase:1,pass,nolog"]]

-- Makes an async build of directives that contain SLOW_RULE finish delay
-- seconds after it starts: the build runs, its result is collected later.
function _M.slow_builds(delay)
    local coraza = require("resty.coraza")
    local build_start, build_poll = coraza.build_start, coraza.build_poll
    local ready_at = {}
    coraza.build_start = function(directives)
        local job, err = build_start(directives)
        -- not the test build of the Admin API
        if job and directives:find("slow-build", 1, true) and ngx.get_phase() ~= "content" then
            ready_at[tonumber(job)] = ngx.now() + delay
        end
        return job, err
    end
    coraza.build_poll = function(job)
        local at = ready_at[tonumber(job)]
        if at then
            if ngx.now() < at then
                return false
            end
            ready_at[tonumber(job)] = nil
        end
        return build_poll(job)
    end
end


-- a custom rule carrying marker, to select its configuration for
-- hold_builds or delay_sync_builds
function _M.marker_rule(marker, id)
    return string.format([[SecRule REQUEST_HEADERS:X-Marker "@streq %s" ]]
                         .. [["id:%d,phase:1,pass,nolog"]], marker, id)
end


local held = {}
local started = {}
-- job -> marker of a build that started while marker was held
local held_jobs = {}
local hold_installed

-- Keeps async builds of directives that contain marker in the "building"
-- state until release(marker): the build runs, its result is collected
-- after the release.
function _M.hold_builds(marker)
    held[marker] = true
    started[marker] = nil
    if hold_installed then
        return
    end
    hold_installed = true

    local coraza = require("resty.coraza")
    local build_start, build_poll = coraza.build_start, coraza.build_poll
    coraza.build_start = function(directives)
        local job, err = build_start(directives)
        -- not the test build of the Admin API
        if job and ngx.get_phase() ~= "content" then
            for m in pairs(held) do
                if directives:find(m, 1, true) then
                    held_jobs[tonumber(job)] = m
                    started[m] = true
                end
            end
        end
        return job, err
    end
    coraza.build_poll = function(job)
        local m = held_jobs[tonumber(job)]
        if m and held[m] then
            return false
        end
        local h, err = build_poll(job)
        if h ~= false then
            held_jobs[tonumber(job)] = nil
        end
        return h, err
    end
end


-- whether a build of marker started since hold_builds(marker)
function _M.build_started(marker)
    return started[marker] == true
end


-- Lets the held builds of marker finish and waits until their results are
-- collected.
function _M.release(marker)
    held[marker] = nil
    for _ = 1, 1000 do
        local pending
        for _, m in pairs(held_jobs) do
            if m == marker then
                pending = true
            end
        end
        if not pending then
            return
        end
        ngx.sleep(0.01)
    end
    error("the builds of " .. marker .. " did not finish")
end


-- Makes a sync build of directives that contain marker block the worker for
-- seconds before it compiles.
function _M.delay_sync_builds(marker, seconds)
    local coraza = require("resty.coraza")
    local new = coraza.new
    coraza.new = function(directives, opts)
        if not (opts and opts.async) and directives:find(marker, 1, true) then
            ngx.update_time()
            local deadline = ngx.now() + seconds
            repeat
                ngx.update_time()
            until ngx.now() >= deadline
        end
        return new(directives, opts)
    end
end


-- Sends one HTTP/1.0 request (so the response is not chunked) to this server
-- with exactly the given headers, and returns the response body.
function _M.raw_request(method, path, headers, body)
    local sock = ngx.socket.tcp()
    assert(sock:connect("127.0.0.1", tonumber(ngx.var.server_port)))
    local lines = { method .. " " .. path .. " HTTP/1.0", "Host: localhost",
                    "Connection: close" }
    for k, v in pairs(headers or {}) do
        lines[#lines + 1] = k .. ": " .. v
    end
    if body then
        lines[#lines + 1] = "Content-Length: " .. #body
    end
    assert(sock:send(table.concat(lines, "\r\n") .. "\r\n\r\n" .. (body or "")))
    local data = assert(sock:receive("*a"))
    sock:close()
    return data:match("\r\n\r\n(.*)$")
end


return _M
