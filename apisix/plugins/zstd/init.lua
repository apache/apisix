--
-- Licensed to the Apache Software Foundation (ASF) under one
-- or more contributor license agreements.  See the NOTICE file
-- distributed with this work for additional information
-- regarding copyright ownership.  The ASF licenses this file
-- to you under the Apache License, Version 2.0 (the
-- "License"); you may not use this file except in compliance
-- with the License.  You may obtain a copy of the License at
--
--     http://www.apache.org/licenses/LICENSE-2.0
--
-- Unless required by applicable law or agreed to in writing,
-- software distributed under the License is distributed on an
-- "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
-- KIND, either express or implied.  See the License for the
-- specific language governing permissions and limitations
-- under the License.
--
local core = require("apisix.core")
local ngx = ngx
local ngx_re_match = ngx.re.match
local ngx_header = ngx.header
local req_http_version = ngx.req.http_version
local str_find = string.find
local str_lower = string.lower
local str_sub = string.sub
local ipairs = ipairs
local tonumber = tonumber
local type = type
local has_zstd, zstd = pcall(require, "apisix.plugins.zstd.binding")


local schema = {
    type = "object",
    properties = {
        types = {
            anyOf = {
                {
                    type = "array",
                    minItems = 1,
                    items = {
                        type = "string",
                        minLength = 1,
                    },
                },
                {
                    enum = {"*"}
                }
            },
            default = {"text/html"}
        },
        min_length = {
            type = "integer",
            minimum = 1,
            default = 20,
        },
        comp_level = {
            type = "integer",
            minimum = 1,
            maximum = 19,
            default = 3,
            -- levels above 19 ("ultra") enlarge the decoder window beyond the
            -- 8 MB that RFC 9659 requires HTTP decoders to support
        },
        http_version = {
            enum = {1.1, 1.0},
            default = 1.1,
        },
        vary = {
            type = "boolean",
        }
    },
}


local _M = {
    version = 0.1,
    priority = 994,
    name = "zstd",
    schema = schema,
}


function _M.check_schema(conf)
    return core.schema.check(schema, conf)
end


local function create_zstd_compressor(comp_level)
    return zstd.compressor:new({level = comp_level})
end


local CODING_ITEM_REGEX =
    [=[^[ \t]*([!#$%&'*+\-.^_`|~0-9A-Za-z]+)[ \t]*(.*)\z]=]
local WEIGHT_REGEX =
    [[^;[ \t]*[qQ]=(0(?:\.[0-9]{0,3})?|1(?:\.0{0,3})?)[ \t]*\z]]


-- read the weights of zstd and the wildcard from one Accept-Encoding line
-- (RFC 9110 section 12.5.3); a weight of 0 means "not acceptable" and an
-- invalid one is treated the same way
local function parse_accept_encoding_line(line, zstd_q, wildcard_q)
    local pos = 1
    local len = #line

    while pos <= len do
        local comma = str_find(line, ",", pos, true)
        local item
        if comma then
            item = str_sub(line, pos, comma - 1)
            pos = comma + 1
        else
            item = str_sub(line, pos)
            pos = len + 1
        end

        local captures, err = ngx_re_match(item, CODING_ITEM_REGEX, "sjo")
        if err then
            core.log.error("failed to match accept-encoding item: ", err)
            return 0, 0
        end

        if captures then
            local coding = str_lower(captures[1])
            if coding == "zstd" or coding == "*" then
                local q = 1
                local rest = captures[2]
                if rest ~= "" then
                    local weight, w_err = ngx_re_match(rest, WEIGHT_REGEX, "jo")
                    if w_err then
                        core.log.error("failed to match qvalue: ", w_err)
                        return 0, 0
                    end
                    q = weight and tonumber(weight[1]) or 0
                end

                if coding == "zstd" then
                    -- a listed zero keeps excluding zstd
                    if zstd_q ~= 0 then
                        zstd_q = q
                    end
                elseif wildcard_q ~= 0 then
                    wildcard_q = q
                end
            end
        end
    end

    return zstd_q, wildcard_q
end


local function check_accept_encoding(ctx)
    -- a table when the request carries more than one Accept-Encoding line
    local accept_encoding = core.request.headers(ctx)["accept-encoding"]
    if not accept_encoding then
        return false
    end

    local zstd_q, wildcard_q
    if type(accept_encoding) == "table" then
        for _, line in ipairs(accept_encoding) do
            zstd_q, wildcard_q = parse_accept_encoding_line(line, zstd_q, wildcard_q)
        end
    else
        zstd_q, wildcard_q = parse_accept_encoding_line(accept_encoding, nil, nil)
    end

    -- the wildcard only matches codings that are not explicitly listed
    if zstd_q ~= nil then
        return zstd_q > 0
    end

    return wildcard_q ~= nil and wildcard_q > 0
end


local function weak_etag_header()
    local etag = ngx_header["Etag"]

    if not etag then
        return
    end

    local regex = [[^(W/)?"([^"]*)"$]]
    local matched, err = ngx.re.match(etag, regex, "jo")
    if err then
        core.log.error("failed to match etag: ", err)
    end
    if not matched then
        -- non-standard etag (not quoted) or a match failure; it cannot be
        -- weakened, so drop it
        core.response.set_header("Etag", nil)
        return
    end

    if not matched[1] then
        -- strong etag, downgrade it
        core.response.set_header("Etag", [[W/"]] .. matched[2] .. [["]])
    else
        -- weak etag, keep it
        return
    end
end


function _M.header_filter(conf, ctx)
    if not has_zstd then
        core.log.error("failed to load the zstd library: ", zstd)
        return
    end

    local allow_encoding = check_accept_encoding(ctx)
    if not allow_encoding then
        return
    end

    local content_encoded = ngx_header["Content-Encoding"]
    if content_encoded then
        -- Don't compress if Content-Encoding is present in upstream data
        return
    end

    local types = conf.types
    local content_type = ngx_header["Content-Type"]
    if not content_type then
        -- Like Nginx, don't compress if Content-Type is missing
        return
    end

    if type(types) == "table" then
        local matched = false
        local from = core.string.find(content_type, ";")
        if from then
            content_type = str_sub(content_type, 1, from - 1)
        end

        for _, ty in ipairs(types) do
            if content_type == ty then
                matched = true
                break
            end
        end

        if not matched then
            return
        end
    end

    local content_length = tonumber(ngx_header["Content-Length"])
    if content_length then
        local min_length = conf.min_length
        if content_length < min_length then
            return
        end
        -- Like Nginx, don't check min_length if Content-Length is missing
    end

    local http_version = req_http_version()
    if http_version < conf.http_version then
        return
    end

    if conf.vary then
        core.response.add_header("Vary", "Accept-Encoding")
    end

    local compressor = create_zstd_compressor(conf.comp_level)
    if not compressor then
        core.log.error("failed to create zstd compressor")
        return
    end

    ctx.zstd_matched = true
    ctx.compressor = compressor
    core.response.set_header("Content-Length", nil)
    core.response.set_header("Content-Encoding", "zstd")
    weak_etag_header()
end


function _M.body_filter(conf, ctx)
    if not ctx.zstd_matched then
        return
    end

    local chunk, eof = ngx.arg[1], ngx.arg[2]
    if type(chunk) == "string" and chunk ~= "" then
        local encode_chunk = ctx.compressor:compress(chunk)
        ngx.arg[1] = encode_chunk .. ctx.compressor:flush()
    end

    if eof then
        -- overwriting the arg[1], results into partial response
        ngx.arg[1] = ngx.arg[1] .. ctx.compressor:finish()
        -- release the context now instead of waiting for the GC; a response
        -- that ends before this point is released by the binding's finalizer
        ctx.compressor:free()
    end
end


return _M
