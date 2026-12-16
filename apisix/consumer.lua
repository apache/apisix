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
local core           = require("apisix.core")
local config_local   = require("apisix.core.config_local")
local secret         = require("apisix.secret")
local plugin         = require("apisix.plugin")
local plugin_checker = require("apisix.plugin").plugin_checker
local check_schema   = require("apisix.core.schema").check
local error          = error
local ipairs         = ipairs
local pairs          = pairs
local type           = type
local tostring       = tostring
local string_sub     = string.sub
local setmetatable   = setmetatable
local rawget         = rawget
local rawset         = rawset
local pcall          = pcall
local ngx_now        = ngx.now
local ngx_timer_at   = ngx.timer.at
local consumers


local _M = {
    version = 0.3,
    -- seconds from an attempt to resolve a consumer secret ref to its next fetch
    SECRET_REFRESH_INTERVAL = 300,
}

local function remove_etcd_prefix(key)
    local prefix = ""
    local local_conf = config_local.local_conf()
    local role = core.table.try_read_attr(local_conf, "deployment", "role")
    local provider = core.table.try_read_attr(local_conf, "deployment", "role_" ..
    role, "config_provider")
    if provider == "etcd" and local_conf.etcd and local_conf.etcd.prefix then
        prefix = local_conf.etcd.prefix
    end
    return string_sub(key, #prefix + 1)
end

-- /{etcd.prefix}/consumers/{consumer_name}/credentials/{credential_id} --> {consumer_name}
local function get_consumer_name_from_credential_etcd_key(key)
    local uri_segs = core.utils.split_uri(remove_etcd_prefix(key))
    return uri_segs[3]
end

local function is_credential_etcd_key(key)
    if not key then
        return false
    end

    local uri_segs = core.utils.split_uri(remove_etcd_prefix(key))
    return uri_segs[2] == "consumers" and uri_segs[4] == "credentials"
end

local function get_credential_id_from_etcd_key(key)
    local uri_segs = core.utils.split_uri(remove_etcd_prefix(key))
    return uri_segs[5]
end

local function filter_consumers_list(data_list)
    if #data_list == 0 then
        return data_list
    end

    local list = {}
    for _, item in ipairs(data_list) do
        if not (type(item) == "table" and is_credential_etcd_key(item.key)) then
            core.table.insert(list, item)
        end
    end

    return list
end

-- Per-worker index of the consumers carrying each auth plugin and of the
-- `key -> consumer` map of those plugins. An entry, keyed by its eid (the etcd
-- key of a consumer or a credential), is indexed and unindexed on its own, so
-- one change re-derives that entry, plus the credentials of a changed consumer.
--
-- Tables, written by the functions in brackets:
--   entries      eid -> {item, name, cred_id, parent, indexed, keys, resolved,
--                due}; keys/resolved/due are keyed by plugin name [apply]
--   consumer_eid consumer name -> eid [apply]
--   creds_of     consumer name -> {credential eid -> true}, count in creds_n [apply]
--   plugin_eids  plugin -> {eid -> true} of the indexed entries carrying the
--                plugin, count in counts [index, unindex]
--   key_attrs    plugin -> key attribute; only these plugins get a key map
--                [build_kv, on the first consumers_kv() of the plugin]
--   kvs          plugin -> {key -> consumer node of the key's winner}
--                [add_owner, remove_owner]
--   owners       plugin -> {key -> eid}, or {key -> {eids, n, winner}} when
--                several entries share the key [add_owner, remove_owner]
--   pending      plugin -> {eid -> true} of the secret refs waiting for a
--                lookup miss, count in pending_n [index_key, unindex,
--                resolve_pending]
--   secret_eids  {eid -> true} of the indexed entries with a secret ref in a
--                keyed auth conf [index_key, unindex]
--   dirty        eid -> last item the config filter saw [mark_dirty]
-- sync_index applies dirty to the tables, or reconciles a new `values` table
-- by modifiedIndex, re-indexes secret_eids when /secrets changes, and
-- rebuilds everything after a plugin reload. resolve_pending (a lookup miss)
-- and refresh_due (a timer) commit fetched secret values.
--
-- Invariants:
--   * entry.keys[plugin] is set iff the entry is an owner of that key, and
--     kvs[plugin][key] is the node of the key's winner, the owner created last;
--   * entry.resolved[plugin] is set iff that key came from a fetched secret;
--   * a keyed secret-ref entry is in exactly one state per plugin: pending,
--     resolved (keys set), or failed (neither); resolved and failed ones
--     have due[plugin] set;
--   * a credential is indexed only while entry.parent is its consumer's entry;
--   * applying changes never yields, so no lookup sees a half-applied index.
--
-- Lifecycle of a secret-ref entry: index() queues it in pending. A lookup
-- miss fetches it and commits the key, or leaves it failed; either way it is
-- due SECRET_REFRESH_INTERVAL later. The first lookup after that starts
-- refresh_due, which commits a new value, or keeps the old one on failure.
-- An update or a delete unindexes the entry first, so its old keys leave the
-- map (fail closed), then indexes the new item, which queues its refs again.
-- A result fetched for an entry, consumer or /secrets version that changed
-- meanwhile is dropped.
--
-- It relies on the config providers: a full reload builds a new `values`
-- table, and an incremental change calls the filter before conf_version moves.
local sync_index
local mark_dirty
local plugin_count
local plugin_nodes
local plugin_kv
do
    -- beyond this many pending entries the next sync reconciles everything,
    -- which bounds the dirty set in processes that never look a consumer up
    local MAX_DIRTY = 4096
    local EMPTY = {}

    local entries = {}
    local consumer_eid = {}
    local creds_of, creds_n = {}, {}
    local plugin_eids, counts = {}, {}
    local key_attrs = {}
    local kvs = {}
    local owners = {}
    local pending, pending_n = {}, {}
    local secret_eids = {}
    local next_refresh       -- earliest due time of a secret ref, may be early
    local refreshing = false -- a refresh timer is pending or running
    local dirty, dirty_n, dirty_overflow = {}, 0, false
    local seen_values, seen_version, seen_secret_ver, seen_load_times


    -- keeps the item the provider just applied: the last one for an eid is
    -- its current value, and the providers key their values differently
    function mark_dirty(item)
        local eid = item.key
        if not eid or dirty_overflow then
            return
        end
        if not dirty[eid] then
            if dirty_n >= MAX_DIRTY then
                dirty, dirty_n, dirty_overflow = {}, 0, true
                return
            end
            dirty_n = dirty_n + 1
        end
        dirty[eid] = item
    end


    local function is_auth_plugin(name)
        local plugin_obj = plugin.get(name)
        return plugin_obj and plugin_obj.type == "auth"
    end


    local function build_node(entry, name, auth_conf)
        local src = entry.parent and entry.parent.item or entry.item
        local node = core.table.clone(src.value)
        node.modifiedIndex = src.modifiedIndex
        if entry.parent then
            node.credential_id = entry.cred_id
        end
        -- the custom_id is used to set in the request headers to the upstream.
        if node.labels then
            node.custom_id = node.labels["custom_id"]
        end
        -- Note: the id here is the key of consumer data, which
        -- is 'username' field in admin
        node.consumer_name = node.id
        node.auth_conf = auth_conf or entry.item.value.plugins[name]
        return node
    end


    local function key_node(eid, name)
        local entry = entries[eid]
        return build_node(entry, name, entry.resolved[name])
    end


    -- duplicate keys go to the entry created last, as when the providers
    -- append new items to values. The etcd create revision does not move when
    -- an entry is edited, so editing a field other than the key never moves
    -- the key to another consumer. Without one, the greatest eid wins.
    local function outranks(eid, other)
        local created = entries[eid].item.createdIndex
        local other_created = entries[other].item.createdIndex
        if created and other_created and created ~= other_created then
            return created > other_created
        end
        return eid > other
    end


    local function winner_of(eids)
        local best
        for eid in pairs(eids) do
            if not best or outranks(eid, best) then
                best = eid
            end
        end
        return best
    end


    local function add_owner(name, key, eid)
        local key_owners = owners[name][key]
        if key_owners == nil then
            owners[name][key] = eid
            kvs[name][key] = key_node(eid, name)
            return
        end

        if type(key_owners) ~= "table" then
            key_owners = {eids = {[key_owners] = true}, n = 1, winner = key_owners}
            owners[name][key] = key_owners
        end
        key_owners.eids[eid] = true
        key_owners.n = key_owners.n + 1
        if outranks(eid, key_owners.winner) then
            key_owners.winner = eid
            kvs[name][key] = key_node(eid, name)
        end
    end


    local function remove_owner(name, key, eid)
        local key_owners = owners[name][key]
        if type(key_owners) ~= "table" then
            owners[name][key] = nil
            kvs[name][key] = nil
            return
        end

        key_owners.eids[eid] = nil
        key_owners.n = key_owners.n - 1
        -- only the winner leaving needs a scan of the other owners
        if key_owners.winner == eid then
            key_owners.winner = winner_of(key_owners.eids)
            kvs[name][key] = key_node(key_owners.winner, name)
        end
        if key_owners.n == 1 then
            owners[name][key] = key_owners.winner
        end
    end


    local function schedule_refresh(entry, name)
        local due = ngx_now() + _M.SECRET_REFRESH_INTERVAL
        entry.due[name] = due
        if not next_refresh or due < next_refresh then
            next_refresh = due
        end
    end


    -- auth_conf is either the entry's own conf, free of secret refs, or a
    -- resolved copy of it
    local function commit_key(eid, entry, name, auth_conf)
        local fetched = auth_conf ~= entry.item.value.plugins[name]
        if fetched then
            schedule_refresh(entry, name)
        end

        local key_attr = key_attrs[name]
        local key_value = auth_conf[key_attr]
        -- fail closed: skip if the credential is unset or an unresolved secret ref,
        -- else a client could auth with the literal $ENV://... reference string
        if key_value == nil then
            core.log.error("missing consumer auth credential '", key_attr,
                           "', skipping consumer: ", entry.name)
            return
        end
        if fetched then
            if secret.has_secret_ref(auth_conf) then
                core.log.error("failed to resolve secret reference in consumer auth ",
                               "credential, skipping consumer: ", entry.name)
                return
            end
            entry.resolved[name] = auth_conf
        end

        entry.keys[name] = key_value
        add_owner(name, key_value, eid)
    end


    local function index_key(eid, entry, name)
        local auth_conf = entry.item.value.plugins[name]
        if not secret.has_secret_ref(auth_conf) then
            commit_key(eid, entry, name, auth_conf)
            return
        end

        secret_eids[eid] = true
        local queued = pending[name]
        if not queued[eid] then
            queued[eid] = true
            pending_n[name] = pending_n[name] + 1
        end
    end


    local function index(eid, entry)
        if entry.cred_id and not entry.parent then
            return
        end

        entry.indexed = true
        for name in pairs(entry.item.value.plugins or EMPTY) do
            if is_auth_plugin(name) then
                local eids = plugin_eids[name]
                if not eids then
                    eids = {}
                    plugin_eids[name] = eids
                end
                eids[eid] = true
                counts[name] = (counts[name] or 0) + 1

                if key_attrs[name] then
                    index_key(eid, entry, name)
                end
            end
        end
    end


    -- removes the old keys before anything is re-resolved (fail closed)
    local function unindex(eid, entry)
        if not entry.indexed then
            return
        end

        entry.indexed = false
        for name in pairs(entry.item.value.plugins or EMPTY) do
            local eids = plugin_eids[name]
            if eids and eids[eid] then
                eids[eid] = nil
                counts[name] = counts[name] - 1

                local key = entry.keys[name]
                if key ~= nil then
                    remove_owner(name, key, eid)
                end
                if pending[name] and pending[name][eid] then
                    pending[name][eid] = nil
                    pending_n[name] = pending_n[name] - 1
                end
            end
        end
        entry.keys = {}
        entry.resolved = {}
        entry.due = {}
        secret_eids[eid] = nil
    end


    local function relink_credentials(consumer_name, parent)
        for eid in pairs(creds_of[consumer_name] or EMPTY) do
            local entry = entries[eid]
            unindex(eid, entry)
            entry.parent = parent
            index(eid, entry)
        end
    end


    local function apply(eid, item)
        local old = entries[eid]
        if old then
            unindex(eid, old)
            entries[eid] = nil
            if not item then
                if old.cred_id then
                    creds_of[old.name][eid] = nil
                    creds_n[old.name] = creds_n[old.name] - 1
                    if creds_n[old.name] == 0 then
                        creds_of[old.name], creds_n[old.name] = nil, nil
                    end
                else
                    consumer_eid[old.name] = nil
                    relink_credentials(old.name, nil)
                end
                return
            end
        end

        if not item then
            return
        end

        local entry = {item = item, keys = {}, resolved = {}, due = {}}
        if is_credential_etcd_key(eid) then
            entry.name = get_consumer_name_from_credential_etcd_key(eid)
            entry.cred_id = get_credential_id_from_etcd_key(eid)
            local creds = creds_of[entry.name]
            if not creds then
                creds = {}
                creds_of[entry.name], creds_n[entry.name] = creds, 0
            end
            if not creds[eid] then
                creds[eid] = true
                creds_n[entry.name] = creds_n[entry.name] + 1
            end

            local parent_eid = consumer_eid[entry.name]
            entry.parent = parent_eid and entries[parent_eid]
            if not entry.parent then
                -- indexed once its consumer arrives
                core.log.warn("credential without its consumer, credential key: ",
                              eid, ", consumer name: ", entry.name)
            end
            entries[eid] = entry
            index(eid, entry)
        else
            entry.name = item.value.id
            consumer_eid[entry.name] = eid
            entries[eid] = entry
            index(eid, entry)
            relink_credentials(entry.name, entry)
        end
    end


    -- changed: eid -> current item, or false when the entry is gone.
    -- Consumers go first so that their credentials find them.
    local function apply_changes(changed)
        local creds = {}
        for eid, item in pairs(changed) do
            if is_credential_etcd_key(eid) then
                creds[eid] = item
            else
                apply(eid, item or nil)
            end
        end
        for eid, item in pairs(creds) do
            apply(eid, item or nil)
        end
    end


    -- a new values table (first load or a full reload): compare by modifiedIndex
    local function reconcile(values)
        local current = {}
        for _, item in ipairs(values) do
            if type(item) == "table" and item.key then
                current[item.key] = item
            end
        end

        local changed = {}
        for eid, item in pairs(current) do
            local entry = entries[eid]
            if not entry or entry.item.modifiedIndex ~= item.modifiedIndex then
                changed[eid] = item
            end
        end
        for eid in pairs(entries) do
            if not current[eid] then
                changed[eid] = false
            end
        end

        apply_changes(changed)
    end


    local function process_dirty(items)
        local changed = {}
        for eid, item in pairs(items) do
            changed[eid] = type(item.value) == "table" and item
        end

        apply_changes(changed)
    end


    -- a plugin reload changes which plugins are auth plugins, so everything
    -- is derived again from scratch
    local function reset()
        entries, consumer_eid, creds_of, creds_n = {}, {}, {}, {}
        plugin_eids, counts, key_attrs = {}, {}, {}
        kvs, owners, pending, pending_n, secret_eids = {}, {}, {}, {}, {}
        next_refresh = nil
    end


    local function secret_version()
        local _, ver = secret.secrets()
        return ver or ""
    end


    local resolve_pending
    local start_refresh

    local function build_kv(name, key_attr)
        key_attrs[name] = key_attr
        owners[name], pending[name], pending_n[name] = {}, {}, 0
        -- a lookup that misses resolves the plugin's queued secret refs
        -- and looks the key up once more
        kvs[name] = setmetatable({}, {
            __index = function (_, key)
                if not resolve_pending(name) then
                    return nil
                end
                sync_index()
                -- a plugin reload while resolving drops the map until the next lookup
                local kv = kvs[name]
                return kv and rawget(kv, key)
            end
        })
        for eid in pairs(plugin_eids[name] or EMPTY) do
            local entry = entries[eid]
            entry.keys[name] = nil
            entry.resolved[name] = nil
            entry.due[name] = nil
            index_key(eid, entry, name)
        end
    end


    -- Brings the index up to the current consumers and secrets config.
    -- Never yields.
    function sync_index(name, key_attr)
        local values = consumers and consumers.values
        local version = consumers and consumers.conf_version
        local secret_ver = secret_version()
        local load_times = plugin.load_times
        if values ~= seen_values or version ~= seen_version
           or secret_ver ~= seen_secret_ver or load_times ~= seen_load_times
        then
            local dirty_items, overflow = dirty, dirty_overflow
            dirty, dirty_n, dirty_overflow = {}, 0, false

            if load_times ~= seen_load_times then
                reset()
                reconcile(values or EMPTY)
            elseif overflow or values ~= seen_values then
                reconcile(values or EMPTY)
            elseif version ~= seen_version then
                process_dirty(dirty_items)
            end

            if secret_ver ~= seen_secret_ver then
                local eids = {}
                for eid in pairs(secret_eids) do
                    eids[eid] = true
                end
                for eid in pairs(eids) do
                    local entry = entries[eid]
                    unindex(eid, entry)
                    index(eid, entry)
                end
            end

            seen_values, seen_version, seen_secret_ver = values, version, secret_ver
            seen_load_times = load_times
        end

        if name and key_attrs[name] ~= key_attr then
            build_kv(name, key_attr)
        end

        if next_refresh and not refreshing and ngx_now() >= next_refresh then
            start_refresh()
        end
    end


    -- Resolves the plugin's queued secret refs. A result is kept only if the
    -- entry, its consumer and the secrets config are still the ones it was
    -- fetched for. Returns false when nothing was queued.
    function resolve_pending(name)
        if (pending_n[name] or 0) == 0 then
            return false
        end

        local queued = pending[name]

        local jobs, n = {}, 0
        for eid in pairs(queued) do
            local entry = entries[eid]
            n = n + 1
            jobs[n] = {eid = eid, entry = entry, parent = entry.parent}
        end

        for i = 1, n do
            local job = jobs[i]
            local eid, entry = job.eid, job.entry
            -- skips what a concurrent lookup already resolved
            if pending[name] == queued and queued[eid] then
                local secret_ver = secret_version()
                -- may yield on a secret backend
                local auth_conf = secret.fetch_secrets(entry.item.value.plugins[name], false)
                if pending[name] == queued and queued[eid]
                   and entries[eid] == entry and entry.parent == job.parent
                   and secret_version() == secret_ver
                then
                    queued[eid] = nil
                    pending_n[name] = pending_n[name] - 1
                    commit_key(eid, entry, name, auth_conf)
                end
            end
        end
        return true
    end


    -- Fetches again the secret refs that are due. Like a miss, it keeps a
    -- result only if the entry, its consumer and the secrets config are
    -- unchanged; unlike a config change, a failure keeps the old value.
    local function refresh_due()
        sync_index()
        local now = ngx_now()
        local jobs, n = {}, 0
        for eid in pairs(secret_eids) do
            local entry = entries[eid]
            for name, due in pairs(entry.due) do
                if due <= now then
                    n = n + 1
                    jobs[n] = {eid = eid, entry = entry, parent = entry.parent, name = name,
                               due = due, resolved = entry.resolved[name]}
                end
            end
        end

        for i = 1, n do
            local job = jobs[i]
            local eid, entry, name = job.eid, job.entry, job.name
            local secret_ver = secret_version()
            -- may yield on a secret backend
            local auth_conf = secret.fetch_secrets(entry.item.value.plugins[name], false)
            sync_index()
            if entries[eid] == entry and entry.parent == job.parent
               and entry.due[name] == job.due and entry.resolved[name] == job.resolved
               and secret_version() == secret_ver
            then
                local key = entry.keys[name]
                if key ~= nil and (auth_conf[key_attrs[name]] == nil
                                   or secret.has_secret_ref(auth_conf))
                then
                    core.log.error("failed to refresh secret reference in consumer auth ",
                                   "credential, keeping the previous value: ", entry.name)
                    schedule_refresh(entry, name)
                else
                    if key ~= nil then
                        remove_owner(name, key, eid)
                    end
                    -- indexes an entry whose earlier resolution failed
                    commit_key(eid, entry, name, auth_conf)
                end
            end
        end

        next_refresh = nil
        for eid in pairs(secret_eids) do
            for _, due in pairs(entries[eid].due) do
                if not next_refresh or due < next_refresh then
                    next_refresh = due
                end
            end
        end
    end


    local function refresh(premature)
        if not premature then
            local ok, err = pcall(refresh_due)
            if not ok then
                core.log.error("failed to refresh consumer secret references: ", err)
            end
        end
        refreshing = false
    end


    function start_refresh()
        refreshing = true
        local ok, err = ngx_timer_at(0, refresh)
        if not ok then
            refreshing = false
            core.log.error("failed to start the consumer secret refresh: ", err)
        end
    end


    function plugin_count(name)
        return counts[name] or 0
    end


    function plugin_nodes(name)
        local nodes, len = {}, 0
        for eid in pairs(plugin_eids[name] or EMPTY) do
            len = len + 1
            nodes[len] = build_node(entries[eid], name)
        end
        return nodes, len
    end


    function plugin_kv(name)
        return kvs[name]
    end
end

_M.filter_consumers_list = filter_consumers_list

function _M.get_consumer_key_from_credential_key(key)
    local uri_segs = core.utils.split_uri(key)
    return "/consumers/" .. uri_segs[3]
end

local plugin_conf_mt
do
    -- nodes and len are materialized on first access, for the custom
    -- plugins that still read them
    local conf_plugin_name = setmetatable({}, {__mode = "k"})

    plugin_conf_mt = {
        __index = function (conf, field)
            if field ~= "nodes" and field ~= "len" then
                return nil
            end
            local nodes, len = plugin_nodes(conf_plugin_name[conf])
            rawset(conf, "nodes", nodes)
            rawset(conf, "len", len)
            return rawget(conf, field)
        end
    }

    local plugin_confs = {}

    function _M.plugin(plugin_name)
        sync_index()
        if plugin_count(plugin_name) == 0 then
            return nil
        end

        local conf = plugin_confs[plugin_name]
        if not conf or conf.conf_version ~= consumers.conf_version then
            conf = setmetatable({conf_version = consumers.conf_version}, plugin_conf_mt)
            conf_plugin_name[conf] = plugin_name
            plugin_confs[plugin_name] = conf
        end
        return conf
    end
end

function _M.consumers_conf(plugin_name)
    return _M.plugin(plugin_name)
end


-- attach chosen consumer to the ctx, used in auth plugin
function _M.attach_consumer(ctx, consumer, conf)
    ctx.consumer = consumer
    ctx.consumer_name = consumer.consumer_name
    ctx.consumer_group_id = consumer.group_id
    ctx.consumer_ver = conf.conf_version

    core.request.set_header(ctx, "X-Consumer-Username", consumer.username)
    core.request.set_header(ctx, "X-Credential-Identifier", consumer.credential_id)
    core.request.set_header(ctx, "X-Consumer-Custom-ID", consumer.custom_id)
end


function _M.consumers()
    if not consumers then
        return nil, nil
    end

    return filter_consumers_list(consumers.values), consumers.conf_version
end


-- A key missing from the returned map makes it resolve the plugin's queued
-- secret refs first, so index it with the key a request presents.
function _M.consumers_kv(plugin_name, consumer_conf, key_attr)
    sync_index(plugin_name, key_attr)
    return plugin_kv(plugin_name)
end


function _M.find_consumer(plugin_name, key, key_value)
    local consumer
    local consumer_conf
    consumer_conf = _M.plugin(plugin_name)
    if not consumer_conf then
        return nil, nil, "Missing related consumer"
    end
    local consumers = _M.consumers_kv(plugin_name, consumer_conf, key)
    consumer = consumers[key_value]
    return consumer, consumer_conf
end


-- The auth plugins below match the consumer by a unique key attribute, which is
-- the attribute that find_consumer() is called with at runtime. Duplicating such
-- keys across consumers/credentials makes the runtime matching ambiguous: the
-- last loaded consumer silently wins.
local plugin_unique_key_attrs = {
    ["key-auth"]   = "key",
    ["basic-auth"] = "username",
    ["jwt-auth"]   = "key",
    ["hmac-auth"]  = "key_id",
    ["ldap-auth"]  = "user_dn",
    ["ldap-auth-advanced"] = "user_dn",
}


local function get_auth_unique_keys(plugins_conf)
    local keys
    for plugin_name, plugin_conf in pairs(plugins_conf) do
        local key_attr = plugin_unique_key_attrs[plugin_name]
        if key_attr and type(plugin_conf) == "table" then
            local key_value = plugin_conf[key_attr]
            if type(key_value) == "string" then
                if secret.is_secret_ref(key_value) then
                    core.log.info("skip duplicate check for the ", key_attr,
                                  " of plugin ", plugin_name,
                                  ": secret reference cannot be resolved at write time")
                else
                    keys = keys or {}
                    keys[plugin_name] = key_value
                end
            end
        end
    end

    return keys
end


-- Reject the write when an auth plugin key in plugins_conf is already used by
-- another consumer or credential, since the runtime consumer matching can not
-- distinguish them.
--
-- The lookup goes through find_consumer(), i.e. the consumer data that this
-- process has already watched and synced from etcd -- the same view the
-- runtime uses for auth matching -- instead of pulling the full /consumers
-- range from etcd on every admin write. The tradeoff is that the local view
-- may lag the latest writes by one sync cycle, so a duplicate written moments
-- earlier can slip through under rapid successive or concurrent writes. This
-- is accepted: the check is best-effort protection against misconfiguration,
-- and the authoritative behavior at runtime remains last-loaded-wins.
--
-- When writing a consumer, consumer_name is its username and credential_id is
-- nil: a key owned by the consumer itself (inline or by its credentials) is
-- not treated as a duplicate. When writing a credential, both consumer_name
-- and credential_id are set: only the credential itself is skipped.
function _M.check_duplicate_key(plugins_conf, consumer_name, credential_id)
    if not plugins_conf then
        return true
    end

    -- the /consumers watcher may not be initialized yet, e.g. the write
    -- arrives right after the worker starts: degrade to allow, consistent
    -- with the best-effort nature of this check
    if not consumers then
        return true
    end

    local in_keys = get_auth_unique_keys(plugins_conf)
    if not in_keys then
        return true
    end

    -- the credential id may come from the request payload as a number, while
    -- the cached credential_id is taken from the etcd key as a string
    if credential_id then
        credential_id = tostring(credential_id)
    end

    for plugin_name, key_value in pairs(in_keys) do
        local key_attr = plugin_unique_key_attrs[plugin_name]
        local owner = _M.find_consumer(plugin_name, key_attr, key_value)
        if owner then
            local is_self
            if credential_id then
                -- a credential does not conflict with itself
                is_self = owner.consumer_name == consumer_name
                          and owner.credential_id == credential_id
            else
                -- a consumer does not conflict with itself or its own credentials
                is_self = owner.consumer_name == consumer_name
            end

            if not is_self then
                local owner_desc
                if owner.credential_id then
                    owner_desc = "credential: " .. owner.credential_id ..
                                 " of consumer: " .. owner.consumer_name
                else
                    owner_desc = "consumer: " .. owner.consumer_name
                end
                return nil, "duplicate " .. key_attr .. " of plugin " .. plugin_name
                            .. " found with " .. owner_desc
            end
        end
    end

    return true
end


local function check_consumer(consumer, key)
    local data_valid
    local err
    if is_credential_etcd_key(key) then
        data_valid, err = check_schema(core.schema.credential, consumer)
    else
        data_valid, err = check_schema(core.schema.consumer, consumer)
    end
    if not data_valid then
        return data_valid, err
    end

    return plugin_checker(consumer, core.schema.TYPE_CONSUMER)
end


local function filter(consumer)
    if not consumer.value or not consumer.value.plugins then
        return
    end
    plugin.set_plugins_meta_parent(consumer.value.plugins, consumer)
end


function _M.init_worker()
    local err
    local cfg = {
        automatic = true,
        checker = check_consumer,
        filter = function (item)
            mark_dirty(item)
            filter(item)
        end
    }

    consumers, err = core.config.new("/consumers", cfg)
    if not consumers then
        error("failed to create etcd instance for fetching consumers: " .. err)
        return
    end
end

local function get_anonymous_consumer_from_local_cache(name)
    local anon_consumer_raw = consumers:get(name)

    if not anon_consumer_raw or not anon_consumer_raw.value or
    not anon_consumer_raw.value.id or not anon_consumer_raw.modifiedIndex then
        return nil, nil, "failed to get anonymous consumer " .. name
    end

    -- make structure of anon_consumer similar to that of consumer_mod.consumers_kv's response
    local anon_consumer = anon_consumer_raw.value
    anon_consumer.consumer_name = anon_consumer_raw.value.id
    anon_consumer.modifiedIndex = anon_consumer_raw.modifiedIndex

    local anon_consumer_conf = {
        conf_version = anon_consumer_raw.modifiedIndex
    }

    return anon_consumer, anon_consumer_conf
end


function _M.get_anonymous_consumer(name)
    local anon_consumer, anon_consumer_conf, err
    anon_consumer, anon_consumer_conf, err = get_anonymous_consumer_from_local_cache(name)

    return anon_consumer, anon_consumer_conf, err
end


return _M
