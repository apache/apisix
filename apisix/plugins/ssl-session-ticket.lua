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

--- Source adapter of the business TLS session ticket keys.
--
-- The plugin is configured only through its plugin metadata and has no request
-- phase. In both the HTTP and the Stream subsystems it watches the record,
-- validates and decrypts it on its own and publishes the result to the neutral
-- state (apisix.session_ticket.state). It never calls the SSL layer.

local core   = require("apisix.core")
local plugin = require("apisix.plugin")
local timers = require("apisix.timers")
local state  = require("apisix.session_ticket.state")
local status = require("apisix.session_ticket.status")
local record = require("apisix.plugins.ssl-session-ticket.record")
local generator = require("apisix.plugins.ssl-session-ticket.generator")
local ngx    = ngx
local type   = type
local ipairs = ipairs
local tonumber = tonumber


local plugin_name = record.name
local timer_name = "plugin#" .. plugin_name
local generator_timer_name = "plugin#" .. plugin_name .. "#generator"
-- how often an unchanged publishing failure is logged again
local FAILURE_LOG_INTERVAL = 60
local REVOKE_RETRY_INTERVAL = 1


local schema = {
    type = "object",
    properties = {},
}


local _M = {
    version = 0.1,
    priority = 1095,
    name = plugin_name,
    schema = schema,
    metadata_schema = record.metadata_schema,
    scope = "global",
    -- the record decrypts each key with the keyring until one gives a valid
    -- key, which the decryption of the config watcher, at the first valid
    -- padding, does not
    keep_marked_metadata = true,
}


function _M.check_schema(conf, schema_type)
    if schema_type == core.schema.TYPE_METADATA then
        -- A stored record also carries the `origin` envelope that only APISIX
        -- writes, and it is validated where it is consumed (see sync) rather
        -- than here: a record rejected here would be dropped by the config
        -- watcher, which also logs its value, and the previous keys would stay
        -- in use instead of being reported as unavailable. The Admin API checks
        -- the request body on its own.
        if type(conf) ~= "table" then
            return false, "invalid configuration"
        end

        return true
    end

    return false, "the plugin can only be configured with its plugin metadata"
end


local function weak_keyring_warning(context)
    for _, warning in ipairs(status.keyring_warnings()) do
        if warning == "encryption_disabled" then
            core.log.warn(context, ": apisix.data_encryption.enable_encrypt_fields is false, ",
                          "the TLS session ticket keys cannot be stored")
        else
            core.log.warn(context, ": apisix.data_encryption.keyring holds a public ",
                          "example key, configure a private keyring to store the ",
                          "TLS session ticket keys")
        end
    end
end


-- the latest revision the config watcher has caught up with: a record that is
-- absent is absent as of this revision; 0 until anything has been loaded
local function observed_revision(metadatas)
    if core.config.type == "etcd" then
        return metadatas.prev_index or 0
    end

    -- standalone: the configuration version; xds keeps its version as a
    -- string, which may not be a number: nothing is published then
    return tonumber(metadatas.conf_version) or 0
end


-- generated keys expire without the record changing, see the generator
local function is_expired(value)
    local origin = type(value) == "table" and value.origin
    if type(origin) ~= "table" or origin.source ~= "generated" then
        return false
    end

    local expires_at = tonumber(origin.expires_at)
    return expires_at ~= nil and ngx.time() >= expires_at
end


local function to_candidate(value, revision, expired)
    if value == nil then
        return {state = "empty", record = false, revision = revision}
    end

    local standalone = core.config.type ~= "etcd"
    local rec, err = record.parse(value, {standalone = standalone})
    if not rec then
        return {state = "unavailable", record = true, revision = revision, error = err}
    end

    if expired and not rec.disabled then
        return {state = "unavailable", record = true, revision = revision,
                error = "the generated keys are not rotated any more, they have expired"}
    end

    local disabled = rec.disabled
    if standalone then
        -- nothing rewrites a standalone record, the local policy decides
        local policy = record.policy()
        disabled = disabled or not (policy and policy.enabled)
    end

    if disabled or #rec.keys == 0 then
        return {
            state = "empty",
            record = true,
            revision = revision,
            source = rec.source,
            disabled = disabled,
        }
    end

    return {
        state = "ready",
        record = true,
        revision = revision,
        source = rec.source,
        disabled = false,
        keys = rec.keys,
    }
end


-- what this process published last, so that an unchanged tick costs a single
-- read of the control record
local last_value
local last_revision
local last_expired = false
local last_ok = false
local last_err
local last_err_at = 0
-- standalone: the configuration version last loaded and its load order
local loaded_version
local loaded_order
-- unloaded by a reload of the plugin list
local retired = false


-- the same failure is logged at most once per FAILURE_LOG_INTERVAL
local function sync_failed(msg, err)
    last_ok = false
    local now = ngx.now()
    if err ~= last_err or now - last_err_at >= FAILURE_LOG_INTERVAL then
        core.log.error(msg, ": ", err)
        last_err = err
        last_err_at = now
    end
end


-- a file that can not be read is not current: nothing is ordered until it is
local function is_current_file(version)
    return core.config.file_version() == version
end


-- checked again with the writer lock held: the plugin may be unloaded while
-- its round waits for the lock
local function is_live()
    return not retired and not ngx.worker.exiting()
end


local function sync()
    if retired or ngx.worker.exiting() then
        -- a process of an older configuration must not write back
        return
    end

    local metadatas = plugin.plugin_metadatas
    if not metadatas then
        return
    end

    local observed = observed_revision(metadatas)
    if observed <= 0 then
        -- nothing loaded yet, the state stays pending
        return
    end

    local item = metadatas:get(plugin_name)
    local value = item and item.value
    local revision = observed
    if core.config.type == "etcd" then
        if value then
            revision = tonumber(item.modifiedIndex) or observed
        end

    elseif core.config.file_version and core.config.file_version() ~= false then
        -- standalone orders a record as it orders a deletion, never by the
        -- modifiedIndex the record may carry. A file restored from a backup
        -- brings its older modification time back, so the versions of a file
        -- are ordered as the node loads them; the API-driven configuration
        -- has a monotonic version.
        if observed ~= loaded_version then
            local order, err = state.load_order(observed, is_current_file)
            if order == nil then
                sync_failed("failed to order the configuration version " .. observed, err)
                return
            end
            if not order then
                -- this process has not loaded the current file yet
                return
            end
            loaded_version = observed
            loaded_order = order
        end
        revision = loaded_order
    end

    local expired = is_expired(value)
    if last_ok and value == last_value and revision == last_revision
       and expired == last_expired
    then
        local ctl = state.read_control()
        if ctl and (ctl.gate == "ready" or ctl.revision > revision) then
            return
        end
        -- a failed or pending target: retry the same input
    end

    local cand = to_candidate(value, revision, expired)
    cand.generation = state.process_generation()

    local res, err = state.publish(cand, is_live)
    if not res then
        sync_failed("failed to publish the TLS session ticket keys of revision " .. revision,
                    err)
        return
    end

    last_value = value
    last_revision = revision
    last_expired = expired
    last_ok = true
    last_err = nil

    if res ~= "published" then
        return
    end

    if cand.state == "unavailable" then
        core.log.error("the ", plugin_name, " record of revision ", revision,
                       " is unavailable: ", cand.error)
        return
    end

    core.log.info("published the TLS session ticket keys of revision ", revision,
                  ": ", cand.state)
    if cand.state == "ready" then
        weak_keyring_warning(plugin_name)
    end
end


-- the config generation whose HTTP subsystem runs the plugin, for the Stream
-- one, which does not know the HTTP plugin list
local HTTP_RUNS = plugin_name .. "-http-runs"


function _M.init()
    retired = false
    -- a revocation may have replaced what this module published before it was
    -- unloaded, while the module itself stayed loaded
    last_ok = false
    if not ngx.shared[state.DICT_NAME] then
        -- only the template of APISIX Runtime defines it
        if ngx.worker.id() == 0 then
            core.log.warn("the shared dict '", state.DICT_NAME, "' is not defined, the ",
                          plugin_name, " plugin needs APISIX Runtime")
        end
        return
    end

    if ngx.config.subsystem == "http" then
        state.set_status(HTTP_RUNS, state.process_generation() or 0)
    end
    timers.register_timer(timer_name, sync)

    if not generator.executes_policy() then
        return
    end

    -- the HTTP subsystem of the privileged agent only: the agent process runs
    -- the init_worker of the Stream subsystem too
    if ngx.config.subsystem == "http" then
        timers.register_timer(generator_timer_name, generator.tick, true)
    end

    if ngx.worker.id() ~= 0 then
        return
    end

    local policy, err = record.policy()
    if not policy then
        core.log.error(err)
        return
    end

    if policy.enabled then
        weak_keyring_warning(plugin_name)
    end
end


local function unregister_timers()
    timers.unregister_timer(timer_name)
    timers.unregister_timer(generator_timer_name, true)
end


-- No source confirms the keys any more: turn them off.
local function revoke()
    if not ngx.shared[state.DICT_NAME] then
        -- nothing was ever published
        return true
    end

    local res, err = state.revoke(state.process_generation())
    if not res then
        core.log.error("failed to revoke the TLS session ticket keys: ", err)
        return false
    end

    if res == "published" then
        core.log.warn("the ", plugin_name, " plugin is unloaded, the TLS session ticket ",
                      "keys are revoked")
    end
    return true
end


-- Each subsystem runs the plugin of its own list. The HTTP one loads the
-- Stream list too, without running it.
local function other_subsystem_runs()
    local enabled = status.enabled_subsystems()
    if ngx.config.subsystem == "http" then
        return enabled.stream and plugin.stream_plugins_hash[plugin_name] ~= nil
    end

    return enabled.http and state.get_status(HTTP_RUNS) == (state.process_generation() or 0)
end


local function after_unload(premature)
    local own = ngx.config.subsystem == "http" and plugin.plugins_hash
                or plugin.stream_plugins_hash
    -- a later load of the plugin list has taken the timers over
    if premature or own[plugin_name] then
        return
    end

    unregister_timers()
    if ngx.config.subsystem == "http" then
        state.set_status(HTTP_RUNS, false)
        generator.stopped()
    end

    if other_subsystem_runs() or revoke() then
        return
    end

    -- the keys stay in use until a revocation succeeds or the plugin is loaded
    -- again
    local ok, err = ngx.timer.at(REVOKE_RETRY_INTERVAL, after_unload)
    if not ok then
        core.log.error("failed to create the timer revoking the TLS session ticket keys: ",
                       err)
    end
end


function _M.destroy()
    retired = true
    -- ngx.worker.exiting() is not available in exit_worker
    if ngx.get_phase() == "exit_worker" or ngx.worker.exiting() then
        unregister_timers()
        return
    end

    -- a reload of the plugin list: decide once it is loaded
    local ok, err = ngx.timer.at(0, after_unload)
    if not ok then
        core.log.error("failed to create the timer checking the unloaded ", plugin_name,
                       " plugin: ", err)
        unregister_timers()
    end
end


return _M
