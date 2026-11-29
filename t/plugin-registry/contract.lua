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

-- Run from the repository root with Lua or LuaJIT.
local core = {
    schema = {plugin_injected_schema = {['$comment'] = 'injected'}},
    log = {error = function() end},
}
package.loaded['apisix.core'] = core
package.loaded['lfs'] = {}
local registry = require('apisix.plugin_registry')

local base = [[return {version = 0.1, priority = 1,
    schema = {type = 'object', properties = {enabled = {type = 'boolean'}}}}]]
local candidate = assert(registry.compile('http~demo', base))
assert(registry.split('stream~demo') == 'stream')
assert(not registry.split('http~../demo'))
assert(not registry.split('http~demo\n'))
assert(not registry.valid_version('bundled'))
assert(not registry.compile('http~demo', string.char(27) .. 'Lua'))
assert(not registry.compile('http~demo', 'return {}'))
assert(not registry.compile('http~demo', 'error("invalid module")'))
assert(registry.compatible(candidate, assert(registry.compile('http~demo', base))))
local changed = assert(registry.compile('http~demo', base:gsub('boolean', 'number')))
assert(not registry.compatible(candidate, changed))
local bare = {schema = {type = 'object'}}
local injected = {schema = {type = 'object', properties = {_meta = {}}, ['$comment'] = 'injected'}}
assert(registry.compatible(injected, bare), 'ignore loader-injected properties')
assert(registry.compatible(bare, injected), 'ignore loader-injected properties in either direction')
assert(not registry.compatible(candidate, bare), 'still reject removal of application properties')
local original_layout = {metadata_schema = {properties = {format = {type = 'object'}}}}
local table_layout = {metadata_schema = {properties = {format = {
    type = 'object', ['x-ui'] = {layout = 'table'},
}}}}
assert(registry.compatible(original_layout, table_layout), 'presentation can change on publish')
local localized_layout = {metadata_schema = {properties = {format = {
    type = 'object',
    title = 'Log format',
    description = 'Fields to log',
    examples = {{method = '$request_method'}},
    ['x-i18n'] = {zh = {title = '日志格式'}},
}}}}
assert(registry.compatible(original_layout, localized_layout), 'localized metadata help can change')
assert(registry.compatible(localized_layout, original_layout), 'localized help can be rolled back')
localized_layout.metadata_schema.properties.format.additionalProperties = false
assert(not registry.compatible(original_layout, localized_layout), 'schema constraints must stay compatible')
assert(not registry.compatible(
    {metadata_schema = {properties = {description = {type = 'string'}}}},
    {metadata_schema = {properties = {description = {type = 'number'}}}}
), 'a configuration field named description is still validated')
local unrestricted_map = {metadata_schema = {properties = {format = {
    type = 'object',
    additionalProperties = {anyOf = {
        {type = 'string', examples = {'$uri'}}, {type = 'number'}, {type = 'boolean'},
        {type = 'object', additionalProperties = true}, {type = 'array'}, {type = 'null'},
    }},
}}}}
assert(registry.compatible(original_layout, unrestricted_map), 'all JSON types preserve the open map')
assert(registry.compatible(unrestricted_map, original_layout), 'open map history remains activatable')
unrestricted_map.metadata_schema.properties.format.additionalProperties.anyOf[1].minLength = 1
assert(not registry.compatible(original_layout, unrestricted_map), 'restricted branches still matter')
assert(registry.compatible(
    {metadata_schema = {dependencies = {format = {description = 'Before'}}}},
    {metadata_schema = {dependencies = {format = {description = 'After'}}}}
), 'annotations in schema dependencies may change')
table_layout.metadata_schema.properties.format.type = 'array'
assert(not registry.compatible(original_layout, table_layout), 'validation type still matters')
assert(not registry.compatible(
    {metadata_schema = {properties = {['x-ui'] = {type = 'string'}}}},
    {metadata_schema = {properties = {['x-ui'] = {type = 'number'}}}}
), 'a configuration field named x-ui is still validated')

local applied = {}
local function swap(item)
    if item.version == 'broken' then
        return nil, 'initialization failed'
    end
    applied[#applied + 1] = item.version
    return true
end
local reconcile = registry.reconciler(swap)
reconcile({id = 'http~demo', version = 'v1', source = base})
reconcile({id = 'http~demo', version = 'v1', source = base})
reconcile({id = 'http~demo', version = 'broken', source = base})
assert(#applied == 1 and registry.status('http~demo').effective == 'v1')
assert(registry.status('http~demo').error == 'initialization failed')
reconcile({id = 'http~demo', version = 'bundled'})
assert(applied[2] == 'bundled' and not registry.status('http~demo').error)
print('plugin registry contracts passed')

-- Verify publication compares the exact draft, version and active revisions.
local id = 'http~demo'
local draft_key = registry.draft_path .. '/' .. id
local history_path = registry.version_path .. '/' .. id
local version_key = history_path .. '/4'
local active_key = registry.active_path .. '/' .. id
local nodes = {
    [draft_key] = {value = {source = base, create_time = 70, update_time = 95}, modifiedIndex = '12'},
    [active_key] = {value = {
        version = '1', source = base, create_time = 75, update_time = 80,
    }, modifiedIndex = '9'},
}
local writes = 0
local draft_changed = true
local admin_conf = {admin_key = {{key = 'test-admin-key', role = 'admin'}}}
core.config = {local_conf = function()
    return {
        deployment = {config_provider = 'etcd', admin = admin_conf},
    }
end}
local now = 100
ngx = {time = function() return now end}
package.loaded['apisix.plugin'] = {
    get = function() return candidate end,
    get_stream = function() return candidate end,
}
package.loaded['apisix.admin.plugin_registry_groups'] = {
    get = function()
        return 200, {groups = {
            {id = 'logging', plugins = {'http~alpha-03', 'stream~alpha', 'http~removed'}},
        }}
    end,
}
core.etcd = {
    get = function(key, directory)
        if directory and key == history_path then
            return {status = 200, body = {list = {
                {value = {version = '1'}},
                {value = {version = '3'}},
                {value = {version = 'legacy-v9'}},
            }}}
        end
        if nodes[key] then
            return {status = 200, body = {node = nodes[key]}}
        end
        return {status = 404}
    end,
    atomic_set = function(key, value)
        nodes[key] = {value = value, modifiedIndex = '13'}
        writes = writes + 1
        return {headers = {['X-Etcd-Index'] = '13'}}
    end,
    get_etcd_cli = function()
        return {txn = function(_, conditions, updates)
            assert(#conditions == 3 and #updates == 2)
            if draft_changed then
                nodes[draft_key].modifiedIndex = '13'
            end
            local compared = {}
            for _, condition in ipairs(conditions) do
                assert(condition.key:sub(1, 5) == '/test')
                assert(condition.target == 'MOD' and condition.result == 'EQUAL')
                compared[condition.key:sub(6)] = condition.mod_revision
            end
            assert(compared[active_key] == '9' and compared[version_key] == '0')
            if compared[draft_key] ~= nodes[draft_key].modifiedIndex then
                return {status = 200, body = {succeeded = false}}
            end
            for _, update in ipairs(updates) do
                local put = update.requestPut
                assert(put.key:sub(1, 5) == '/test')
                nodes[put.key:sub(6)] = {value = put.value, modifiedIndex = '14'}
                writes = writes + 1
            end
            return {status = 200, body = {succeeded = true, header = {revision = '14'}}}
        end}, '/test'
    end,
}
local admin = require('apisix.admin.plugin_registry')
local publish = {action = 'publish', active_revision = '9', draft_revision = '12'}
admin_conf.admin_key_required = false
assert(admin:put(id, {source = base, draft_revision = '12'}) == 403)
assert(admin:post(id, publish) == 403)
admin_conf.admin_key_required = true
assert(admin:post(id, publish) == 409, 'a concurrently modified draft must reject publication')
assert(not nodes[version_key] and nodes[active_key].value.version == '1' and writes == 0)
draft_changed = false
publish.draft_revision = '13'
local code, result = admin:post(id, publish)
assert(code == 200 and result.revision == '14' and result.version == '4' and writes == 2)
assert(nodes[version_key].value.source == base and nodes[active_key].value.version == '4')
assert(nodes[version_key].value.created_at == 100)
assert(nodes[active_key].value.create_time == 75 and nodes[active_key].value.update_time == 100)
local detail_code, detail = admin:get(id)
assert(detail_code == 200 and detail.create_time == 70 and detail.update_time == 100)
now = 110
assert(admin:put(id, {source = base, draft_revision = '13'}) == 200)
assert(nodes[draft_key].value.create_time == 70 and nodes[draft_key].value.update_time == 110)
detail_code, detail = admin:get(id)
assert(detail_code == 200 and detail.create_time == 70 and detail.update_time == 110)
now = 120
assert(admin:post(id, {action = 'activate', active_revision = '14', version = '4'}) == 200)
assert(nodes[active_key].value.create_time == 75 and nodes[active_key].value.update_time == 120)
assert(nodes[version_key].value.created_at == 100)
print('plugin registry publication transaction passed')

local builtins = {['stream~alpha'] = true, ['http~other'] = true}
for i = 1, 21 do
    builtins[string.format('http~alpha-%02d', i)] = true
end
registry.builtins = function() return builtins end
core.table = {new = function() return {} end}
core.json = {array_mt = {}}
local legacy_code, legacy = admin:get()
assert(legacy_code == 200 and #legacy.plugins == 23 and legacy.total == nil)
local page_code, page = admin:get(nil, nil, nil, {
    page = '2', page_size = '10', name = 'ALPHA', subsystem = 'http', ungrouped = 'true',
})
assert(page_code == 200 and page.total == 20 and #page.plugins == 10)
assert(page.plugins[1].id == 'http~alpha-12' and page.plugins[10].id == 'http~alpha-21')
assert(page.counts.total == 23 and page.counts.ungrouped == 21 and page.counts.by_group.logging == 2)
page_code, page = admin:get(nil, nil, nil, {group_id = 'logging', subsystem = 'stream'})
assert(page_code == 200 and page.total == 1 and page.plugins[1].id == 'stream~alpha')
page_code, page = admin:get(nil, nil, nil, {page = '999', group_id = 'logging'})
assert(page_code == 200 and page.total == 2 and #page.plugins == 0)
assert(admin:get(nil, nil, nil, {page = '1.5'}) == 400)
assert(admin:get(nil, nil, nil, {page_size = '501'}) == 400)
assert(admin:get(nil, nil, nil, {group_id = 'logging', ungrouped = 'true'}) == 400)
local get_etcd = core.etcd.get
core.etcd.get = function(key, directory)
    if directory and key == registry.active_path then
        return {status = 200, body = {list = {
            {key = key .. '/http~alpha-02', value = {update_time = 50}, modifiedIndex = 7},
            {key = key .. '/http~alpha-21', value = {update_time = 50}, modifiedIndex = 8},
        }}}
    end
    if directory and key == registry.draft_path then
        return {status = 200, body = {list = {
            {key = key .. '/http~alpha-20', value = {update_time = 60}, modifiedIndex = 9},
        }}}
    end
    return get_etcd(key, directory)
end
page_code, page = admin:get(nil, nil, nil, {page = '1', page_size = '10',
    subsystem = 'http', sort = 'update_time_desc'})
assert(page_code == 200 and page.total == 22 and #page.plugins == 10)
assert(page.plugins[1].id == 'http~alpha-20' and page.plugins[2].id == 'http~alpha-21'
       and page.plugins[3].id == 'http~alpha-02')
core.etcd.get = get_etcd
print('plugin registry catalogue pagination and filtering passed')

-- Each worker uses exactly one Lua plugin source for its lifetime.
local function check_loading(enable_files, releases, delayed)
    package.loaded['apisix.plugin'] = nil
    package.loaded['apisix.plugin_registry'] = nil
    ngx.config = {subsystem = 'http'}
    local conf = {
        apisix = {enable_file_plugins = enable_files, enable_admin = true},
        deployment = {config_provider = 'etcd'},
        plugins = {'published', 'broken', 'local-only', 'bundled-marker'},
        stream_plugins = {'published', 'local-only'},
        wasm = {plugins = {{name = 'wasm-only'}}},
    }
    core.table = {
        new = function() return {} end,
        insert = table.insert,
        clear = function(t)
            for key in pairs(t) do
                t[key] = nil
            end
        end,
        try_read_attr = function() end,
    }
    core.json = {delay_encode = function() end}
    core.lrucache = {new = function() end}
    core.log.warn = function() end
    core.log.info = function() end
    package.loaded['apisix.debug'] = {enable_debug = function() return false end}
    package.loaded['apisix.wasm'] = {require = function()
        return true, {version = 0.1, priority = 2, schema = {}, type = 'wasm'}
    end}
    for _, module in ipairs({'apisix.core.config_util', 'resty.expr.v1', 'apisix.secret',
                             'apisix.tracer', 'lyaml'}) do
        package.loaded[module] = {}
    end

    local file_loads = 0
    for _, prefix in ipairs({'apisix.plugins.', 'apisix.stream.plugins.'}) do
        for _, name in ipairs({'published', 'broken', 'local-only', 'bundled-marker'}) do
            local entry = prefix .. name
            package.loaded[entry] = nil
            package.preload[entry] = function()
                file_loads = file_loads + 1
                return {version = 0.1, priority = 1, schema = {}, source = 'file'}
            end
        end
    end

    local finish_snapshot
    core.config = {
        local_conf = function() return conf end,
        new = function(path, opts)
            local watcher = {values = {}}
            if path == '/plugin_registry_active' then
                finish_snapshot = function()
                    for _, release in ipairs(releases) do
                        local item = {value = release}
                        table.insert(watcher.values, item)
                        opts.filter(item)
                    end
                    if opts.on_first_load then
                        opts.on_first_load()
                    end
                end
                if not delayed then
                    finish_snapshot()
                end
            end
            return watcher
        end,
    }

    local plugin = require('apisix.plugin')
    plugin.init_worker()
    local file_mode = enable_files == true
    if file_mode then
        assert(not finish_snapshot, 'file mode must not watch etcd plugin releases')
        assert(not require('apisix.plugin_registry').enabled(), 'file mode disables the registry')
    elseif delayed then
        plugin.load()
        assert(file_loads == 0, 'a pending etcd snapshot must not load files')
        finish_snapshot()
    end
    if file_mode then
        assert(plugin.get('published').source == 'file')
        assert(plugin.get_stream('published').source == 'file')
        assert(plugin.get('broken').source == 'file')
        assert(file_loads == 6)
    elseif #releases > 0 then
        local published = plugin.get('published')
        assert(published and published.source == 'etcd')
        assert(plugin.get_stream('published').source == 'etcd')
        assert(not plugin.get('broken'), 'failed etcd activation must not load the same file')
        assert(not plugin.get('bundled-marker'), 'a legacy bundled record must not load a file')
        plugin.load()
        assert(plugin.get('published') == published, 'reload must keep the active registry module')
    end

    conf.apisix.enable_file_plugins = not file_mode
    plugin.load()
    assert((plugin.get('local-only') ~= nil) == file_mode, 'a reload must keep the worker source')
    assert((plugin.get_stream('local-only') ~= nil) == file_mode)
    assert(plugin.get('wasm-only'), 'Wasm loading is independent of the Lua file switch')
    if not file_mode then
        assert(file_loads == 0, 'etcd mode must never execute a Lua file entrypoint')
    end
end

local published_source = [[return {version = 0.1, priority = 99, schema = {}, source = 'etcd'}]]
local releases = {
    {id = 'http~published', version = 'v1', source = published_source},
    {id = 'stream~published', version = 'v1', source = published_source},
    {id = 'http~broken', version = 'v1', source = 'return {}'},
    {id = 'http~bundled-marker', version = 'bundled'},
}
check_loading(nil, {}, false)
check_loading(false, releases, false)
check_loading(false, releases, true)
check_loading(true, releases, false)
print('exclusive Lua plugin sources passed')
