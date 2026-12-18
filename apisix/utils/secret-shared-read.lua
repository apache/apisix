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

local semaphore = require("ngx.semaphore")
local secret    = require("apisix.secret")

local ngx       = ngx
local get_phase = ngx.get_phase
local now       = ngx.now
local tostring  = tostring
local min       = math.min
local setmetatable = setmetatable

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

-- a flight lives as long as its owner and waiters reference it, so the flight
-- of an aborted read is collected with its request
local in_flight = setmetatable({}, {__mode = "v"})

local _M = {}


local function shared_read(conf, key, timeout, read, ...)
    -- a flight holds its conf, so no other conf gets its address while it lives
    local flight_key = tostring(conf) .. "\0" .. key
    local flight = in_flight[flight_key]
    if flight and flight.deadline > now() then
        if WAITABLE_PHASES[get_phase()] then
            flight.waiters = flight.waiters + 1
            if flight.sema:wait(flight.deadline - now()) then
                local res = flight.res
                return res[1], res[2], res[3]
            end
        end

        -- the owner's request may have been aborted
        return read(...)
    end

    flight = {
        conf = conf,
        deadline = now() + min(timeout, MAX_WAIT),
        sema = semaphore.new(),
        waiters = 0,
    }
    in_flight[flight_key] = flight

    local res = {read(...)}

    if in_flight[flight_key] == flight then
        in_flight[flight_key] = nil
    end
    flight.res = res
    if flight.waiters > 0 then
        flight.sema:post(flight.waiters)
    end
    return res[1], res[2], res[3]
end


-- Reads the container `key` of the secret manager config `conf` with read(...).
--
-- Within `reads` (see secret.read_container) the container is read once.
-- Concurrent reads of one container with the same conf share one read, waited
-- for at most `timeout` seconds, the request timeout of the secret manager. A
-- changed secret manager config is a new conf and does not join a read of the
-- previous one.
function _M.read(reads, conf, key, timeout, read, ...)
    return secret.read_container(reads, conf, key, shared_read, conf, key, timeout, read, ...)
end


return _M
