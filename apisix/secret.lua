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

local require   = require
local core      = require("apisix.core")
local string    = require("apisix.core.string")
local tracer    = require("apisix.tracer")
local semaphore = require("ngx.semaphore")

local local_conf = require("apisix.core.config_local").local_conf()

local find      = string.find
local sub       = string.sub
local upper     = string.upper
local byte      = string.byte
local type      = type
local pcall     = pcall
local tostring  = tostring
local timer_at  = ngx.timer.at
local setmetatable = setmetatable
local pairs     = pairs
local ipairs    = ipairs
local sort      = table.sort
local concat    = table.concat
local max       = math.max
local ngx       = ngx

local _M = {}


local PREFIX = "$secret://"
local secrets

local function check_secret(conf)
    local idx = find(conf.id or "", "/")
    if not idx then
        return false, "no secret id"
    end
    local manager = sub(conf.id, 1, idx - 1)

    local ok, secret_manager = pcall(require, "apisix.secret." .. manager)
    if not ok then
        return false, "secret manager not exits, manager: " .. manager
    end

    return core.schema.check(secret_manager.schema, conf)
end


local function secret_kv(manager, confid)
    local secret_values
    secret_values = core.config.fetch_created_obj("/secrets")
    if not secret_values or not secret_values.values then
       return nil
    end

    local secret = secret_values:get(manager .. "/" .. confid)
    if not secret then
        return nil
    end

    return secret.value
end


function _M.secrets()
    if not secrets then
        return nil, nil
    end

    return secrets.values, secrets.conf_version
end


function _M.init_worker()
    local cfg = {
        automatic = true,
        checker = check_secret,
    }

    secrets = core.config.new("/secrets", cfg)
end


local function check_secret_uri(secret_uri)
    -- Avoid the error caused by has_prefix to cause a crash.
    if type(secret_uri) ~= "string" then
        return false, "error secret_uri type: " .. type(secret_uri)
    end

    if not string.has_prefix(secret_uri, PREFIX) and
        not string.has_prefix(upper(secret_uri), core.env.PREFIX) then
        return false, "error secret_uri prefix: " .. secret_uri
    end

    return true
end

_M.check_secret_uri = check_secret_uri


local function parse_secret_uri(secret_uri)
    local is_secret_uri, err = check_secret_uri(secret_uri)
    if not is_secret_uri then
        return is_secret_uri, err
    end

    local path = sub(secret_uri, #PREFIX + 1)
    local idx1 = find(path, "/")
    if not idx1 then
        return nil, "error format: no secret manager"
    end
    local manager = sub(path, 1, idx1 - 1)

    local idx2 = find(path, "/", idx1 + 1)
    if not idx2 then
        return nil, "error format: no secret conf id"
    end
    local confid = sub(path, idx1 + 1, idx2 - 1)

    local key = sub(path, idx2 + 1)
    if key == "" then
        return nil, "error format: no secret key id"
    end

    local opts = {
        manager = manager,
        confid = confid,
        key = key
    }
    return opts
end


-- `reads`, when given, lives for one resolution: each secret manager config is
-- looked up once in it, and providers that support it read each container once
-- in it.
local function fetch_by_uri_secret(secret_uri, reads)
    core.log.info("fetching data from secret uri: ", secret_uri)
    local opts, err = parse_secret_uri(secret_uri)
    if not opts then
        return nil, err
    end

    local conf
    if reads then
        local conf_id = opts.manager .. "/" .. opts.confid
        conf = reads.confs[conf_id]
        if not conf then
            conf = secret_kv(opts.manager, opts.confid)
            reads.confs[conf_id] = conf
        end
    else
        conf = secret_kv(opts.manager, opts.confid)
    end
    if not conf then
        return nil, "no secret conf, secret_uri: " .. secret_uri
    end

    local ok, sm = pcall(require, "apisix.secret." .. opts.manager)
    if not ok then
        return nil, "no secret manager: " .. opts.manager
    end

    local span = tracer.start(ngx.ctx, "fetch_secret", tracer.kind.client)
    local value, err = sm.get(conf, opts.key, reads)
    if err then
        span:set_status(tracer.status.ERROR, err)
        span:finish(ngx.ctx)
        return nil, err
    end

    span:finish(ngx.ctx)
    return value
end

-- for test
_M.fetch_by_uri = fetch_by_uri_secret


-- A provider resolves one field per call but reads the whole container (a
-- vault path, a JSON secret, ...) to do it. This cache makes concurrent readers
-- of one container in the worker share the read in flight. Nothing is kept
-- once the read completes.
--
-- The read runs in a timer rather than in the first caller, so a caller whose
-- request is aborted (a client leaving mid-handshake) cannot strand the others.
local YIELDABLE_PHASES = {
    rewrite = true,
    server_rewrite = true,
    access = true,
    content = true,
    timer = true,
    ssl_cert = true,
    ssl_client_hello = true,
    ssl_session_fetch = true,
    preread = true,
}

local function release(pending)
    local waiting = -pending.sema:count()
    if waiting > 0 then
        pending.sema:post(waiting)
    end
end

local function read_container(premature, inflight, key, pending, read, ...)
    pending.started = true
    local ok, val, err = pcall(read, ...)
    if not ok then
        val, err = nil, "failed to read secret container: " .. tostring(val)
    end

    pending.val, pending.err = val, err
    pending.done = true
    if inflight[key] == pending then
        inflight[key] = nil
    end
    release(pending)
end

-- A caller waits for as long as the shared read runs, as it would have waited
-- for its own read: a provider's timeout bounds each step of a request, not the
-- request as a whole, so no fixed limit is shorter than a read that can still
-- succeed.
local function read_shared(all_inflight, key, conf, read, ...)
    -- a phase that cannot yield cannot wait, so it reads as it did on its own
    if not YIELDABLE_PHASES[ngx.get_phase()] then
        return read(...)
    end

    local inflight = all_inflight[conf]
    if not inflight then
        inflight = {}
        all_inflight[conf] = inflight
    end

    local pending = inflight[key]
    if not pending then
        pending = {sema = semaphore.new()}
        local ok, err = timer_at(0, read_container, inflight, key, pending, read, ...)
        if not ok then
            core.log.warn("failed to create timer to read secret container: ", err)
            return read(...)
        end
        inflight[key] = pending
    end

    while not pending.done do
        local ok, err = pending.sema:wait(1)
        if not ok then
            if err ~= "timeout" then
                return nil, "failed to wait for the secret container read: " .. err
            end

            -- A timer that is due runs before a later wait times out, unless
            -- nginx drops it (lua_max_running_timers, worker_connections), in
            -- which case it never runs.
            if not pending.started then
                pending.dropped = true
                if inflight[key] == pending then
                    inflight[key] = nil
                end
                release(pending)
            end
        end

        if pending.dropped then
            return read(...)
        end
    end
    return pending.val, pending.err
end

-- Returns function(key, conf, reads, read, ...) that reads the container `key`
-- of the secret manager config `conf` with read(...).
--
-- `reads` is optional and lives for one resolution, such as the certificates
-- and keys of one ssl object: a container read once in it is not read again,
-- so the fields resolved in it come from the same read.
function _M.new_container_cache()
    local all_inflight = setmetatable({}, {__mode = "k"})

    return function (key, conf, reads, read, ...)
        local seen
        if reads then
            local by_conf = reads[all_inflight]
            if not by_conf then
                by_conf = {}
                reads[all_inflight] = by_conf
            end
            seen = by_conf[conf]
            if not seen then
                seen = {}
                by_conf[conf] = seen
            end

            local val = seen[key]
            if val ~= nil then
                return val
            end
        end

        local val, err = read_shared(all_inflight, key, conf, read, ...)
        if seen and val ~= nil then
            seen[key] = val
        end
        return val, err
    end
end


local function new_lrucache()
    local ttl = core.table.try_read_attr(local_conf, "apisix", "lru", "secret", "ttl")
    if not ttl then
        ttl = 300
    end

    local count = core.table.try_read_attr(local_conf, "apisix", "lru", "secret", "count")
    if not count then
        count = 512
    end

    local neg_ttl = core.table.try_read_attr(local_conf, "apisix", "lru", "secret", "neg_ttl")
    if not neg_ttl then
        neg_ttl = 60  -- 1 minute default for failures
    end

    local neg_count = core.table.try_read_attr(local_conf, "apisix", "lru", "secret", "neg_count")
    if not neg_count then
        neg_count = 512
    end

    core.log.info("secret lrucache ttl: ", ttl, ", count: ", count,
                  ", neg_ttl: ", neg_ttl, ", neg_count: ", neg_count)

    return core.lrucache.new({
        ttl = ttl,
        count = count,
        neg_ttl = neg_ttl,
        neg_count = neg_count,
        invalid_stale = true,
        refresh_stale = true
    })
end

local secrets_cache = new_lrucache()
local ssl_material_cache = new_lrucache()



local function fetch(uri, use_cache)
    -- do a quick filter to improve retrieval speed
    if byte(uri, 1, 1) ~= byte('$') then
        return nil
    end

    local fetch_by_uri
    if string.has_prefix(upper(uri), core.env.PREFIX) then
        fetch_by_uri = core.env.fetch_by_uri
    elseif string.has_prefix(uri, PREFIX) then
        fetch_by_uri = fetch_by_uri_secret
    else
        return nil
    end

    if not use_cache then
        return fetch_by_uri(uri)
    end

    -- pass the secrets conf_version so the cache re-resolves when /secrets changes
    local version = secrets and secrets.conf_version or ""
    return secrets_cache(uri, version, fetch_by_uri, uri)
end

local function retrieve_refs(refs, use_cache)
    for k, v in pairs(refs) do
        local typ = type(v)
        if typ == "string" then
            local val, err = fetch(v, use_cache)
            if val == nil and _M.is_secret_ref(v) then
                -- an unresolved reference is kept as-is, so it would otherwise
                -- be used verbatim as a password, key or token
                core.log.error("failed to resolve secret reference: ", v,
                               ", field: ", k, ", err: ", err or "no value")
            end
            refs[k] = val or v
        elseif typ == "table" then
            retrieve_refs(v, use_cache)
        end
    end
    return refs
end

function _M.fetch_secrets(refs, use_cache)
    if not refs or type(refs) ~= "table" then
        return nil
    end

    local new_refs = core.table.deepcopy(refs)
    return retrieve_refs(new_refs, use_cache)
end


local SSL_MATERIAL_FIELDS = {"cert", "key", "certs", "keys"}

local function collect_refs(v, seen, uris)
    if type(v) == "table" then
        for _, item in ipairs(v) do
            collect_refs(item, seen, uris)
        end
    elseif _M.is_secret_ref(v) and not seen[v] then
        seen[v] = true
        uris[#uris + 1] = v
    end
end

local function fetch_all(uris)
    local vals = {}
    -- the certificates and keys share their container reads, so a pair is read
    -- from one version of its secret whatever happens between the two fields
    local reads = {confs = {}}
    for _, uri in ipairs(uris) do
        local val, err
        if string.has_prefix(uri, PREFIX) then
            val, err = fetch_by_uri_secret(uri, reads)
        else
            val, err = fetch(uri, false)
        end
        if val == nil then
            return nil, "failed to resolve secret reference: " .. uri
                        .. ", err: " .. (err or "no value")
        end
        vals[uri] = val
    end
    return vals
end

local function substitute(v, vals)
    if type(v) == "table" then
        for i, item in ipairs(v) do
            v[i] = substitute(item, vals)
        end
        return v
    end
    return vals[v] or v
end

-- Resolves an ssl object. Its certificates and keys are fetched, cached and
-- refreshed as one unit, so a handshake never pairs a certificate with a key
-- from another version of the secret. Other references resolve as in
-- fetch_secrets.
function _M.fetch_ssl_secrets(ssl_conf)
    -- the resolved conf is only read, so inline PEM objects need no copy
    if not _M.has_secret_ref(ssl_conf) then
        return ssl_conf
    end

    local new_conf = core.table.deepcopy(ssl_conf)
    -- A key is fetched right after its certificate, so the pair is read within
    -- the lifetime of one container read even when other pairs are slow.
    local seen, uris = {}, {}
    collect_refs(new_conf.cert, seen, uris)
    collect_refs(new_conf.key, seen, uris)
    local certs, keys = new_conf.certs or {}, new_conf.keys or {}
    for i = 1, max(#certs, #keys) do
        collect_refs(certs[i], seen, uris)
        collect_refs(keys[i], seen, uris)
    end

    if #uris > 0 then
        -- the same references share one entry whichever ssl object holds them
        local sorted = core.table.clone(uris)
        sort(sorted)
        local version = secrets and secrets.conf_version or ""
        local vals, err = ssl_material_cache(concat(sorted, " "), version, fetch_all, uris)
        if not vals then
            return nil, err
        end

        for _, field in ipairs(SSL_MATERIAL_FIELDS) do
            new_conf[field] = substitute(new_conf[field], vals)
        end
    end

    return retrieve_refs(new_conf, true)
end


-- Used as jsonschema skip_validation hook: signature is (value, schema).
-- Returns true to skip validation when value is a secret reference ($secret:// or $env://).
-- Only skips for fields whose schema accepts string values.
function _M.is_secret_ref(value, schema)
    if type(value) ~= "string" or byte(value, 1) ~= 36 then  -- '$'
        return false
    end
    if schema and schema.type and schema.type ~= "string" then
        return false
    end
    if not (string.has_prefix(value, PREFIX)
            or string.has_prefix(upper(value), core.env.PREFIX)) then
        return false
    end

    return true
end


local function _has_secret_ref(t, visited)
    if visited[t] then
        return false
    end
    visited[t] = true
    for _, v in pairs(t) do
        if type(v) == "string" then
            if _M.is_secret_ref(v) then
                return true
            end
        elseif type(v) == "table" then
            if _has_secret_ref(v, visited) then
                return true
            end
        end
    end
    return false
end


function _M.has_secret_ref(conf)
    if type(conf) ~= "table" then
        return false
    end
    return _has_secret_ref(conf, {})
end


local function _collect_secret_values(t, vals, use_cache, visited)
    if visited[t] then
        return
    end
    visited[t] = true
    for _, v in pairs(t) do
        if type(v) == "string" and _M.is_secret_ref(v) then
            vals[v] = fetch(v, use_cache)
        elseif type(v) == "table" then
            _collect_secret_values(v, vals, use_cache, visited)
        end
    end
end


function _M.collect_secret_values(conf, use_cache)
    local vals = {}
    if type(conf) ~= "table" then
        return vals
    end
    _collect_secret_values(conf, vals, use_cache, {})
    return vals
end


return _M
