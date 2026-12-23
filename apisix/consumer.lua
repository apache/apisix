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
local consumer_index = require("apisix.consumer_index")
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
local pcall          = pcall
local min            = math.min
local ngx_now        = ngx.now
local timer_at       = ngx.timer.at
local consumers
local index


local _M = {
    version = 0.3,
}

local consumers_count_for_lrucache = core.table.try_read_attr(config_local.local_conf(),
                                        "apisix", "lru", "consumer", "count")
if not consumers_count_for_lrucache then
    consumers_count_for_lrucache = 4096
end
core.log.info("consumer lrucache count: ", consumers_count_for_lrucache)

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

local function is_credential_etcd_key(key)
    if not key then
        return false
    end

    local uri_segs = core.utils.split_uri(remove_etcd_prefix(key))
    return uri_segs[2] == "consumers" and uri_segs[4] == "credentials"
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

local consumers_id_lrucache = core.lrucache.new({
    count = consumers_count_for_lrucache
})


local function build_consumer(parent, credential_id, plugin_config)
    local consumer = core.table.clone(parent.value)
    consumer.modifiedIndex = parent.modifiedIndex
    consumer.credential_id = credential_id
    consumer.consumer_name = consumer.id
    if consumer.labels then
        consumer.custom_id = consumer.labels["custom_id"]
    end
    consumer.auth_conf = core.table.deepcopy(plugin_config)
    return {consumer = consumer, has_refs = secret.has_secret_ref(plugin_config)}
end


local function construct_consumer_data(val, name, plugin_config)
    local id = val.value.id
    local username, credential_id = tostring(id):match("^([^/]+)/credentials/([^/]+)$")
    local parent, version = val, val.modifiedIndex
    if username then
        parent = consumers:get(username)
        if not parent then
            return nil, "missing consumer for credential " .. id
        end
        version = version .. "#" .. parent.modifiedIndex
    end

    local entry = consumers_id_lrucache(id .. "#" .. name, version, build_consumer,
                                       parent, credential_id, plugin_config)
    return entry.consumer, nil, entry.has_refs
end


-- the consumer lookup map of each plugin, see lookup_map
local maps = {}


local function plugin_consumer()
    local plugins = {}

    if consumers.values == nil then
        return plugins
    end

    -- consumers.values is the list that got from etcd by prefix key {etcd_prefix}/consumers.
    -- So it contains consumers and credentials.
    -- The val in the for-loop may be a Consumer or a Credential.
    for _, val in ipairs(consumers.values) do
        if type(val) ~= "table" then
            goto CONTINUE
        end

        for name, config in pairs(val.value.plugins or {}) do
            local plugin_obj = plugin.get(name)
            if plugin_obj and plugin_obj.type == "auth" then
                if not plugins[name] then
                    plugins[name] = {
                        nodes = {},
                        len = 0,
                        conf_version = consumers.conf_version
                    }
                end

                local consumer, err = construct_consumer_data(val, name, config)
                if not consumer then
                    core.log.error("failed to construct consumer data for plugin ",
                                   name, ": ", err)
                    goto CONTINUE
                end

                plugins[name].len = plugins[name].len + 1
                core.table.insert(plugins[name].nodes, plugins[name].len,
                                    consumer)
            end
        end

        ::CONTINUE::
    end


    -- a plugin without consumers drops its map and the secrets resolved in it
    for name in pairs(maps) do
        if not plugins[name] then
            maps[name] = nil
        end
    end
    return plugins
end


_M.filter_consumers_list = filter_consumers_list

function _M.get_consumer_key_from_credential_key(key)
    local uri_segs = core.utils.split_uri(key)
    return "/consumers/" .. uri_segs[3]
end

function _M.plugin(plugin_name)
    local plugin_conf = core.lrucache.global("/consumers",
                            consumers.conf_version, plugin_consumer)
    return plugin_conf[plugin_name]
end

function _M.consumers_conf(plugin_name)
    return _M.plugin(plugin_name)
end


-- request headers attach_consumer always sets
_M.attach_headers = {"X-Consumer-Username", "X-Credential-Identifier", "X-Consumer-Custom-ID"}


-- attach chosen consumer to the ctx, used in auth plugin
function _M.attach_consumer(ctx, consumer, conf)
    ctx.consumer = consumer
    ctx.consumer_name = consumer.consumer_name
    ctx.consumer_group_id = consumer.group_id
    ctx.consumer_ver = conf.conf_version

    core.request.clear_header(ctx, "X-Consumer-Username")
    core.request.clear_header(ctx, "X-Credential-Identifier")
    core.request.clear_header(ctx, "X-Consumer-Custom-ID")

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


-- The lookup map of each plugin, see lookup_map. Every build of a map takes an
-- attempt number before it can yield, and a build publishes its map and its
-- retry state only if no build that started after it has published, so a
-- build that finishes late with older secret values never replaces a newer
-- map.
local MAX_RETRY_INTERVAL = 60
-- a timer can be dropped uncalled, so a rebuild is scheduled again after this
local RESCHEDULE_INTERVAL = 1
local TIMER_FAILURE_LOG_INTERVAL = 60


local function map_state(plugin_name)
    local state = maps[plugin_name]
    if not state then
        state = {attempt = 0, published = 0}
        maps[plugin_name] = state
    end
    return state
end


local create_consume_cache
do
    local consumer_lrucache = core.lrucache.new({
            count = consumers_count_for_lrucache
        })

-- returns the resolved copy, or nil and a copy that is not cached: one that
-- failed to resolve, or one of a build that is no longer the latest started
local function fill_consumer_secret(consumer, reads, state, attempt)
    local new_consumer = core.table.clone(consumer)
    new_consumer.auth_conf = secret.fetch_secrets(new_consumer.auth_conf, false, reads)
    if secret.has_secret_ref(new_consumer.auth_conf) or attempt ~= state.attempt then
        return nil, new_consumer
    end
    return new_consumer
end


local function resolve_consumer(consumer, reads, state, attempt)
    local new_consumer, uncached = consumer_lrucache(consumer, nil, fill_consumer_secret,
                                                     consumer, reads, state, attempt)
    return new_consumer or uncached
end


-- returns the map, and whether every consumer was resolved
function create_consume_cache(consumers_conf, key_attr, state, attempt)
    local consumer_names = {}
    -- the consumers of one rebuild share the reads of their secrets
    local reads = secret.new_read_context()

    local nodes = consumers_conf.nodes
    local resolved = {}
    for i, consumer in ipairs(nodes) do
        resolved[i] = resolve_consumer(consumer, reads, state, attempt)
    end
    -- a consumer that failed tries again once the others are resolved: the read
    -- it failed on may have succeeded for another consumer since, or is tried
    -- once more now
    for i, consumer in ipairs(nodes) do
        if secret.has_secret_ref(resolved[i].auth_conf) then
            resolved[i] = resolve_consumer(consumer, reads, state, attempt)
        end
    end

    local complete = true
    for _, new_consumer in ipairs(resolved) do
        local key_value = new_consumer.auth_conf[key_attr]
        -- fail closed: skip if the credential is unset or an unresolved secret ref,
        -- else a client could auth with the literal $ENV://... reference string
        if key_value == nil then
            core.log.error("missing consumer auth credential '", key_attr,
                           "', skipping consumer: ", new_consumer.consumer_name)

        elseif secret.has_secret_ref(new_consumer.auth_conf) then
            core.log.error("failed to resolve secret reference in consumer auth ",
                           "credential, skipping consumer: ", new_consumer.consumer_name)
            complete = false

        else
            consumer_names[key_value] = new_consumer
        end
    end

    return consumer_names, complete
end

end


-- A map built while the secrets of a consumer failed to resolve is rebuilt in
-- the background after a retry deadline, which starts at 1 second and doubles,
-- up to 60 seconds, on each background rebuild that still fails. The builds on
-- requests, which run concurrently on the first lookups of a version, start it
-- afresh.
local function set_retry(state, complete, background)
    if complete then
        state.interval = nil
        state.deadline = nil
        return
    end

    if background and state.interval then
        state.interval = min(state.interval * 2, MAX_RETRY_INTERVAL)
    else
        state.interval = 1
    end
    state.deadline = ngx_now() + state.interval
end


local function build_map(state, version, consumers_conf, key_attr, background)
    state.attempt = state.attempt + 1
    local attempt = state.attempt

    local map, complete = create_consume_cache(consumers_conf, key_attr, state, attempt)
    -- a background rebuild of a version that a newer one has replaced retires
    if attempt > state.published and not (background and state.version ~= version) then
        state.published = attempt
        state.map = map
        state.version = version
        set_retry(state, complete, background)
    elseif state.version == version then
        return state.map
    end
    return map
end


local function rebuild_in_background(premature, state, version, consumers_conf, key_attr)
    -- another rebuild may have run since this one was scheduled
    if premature or state.rebuilding or state.version ~= version
       or not state.deadline or state.deadline > ngx_now() then
        return
    end

    -- mark the run here, not when its timer is created: a timer that fires
    -- while running timers or connections are exhausted is dropped uncalled
    state.rebuilding = true
    local ok, err = pcall(build_map, state, version, consumers_conf, key_attr, true)
    state.rebuilding = nil
    if not ok then
        core.log.error("failed to rebuild the consumer lookup map: ", err)
        if state.version == version then
            set_retry(state, false, true)
        end
    end
end


local function log_timer_failure(state, err, now)
    state.timer_failures = (state.timer_failures or 0) + 1
    if state.timer_failure_logged_at
       and now - state.timer_failure_logged_at < TIMER_FAILURE_LOG_INTERVAL then
        return
    end

    core.log.warn("failed to create the timer to rebuild the consumer lookup map ",
                  state.timer_failures, " time(s) since the last report: ", err)
    state.timer_failure_logged_at = now
    state.timer_failures = 0
end


-- Returns the lookup map of `version`, building it on the first lookup. Once
-- the retry deadline of an incomplete map expires, a timer rebuilds it while
-- the lookups keep the current map.
local function lookup_map(plugin_name, version, consumers_conf, key_attr)
    local state = map_state(plugin_name)
    if state.version ~= version or not state.map then
        return build_map(state, version, consumers_conf, key_attr)
    end

    local now = ngx_now()
    if state.deadline and state.deadline <= now and not state.rebuilding
       and not (state.scheduled_at and now - state.scheduled_at < RESCHEDULE_INTERVAL) then
        state.scheduled_at = now
        local ok, err = timer_at(0, rebuild_in_background, state, version,
                                 consumers_conf, key_attr)
        if not ok then
            log_timer_failure(state, err, now)
        end
    end
    return state.map
end


function _M.consumers_kv(plugin_name, consumer_conf, key_attr)
    return lookup_map(plugin_name, consumer_conf.conf_version, consumer_conf, key_attr)
end


-- Consumers of find_consumer normally need only the version for attach_consumer.
-- Materialize the full list only for callers that explicitly read nodes or len.
local lookup_confs = {}
local function lookup_conf(name)
    local version = consumers.conf_version
    local conf = lookup_confs[name]
    if not conf or conf.conf_version ~= version then
        conf = setmetatable({conf_version = version}, {
            __index = function (_, field)
                if (field == "nodes" or field == "len") and version == consumers.conf_version then
                    local conf = _M.plugin(name)
                    return conf and conf[field]
                end
            end
        })
        lookup_confs[name] = conf
    end
    return conf
end


local function get_by_id(name, id)
    local item = consumers:get(id)
    local consumer, _, has_refs = construct_consumer_data(item, name, item.value.plugins[name])
    if not consumer or not has_refs then
        return consumer
    end

    -- Resolve only this candidate. The shared secret cache owns expiry,
    -- negative caching and invalidation on changes to /secrets.
    local _, version = secret.secrets()
    local resolved = core.table.clone(consumer)
    resolved.auth_conf = secret.fetch_secrets(consumer.auth_conf, true)
    local _, current = secret.secrets()
    if current ~= version then
        return nil, true
    end
    if secret.has_secret_ref(resolved.auth_conf) then
        core.log.error("failed to resolve secret reference in consumer auth ",
                       "credential, skipping consumer: ", consumer.consumer_name)
        return nil
    end
    return resolved
end


local function find_indexed(name, key_value, retry)
    local ids, count = consumer_index.lookup(index, name, key_value)
    if not count then
        return nil, nil, nil
    end
    local obj = plugin.get(name)
    if count == 0 or not obj or obj.type ~= "auth" then
        return nil, nil, "Missing related consumer"
    end

    local conf = lookup_conf(name)
    if ids then
        for _, id in ipairs(ids) do
            local consumer, changed = get_by_id(name, id)
            -- A secret provider may yield across a watch update. Repeat the
            -- lookup once using the new order and the new configuration.
            if changed or conf.conf_version ~= consumers.conf_version then
                if retry then
                    return find_indexed(name, key_value, false)
                end
                return nil, nil, "Consumer configuration changed during lookup"
            end
            if consumer then
                return consumer, conf
            end
        end
    end
    return nil, conf
end


function _M.find_consumer(plugin_name, key, key_value)
    if index and key and consumer_index.fields[plugin_name] == key then
        local consumer, conf, err = find_indexed(plugin_name, key_value, true)
        if conf or err then
            return consumer, conf, err
        end
    end

    local consumer_conf = _M.plugin(plugin_name)
    if not consumer_conf then
        return nil, nil, "Missing related consumer"
    end
    local consumers = _M.consumers_kv(plugin_name, consumer_conf, key)
    return consumers[key_value], consumer_conf
end


-- The auth plugins below match the consumer by a unique key attribute, which is
-- the attribute that find_consumer() is called with at runtime. Duplicate
-- keys make the runtime matching ambiguous. The literal-key index prefers
-- the most recently modified valid entry. The full map uses load order.
local plugin_unique_key_attrs = core.table.clone(consumer_index.fields)
plugin_unique_key_attrs["ldap-auth"] = "user_dn"
plugin_unique_key_attrs["ldap-auth-advanced"] = "user_dn"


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
-- is accepted: the check is best-effort protection against misconfiguration.
-- The runtime lookup decides which entry wins if duplicate keys exist.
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
    if index then
        -- Delete events have no value. Keep the relative path for credentials.
        local id = consumer.value and consumer.value.id
                   or string_sub(consumer.key, #consumers.key + 2)
        consumer_index.changed(index, id)
    end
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
        filter = filter
    }

    index = nil
    consumers, err = core.config.new("/consumers", cfg)
    if not consumers then
        error("failed to create etcd instance for fetching consumers: " .. err)
        return
    end
    index = consumer_index.new(consumers, consumers_count_for_lrucache)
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
