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
local require = require
local core = require("apisix.core")
local rr_balancer = require("apisix.balancer.roundrobin")
local plugin = require("apisix.plugin")
local t1k = require "resty.t1k"
local expr = require("resty.expr.v1")

local ngx = ngx
local ngx_now = ngx.now
local string = string
local fmt = string.format
local tostring = tostring
local tonumber = tonumber
local ipairs = ipairs

local plugin_name = "chaitin-waf"

local vars_schema = {
    type = "array",
}

local lrucache = core.lrucache.new({
    ttl = 300, count = 1024
})

local match_schema = {
    type = "array",
    items = {
        type = "object",
        properties = {
            vars = vars_schema
        }
    },
}

local plugin_schema = {
    type = "object",
    properties = {
        mode = {
            type = "string",
            enum = { "off", "monitor", "block" }
        },
        match = match_schema,
        append_waf_resp_header = {
            type = "boolean",
            default = true
        },
        append_waf_debug_header = {
            type = "boolean",
            default = false
        },
        allow_degradation = {
            -- Leave unset to inherit the plugin metadata value.
            type = "boolean"
        },
        config = {
            type = "object",
            properties = {
                connect_timeout = {
                    type = "integer",
                },
                send_timeout = {
                    type = "integer",
                },
                read_timeout = {
                    type = "integer",
                },
                req_body_size = {
                    type = "integer",
                },
                keepalive_size = {
                    type = "integer",
                },
                keepalive_timeout = {
                    type = "integer",
                },
                real_client_ip = {
                    type = "boolean"
                },
                log_resp = {
                    type = "boolean"
                },
                resp_body_size = {
                    type = "integer",
                    minimum = 0
                },
                extra_ignored_content_types = {
                    type = "string"
                }
            },
        },
    },
}

local metadata_schema = {
    type = "object",
    title = "Shared SafeLine WAF settings",
    description = "Configure the detection service nodes and defaults for plugin instances.",
    ["x-i18n"] = {zh = {
        title = "雷池 WAF 共享设置",
        description = "配置检测服务节点及插件实例的默认设置。",
    }},
    ["x-ui"] = {order = {"nodes", "mode", "allow_degradation", "config"}},
    properties = {
        mode = {
            type = "string",
            enum = { "off", "monitor", "block" },
            title = "Default detection mode",
            description = "An instance mode takes precedence. The fallback is monitor. "
                        .. "Use off to skip checks, monitor to log detections, "
                        .. "or block to enforce the WAF's decision.",
            ["x-i18n"] = {zh = {
                title = "默认检测模式",
                description = "实例设置的模式优先，均未设置时使用 monitor。"
                           .. "off 跳过检测，monitor 记录结果，"
                           .. "block 按 WAF 的判定拦截。",
            }},
        },
        allow_degradation = {
            type = "boolean",
            default = false,
            title = "Allow requests if WAF integration fails",
            description = "Let requests continue when nodes are unavailable or detection fails. "
                        .. "An explicit instance setting takes precedence, including false.",
            ["x-i18n"] = {zh = {
                title = "WAF 集成故障时放行请求",
                description = "节点不可用或检测失败时放行请求。"
                           .. "实例的显式设置优先，包括 false。",
            }},
        },
        nodes = {
            type = "array",
            title = "WAF service nodes",
            description = "Configure at least one SafeLine WAF detection service endpoint.",
            ["x-i18n"] = {zh = {
                title = "WAF 服务节点",
                description = "至少配置一个雷池 WAF 检测服务端点。",
            }},
            items = {
                type = "object",
                ["x-ui"] = {order = {"host", "port"}},
                properties = {
                    host = {
                        type = "string",
                        pattern = "^\\*?[0-9a-zA-Z-._\\[\\]:/]+$",
                        title = "Host",
                        description = "Address of the SafeLine WAF detection service.",
                        ["x-i18n"] = {zh = {
                            title = "主机",
                            description = "雷池 WAF 检测服务的地址。",
                        }},
                    },
                    port = {
                        type = "integer",
                        minimum = 1,
                        default = 80,
                        title = "Port",
                        description = "Port of the SafeLine WAF detection service.",
                        ["x-i18n"] = {zh = {
                            title = "端口",
                            description = "雷池 WAF 检测服务的端口。",
                        }},
                    },
                },
                required = { "host" }
            },
            minItems = 1,
        },
        config = {
            type = "object",
            title = "Advanced WAF settings",
            description = "Settings on a plugin instance override the corresponding fields here.",
            ["x-i18n"] = {zh = {
                title = "WAF 高级设置",
                description = "插件实例中已设置的字段会覆盖此处对应的字段。",
            }},
            ["x-ui"] = {order = {
                "connect_timeout", "send_timeout", "read_timeout",
                "keepalive_size", "keepalive_timeout", "req_body_size",
                "real_client_ip", "log_resp", "resp_body_size", "extra_ignored_content_types",
            }},
            properties = {
                connect_timeout = {
                    type = "integer",
                    default = 1000, -- milliseconds
                    title = "Connection timeout",
                    description = "Time allowed to connect to the WAF service, in milliseconds.",
                    ["x-i18n"] = {zh = {
                        title = "连接超时",
                        description = "连接 WAF 服务的超时时间，单位为毫秒。",
                    }},
                },
                send_timeout = {
                    type = "integer",
                    default = 1000, -- milliseconds
                    title = "Send timeout",
                    description = "Timeout for sending data to the WAF service, in milliseconds.",
                    ["x-i18n"] = {zh = {
                        title = "发送超时",
                        description = "发送数据至 WAF 的超时时间，单位为毫秒。",
                    }},
                },
                read_timeout = {
                    type = "integer",
                    default = 1000, -- milliseconds
                    title = "Read timeout",
                    description = "Timeout for reading from the WAF service, in milliseconds.",
                    ["x-i18n"] = {zh = {
                        title = "读取超时",
                        description = "读取 WAF 数据的超时时间，单位为毫秒。",
                    }},
                },
                req_body_size = {
                    type = "integer",
                    default = 1024,
                    title = "Request body limit",
                    description = "Maximum amount of the request body sent for detection, in KB.",
                    ["x-i18n"] = {zh = {
                        title = "请求体大小上限",
                        description = "送检的请求体大小上限，单位为 KB。",
                    }},
                },
                -- maximum concurrent idle connections to
                -- the SafeLine WAF detection service
                keepalive_size = {
                    type = "integer",
                    default = 256,
                    title = "Idle connection limit",
                    description = "Maximum number of idle connections to the WAF service.",
                    ["x-i18n"] = {zh = {
                        title = "空闲连接数上限",
                        description = "可同时保留的 WAF 服务空闲连接数上限。",
                    }},
                },
                keepalive_timeout = {
                    type = "integer",
                    default = 60000, -- milliseconds
                    title = "Idle connection timeout",
                    description = "How long an idle connection can stay open, in milliseconds.",
                    ["x-i18n"] = {zh = {
                        title = "空闲连接超时",
                        description = "空闲连接可保持打开的时长，单位为毫秒。",
                    }},
                },
                real_client_ip = {
                    type = "boolean",
                    default = true,
                    title = "Send resolved client IP",
                    description = "Send the client IP resolved by APISIX. "
                                .. "When disabled, send the directly connected peer's IP.",
                    ["x-i18n"] = {zh = {
                        title = "发送解析后的客户端 IP",
                        description = "发送 APISIX 解析得到的客户端 IP。"
                                   .. "关闭时发送直连对端的 IP。",
                    }},
                },
                -- report the response to the WAF detection service
                log_resp = {
                    type = "boolean",
                    default = false,
                    title = "Report responses",
                    description = "Also report responses to the WAF service for inspection.",
                    ["x-i18n"] = {zh = {
                        title = "上报响应",
                        description = "同时将响应上报给 WAF 服务进行检测。",
                    }},
                },
                -- amount of the response body to report, in KB,
                -- 0 disables body buffering
                resp_body_size = {
                    type = "integer",
                    minimum = 0,
                    default = 4,
                    title = "Reported response body size",
                    description = "Amount of response body reported, in KB. When reporting is on, "
                                .. "set to 0 to report only the status line and response headers.",
                    ["x-i18n"] = {zh = {
                        title = "上报的响应体大小",
                        description = "上报的响应体大小，单位为 KB。"
                                   .. "设为 0 时仅上报状态行和响应头。",
                    }},
                },
                -- extra response content types (comma separated) to skip
                -- on top of the built-in ignored list
                extra_ignored_content_types = {
                    type = "string",
                    title = "Additional ignored content types",
                    description = "Comma-separated response Content-Type values to skip "
                                .. "in addition to the built-in list when reporting responses.",
                    ["x-i18n"] = {zh = {
                        title = "额外忽略的内容类型",
                        description = "以逗号分隔的响应 Content-Type 列表。"
                                   .. "上报响应时额外跳过这些类型。",
                    }},
                }
            },
            default = {},
        },
    },
    required = { "nodes" },
}

-- every field of the config object, both in plugin_schema and metadata_schema
local config_fields = {
    "connect_timeout",
    "send_timeout",
    "read_timeout",
    "req_body_size",
    "keepalive_size",
    "keepalive_timeout",
    "real_client_ip",
    "log_resp",
    "resp_body_size",
    "extra_ignored_content_types",
}

local _M = {
    version = 0.1,
    priority = 2700,
    name = plugin_name,
    schema = plugin_schema,
    metadata_schema = metadata_schema
}

local global_server_picker

local HEADER_CHAITIN_WAF = "X-APISIX-CHAITIN-WAF"
local HEADER_CHAITIN_WAF_ERROR = "X-APISIX-CHAITIN-WAF-ERROR"
local HEADER_CHAITIN_WAF_TIME = "X-APISIX-CHAITIN-WAF-TIME"
local HEADER_CHAITIN_WAF_STATUS = "X-APISIX-CHAITIN-WAF-STATUS"
local HEADER_CHAITIN_WAF_ACTION = "X-APISIX-CHAITIN-WAF-ACTION"
local HEADER_CHAITIN_WAF_SERVER = "X-APISIX-CHAITIN-WAF-SERVER"
local blocked_message = [[{"code": %s, "success":false, ]] ..
        [["message": "blocked by Chaitin SafeLine Web Application Firewall", "event_id": "%s"}]]
local warning_message = "chaitin-waf monitor mode: request would have been rejected, event_id: "


function _M.check_schema(conf, schema_type)
    if schema_type == core.schema.TYPE_METADATA then
        return core.schema.check(metadata_schema, conf)
    end

    local ok, err = core.schema.check(plugin_schema, conf)

    if not ok then
        return false, err
    end

    if conf.match then
        for _, m in ipairs(conf.match) do
            local ok, err = expr.new(m.vars)
            if not ok then
                return false, "failed to validate the 'vars' expression: " .. err
            end
        end
    end

    return true
end


local function get_healthy_chaitin_server_nodes(metadata, checker)
    local nodes = metadata.nodes
    local new_nodes = core.table.new(0, #nodes)

    for i = 1, #nodes do
        local host, port = nodes[i].host, nodes[i].port
        new_nodes[host .. ":" .. tostring(port)] = 1
    end

    return new_nodes
end


local function get_chaitin_server(metadata, ctx)
    if not global_server_picker or global_server_picker.upstream ~= metadata.value.nodes then
        local up_nodes = get_healthy_chaitin_server_nodes(metadata.value)
        if core.table.nkeys(up_nodes) == 0 then
            return nil, nil, "no healthy nodes"
        end
        core.log.info("chaitin-waf nodes: ", core.json.delay_encode(up_nodes))

        global_server_picker = rr_balancer.new(up_nodes, metadata.value.nodes)
    end

    local server = global_server_picker.get(ctx)
    local host, port, err = core.utils.parse_addr(server)
    if err then
        return nil, nil, err
    end

    return host, port, nil
end


local function check_match(conf, ctx)
    if not conf.match or #conf.match == 0 then
        return true
    end

    for _, match in ipairs(conf.match) do
        local cache_key = tostring(match.vars)

        local exp, err = lrucache(cache_key, nil, function(vars)
            return expr.new(vars)
        end, match.vars)

        if not exp then
            local msg = "failed to create match expression for " ..
                        tostring(match.vars) .. ", err: " .. tostring(err)
            return false, msg
        end

        local matched = exp:eval(ctx.var)
        if matched then
            return true
        end
    end

    return false
end


local function get_conf(conf, metadata)
    local t = {
        mode = "monitor",
        real_client_ip = true,
    }

    -- only copy what the config actually sets, so that a plugin level config
    -- overrides the metadata defaults field by field instead of wholesale
    local function apply(config)
        if not config then
            return
        end

        for _, name in ipairs(config_fields) do
            local value = config[name]
            if value ~= nil then
                t[name] = value
            end
        end
    end

    -- metadata config first, then route/service level config overrides it
    apply(metadata.config)
    apply(conf.config)

    t.mode = conf.mode or metadata.mode or t.mode

    return t
end


local function do_access(conf, ctx)
    local extra_headers = {}

    local metadata = plugin.plugin_metadata(plugin_name)
    local allow_degradation = conf.allow_degradation
    if allow_degradation == nil then
        allow_degradation = core.table.try_read_attr(metadata, "value", "allow_degradation")
                            or false
    end

    if not core.table.try_read_attr(metadata, "value", "nodes") then
        extra_headers[HEADER_CHAITIN_WAF] = "err"
        extra_headers[HEADER_CHAITIN_WAF_ERROR] = "missing metadata"

        if allow_degradation then
            core.log.warn("chaitin-waf: missing metadata, degradation enabled, passing request")
            return nil, nil, extra_headers
        end

        return 500, nil, extra_headers
    end

    local host, port, err = get_chaitin_server(metadata, ctx)
    if err then
        extra_headers[HEADER_CHAITIN_WAF] = "unhealthy"
        extra_headers[HEADER_CHAITIN_WAF_ERROR] = tostring(err)

        if allow_degradation then
            core.log.warn("chaitin-waf: no healthy nodes, degradation enabled, passing request")
            return nil, nil, extra_headers
        end

        return 500, nil, extra_headers
    end

    core.log.info("picked chaitin-waf server: ", host, ":", port)
    local t = get_conf(conf, metadata.value)
    t.host = host
    t.port = port

    extra_headers[HEADER_CHAITIN_WAF_SERVER] = host

    local mode = t.mode or "monitor"
    if mode == "off" then
        extra_headers[HEADER_CHAITIN_WAF] = "off"
        return nil, nil, extra_headers
    end

    local match, err = check_match(conf, ctx)
    if not match then
        if err then
            extra_headers[HEADER_CHAITIN_WAF] = "err"
            extra_headers[HEADER_CHAITIN_WAF_ERROR] = tostring(err)
            return 500, nil, extra_headers
        else
            extra_headers[HEADER_CHAITIN_WAF] = "no"
            return nil, nil, extra_headers
        end
    end

    if t.real_client_ip then
        t.client_ip = core.request.get_remote_client_ip(ctx)
    else
        t.client_ip = core.request.get_ip(ctx)
    end
    core.log.info("chaitin-waf client_ip: ", t.client_ip)

    local start_time = ngx_now() * 1000
    local ok, err, result = t1k.do_access(t, false)

    extra_headers[HEADER_CHAITIN_WAF_TIME] = ngx_now() * 1000 - start_time

    if not ok then
        extra_headers[HEADER_CHAITIN_WAF] = "waf-err"
        local err_msg = tostring(err)
        if core.string.find(err_msg, "timeout") then
            extra_headers[HEADER_CHAITIN_WAF] = "timeout"
        end
        extra_headers[HEADER_CHAITIN_WAF_ERROR] = tostring(err)

        if allow_degradation then
            core.log.warn("chaitin-waf: WAF error (", err_msg,
                          "), degradation enabled, passing request")
            return nil, nil, extra_headers
        end

        if mode == "monitor" then
            core.log.warn("chaitin-waf monitor mode: detected waf error - ", err_msg)
            return nil, nil, extra_headers
        end

        return 500, nil, extra_headers
    else
        extra_headers[HEADER_CHAITIN_WAF] = "yes"
        extra_headers[HEADER_CHAITIN_WAF_ACTION] = "pass"
    end

    local code = 200
    extra_headers[HEADER_CHAITIN_WAF_STATUS] = code

    if result and result.status and result.status ~= 200 and result.event_id then
        extra_headers[HEADER_CHAITIN_WAF_STATUS] = result.status
        extra_headers[HEADER_CHAITIN_WAF_ACTION] = "reject"

        if mode == "monitor" then
            core.log.warn(warning_message, result.event_id)
            return nil, nil, extra_headers
        end

        core.log.error("request rejected by chaitin-waf, event_id: " .. result.event_id)

        return tonumber(result.status),
               fmt(blocked_message, result.status, result.event_id) .. "\n",
               extra_headers
    end

    return nil, nil, extra_headers
end


function _M.access(conf, ctx)
    local code, msg, extra_headers = do_access(conf, ctx)

    if not conf.append_waf_debug_header then
        extra_headers[HEADER_CHAITIN_WAF_ERROR] = nil
        extra_headers[HEADER_CHAITIN_WAF_SERVER] = nil
    end

    if conf.append_waf_resp_header then
        core.response.set_header(extra_headers)
    end

    return code, msg
end


function _M.header_filter(conf, ctx)
    t1k.do_header_filter()
end


function _M.body_filter(conf, ctx)
    t1k.do_body_filter()
end


function _M.log(conf, ctx)
    t1k.do_log()
end


return _M
