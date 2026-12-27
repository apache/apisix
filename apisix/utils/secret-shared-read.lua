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

--- Concurrent reads of one container of a secret manager share one read of
--  its backend.

local core      = require("apisix.core")
local semaphore = require("ngx.semaphore")
local secret    = require("apisix.secret")

local ngx       = ngx
local get_phase = ngx.get_phase
local now       = ngx.now
local error     = error
local pcall     = pcall
local tostring  = tostring
local min       = math.min
local setmetatable = setmetatable

local MAX_WAIT = 5
-- the waiters outlast the request timeout of the owner, so they get its error
local WAIT_MARGIN = 0.5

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

-- a flight lives as long as its owner and waiters reference it, so the flight
-- of an aborted read is collected with its request
local in_flight = setmetatable({}, {__mode = "v"})

local _M = {}


local function own(flight_key, conf, timeout, read, ...)
    local flight = {
        conf = conf,
        deadline = now() + min(timeout, MAX_WAIT) + WAIT_MARGIN,
        sema = semaphore.new(),
        waiters = 0,
    }
    in_flight[flight_key] = flight

    local res = {pcall(read, ...)}

    if in_flight[flight_key] == flight then
        in_flight[flight_key] = nil
    end
    flight.res = res
    if flight.waiters > 0 then
        flight.sema:post(flight.waiters)
    end

    if not res[1] then
        error(res[2], 0)
    end
    return res[2], res[3], res[4]
end


local function shared_read(conf, key, timeout, read, ...)
    if not WAITABLE_PHASES[get_phase()] then
        return read(...)
    end

    -- a flight holds its conf, so no other conf gets its address while it lives
    local flight_key = tostring(conf) .. "\0" .. key
    -- a waiter whose flight never ends, as its owner was aborted, joins or
    -- starts one more flight before it reads by itself
    local expired
    for _ = 1, 2 do
        local flight = in_flight[flight_key]
        if not flight or flight == expired or flight.deadline <= now() then
            return own(flight_key, conf, timeout, read, ...)
        end

        flight.waiters = flight.waiters + 1
        if flight.sema:wait(flight.deadline - now()) then
            local res = flight.res
            if not res[1] then
                return nil, "failed to read: " .. tostring(res[2])
            end
            return res[2], res[3], res[4]
        end
        expired = flight
    end

    return read(...)
end


-- Reads the container `key` of the secret manager config `conf` with read(...).
--
-- Within `reads` (see secret.read_container) the container is read once.
-- Concurrent reads of one container with the same conf share one read, waited
-- for a little longer than `timeout` seconds, the request timeout of the secret
-- manager. A changed secret manager config is a new conf and does not join a
-- read of the previous one.
function _M.read(reads, conf, key, timeout, read, ...)
    return secret.read_container(reads, conf, key, shared_read, conf, key, timeout, read, ...)
end


-- a JSON null is a missing field, so the reference stays unresolved
local DECODE_OPTS = {null_as_nil = true}


-- Decodes the JSON document `str` of a container once in `reads`.
function _M.decode_json(reads, str)
    if not reads then
        return core.json.decode(str, DECODE_OPTS)
    end

    local decoded = reads.decoded
    if not decoded then
        decoded = {}
        reads.decoded = decoded
    end

    local res = decoded[str]
    if not res then
        res = {core.json.decode(str, DECODE_OPTS)}
        decoded[str] = res
    end
    return res[1], res[2]
end


return _M
