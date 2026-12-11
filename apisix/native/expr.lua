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

--- Conditional expressions with the interface of lua-resty-expr:
-- `new(rule)` compiles a rule and `expr:eval(ctx)` evaluates it.
--
-- `apisix.enable_rust_module` chooses the engine. When it is true, the
-- default, the CLI loads ngx_http_apisix_rs_module, and rules are evaluated
-- by apisix-expr, the Rust library in it, through the LuaJIT FFI. A rule
-- that apisix-expr does not support, such as a regex with a lookahead, is
-- an error: `validate()` rejects it when the Admin API writes it, and when
-- it is synced. When it is false, rules are evaluated by lua-resty-expr.
--
-- apisix-expr reads variables on demand, like lua-resty-expr: the Rust side
-- returns the index of the next variable that it needs, and Lua reads it
-- from `ctx` and calls again. Reading a variable can yield, for example to
-- read the request body for `post_arg.*`, so it has to happen in Lua.
--
-- The FFI calls are made by functions that read nothing from `ctx`. Reading
-- `ctx.var` often stops LuaJIT from compiling the function that reads it, as
-- it does with much of the router, and an FFI call or a write to a C struct
-- that LuaJIT interprets costs many times more than a compiled one. A
-- function without such reads is compiled on its own even when its caller
-- is interpreted.
local require   = require
local ffi       = require("ffi")
local lua_expr  = require("resty.expr.v1")
local config_local = require("apisix.core.config_local")
local cjson     = require("cjson.safe")
local ngx       = ngx
local C         = ffi.C
local ffi_new   = ffi.new
local ffi_gc    = ffi.gc
local ffi_cast  = ffi.cast
local ffi_string = ffi.string
local ffi_fill  = ffi.fill
local ffi_sizeof = ffi.sizeof
local clear_tab = require("table.clear")
local tonumber  = tonumber
local tostring  = tostring
local ipairs    = ipairs
local type      = type
local next      = next
local pcall     = pcall
local error     = error
local setmetatable = setmetatable
local str_format = string.format
local concat    = table.concat
local huge      = math.huge
local null      = ngx.null

local _M = {}

ffi.cdef[[
typedef struct {
    int kind;
    size_t len;
    double num;
    const char *ptr;
} apisix_rs_expr_value_t;

void *apisix_rs_expr_compile(const char *json, size_t len);
void apisix_rs_expr_free(void *handle);
size_t apisix_rs_expr_nvars(const void *handle);
const char *apisix_rs_expr_var(const void *handle, size_t index, size_t *len);
int apisix_rs_expr_eval(const void *handle, const apisix_rs_expr_value_t *values,
                        size_t n);
int apisix_rs_expr_eval1(const void *handle, int kind0, double num0, const char *ptr0,
                         size_t len0);
int apisix_rs_expr_eval2(const void *handle, int kind0, double num0, const char *ptr0,
                         size_t len0, size_t index1, int kind1, double num1,
                         const char *ptr1, size_t len1);
int apisix_rs_expr_eval3(const void *handle, int kind0, double num0, const char *ptr0,
                         size_t len0, size_t index1, int kind1, double num1,
                         const char *ptr1, size_t len1, size_t index2, int kind2,
                         double num2, const char *ptr2, size_t len2);
const char *apisix_rs_expr_errmsg(size_t *len);
]]

local EVAL_FALSE, EVAL_TRUE, EVAL_NEED = 0, 1, 2
local NIL, NULL, FALSE, TRUE, NUMBER, STRING, ARRAY, OBJECT = 1, 2, 3, 4, 5, 6, 7, 8

local values_t = ffi.typeof("apisix_rs_expr_value_t[?]")
local value_size = ffi_sizeof("apisix_rs_expr_value_t")
local const_char_ptr_t = ffi.typeof("const char *")
local len_buf = ffi_new("size_t[1]")

local has_rust = pcall(function () return C.apisix_rs_expr_compile end)


-- The engine is chosen once, when this file is loaded.
local use_rust
do
    local local_conf, err = config_local.local_conf()
    if not local_conf then
        error("failed to read the local configuration: " .. tostring(err))
    end
    use_rust = not (local_conf.apisix and local_conf.apisix.enable_rust_module == false)
    if use_rust and not has_rust then
        error("apisix.enable_rust_module is true, but ngx_http_apisix_rs_module is not loaded")
    end
end

-- Looked up once: in LuaJIT's interpreter, each lookup in ffi.C costs.
local rs_eval = use_rust and C.apisix_rs_expr_eval
local rs_eval1 = use_rust and C.apisix_rs_expr_eval1
local rs_eval2 = use_rust and C.apisix_rs_expr_eval2
local rs_eval3 = use_rust and C.apisix_rs_expr_eval3


local function rust_errmsg()
    local ptr = C.apisix_rs_expr_errmsg(len_buf)
    return ffi_string(ptr, len_buf[0])
end


-- JSON text of a rule, as lua-resty-expr reads the Lua table: the sequence
-- of a table is an array; a table without one is an object, whose contents
-- no rule reads. Numbers are written so that they read back as the same
-- double, which cjson.encode() does not guarantee with its 14 digits.
local function encode(value, buf)
    local t = type(value)
    if t == "string" then
        buf[#buf + 1] = cjson.encode(value)
    elseif t == "number" then
        if value ~= value or value == huge or value == -huge then
            return nil, "a number of the rule is not finite"
        end
        local s
        for precision = 14, 17 do
            s = str_format("%." .. precision .. "g", value)
            if tonumber(s) == value then
                break
            end
        end
        buf[#buf + 1] = s
    elseif t == "boolean" then
        buf[#buf + 1] = value and "true" or "false"
    elseif value == null then
        buf[#buf + 1] = "null"
    elseif t == "table" then
        local n = #value
        if n > 0 then
            buf[#buf + 1] = "["
            for i = 1, n do
                if i > 1 then
                    buf[#buf + 1] = ","
                end
                local ok, err = encode(value[i], buf)
                if not ok then
                    return nil, err
                end
            end
            buf[#buf + 1] = "]"
        elseif next(value) == nil then
            buf[#buf + 1] = "[]"
        else
            buf[#buf + 1] = "{}"
        end
    else
        return nil, "a rule cannot hold a " .. t
    end
    return true
end


local function encode_rule(rule)
    local buf = {}
    local ok, err = encode(rule, buf)
    if not ok then
        return nil, err
    end
    return concat(buf)
end


-- Fills in the slot of a variable. Returns what the caller has to keep
-- alive until the call is over (the string, or the array of elements of a
-- table), or true, or nil and an error.
local function set_value(slot, value)
    local t = type(value)
    if value == nil then
        slot.kind = NIL
    elseif t == "string" then
        slot.kind = STRING
        slot.len = #value
        slot.ptr = value
        return value
    elseif t == "number" then
        slot.kind = NUMBER
        slot.num = value
    elseif t == "boolean" then
        slot.kind = value and TRUE or FALSE
    elseif value == null then
        slot.kind = NULL
    elseif t == "table" then
        -- `has` reads the elements as ipairs() of lua-resty-expr does.
        local n = 0
        for _ in ipairs(value) do
            n = n + 1
        end
        if n == 0 then
            slot.kind = OBJECT
            return true
        end
        local elements = ffi_new(values_t, n)
        for i, element in ipairs(value) do
            local e = elements[i - 1]
            -- The table keeps its element strings alive.
            if type(element) == "table" then
                e.kind = OBJECT
            elseif not set_value(e, element) then
                return nil, "an element of a variable is a " .. type(element)
            end
        end
        slot.kind = ARRAY
        slot.len = n
        slot.ptr = ffi_cast(const_char_ptr_t, elements)
        return elements
    else
        return nil, "a variable is a " .. t
    end
    return true
end


local function finish(rc)
    if rc == EVAL_TRUE then
        return true
    end
    if rc == EVAL_FALSE then
        return false
    end
    return nil, rust_errmsg()
end


local rust_mt = {}
rust_mt.__index = rust_mt

-- Compiled rules by their JSON text. A compiled rule does not change, so the
-- routes and plugins that have the same rule share it, and rebuilding the
-- router does not compile its regexes again while the old router holds
-- them. An entry goes away with the last user of the rule.
local compiled = setmetatable({}, {__mode = "v"})


local function rust_new(rule)
    local json, err = encode_rule(rule)
    if not json then
        return nil, err
    end

    local ex = compiled[json]
    if ex then
        return ex
    end

    local handle = C.apisix_rs_expr_compile(json, #json)
    if handle == nil then
        return nil, rust_errmsg()
    end
    handle = ffi_gc(handle, C.apisix_rs_expr_free)

    local nvars = tonumber(C.apisix_rs_expr_nvars(handle))
    local names = {}
    for i = 1, nvars do
        local ptr = C.apisix_rs_expr_var(handle, i - 1, len_buf)
        names[i] = ffi_string(ptr, len_buf[0])
    end

    ex = setmetatable({handle = handle, nvars = nvars, names = names, json = json},
                      rust_mt)
    compiled[json] = ex
    return ex
end


-- The arguments of apisix-expr for the value of a variable: its kind,
-- number, string and length, or nil for a table, which needs a slot.
local function scalar(value)
    local t = type(value)
    if t == "string" then
        return STRING, 0, value, #value
    end
    if t == "number" then
        return NUMBER, value, nil, 0
    end
    if value == nil then
        return NIL, 0, nil, 0
    end
    if t == "boolean" then
        return value and TRUE or FALSE, 0, nil, 0
    end
    if value == null then
        return NULL, 0, nil, 0
    end
    return nil
end


-- Evaluate with the variable 0, then the variables i1 and i2 too, given as
-- arguments. Each returns nil if a value is a table.
--
-- The results are not returned through tail calls: LuaJIT cannot end a
-- trace that starts in a function when it returns through a tail call to a
-- C function.
local function call1(handle, v0)
    local k0, n0, p0, l0 = scalar(v0)
    if not k0 then
        return nil
    end
    local rc = rs_eval1(handle, k0, n0, p0, l0)
    return rc
end


local function call2(handle, v0, i1, v1)
    local k0, n0, p0, l0 = scalar(v0)
    local k1, n1, p1, l1 = scalar(v1)
    if not (k0 and k1) then
        return nil
    end
    local rc = rs_eval2(handle, k0, n0, p0, l0, i1, k1, n1, p1, l1)
    return rc
end


local function call3(handle, v0, i1, v1, i2, v2)
    local k0, n0, p0, l0 = scalar(v0)
    local k1, n1, p1, l1 = scalar(v1)
    local k2, n2, p2, l2 = scalar(v2)
    if not (k0 and k1 and k2) then
        return nil
    end
    local rc = rs_eval3(handle, k0, n0, p0, l0, i1, k1, n1, p1, l1, i2, k2, n2, p2, l2)
    return rc
end


-- Fills in the slot of the variable `index`, and keeps what it points to
-- alive in `anchors` until the evaluation is over.
local function fill(values, anchors, index, value)
    local anchor, err = set_value(values[index], value)
    if not anchor then
        return nil, err
    end
    anchors[2 * index + 1] = value
    anchors[2 * index + 2] = anchor
    return true
end


-- An evaluation with slots, for a variable that is a table, or a rule that
-- reads more than three variables: v0 is the variable 0, and v1 and v2 are
-- the variables i1 and i2, if they have been read. Reading a variable can
-- yield, and another evaluation of the rule can run meanwhile, so it takes
-- the array of the rule, or a new one when that is in use.
local function eval_slots(self, ctx, v0, i1, v1, i2, v2)
    local n = self.nvars
    local values, anchors = self.values, self.anchors
    if values then
        self.values = nil
    else
        values, anchors = ffi_new(values_t, n), {}
    end

    local rc
    local ok, err = fill(values, anchors, 0, v0)
    if ok and i1 then
        ok, err = fill(values, anchors, i1, v1)
    end
    if ok and i2 then
        ok, err = fill(values, anchors, i2, v2)
    end
    if ok then
        rc = rs_eval(self.handle, values, n)
        while rc >= EVAL_NEED do
            local index = rc - EVAL_NEED
            ok, err = fill(values, anchors, index, ctx[self.names[index + 1]])
            if not ok then
                rc = nil
                break
            end
            rc = rs_eval(self.handle, values, n)
        end
    end

    -- every slot is unfetched again, and the array is free
    ffi_fill(values, n * value_size)
    clear_tab(anchors)
    self.values, self.anchors = values, anchors

    if not rc then
        return nil, err
    end
    return finish(rc)
end


-- The evaluation starts with the first condition of the rule, so it reads
-- the variable 0 first, then each variable that apisix-expr asks for. Up
-- to three of them go to apisix-expr as arguments.
function rust_mt.eval(self, ctx)
    ctx = ctx or ngx.var
    if type(ctx) ~= "table" then
        return nil, "bad ctx type"
    end

    local handle, names = self.handle, self.names
    if self.nvars == 0 then
        return finish(rs_eval(handle, nil, 0))
    end

    local v0 = ctx[names[1]]
    local rc = call1(handle, v0)
    if not rc then
        return eval_slots(self, ctx, v0)
    end
    if rc < EVAL_NEED then
        return finish(rc)
    end

    local i1 = rc - EVAL_NEED
    local v1 = ctx[names[i1 + 1]]
    rc = call2(handle, v0, i1, v1)
    if not rc then
        return eval_slots(self, ctx, v0, i1, v1)
    end
    if rc < EVAL_NEED then
        return finish(rc)
    end

    local i2 = rc - EVAL_NEED
    local v2 = ctx[names[i2 + 1]]
    rc = call3(handle, v0, i1, v1, i2, v2)
    if rc and rc < EVAL_NEED then
        return finish(rc)
    end
    return eval_slots(self, ctx, v0, i1, v1, i2, v2)
end


--- Compiles a rule.
-- @return an object with `eval(ctx)`, or nil and an error message
function _M.new(rule)
    if use_rust then
        return rust_new(rule)
    end
    return lua_expr.new(rule)
end


--- Checks a rule for the Admin API and for synced configuration, with the
-- engine that evaluates it: a rule that apisix-expr does not support is
-- rejected here, instead of failing when it is used.
-- @return true, or nil and an error message
function _M.validate(rule)
    local ex, err = _M.new(rule)
    if not ex then
        return nil, err
    end
    return true
end


--- Whether rules are evaluated by apisix-expr.
function _M.active()
    return use_rust
end


--- A filter_fun for lua-resty-radixtree that evaluates `vars`, then calls
-- `filter_fun`, as radixtree does when it is given `vars` itself: after
-- the method, host and remote_addr checks, and before filter_fun. The
-- caller then passes no `vars` to radixtree.
function _M.radixtree_filter(vars, filter_fun)
    local ex, err = _M.new(vars)
    if not ex then
        return nil, err
    end

    return function (ngx_vars, opts, ...)
        local ok, eval_err = ex:eval(ngx_vars, opts)
        if not ok then
            if ok == nil then
                ngx.log(ngx.ERR, "failed to eval expression: ", eval_err)
            end
            return false
        end

        if filter_fun then
            return filter_fun(ngx_vars, opts, ...)
        end
        return true
    end
end


return _M
