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
local bp_manager_mod  = require("apisix.utils.batch-processor-manager")
local log_util        = require("apisix.utils.log-util")
local core            = require("apisix.core")
local http            = require("resty.http")
local url             = require("net.url")

local tostring = tostring
local ipairs   = ipairs

local plugin_name = "http-logger"
local batch_processor_manager = bp_manager_mod.new("http logger", plugin_name)

local log_fields = {
    anyOf = {
        {
            type = "string",
            description = "Enter fixed text or a request variable beginning with $.",
            ["x-i18n"] = {
                zh = {description = "填写固定文本，或以 $ 开头的请求变量。"}
            },
            examples = {"$uri", "$status", "$request_method"},
        },
        {type = "number"},
        {type = "boolean"},
        {type = "object", additionalProperties = true},
        {type = "array"},
        {type = "null"},
    },
}


local log_field_name = {
    title = "Field name",
    ["x-i18n"] = {zh = {title = "字段名"}},
}


local log_format = {
    type = "object",
    title = "Custom log format",
    description = "Choose which fields to write to each log entry.",
    ["x-i18n"] = {
        zh = {
            title = "自定义日志格式",
            description = "指定每条日志要输出的字段。",
        },
    },
    ["x-ui"] = {field_name = log_field_name, omit_empty = true},
    additionalProperties = log_fields,
    examples = {{path = "$uri", status = "$status"}},
}


local function additional_log_fields(min_properties)
    return {
        type = "object",
        title = "Additional log fields",
        description = "Adds fields when the default log format is in use. Existing default fields "
                      .. "keep their values when names overlap.",
        ["x-i18n"] = {
            zh = {
                title = "追加日志字段",
                description = "使用默认日志格式时追加字段。重名字段保留默认日志中的值。",
            },
        },
        ["x-ui"] = {
            field_name = log_field_name,
            omit_empty = true,
            inactiveWhen = {field = "log_format", minProperties = min_properties},
        },
        additionalProperties = log_fields,
        examples = {{method = "$request_method"}},
    }
end


local function describe_field(field, title, zh_title, description, zh_description)
    field.title = title
    field.description = description
    field["x-i18n"] = {zh = {title = zh_title, description = zh_description}}
end


local instance_log_format = core.table.clone(log_format)
describe_field(instance_log_format, "Custom log format", "自定义日志格式",
    "Omit this field to inherit the shared format. A configured object replaces the shared format in full.",
    "留空时继承插件元数据中的日志格式。填写后，整份格式用于当前实例。")


local schema = {
    type = "object",
    description = "Send logs from this plugin instance to an HTTP endpoint.",
    ["x-i18n"] = {zh = {description = "把当前插件实例的日志发送到指定的 HTTP 地址。"}},
    ["x-ui"] = {order = {
        "uri", "auth_header", "ssl_verify", "timeout",
        "log_format", "log_format_extra", "concat_method",
        "include_req_body", "include_req_body_expr", "max_req_body_bytes",
        "include_resp_body", "include_resp_body_expr", "max_resp_body_bytes",
        "batch_max_size", "inactive_timeout", "buffer_duration", "max_retry_count", "retry_delay", "name",
    }},
    properties = {
        uri = core.table.clone(core.schema.uri_def),
        auth_header = {type = "string"},
        timeout = {type = "integer", minimum = 1, default = 3},
        log_format = instance_log_format,
        log_format_extra = additional_log_fields(0),
        include_req_body = {type = "boolean", default = false},
        include_req_body_expr = {
            type = "array",
            minItems = 1,
            items = {
                type = "array"
            }
        },
        include_resp_body = {type = "boolean", default = false},
        include_resp_body_expr = {
            type = "array",
            minItems = 1,
            items = {
                type = "array"
            }
        },
        max_req_body_bytes = {type = "integer", minimum = 1, default = 524288},
        max_resp_body_bytes = {type = "integer", minimum = 1, default = 524288},
        concat_method = {type = "string", default = "json",
                         enum = {"json", "new_line"}},
        ssl_verify = {type = "boolean", default = false},
    },
    encrypt_fields = {"auth_header"},
    required = {"uri"}
}


schema = batch_processor_manager:wrap_schema(schema)
local fields = schema.properties
describe_field(fields.uri, "Log destination URL", "日志接收地址",
    "The HTTP or HTTPS endpoint that receives log batches.",
    "接收批量日志的 HTTP 或 HTTPS 地址。")
fields.uri.examples = {"https://logs.example.com/ingest"}
describe_field(fields.auth_header, "Authorization header", "鉴权请求头",
    "The Authorization value sent to the log receiver.",
    "发送给日志接收端的 Authorization 请求头值。")
describe_field(fields.ssl_verify, "Verify receiver certificate", "校验接收端 TLS 证书",
    "Applies when the destination URL uses HTTPS.",
    "日志接收地址使用 HTTPS 时生效。")
describe_field(fields.timeout, "Delivery timeout (seconds)", "投递超时（秒）",
    "Socket timeout for sending logs to the receiver.",
    "APISIX 向接收端投递日志时使用的网络超时。")
describe_field(fields.log_format_extra, "Additional log fields", "追加日志字段",
    "Adds fields to the built-in format when no custom format is active. Built-in values win on name conflicts.",
    "使用内置日志格式时追加字段。自定义格式生效时跳过追加，重名时保留内置字段的值。")
describe_field(fields.concat_method, "Batch encoding", "批量日志格式",
    "Choose a JSON array (json) or one JSON object per line (new_line).",
    "可选 JSON 数组（json）或每行一个 JSON 对象（new_line）。")
describe_field(fields.include_req_body, "Include request body", "记录请求体")
describe_field(fields.include_req_body_expr, "Request body conditions", "请求体记录条件",
    "Conditions apply when request body logging is enabled.",
    "开启记录请求体后，只有满足这些条件的请求才会记录请求体。")
describe_field(fields.max_req_body_bytes, "Request body limit (bytes)", "请求体上限（字节）",
    "Larger request bodies are truncated in the log.",
    "日志中的请求体超过此大小时截断。")
describe_field(fields.include_resp_body, "Include response body", "记录响应体")
describe_field(fields.include_resp_body_expr, "Response body conditions", "响应体记录条件",
    "Conditions apply when response body logging is enabled.",
    "开启记录响应体后，只有满足这些条件的请求才会记录响应体。")
describe_field(fields.max_resp_body_bytes, "Response body limit (bytes)", "响应体上限（字节）",
    "Larger response bodies are truncated in the log.",
    "日志中的响应体超过此大小时截断。")
describe_field(fields.batch_max_size, "Maximum batch entries", "每批日志条数")
describe_field(fields.inactive_timeout, "Idle flush timeout (seconds)", "空闲发送超时（秒）")
describe_field(fields.buffer_duration, "Maximum buffer time (seconds)", "最长缓冲时间（秒）")
describe_field(fields.max_retry_count, "Maximum retry count", "最大重试次数")
describe_field(fields.retry_delay, "Retry delay (seconds)", "重试间隔（秒）")
describe_field(fields.name, "Batch processor name", "批处理器名称")


local metadata_schema = batch_processor_manager:wrap_metadata_schema({
    type = "object",
    description = "Shared log settings for http-logger. A format set on a route or service "
                  .. "takes precedence for that instance.",
    ["x-i18n"] = {
        zh = {description = "为使用 http-logger 的路由和服务提供共享配置。"
                            .. "路由或服务单独设置的日志格式优先。"},
    },
    ["x-ui"] = {order = {"log_format", "log_format_extra", "max_pending_entries"}},
    properties = {
        log_format = log_format,
        log_format_extra = additional_log_fields(1),
    },
})

local max_pending_entries = metadata_schema.properties.max_pending_entries
max_pending_entries.title = "Maximum pending log entries"
max_pending_entries["x-i18n"] = {
    zh = {
        title = "待处理日志上限",
        description = "每个 worker 可积压的日志条数。达到上限后丢弃新日志。",
    },
}


local _M = {
    version = 0.1,
    priority = 410,
    name = plugin_name,
    schema = schema,
    metadata_schema = metadata_schema,
}


function _M.check_schema(conf, schema_type)
    if schema_type == core.schema.TYPE_METADATA then
        return core.schema.check(metadata_schema, conf)
    end

    local check = {"uri"}
    core.utils.check_https(check, conf, plugin_name)
    core.utils.check_tls_bool({"ssl_verify"}, conf, plugin_name)

    local ok, err = core.schema.check(schema, conf)
    if not ok then
        return nil, err
    end
    return log_util.check_log_schema(conf)
end


local function send_http_data(conf, log_message)
    local err_msg
    local res = true
    local url_decoded = url.parse(conf.uri)
    local host = url_decoded.host
    local port = url_decoded.port

    core.log.info("sending a batch logs to ", conf.uri)

    if ((not port) and url_decoded.scheme == "https") then
        port = 443
    elseif not port then
        port = 80
    end

    local httpc = http.new()
    httpc:set_timeout(conf.timeout * 1000)
    local ok, err = httpc:connect(host, port)

    if not ok then
        return false, "failed to connect to host[" .. host .. "] port["
            .. tostring(port) .. "] " .. err
    end

    if url_decoded.scheme == "https" then
        ok, err = httpc:ssl_handshake(true, host, conf.ssl_verify)
        if not ok then
            return false, "failed to perform SSL with host[" .. host .. "] "
                .. "port[" .. tostring(port) .. "] " .. err
        end
    end

    local content_type
    if conf.concat_method == "json" then
        content_type = "application/json"
    else
        content_type = "text/plain"
    end

    local httpc_res, httpc_err = httpc:request({
        method = "POST",
        path = #url_decoded.path ~= 0 and url_decoded.path or "/",
        query = url_decoded.query,
        body = log_message,
        headers = {
            ["Host"] = url_decoded.host,
            ["Content-Type"] = content_type,
            ["Authorization"] = conf.auth_header
        }
    })

    if not httpc_res then
        return false, "error while sending data to [" .. host .. "] port["
            .. tostring(port) .. "] " .. httpc_err
    end

    -- some error occurred in the server
    if httpc_res.status >= 400 then
        res =  false
        err_msg = "server returned status code[" .. httpc_res.status .. "] host["
            .. host .. "] port[" .. tostring(port) .. "] "
            .. "body[" .. httpc_res:read_body() .. "]"
    end

    return res, err_msg
end


_M.access = log_util.check_and_read_req_body


function _M.body_filter(conf, ctx)
    log_util.collect_body(conf, ctx)
end


function _M.log(conf, ctx)
    local entry = log_util.get_log_entry(plugin_name, conf, ctx)

    if not entry.route_id then
        entry.route_id = "no-matched"
    end

    if batch_processor_manager:add_entry(conf, entry) then
        return
    end

    -- Generate a function to be executed by the batch processor
    local func = function(entries, batch_max_size)
        local data, err

        if conf.concat_method == "json" then
            if batch_max_size == 1 then
                data, err = core.json.encode(entries[1]) -- encode as single {}
            else
                data, err = core.json.encode(entries) -- encode as array [{}]
            end

        elseif conf.concat_method == "new_line" then
            if batch_max_size == 1 then
                data, err = core.json.encode(entries[1]) -- encode as single {}
            else
                local t = core.table.new(#entries, 0)
                for i, entry in ipairs(entries) do
                    t[i], err = core.json.encode(entry)
                    if err then
                        core.log.warn("failed to encode http log: ", err, ", log data: ", entry)
                        break
                    end
                end
                data = core.table.concat(t, "\n") -- encode as multiple string
            end

        else
            -- defensive programming check
            err = "unknown concat_method " .. (conf.concat_method or "nil")
        end

        if not data then
            return false, 'error occurred while encoding the data: ' .. err
        end

        return send_http_data(conf, data)
    end

    batch_processor_manager:add_entry_to_new_processor(conf, entry, ctx, func)
end


return _M
