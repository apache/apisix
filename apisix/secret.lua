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

local local_conf = require("apisix.core.config_local").local_conf()

local find      = string.find
local sub       = string.sub
local upper     = string.upper
local byte      = string.byte
local type      = type
local pcall     = pcall
local pairs     = pairs
local ipairs    = ipairs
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


-- `reads`, when given, lives for one resolution, see new_read_context. It is
-- passed to the provider, which may read each of its containers once in it
-- with read_container.
local function fetch_by_uri_secret(secret_uri, reads)
    core.log.info("fetching data from secret uri: ", secret_uri)
    local opts, err = parse_secret_uri(secret_uri)
    if not opts then
        return nil, err
    end

    local conf
    if reads and reads.confs then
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
-- and keys of one ssl object: a container read successfully in it is not read
-- again, so the fields resolved in it come from the same read. In a resolution
-- that continues after a failed field, a failed read is tried once more by the
-- next field that needs the container, and a second failure is kept, so an
-- unavailable secret manager costs two reads of each container.
function _M.read_container(reads, conf, key, read, ...)
    if not reads then
        return read(...)
    end

    local containers = reads.containers[conf]
    if not containers then
        containers = {}
        reads.containers[conf] = containers
    end

    -- a secret that does not exist (an AWS probe) stays so in the context
    local res = containers[key]
    if not res or (res[1] == nil and not res[3] and not res.retried) then
        local retried = res ~= nil
        res = {read(...)}
        res.retried = retried
        containers[key] = res
    end
    return res[1], res[2], res[3]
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


-- Returns a context for one resolution, see read_container. With `pin_confs`,
-- each secret manager config is looked up once in it, so a resolution that is
-- versioned as a whole is resolved with one version of each config.
function _M.new_read_context(pin_confs)
    return {confs = pin_confs and {} or nil, containers = {}}
end


-- The cache version of the `$secret://` reference `uri` is the version of
-- the secret object `<manager>/<confid>` it points to, so a change to one
-- secret object only re-resolves the references to that object. Other
-- references (`$env://`), and references whose secret object cannot be found,
-- use the version of the whole /secrets collection.
--
-- Only etcd gives every write a new modifiedIndex. In standalone mode an item
-- can be removed and added again with the same explicit modifiedIndex and
-- other content, so the version of the whole collection is used there.
local per_object_version = core.config.type == "etcd"

local function object_version(uri)
    if per_object_version and string.has_prefix(uri, PREFIX) then
        local opts = parse_secret_uri(uri)
        if opts then
            local id = opts.manager .. "/" .. opts.confid
            local item = secrets and secrets.values and secrets:get(id)
            if item and item.modifiedIndex then
                return id .. "#" .. item.modifiedIndex
            end
        end
    end
    return nil
end


local function collection_version()
    return secrets and secrets.conf_version or ""
end


local function ref_version(uri)
    return object_version(uri) or collection_version()
end
_M._ref_version = ref_version   -- for test


-- The cache version of a value resolved from several references: the
-- versions of every secret object involved, sorted and joined.
local function refs_version(uris)
    local seen, vers = {}, {}
    for _, uri in ipairs(uris) do
        local ver = object_version(uri)
        if not ver then
            return collection_version()
        end
        if not seen[ver] then
            seen[ver] = true
            vers[#vers + 1] = ver
        end
    end
    sort(vers)
    return concat(vers, ",")
end
_M._refs_version = refs_version   -- for test


local function fetch(uri, use_cache, reads)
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
        return fetch_by_uri(uri, reads)
    end

    return secrets_cache(uri, ref_version(uri), fetch_by_uri, uri)
end

-- `skip`, when given, names top-level fields of `refs` that are left as they are
local function retrieve_refs(refs, use_cache, skip, reads)
    for k, v in pairs(refs) do
        if skip and skip[k] then
            goto continue
        end

        local typ = type(v)
        if typ == "string" then
            local val, err = fetch(v, use_cache, reads)
            if val == nil and _M.is_secret_ref(v) then
                -- an unresolved reference is kept as-is, so it would otherwise
                -- be used verbatim as a password, key or token
                core.log.error("failed to resolve secret reference: ", v,
                               ", field: ", k, ", err: ", err or "no value")
            end
            refs[k] = val or v
        elseif typ == "table" then
            retrieve_refs(v, use_cache, nil, reads)
        end

        ::continue::
    end
    return refs
end

-- Without `use_cache`, every reference is read from its secret manager, each
-- container once in `reads`. Several calls can share one read context, see
-- new_read_context, so that each container is read once for all of them.
function _M.fetch_secrets(refs, use_cache, reads)
    if not refs or type(refs) ~= "table" then
        return nil
    end

    if not use_cache and not reads then
        reads = _M.new_read_context()
    end

    local new_refs = core.table.deepcopy(refs)
    return retrieve_refs(new_refs, use_cache, nil, reads)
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
    local reads = _M.new_read_context(true)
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
        local version = refs_version(uris)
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
