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
local core = require("apisix.core")
local registry = require("apisix.plugin_registry")
local groups_api = require("apisix.admin.plugin_registry_groups")
local path_active = registry.active_path
local path_draft = registry.draft_path
local path_version = registry.version_path

local _M = {}


local function failure(status, message)
    return status, {error_msg = message}
end


local function read(path, directory)
    local res, err = core.etcd.get(path, directory)
    if not res then
        return nil, err or "failed to read plugin registry"
    end
    if res.status == 404 then
        return {}
    end
    if res.status ~= 200 then
        return nil, "failed to read plugin registry: " .. res.status
    end
    if directory then
        return {nodes = res.body.list or res.body.node and res.body.node.nodes}
    end
    return res.body.node
end


local function revision(node)
    return tostring(node.modifiedIndex or 0)
end


local function set_timestamps(value, previous)
    local now = ngx.time()
    value.create_time = previous and previous.create_time or now
    value.update_time = now
    return value
end


local function write(path, value, current)
    set_timestamps(value, current.value)
    local res, err = core.etcd.atomic_set(path, value, nil, revision(current))
    if not res then
        if err == "value changed before overwritten" then
            return failure(409, "plugin registry changed, reload before retrying")
        end
        return failure(503, err or "failed to update plugin registry")
    end
    return 200, {revision = revision({modifiedIndex = res.headers["X-Etcd-Index"]})}
end


local function publish_version(draft_key, draft, key, note, active_key, current, version)
    local cli, prefix, err = core.etcd.get_etcd_cli()
    if not cli then
        return failure(503, err or "failed to connect to etcd")
    end
    draft_key = prefix .. draft_key
    key = prefix .. key
    active_key = prefix .. active_key
    local compare = {
        {key = draft_key, target = "MOD", result = "EQUAL", mod_revision = revision(draft)},
        {key = key, target = "MOD", result = "EQUAL", mod_revision = "0"},
        {key = active_key, target = "MOD", result = "EQUAL", mod_revision = revision(current)},
    }
    local updates = {
        {requestPut = {key = active_key, value = version}},
        {requestPut = {key = key, value = {
            version = version.version,
            source = version.source,
            note = note,
            created_at = version.update_time,
        }}},
    }
    local res, txn_err = cli:txn(compare, updates)
    if not res or res.status ~= 200 then
        return failure(503, txn_err or "failed to publish plugin version")
    end
    if not res.body.succeeded then
        return failure(409, "plugin registry changed, reload before retrying")
    end
    return 200, {revision = tostring(res.body.header.revision), version = version.version}
end


local function sequence_number(version)
    if type(version) == "string" and version:match("^[1-9]%d*$") then
        return tonumber(version)
    end
end


local function next_version(history)
    local versions, err = read(history, true)
    if not versions then
        return nil, 503, err
    end

    local latest = 0
    for _, node in ipairs(versions.nodes or {}) do
        local number = sequence_number(node.value.version)
        if number and number > latest then
            latest = number
        end
    end
    if latest >= 9007199254740991 then
        return nil, 409, "plugin version sequence is exhausted"
    end
    return string.format("%.0f", latest + 1)
end


local function loaded_plugin(subsystem, name)
    local plugin = require("apisix.plugin")
    if subsystem == "stream" then
        return plugin.get_stream(name)
    end
    return plugin.get(name)
end


function _M.include_loaded_plugins(subsystem, priorities, names)
    if not registry.enabled() then
        return
    end
    local http_plugins, stream_plugins = require("apisix.plugin").get_all({priority = true})
    local plugins = subsystem == "stream" and stream_plugins or http_plugins
    for name, plugin in pairs(plugins) do
        local status = registry.status(subsystem .. "~" .. name)
        if not priorities[name] and status and status.effective then
            priorities[name] = plugin.priority
            names[#names + 1] = name
        end
    end
end


local function latest_update_time(active, draft)
    local active_time = active and (active.update_time or active.create_time)
    local draft_time = draft and (draft.update_time or draft.create_time)
    if active_time and draft_time then
        return math.max(active_time, draft_time)
    end
    return active_time or draft_time
end


local function describe(id, builtin, active, draft)
    active = active or {}
    draft = draft or {}
    local subsystem, name = registry.split(id)
    local status = registry.status(id) or {}
    return {
        id = id,
        name = name,
        subsystem = subsystem,
        builtin = builtin == true,
        desired = active.version,
        effective = status.effective,
        error = status.error,
        create_time = active.create_time and draft.create_time
                      and math.min(active.create_time, draft.create_time)
                      or active.create_time or draft.create_time,
        update_time = latest_update_time(active, draft),
    }
end


local function list_options(args)
    if not args or (args.page == nil and args.page_size == nil and args.name == nil
        and args.subsystem == nil and args.group_id == nil and args.ungrouped == nil
        and args.sort == nil)
    then
        return nil
    end
    local page, page_size = tonumber(args.page or "1"), tonumber(args.page_size or "20")
    if not page or page < 1 or page % 1 ~= 0 or page > 9007199254740991 then
        return nil, "page must be a positive integer"
    end
    if not page_size or page_size % 1 ~= 0 or page_size < 10 or page_size > 500 then
        return nil, "page_size must be an integer between 10 and 500"
    end
    if args.subsystem ~= nil and args.subsystem ~= "http" and args.subsystem ~= "stream" then
        return nil, "invalid plugin subsystem"
    end
    if args.name ~= nil and type(args.name) ~= "string" then
        return nil, "name must be a string"
    end
    if args.group_id ~= nil and (type(args.group_id) ~= "string"
        or not args.group_id:match("^[%w_-]+$") or #args.group_id > 64)
    then
        return nil, "invalid plugin group identifier"
    end
    if args.ungrouped ~= nil and (args.ungrouped ~= "true" or args.group_id ~= nil) then
        return nil, "ungrouped must be true and cannot be combined with group_id"
    end
    return {
        page = page, page_size = page_size, name = args.name and args.name:lower(),
        subsystem = args.subsystem, group_id = args.group_id, ungrouped = args.ungrouped,
        latest_first = args.sort == "update_time_desc",
    }
end


local function catalogue(options)
    local active, active_err = read(path_active, true)
    local drafts, draft_err = read(path_draft, true)
    if not active or not drafts then
        return failure(503, active_err or draft_err)
    end
    local builtins = registry.builtins()
    local releases = {}
    local saved_drafts = {}
    local ids = {}
    local revisions = {}
    for id in pairs(builtins) do
        ids[id] = true
    end
    for _, node in ipairs(active.nodes or {}) do
        local id = node.key:match("/([^/]+)$")
        if registry.split(id) then
            ids[id] = true
            releases[id] = node.value
            revisions[id] = tonumber(node.modifiedIndex) or 0
        end
    end
    for _, node in ipairs(drafts.nodes or {}) do
        local id = node.key:match("/([^/]+)$")
        if registry.split(id) then
            ids[id] = true
            saved_drafts[id] = node.value
            revisions[id] = math.max(revisions[id] or 0, tonumber(node.modifiedIndex) or 0)
        end
    end
    local memberships, counts
    if options then
        local status, config = groups_api:get()
        if status ~= 200 then
            return status, config
        end
        memberships = {}
        counts = {total = 0, ungrouped = 0, by_group = {}}
        for _, group in ipairs(config.groups) do
            counts.by_group[group.id] = 0
            for _, id in ipairs(group.plugins) do
                memberships[id] = group.id
            end
        end
    end
    local matching = core.table.new(0, 0)
    for id in pairs(ids) do
        if not options then
            matching[#matching + 1] = id
        else
            local group_id = memberships[id]
            counts.total = counts.total + 1
            if group_id then
                counts.by_group[group_id] = counts.by_group[group_id] + 1
            else
                counts.ungrouped = counts.ungrouped + 1
            end
            local subsystem, name = registry.split(id)
            if (not options.subsystem or options.subsystem == subsystem)
                and (not options.name or name:lower():find(options.name, 1, true))
                and (not options.group_id or options.group_id == group_id)
                and (not options.ungrouped or not group_id)
            then
                matching[#matching + 1] = id
            end
        end
    end
    if options and options.latest_first then
        local updated = {}
        for _, id in ipairs(matching) do
            updated[id] = latest_update_time(releases[id], saved_drafts[id]) or 0
        end
        table.sort(matching, function(left, right)
            if updated[left] ~= updated[right] then
                return updated[left] > updated[right]
            end
            local left_revision, right_revision = revisions[left] or 0, revisions[right] or 0
            if left_revision ~= right_revision then
                return left_revision > right_revision
            end
            return left < right
        end)
    else
        table.sort(matching)
    end
    local total = #matching
    local first, last = 1, total
    if options then
        local offset = math.min(total, (options.page - 1) * options.page_size)
        first, last = offset + 1, math.min(total, offset + options.page_size)
    end
    local plugins = setmetatable({}, core.json.array_mt)
    for index = first, last do
        local id = matching[index]
        plugins[#plugins + 1] = describe(id, builtins[id], releases[id], saved_drafts[id])
    end
    return 200, {enabled = true, plugins = plugins, total = options and total, counts = counts}
end


function _M:get(id, _, sub_path, args)
    if not registry.enabled() then
        return 200, {enabled = false}
    end
    if sub_path and sub_path ~= "" then
        return failure(404, "plugin registry endpoint not found")
    end
    if not id then
        local options, err = list_options(args)
        if err then
            return failure(400, err)
        end
        return catalogue(options)
    end
    if not registry.split(id) then
        return failure(400, "invalid plugin identifier")
    end
    if args and args.version ~= nil then
        if not registry.valid_version(args.version) then
            return failure(400, "invalid plugin version")
        end
        local node, err = read(path_version .. "/" .. id .. "/" .. args.version)
        if not node then
            return failure(503, err)
        end
        if not node.value then
            return failure(404, "plugin version not found")
        end
        return 200, node.value
    end
    local draft, draft_err = read(path_draft .. "/" .. id)
    local active, active_err = read(path_active .. "/" .. id)
    local versions, versions_err = read(path_version .. "/" .. id, true)
    if not draft or not active or not versions then
        return failure(503, draft_err or active_err or versions_err)
    end
    local base = registry.builtin_source(id)
    if not base and not draft.value and not active.value and not versions.nodes then
        return failure(404, "plugin not found")
    end
    local detail = describe(id, base ~= nil, active.value, draft.value)
    detail.bundled_source = base
    detail.draft = draft.value
    detail.draft_revision = revision(draft)
    detail.active_revision = revision(active)
    detail.versions = {}
    for _, node in ipairs(versions.nodes or {}) do
        local value = node.value
        detail.versions[#detail.versions + 1] = {
            version = value.version, note = value.note, created_at = value.created_at,
        }
    end
    table.sort(detail.versions, function(a, b)
        local a_number = sequence_number(a.version)
        local b_number = sequence_number(b.version)
        if a_number and b_number then
            return a_number > b_number
        end
        if a_number or b_number then
            return a_number ~= nil
        end
        if a.created_at == b.created_at then
            return a.version > b.version
        end
        return a.created_at > b.created_at
    end)
    return 200, detail
end


local function can_write()
    if not registry.enabled() then
        return nil, "plugin registry is disabled"
    end
    local conf = core.config.local_conf()
    local admin = conf.deployment.admin
    if not admin or admin.admin_key_required == false or not admin.admin_key then
        return nil, "plugin registry requires Admin API authentication"
    end
    return true
end


function _M:put(id, body, sub_path)
    local ok, err = can_write()
    if not ok then
        return failure(403, err)
    end
    if (sub_path and sub_path ~= "") or not registry.split(id) or type(body) ~= "table"
        or type(body.source) ~= "string" or #body.source == 0
        or #body.source > registry.max_source or type(body.draft_revision) ~= "string" then
        return failure(400, "expected a plugin identifier, Lua source and draft revision")
    end
    local path = path_draft .. "/" .. id
    local current, read_err = read(path)
    if not current then
        return failure(503, read_err)
    end
    if body.draft_revision ~= revision(current) then
        return failure(409, "plugin draft changed, reload before retrying")
    end
    return write(path, {source = body.source}, current)
end


local function validate(id, candidate_source, active)
    local candidate, compile_err = registry.compile(id, candidate_source)
    if not candidate then
        return failure(400, compile_err)
    end
    local subsystem, name = registry.split(id)
    local loaded = loaded_plugin(subsystem, name)
    if loaded and loaded.type == "wasm" then
        return failure(409, "plugin name is already in use by a Wasm plugin")
    end
    local previous = active and active.source
    local baseline = loaded
    if previous then
        local err
        baseline, err = registry.compile(id, previous)
        if not baseline then
            return failure(409, "cannot validate the current plugin contract: " .. err)
        end
    end
    if baseline then
        local ok, err = registry.compatible(baseline, candidate)
        if not ok then
            return failure(409, err)
        end
    end
    return 200
end


function _M:post(id, body, sub_path)
    local ok, err = can_write()
    if not ok then
        return failure(403, err)
    end
    if (sub_path and sub_path ~= "") or not registry.split(id) or type(body) ~= "table"
        or type(body.active_revision) ~= "string"
        or (body.action ~= "publish" and body.action ~= "activate") then
        return failure(400, "expected a valid action and active revision")
    end
    if body.action == "activate" then
        if body.version == registry.bundled then
            return failure(409, "a published etcd plugin version is required")
        end
        if not registry.valid_version(body.version) then
            return failure(400, "expected a valid plugin version")
        end
    end
    if body.action == "publish" and body.version ~= nil then
        return failure(400, "plugin versions are assigned automatically on publish")
    end
    local active_key = path_active .. "/" .. id
    local current, read_err = read(active_key)
    if not current then
        return failure(503, read_err)
    end
    if body.active_revision ~= revision(current) then
        return failure(409, "active version changed, reload before retrying")
    end
    local history = path_version .. "/" .. id
    local source, draft
    local draft_key = path_draft .. "/" .. id
    if body.action == "publish" then
        local draft_err
        draft, draft_err = read(draft_key)
        if not draft then
            return failure(503, draft_err)
        end
        if not draft.value or body.draft_revision ~= revision(draft) then
            return failure(409, "save or reload the draft before publishing")
        end
        if body.note ~= nil and (type(body.note) ~= "string" or #body.note > 1024) then
            return failure(400, "version note exceeds 1024 bytes")
        end
        source = draft.value.source
    else
        local previous, previous_err = read(history .. "/" .. body.version)
        if not previous then
            return failure(503, previous_err)
        end
        source = previous.value and previous.value.source
    end
    if not source then
        return failure(404, "plugin version not found")
    end
    local status, problem = validate(id, source, current.value)
    if status ~= 200 then
        return status, problem
    end
    if body.action == "publish" then
        local number, code, sequence_err = next_version(history)
        if not number then
            return failure(code, sequence_err)
        end
        local version = set_timestamps({version = number, source = source},
                                       current.value or draft.value)
        return publish_version(draft_key, draft, history .. "/" .. number, body.note, active_key,
                               current, version)
    end
    return write(active_key, {version = body.version, source = source}, current)
end


return _M
