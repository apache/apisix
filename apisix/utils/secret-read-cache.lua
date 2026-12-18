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

--- Short-lived cache of the reads a secret manager makes to its backend.
--  Many secret references that miss at once, or that name different fields
--  of one container, share one read of that container.

local lrucache  = require("resty.lrucache")
local semaphore = require("ngx.semaphore")
local secret    = require("apisix.secret")

local ngx       = ngx
local get_phase = ngx.get_phase
local now       = ngx.now
local tostring  = tostring
local min       = math.min
local setmetatable = setmetatable

local TTL = 10
local MAX_WAIT = 5

-- the phases in which a semaphore wait can yield
local WAITABLE_PHASES = {
    rewrite = true,
    access = true,
    content = true,
    timer = true,
    ssl_cert = true,
    ssl_client_hello = true,
    preread = true,
}

local cache = lrucache.new(512)
-- a flight lives as long as its owner and waiters reference it, so the flight
-- of an aborted read is collected with its request
local in_flight = setmetatable({}, {__mode = "v"})

local _M = {}


-- the order in which reads start
local read_seq = 0


-- An entry holds its conf, so no other conf gets its address while it lives.
local function cache_key_of(conf, key)
    return tostring(conf) .. "\0" .. key
end


local function read_and_cache(cache_key, conf, read, ...)
    read_seq = read_seq + 1
    local seq = read_seq

    local res = {read(...)}
    if res[3] then
        -- a read that finishes late does not replace the result of a later one
        local cur, stale = cache:get(cache_key)
        cur = cur or stale
        if not (cur and cur.conf == conf and cur.seq > seq) then
            res.conf = conf
            res.seq = seq
            cache:set(cache_key, res, TTL)
        end
    end
    return res
end


local function fresh_read(conf, key, read, ...)
    local res = read_and_cache(cache_key_of(conf, key), conf, read, ...)
    return res[1], res[2], res[3]
end


local function shared_read(conf, key, timeout, read, ...)
    local cache_key = cache_key_of(conf, key)
    local res = cache:get(cache_key)
    if res and res.conf == conf then
        return res[1], res[2], res[3]
    end

    local flight = in_flight[cache_key]
    if flight and flight.conf == conf and flight.deadline > now() then
        if WAITABLE_PHASES[get_phase()] then
            flight.waiters = flight.waiters + 1
            if flight.sema:wait(flight.deadline - now()) then
                res = flight.res
                return res[1], res[2], res[3]
            end
        end

        -- the owner's request may have been aborted
        res = read_and_cache(cache_key, conf, read, ...)
        return res[1], res[2], res[3]
    end

    flight = {
        conf = conf,
        deadline = now() + min(timeout, MAX_WAIT),
        sema = semaphore.new(),
        waiters = 0,
    }
    in_flight[cache_key] = flight

    res = read_and_cache(cache_key, conf, read, ...)

    if in_flight[cache_key] == flight then
        in_flight[cache_key] = nil
    end
    flight.res = res
    if flight.waiters > 0 then
        flight.sema:post(flight.waiters)
    end
    return res[1], res[2], res[3]
end


-- Reads the container `key` of the secret manager config `conf` with
-- read(...), which returns `value, err, cacheable`.
--
-- Within `reads` (see secret.read_container) the container is read once. Across
-- requests, a result returned with `cacheable` set is reused for a few seconds
-- by the same conf; a changed secret manager config is a new conf and reads
-- afresh. Concurrent reads of one container share one read, waited for at most
-- `timeout` seconds, the request timeout of the secret manager. A fresh `reads`
-- (see secret.new_read_context) reads the container itself, and only stores
-- the result.
function _M.read(reads, conf, key, timeout, read, ...)
    if reads and reads.fresh then
        return secret.read_container(reads, conf, key, fresh_read, conf, key, read, ...)
    end
    return secret.read_container(reads, conf, key, shared_read, conf, key, timeout, read, ...)
end


return _M
