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
local pairs     = pairs
local ipairs    = ipairs
local tostring  = tostring
local sort      = table.sort
local concat    = table.concat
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
-- looked up once in it, and is passed to the provider, which may read each of
-- its containers once in it with read_container.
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


-- Reads the container `key` (a vault path, an AWS secret, ...) of the secret
-- manager config `conf` with read(...).
--
-- `reads` is optional and lives for one resolution, such as the certificates
-- and keys of one ssl object: a container read once in it, whatever the
-- outcome, is not read again, so the fields resolved in it come from the same
-- read.
function _M.read_container(reads, conf, key, read, ...)
    if not reads then
        return read(...)
    end

    local containers = reads.containers[conf]
    if not containers then
        containers = {}
        reads.containers[conf] = containers
    end

    local res = containers[key]
    if not res then
        res = {read(...)}
        containers[key] = res
    end
    return res[1], res[2], res[3]
end


local function new_lrucache(serve_stale_allowed)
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

    -- when the secret object a cached reference points to changes, keep
    -- serving the cached value while it is re-resolved in the background,
    -- instead of making every request re-fetch it synchronously at once
    local serve_stale = core.table.try_read_attr(local_conf, "apisix", "lru", "secret",
                                                 "serve_stale_on_change")
    if serve_stale == nil then
        serve_stale = true
    end
    serve_stale = serve_stale and serve_stale_allowed

    core.log.info("secret lrucache ttl: ", ttl, ", count: ", count,
                  ", neg_ttl: ", neg_ttl, ", neg_count: ", neg_count,
                  ", serve_stale_on_change: ", serve_stale)

    return core.lrucache.new({
        ttl = ttl,
        count = count,
        neg_ttl = neg_ttl,
        neg_count = neg_count,
        invalid_stale = true,
        refresh_stale = true,
        stale_on_ver_change = serve_stale and function (old_ver, new_ver)
            return _M._same_generation(old_ver, new_ver)
        end or nil,
    })
end

local secrets_cache = new_lrucache(true)
-- a changed certificate or key is fetched again in the next handshake, never
-- served stale, so a handshake does not use material from a removed secret
local ssl_material_cache = new_lrucache(false)


-- Version of a cached secret reference.
--
-- A reference `$secret://<manager>/<confid>/<key>` depends only on the secret
-- object `<manager>/<confid>`, so its cache version is derived from the
-- content of that object, not from the version of the whole `/secrets`
-- collection:
--  * writing a secret object again with the same content (a deployment
--    pipeline re-applying everything, or a reload of apisix.yaml in
--    standalone mode, where every item gets a new modifiedIndex) keeps the
--    cached values;
--  * changing one secret object only re-resolves the references to it.
--
-- The version is "<manager>/<confid>#<generation>#<md5 of content>".
-- <generation> is increased each time the object is seen deleted, so a value
-- cached before a deletion is never served for a re-created object.
local VERSION_IGNORED_FIELDS = {
    id = true, create_time = true, update_time = true,
}

local function canonical(v, top)
    local typ = type(v)
    if typ ~= "table" then
        return typ .. ":" .. tostring(v)
    end

    local keys = {}
    for k in pairs(v) do
        if not (top and VERSION_IGNORED_FIELDS[k]) then
            keys[#keys + 1] = k
        end
    end
    sort(keys, function (a, b)
        return type(a) .. tostring(a) < type(b) .. tostring(b)
    end)

    local parts = {}
    for i, k in ipairs(keys) do
        parts[i] = type(k) .. ":" .. tostring(k) .. "=" .. canonical(v[k])
    end
    return "{" .. concat(parts, ",") .. "}"
end
_M._canonical = function (v)    -- for test
    return canonical(v, true)
end

local obj_versions = {}     -- "<manager>/<confid>" -> {idx = modifiedIndex, ver = version}
local obj_generations = {}  -- "<manager>/<confid>" -> times the object was seen deleted
local ref_objects = {}      -- secret uri -> "<manager>/<confid>", false if not parsable
local ref_objects_count = 0
local REF_OBJECTS_MAX = 4096


-- returns the cache version of the reference `uri`, or nil when the uri is
-- invalid or the secret object it points to does not exist
local function ref_version(uri)
    local obj_key = ref_objects[uri]
    if obj_key == nil then
        local opts = parse_secret_uri(uri)
        obj_key = opts and (opts.manager .. "/" .. opts.confid) or false
        if ref_objects_count >= REF_OBJECTS_MAX then
            ref_objects = {}
            ref_objects_count = 0
        end
        ref_objects[uri] = obj_key
        ref_objects_count = ref_objects_count + 1
    end
    if not obj_key then
        return nil
    end

    local secret_values = core.config.fetch_created_obj("/secrets")
    local item = secret_values and secret_values.values and secret_values:get(obj_key)
    if not item or not item.value then
        if obj_versions[obj_key] then
            obj_versions[obj_key] = nil
            obj_generations[obj_key] = (obj_generations[obj_key] or 0) + 1
        end
        return nil
    end

    local cached = obj_versions[obj_key]
    if cached and cached.idx == item.modifiedIndex then
        return cached.ver
    end

    local ver = obj_key .. "#" .. (obj_generations[obj_key] or 0) .. "#"
                .. ngx.md5(canonical(item.value, true))
    obj_versions[obj_key] = {idx = item.modifiedIndex, ver = ver}
    return ver
end
_M._ref_version = ref_version   -- for test


-- a cached value may be served while it is re-resolved only if it was
-- resolved from the same secret object, in the same generation
local function same_generation(old_ver, new_ver)
    if type(old_ver) ~= "string" or type(new_ver) ~= "string" then
        return false
    end
    -- compare everything before the content digest
    local pos = string.rfind_char(new_ver, "#")
    return pos ~= nil and sub(old_ver, 1, pos) == sub(new_ver, 1, pos)
end
_M._same_generation = same_generation   -- for test


-- Requests of one worker that miss the cache for the same uri at the same
-- time share one call to the secret manager, instead of each of them calling
-- it (a thundering herd when many requests arrive right after a change).
local can_wait_phases = {
    rewrite = true, access = true, content = true, timer = true,
    ssl_cert = true, ssl_session_fetch = true,
}
local inflight = {}
local INFLIGHT_WAIT = 10    -- seconds

local function fetch_secret_once(uri)
    local cur = inflight[uri]
    if cur and ngx.now() - cur.start > INFLIGHT_WAIT then
        -- the call that owns this entry never finished (e.g. its request
        -- was aborted): stop waiting for it
        cur = nil
    end

    if cur then
        if can_wait_phases[ngx.get_phase()] then
            cur.waiters = cur.waiters + 1
            cur.sema:wait(INFLIGHT_WAIT)
            if cur.done then
                return cur.val, cur.err
            end
        end
        -- cannot wait in this phase, or waited too long: fetch on our own
        return fetch_by_uri_secret(uri)
    end

    cur = {sema = semaphore.new(), waiters = 0, start = ngx.now()}
    inflight[uri] = cur

    local ok, val, err = pcall(fetch_by_uri_secret, uri)
    if not ok then
        val, err = nil, val
    end

    cur.val, cur.err, cur.done = val, err, true
    if inflight[uri] == cur then
        inflight[uri] = nil
    end
    if cur.waiters > 0 then
        cur.sema:post(cur.waiters)
    end
    return val, err
end
_M._fetch_secret_once = fetch_secret_once   -- for test



local function fetch(uri, use_cache)
    -- do a quick filter to improve retrieval speed
    if byte(uri, 1, 1) ~= byte('$') then
        return nil
    end

    if string.has_prefix(upper(uri), core.env.PREFIX) then
        if not use_cache then
            return core.env.fetch_by_uri(uri)
        end
        -- environment variables do not depend on /secrets
        return secrets_cache(uri, "env", core.env.fetch_by_uri, uri)
    end

    if not string.has_prefix(uri, PREFIX) then
        return nil
    end

    if not use_cache then
        return fetch_secret_once(uri)
    end

    local version = ref_version(uri)
    if not version then
        -- invalid uri, or the secret object was removed: never serve a value
        -- cached for it, fail now with the real error
        return fetch_by_uri_secret(uri)
    end
    return secrets_cache(uri, version, fetch_secret_once, uri)
end

-- `skip`, when given, names top-level fields of `refs` that are left as they are
local function retrieve_refs(refs, use_cache, skip)
    for k, v in pairs(refs) do
        if skip and skip[k] then
            goto continue
        end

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

        ::continue::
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
local SSL_MATERIAL_FIELD_SET = {cert = true, key = true, certs = true, keys = true}
local SSL_EXTRA_FIELDS = {"certs", "keys"}

local function collect_ref(v, seen, uris)
    if _M.is_secret_ref(v) and not seen[v] then
        seen[v] = true
        uris[#uris + 1] = v
    end
end

local function fetch_all(uris)
    local vals = {}
    -- the certificates and keys share their container reads, so a pair is read
    -- from one version of its secret whatever happens between the two fields
    local reads = {confs = {}, containers = {}}
    for _, uri in ipairs(uris) do
        local val, err
        if string.has_prefix(uri, PREFIX) then
            val, err = fetch_by_uri_secret(uri, reads)
        else
            val, err = fetch(uri, false)
        end
        if type(val) ~= "string" then
            return nil, "failed to resolve secret reference: " .. uri
                        .. ", err: " .. (err or "no value")
        end
        vals[uri] = val
    end
    return vals
end

-- The version of the material of an ssl object: the versions of the secret
-- objects its references point to, so reloading or re-applying unchanged
-- secrets keeps it cached. An $env reference, or one whose secret object is
-- not found, falls back to the version of the whole /secrets collection.
local function ssl_material_version(uris)
    local vers = {}
    for i, uri in ipairs(uris) do
        local ver = string.has_prefix(uri, PREFIX) and ref_version(uri)
        if not ver then
            return secrets and secrets.conf_version or ""
        end
        vers[i] = ver
    end
    return concat(vers, "\0")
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
    local seen, uris = {}, {}
    collect_ref(new_conf.cert, seen, uris)
    collect_ref(new_conf.key, seen, uris)
    -- a client certificate uses only cert and key
    if new_conf.type ~= "client" then
        for _, field in ipairs(SSL_EXTRA_FIELDS) do
            for _, v in ipairs(new_conf[field] or {}) do
                collect_ref(v, seen, uris)
            end
        end
    end

    if #uris > 0 then
        -- the same references share one entry whichever ssl object holds them
        sort(uris)
        local version = ssl_material_version(uris)
        local vals, err = ssl_material_cache(concat(uris, "\0"), version, fetch_all, uris)
        if not vals then
            return nil, err
        end

        for _, field in ipairs(SSL_MATERIAL_FIELDS) do
            new_conf[field] = substitute(new_conf[field], vals)
        end
    end

    return retrieve_refs(new_conf, true, SSL_MATERIAL_FIELD_SET)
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
