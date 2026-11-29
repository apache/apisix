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

local core = require("apisix.core")
local plugin = require("apisix.plugin")
local bp_manager_mod = require("apisix.utils.batch-processor-manager")
local fetch_log = require("apisix.utils.log-util").get_full_log
local service_fetch = require("apisix.http.service").get
local ngx = ngx
local udp = ngx.socket.udp
local format = string.format
local concat = table.concat
local tostring = tostring
local ipairs = ipairs
local floor = math.floor
local unpack = unpack

local plugin_name = "datadog"
local defaults = {
    host = "127.0.0.1",
    port = 8125,
    namespace = "apisix",
    constant_tags = {"source:apisix"}
}

-- DogStatsD agent's default receive buffer (dogstatsd_buffer_size); datagrams
-- larger than this are silently truncated, so cap coalescing here
local MAX_DATAGRAM_SIZE = 8192

local batch_processor_manager = bp_manager_mod.new(plugin_name)

-- Shared schema for individual tag strings.
local tag_schema = {
    type = "string",
    -- Tags must be between 1 and 200 characters.
    minLength = 1,
    maxLength = 200,
    -- Tags must follow the Datadog tag format:
    --   - `^[\p{L}]`: Must start with any kind of Unicode letter.
    --   - `[\p{L}\p{N}_.:/-]*`: Followed by Unicode letters (\p{L}), numbers (\p{N}),
    --     or the allowed special characters (underscore, hyphen, colon,
    --     period, and slash).
    --   - `(?<!:)$`: Must not end with a colon.
    pattern = [[^[\p{L}][\p{L}\p{N}_.:/-]*(?<!:)$]]
}

local schema = {
    type = "object",
    properties = {
        prefer_name = {type = "boolean", default = true},
        include_path = {type = "boolean", default = false},
        include_method = {type = "boolean", default = false},
        constant_tags = {
            type = "array",
            items = tag_schema,
            default = {}
        }
    }
}

local metadata_schema = {
    type = "object",
    ["x-ui"] = {order = {"host", "port", "namespace", "constant_tags", "max_pending_entries"}},
    properties = {
        host = {
            type = "string", default = defaults.host,
            title = "DogStatsD host", ["x-i18n"] = {zh = {title = "DogStatsD 主机"}},
        },
        port = {
            type = "integer", minimum = 0, default = defaults.port,
            title = "DogStatsD port", ["x-i18n"] = {zh = {title = "DogStatsD 端口"}},
        },
        namespace = {
            type = "string", default = defaults.namespace,
            title = "Metric namespace", ["x-i18n"] = {zh = {title = "指标命名空间"}},
        },
        constant_tags = {
            type = "array",
            items = tag_schema,
            default = defaults.constant_tags,
            title = "Constant tags",
            description = "Instance tags are appended to these shared tags.",
            ["x-i18n"] = {zh = {title = "固定标签", description = "插件实例的标签会追加到这组共享标签。"}},
        }
    },
}

local _M = {
    version = 0.1,
    priority = 495,
    name = plugin_name,
    schema = batch_processor_manager:wrap_schema(schema),
    metadata_schema = batch_processor_manager:wrap_metadata_schema(metadata_schema),
}


function _M.check_schema(conf, schema_type)
    if schema_type == core.schema.TYPE_METADATA then
        return core.schema.check(metadata_schema, conf)
    end
    return core.schema.check(schema, conf)
end


local function generate_tag(entry, const_tags)
    local tags
    if const_tags and #const_tags > 0 then
        tags = core.table.clone(const_tags)
    else
        tags = {}
    end

    if entry.constant_tags and #entry.constant_tags > 0 then
        for _, tag in ipairs(entry.constant_tags) do
            core.table.insert(tags, tag)
        end
    end

    local variable_tags = {
        {"route_name", entry.route_id},
        {"path", entry.path},
        {"method", entry.method},
        {"service_name", entry.service_id},
        {"consumer", entry.consumer and entry.consumer.username},
        {"balancer_ip", entry.balancer_ip},
        {"response_status", entry.response.status},
        {
            "response_status_class",
            entry.response.status and floor(entry.response.status / 100) .. "xx"
        },
        {"scheme", entry.scheme}
    }

    for _, tag in ipairs(variable_tags) do
        local key, value = unpack(tag)
        if value and value ~= "" then
            core.table.insert(tags, key .. ":" .. value)
        end
    end

    if #tags > 0 then
        return "|#" .. concat(tags, ',')
    end

    return ""
end


-- Build the DogStatsD metric lines for one entry.
local function build_metrics(entry, metadata)
    -- Generate prefix & suffix according dogstatsd udp data format.
    local suffix = generate_tag(entry, metadata.value.constant_tags)
    local prefix = metadata.value.namespace
    if prefix ~= "" then
        prefix = prefix .. "."
    end

    local metrics = {
        format("%s:%s|%s%s", prefix .. "request.counter", 1, "c", suffix),
        format("%s:%s|%s%s", prefix .. "request.latency", entry.latency, "h", suffix),
    }

    if entry.upstream_latency then
        core.table.insert(metrics, format("%s:%s|%s%s", prefix .. "upstream.latency",
                                           entry.upstream_latency, "h", suffix))
    end

    core.table.insert(metrics, format("%s:%s|%s%s", prefix .. "apisix.latency",
                                      entry.apisix_latency, "h", suffix))
    core.table.insert(metrics, format("%s:%s|%s%s", prefix .. "ingress.size",
                                      entry.request.size, "ms", suffix))
    core.table.insert(metrics, format("%s:%s|%s%s", prefix .. "egress.size",
                                      entry.response.size, "ms", suffix))

    return metrics
end


local function push_metrics(entries)
    -- Fetching metadata details
    local metadata = plugin.plugin_metadata(plugin_name)
    core.log.info("metadata of plugin ", plugin_name, " found: ", metadata ~= nil)

    if not metadata then
        core.log.info("received nil metadata: using metadata defaults: ",
                      core.json.delay_encode(defaults, true))
        metadata = {}
        metadata.value = defaults
    end

    local host, port = metadata.value.host, metadata.value.port
    core.log.info("sending batch metrics to dogstatsd: ", host, ":", port)

    -- reuse a single socket for the whole batch instead of one per entry
    local sock = udp()
    local ok, err = sock:setpeername(host, port)
    if not ok then
        return false, "failed to connect to UDP server: host[" .. host
                      .. "] port[" .. tostring(port) .. "] err: " .. err
    end

    local err_msg, first_fail
    for i = 1, #entries do
        local lines = build_metrics(entries[i], metadata)
        local payload = concat(lines, "\n")

        local send_ok, send_err
        if #payload <= MAX_DATAGRAM_SIZE then
            -- coalesce the entry's metrics into one datagram
            send_ok, send_err = sock:send(payload)
        else
            -- too large to coalesce safely: one datagram per metric
            for j = 1, #lines do
                if #lines[j] > MAX_DATAGRAM_SIZE then
                    core.log.warn("dogstatsd metric line exceeds ", MAX_DATAGRAM_SIZE,
                                  " bytes, agent may truncate it")
                end
                send_ok, send_err = sock:send(lines[j])
                if not send_ok then
                    break
                end
            end
        end

        if not send_ok then
            err_msg = "failed to send metrics to dogstatsd server: host[" .. host
                      .. "] port[" .. tostring(port) .. "] err: " .. send_err
            first_fail = i
            break
        end
    end

    ok, err = sock:close()
    if not ok then
        core.log.error("failed to close the UDP connection, host[",
                       host, "] port[", port, "] ", err)
    end

    if err_msg then
        return false, err_msg, first_fail
    end

    return true
end


function _M.log(conf, ctx)
    local entry = fetch_log(ngx, {})
    entry.balancer_ip = ctx.balancer_ip or ""
    entry.scheme = ctx.upstream_scheme or ""

    -- if prefer_name is set, fetch the service/route name. If the name is nil, fall back to id.
    if conf.prefer_name then
        if entry.service_id and entry.service_id ~= "" then
            local svc = service_fetch(entry.service_id)

            if svc and svc.value.name ~= "" then
                entry.service_id =  svc.value.name
            end
        end

        if ctx.route_name and ctx.route_name ~= "" then
            entry.route_id = ctx.route_name
        end
    end

    if conf.include_path then
        if ctx.curr_req_matched and ctx.curr_req_matched._path then
            entry.path = ctx.curr_req_matched._path
        end
    end

    if conf.include_method then
        entry.method = ctx.var.method
    end

    if conf.constant_tags and #conf.constant_tags > 0 then
        entry.constant_tags = core.table.clone(conf.constant_tags)
    end

    if batch_processor_manager:add_entry(conf, entry) then
        return
    end

    batch_processor_manager:add_entry_to_new_processor(conf, entry, ctx, push_metrics)
end

return _M
