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

--- JSON Schema validation with the interface of jsonschema:
-- `generate_validator(schema, opts)` compiles a schema, and returns a
-- function that validates a value, `validator(value)`, and returns true, or
-- false and a message. Validation inserts the defaults of the schema into
-- the value. `require_library(name)` requires a library that requires
-- jsonschema itself, such as lua-resty-openapi-validator, so that it
-- validates with this module too.
--
-- `apisix.enable_rust_module` chooses the engine. When it is true, the
-- default, the CLI loads ngx_http_apisix_rs_module, and schemas are compiled
-- and values validated by apisix-jsonschema, the Rust library in it, through
-- the LuaJIT FFI. It gives the results, the messages and the defaults of
-- jsonschema 0.9.13. A pattern that it does not support, such as one with a
-- lookahead, makes the schema invalid. When it is false, the jsonschema
-- library validates.
--
-- The FFI cannot read Lua tables, so Lua writes a schema, and each value to
-- validate, into an array of nodes: the value in pre-order, where a table is
-- followed by its entries in the order of pairs(), and a table met again is
-- a reference to it. Validation does not yield, so one array serves every
-- call. The defaults that validation inserted come back as a list, which
-- Lua applies to the tables of the value.
--
-- Each validation copies the value into the array, where jsonschema reads
-- the Lua tables in place: it costs a few microseconds for a request body
-- of a kilobyte. The copy goes away when the value is held in Rust, and
-- Rust validates it there.
--
-- jsonschema reads properties with t[name], and so with the __index
-- metamethod of a table, as the table of request headers needs to find
-- "User-Agent" under "user-agent". For such a table of a value, Lua also
-- writes what t[name] gives for the names of properties that the schema
-- reads and the table does not hold; the checks that walk the table with
-- pairs() do not see them. A schema with such a table is invalid.
local require      = require
local package_loaded = package.loaded
local ffi          = require("ffi")
local cjson        = require("cjson.safe")
local new_tab      = require("table.new")
local clear_tab    = require("table.clear")
local config_local = require("apisix.core.config_local")
local C            = ffi.C
local ffi_new      = ffi.new
local ffi_copy     = ffi.copy
local ffi_gc       = ffi.gc
local ffi_string   = ffi.string
local ffi_sizeof   = ffi.sizeof
local type         = type
local pairs        = pairs
local ipairs       = ipairs
local tonumber     = tonumber
local tostring     = tostring
local rawget       = rawget
local getmetatable = debug.getmetatable
local error        = error
local pcall        = pcall
local null         = cjson.null
local array_mt     = cjson.array_mt
local empty_array_mt = cjson.empty_array_mt

local _M = {}

ffi.cdef[[
typedef struct {
    int kind;
    int flags;
    double num;
    const char *ptr;
    size_t len;
    size_t aux;
} apisix_rs_jsonschema_node_t;

typedef struct {
    size_t table;
    const char *key;
    size_t key_len;
    size_t default_index;
} apisix_rs_jsonschema_insert_t;

typedef struct {
    const char *ptr;
    size_t len;
} apisix_rs_jsonschema_name_t;

void *apisix_rs_jsonschema_compile(const apisix_rs_jsonschema_node_t *nodes, size_t n,
                                   int secret_refs);
void apisix_rs_jsonschema_free(void *schema);
int apisix_rs_jsonschema_validate(const void *schema, const apisix_rs_jsonschema_node_t *nodes,
                                  size_t n);
const apisix_rs_jsonschema_insert_t *apisix_rs_jsonschema_inserts(size_t *n);
const apisix_rs_jsonschema_node_t *apisix_rs_jsonschema_default(const void *schema,
                                                                size_t index, size_t *n);
const char *apisix_rs_jsonschema_errmsg(size_t *len);
const apisix_rs_jsonschema_name_t *apisix_rs_jsonschema_names(const void *schema, size_t *n);
]]

local NIL, NULL, FALSE, TRUE, NUMBER, STRING, TABLE, REF = 0, 1, 2, 3, 4, 5, 6, 7
local FUNCTION, USERDATA, THREAD, CDATA, ARRAY = 8, 9, 10, 11, 12
local ARRAY_MT, INDEXED = 1, 2
-- lua-cjson decodes at most 1000 levels.
local MAX_DEPTH = 1000

local nkeys        = require("table.nkeys")
local nodes_t = ffi.typeof("apisix_rs_jsonschema_node_t[?]")
local node_size = ffi_sizeof("apisix_rs_jsonschema_node_t")
local len_buf = ffi_new("size_t[1]")

local has_rust = pcall(function () return C.apisix_rs_jsonschema_compile end)


-- The engine is chosen when it is first used, so that loading apisix.core
-- needs neither the configuration nor the module.
local use_rust
local function rust_engine()
    if use_rust == nil then
        local local_conf, err = config_local.local_conf()
        if not local_conf then
            error("failed to read the local configuration: " .. tostring(err))
        end
        use_rust = not (local_conf.apisix and local_conf.apisix.enable_rust_module == false)
        if use_rust and not has_rust then
            error("apisix.enable_rust_module is true, but ngx_http_apisix_rs_module is not loaded")
        end
    end
    return use_rust
end


local function rust_errmsg()
    local ptr = C.apisix_rs_jsonschema_errmsg(len_buf)
    return ffi_string(ptr, len_buf[0])
end


-- The array of nodes, and the state of the value being written: the tables
-- met so far by position, the positions of tables, and the identities of
-- functions, userdata, threads and cdata. An array that grew for a large
-- value goes back to its first size after it.
local INITIAL_CAP = 256
local nodes, cap = nodes_t(INITIAL_CAP), INITIAL_CAP
local count = 0
local tables = new_tab(16, 0)
local ntables = 0
local seen = new_tab(0, 16)
local nobjects = 0
-- the names of the properties that the schema reads, for the tables with an
-- __index metamethod of a value; false while a schema is written
local property_names = false


local function grow()
    local bigger = nodes_t(cap * 2)
    ffi_copy(bigger, nodes, count * node_size)
    nodes, cap = bigger, cap * 2
end


local function reset()
    count, ntables, nobjects = 0, 0, 0
    clear_tab(tables)
    clear_tab(seen)
    if cap > 64 * INITIAL_CAP then
        nodes, cap = nodes_t(INITIAL_CAP), INITIAL_CAP
    end
end


local encode

-- Whether the keys of a table are the integers from 1 to n, its length, when
-- it has n keys: a table with a hole has another key.
local function is_sequence(value, n)
    for i = 1, n do
        if value[i] == nil then
            return false
        end
    end
    return true
end


local function encode_table(value, depth)
    local ref = seen[value]
    if ref then
        local node = nodes[count]
        node.kind = REF
        node.len = ref
        count = count + 1
        return
    end
    seen[value] = ntables
    ntables = ntables + 1
    tables[ntables] = value

    local at = count
    local node = nodes[at]
    local mt = getmetatable(value)
    local indexed = mt ~= nil and rawget(mt, "__index") ~= nil
    if indexed and not property_names then
        error("invalid schema: a table of the schema has an __index metamethod", 0)
    end
    node.flags = (mt ~= nil and (mt == array_mt or mt == empty_array_mt)) and ARRAY_MT or 0
    local n = #value
    count = count + 1
    if n > 0 and not indexed and nkeys(value) == n and is_sequence(value, n) then
        -- A sequence: its order does not change the result, and a loop on
        -- its indexes is faster than pairs(). Numbers and strings are
        -- written here, without a call. The FFI does not check bounds, so
        -- every write checks the size of the array first: an item that is
        -- a table can take any number of nodes.
        node.kind = ARRAY
        node.len = n
        for i = 1, n do
            local item = value[i]
            local t = type(item)
            if t == "number" or t == "string" then
                if count >= cap then
                    grow()
                end
                local item_node = nodes[count]
                count = count + 1
                if t == "number" then
                    item_node.kind = NUMBER
                    item_node.num = item
                else
                    item_node.kind = STRING
                    item_node.ptr = item
                    item_node.len = #item
                end
            else
                encode(item, depth + 1)
            end
        end
        return
    end
    node.kind = TABLE
    node.aux = n
    local entries = 0
    for k, v in pairs(value) do
        encode(k, depth + 1)
        encode(v, depth + 1)
        entries = entries + 1
    end
    local found = 0
    if indexed then
        -- what t[name] gives, as jsonschema reads a property
        for _, name in ipairs(property_names) do
            if rawget(value, name) == nil then
                local v = value[name]
                if v ~= nil then
                    encode(name, depth + 1)
                    encode(v, depth + 1)
                    found = found + 1
                end
            end
        end
    end
    -- the array may have grown: write through its current address
    node = nodes[at]
    node.len = entries
    if found > 0 then
        node.flags = node.flags + INDEXED
        node.num = found
    end
end


encode = function (value, depth)
    if depth > MAX_DEPTH then
        error("the value is nested too deeply", 0)
    end
    if count >= cap then
        grow()
    end
    local t = type(value)
    if t == "table" then
        return encode_table(value, depth)
    end
    local node = nodes[count]
    count = count + 1
    if t == "string" then
        node.kind = STRING
        node.ptr = value
        node.len = #value
    elseif t == "number" then
        node.kind = NUMBER
        node.num = value
    elseif t == "boolean" then
        node.kind = value and TRUE or FALSE
    elseif value == nil then
        node.kind = NIL
    elseif value == null then
        node.kind = NULL
    else
        local id = seen[value]
        if not id then
            nobjects = nobjects + 1
            id = nobjects
            seen[value] = id
        end
        node.len = id
        if t == "cdata" then
            node.kind = CDATA
            local n = tonumber(value)
            node.aux = n and 1 or 0
            node.num = n or 0
        elseif t == "function" then
            node.kind = FUNCTION
        elseif t == "thread" then
            node.kind = THREAD
        else
            node.kind = USERDATA
        end
    end
end


-- Writes a value into the array of nodes, and returns their number, or nil
-- and an error. `names` are the names of the properties that the schema
-- reads, or false to write a schema.
local function write(value, names)
    reset()
    property_names = names
    local ok, err = pcall(encode, value, 0)
    property_names = false
    if not ok then
        reset()
        return nil, err
    end
    return count
end


-- Builds the default `index` of a schema, as a new value: tables it creates
-- are added to `objs`, in pre-order, as validation numbered them.
local function build(defaults, i, objs)
    local node = defaults[i]
    local kind = node.kind
    if kind == STRING then
        return ffi_string(node.ptr, node.len), i + 1
    elseif kind == NUMBER then
        return tonumber(node.num), i + 1
    elseif kind == TRUE then
        return true, i + 1
    elseif kind == FALSE then
        return false, i + 1
    end
    local n, border = tonumber(node.len), tonumber(node.aux)
    local t = new_tab(border, n - border)
    objs[#objs + 1] = t
    i = i + 1
    for _ = 1, n do
        local k, v
        k, i = build(defaults, i, objs)
        v, i = build(defaults, i, objs)
        t[k] = v
    end
    return t, i
end


-- Inserts the defaults of the last validation into the tables of the value.
local function apply_defaults(handle)
    local inserts = C.apisix_rs_jsonschema_inserts(len_buf)
    local n = tonumber(len_buf[0])
    if n == 0 then
        return
    end
    -- Copy what the inserts and the tables need first: assigning a value can
    -- run a metamethod, which may validate another value.
    local objs = new_tab(ntables, 0)
    for i = 1, ntables do
        objs[i] = tables[i]
    end
    local list = new_tab(n * 3, 0)
    for i = 0, n - 1 do
        local insert = inserts[i]
        list[i * 3 + 1] = tonumber(insert.table)
        list[i * 3 + 2] = ffi_string(insert.key, insert.key_len)
        list[i * 3 + 3] = tonumber(insert.default_index)
    end
    reset()
    for i = 0, n - 1 do
        local t = objs[list[i * 3 + 1] + 1]
        local defaults = C.apisix_rs_jsonschema_default(handle, list[i * 3 + 3], len_buf)
        local value = build(defaults, 0, objs)
        t[list[i * 3 + 2]] = value
    end
end


local function rust_generate_validator(schema, opts)
    local n, err = write(schema, false)
    if not n then
        error(err, 0)
    end
    local secret_refs = (opts and opts.secret_refs) and 1 or 0
    local handle = C.apisix_rs_jsonschema_compile(nodes, n, secret_refs)
    reset()
    if handle == nil then
        error(rust_errmsg(), 0)
    end
    handle = ffi_gc(handle, C.apisix_rs_jsonschema_free)

    local names_ptr = C.apisix_rs_jsonschema_names(handle, len_buf)
    local names = new_tab(tonumber(len_buf[0]), 0)
    for i = 0, tonumber(len_buf[0]) - 1 do
        names[i + 1] = ffi_string(names_ptr[i].ptr, names_ptr[i].len)
    end

    return function (value)
        local count_, write_err = write(value, names)
        if not count_ then
            return false, write_err
        end
        local rc = C.apisix_rs_jsonschema_validate(handle, nodes, count_)
        local msg
        if rc ~= 1 then
            msg = rust_errmsg()
        end
        apply_defaults(handle)
        reset()
        if rc == 1 then
            return true
        end
        return false, msg
    end
end


local function lua_generate_validator(schema, opts)
    local custom
    if opts and opts.secret_refs then
        -- required here: apisix.secret requires apisix.core
        custom = {skip_validation = require("apisix.secret").is_secret_ref}
    end
    return require("jsonschema").generate_validator(schema, custom)
end


-- What a library that requires jsonschema itself gets in its place.
local library = {}


function library.generate_validator(schema, opts)
    if not rust_engine() then
        return lua_generate_validator(schema, opts)
    end
    local ok, validator = pcall(rust_generate_validator, schema, opts)
    if ok then
        return validator
    end
    -- A schema that only jsonschema compiles, such as one with a lookahead
    -- in a pattern, fails every value with the reason: a library that skips
    -- the schemas it cannot compile would otherwise not check the values.
    if pcall(lua_generate_validator, schema, opts) then
        local err = validator
        return function ()
            return false, err
        end
    end
    error(validator, 0)
end


--- Requires a library that requires jsonschema itself, such as
-- lua-resty-openapi-validator, with this module in the place of jsonschema,
-- so that its schemas are compiled and its values validated as those of
-- core.schema are. A schema that only jsonschema compiles fails every value.
-- @param name the name of the library
-- @return the library
function _M.require_library(name)
    local saved = package_loaded.jsonschema
    package_loaded.jsonschema = library
    local ok, mod = pcall(require, name)
    package_loaded.jsonschema = saved
    if not ok then
        error(mod, 0)
    end
    return mod
end


--- Compiles a schema, and returns its validator. Raises an error if the
-- schema is invalid, as jsonschema does.
-- @param schema the schema
-- @param opts nil, or a table with `secret_refs = true` to skip the checks of
-- strings that are secret references, `$secret://` or `$env://`, where the
-- schema has no type or the type string, as `core.schema` does
-- @return a function that validates a value: it returns true, or false and
-- a message
function _M.generate_validator(schema, opts)
    if rust_engine() then
        return rust_generate_validator(schema, opts)
    end
    return lua_generate_validator(schema, opts)
end


--- Whether schemas are validated by apisix-jsonschema.
function _M.active()
    return rust_engine()
end


return _M
