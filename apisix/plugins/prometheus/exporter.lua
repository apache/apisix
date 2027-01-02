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
local require         = require
local base_prometheus = require("prometheus")
local tonumber        = tonumber
local core      = require("apisix.core")
local plugin    = require("apisix.plugin")
local control   = require("apisix.control.v1")
local ipairs    = ipairs
local pairs     = pairs
local ngx       = ngx
local ffi       = require("ffi")
local C         = ffi.C
local pcall = pcall
local select = select
local type = type
local tostring = tostring
local prometheus
local prometheus_bkp
local router = require("apisix.router")
local get_routes = router.http_routes
local get_ssls   = router.ssls
local get_services = require("apisix.http.service").services
local get_consumers = require("apisix.consumer").consumers
local get_upstreams = require("apisix.upstream").upstreams
local get_global_rules = require("apisix.global_rules").global_rules
local get_global_rules_prev_index = require("apisix.global_rules").get_pre_index
local clear_tab = core.table.clear
local get_stream_routes = router.stream_routes
local get_protos = require("apisix.plugins.grpc-transcode.proto").protos
local service_fetch = require("apisix.http.service").get
local latency_details = require("apisix.utils.log-util").latency_details_in_ms
local xrpc = require("apisix.stream.xrpc")
local process_metrics = require("apisix.plugins.prometheus.process_metrics")
local unpack = unpack
local next = next
local str_sub = string.sub
local utf8_invalid_offset = require("lua-utf8").invalidoffset
local process = require("ngx.process")
local tonumber = tonumber
local shdict_prometheus_cache = ngx.shared["prometheus-cache"]
local ngx_timer_every = ngx.timer.every

if not shdict_prometheus_cache then
    error("lua_shared_dict \"prometheus-cache\" not configured")
end

local plugin_name = "prometheus"
local default_export_uri = "/apisix/prometheus/metrics"
-- Default set of latency buckets, 1ms to 60s:
local DEFAULT_BUCKETS = {1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 30000, 60000}
-- Default set of LLM token buckets, suitable for prompt/completion token counts.
-- OTel GenAI semconv does not prescribe bucket boundaries for token histograms,
-- so these are tuned to real-world token ranges (dense around common prompt
-- sizes) with the upper bound raised to 1M to cover large-context models.
local DEFAULT_TOKEN_BUCKETS = {1, 10, 50, 100, 200, 500, 1000, 2000, 5000, 10000,
                               20000, 50000, 100000, 200000, 500000, 1000000}

-- Max byte length for model-name labels. Model names are client-supplied, so
-- cap them to stop arbitrarily long strings from exhausting the metrics shm.
-- Non-scalar values become "<non-scalar>" so pointer strings never enter the index.
local MAX_MODEL_LABEL_LEN = 128

local function model_to_label(val)
    if val == nil then
        return nil
    end
    local t = type(val)
    if t == "string" then
        return str_sub(val, 1, MAX_MODEL_LABEL_LEN)
    elseif t == "number" then
        return str_sub(tostring(val), 1, MAX_MODEL_LABEL_LEN)
    else
        return "<non-scalar>"
    end
end
-- Default refresh interval
local DEFAULT_REFRESH_INTERVAL = 15

local CACHED_METRICS_KEY = "cached_metrics_text"

local metrics = {}

local inner_tab_arr = {}

local exporter_timer_running = false

local exporter_timer_created = false

local function gen_arr(...)
    clear_tab(inner_tab_arr)
    for i = 1, select('#', ...) do
        inner_tab_arr[i] = select(i, ...)
    end

    return inner_tab_arr
end

local extra_labels_tbl = {}

local function extra_labels(name, ctx)
    clear_tab(extra_labels_tbl)

    local attr = plugin.plugin_attr("prometheus")
    local metrics = attr.metrics

    if metrics and metrics[name] and metrics[name].extra_labels then
        local labels = metrics[name].extra_labels
        for _, kv in ipairs(labels) do
            local val, v = next(kv)
            if ctx then
                val = ctx.var[v:sub(2)]
                if val == nil then
                    val = ""
                end
            end
            core.table.insert(extra_labels_tbl, val)
        end
    end

    return extra_labels_tbl
end


local lrucache = core.lrucache.new({
    type = "plugin",
})


local metric_label_map = {
    http_status = {"code", "route", "matched_uri", "matched_host", "service", "consumer", "node",
        "request_type", "request_llm_model", "llm_model", "response_source"},
    http_latency = {"type", "route", "service", "consumer", "node",
        "request_type", "request_llm_model", "llm_model"},
    bandwidth = {"type", "route", "service", "consumer", "node",
        "request_type", "request_llm_model", "llm_model"},
    llm_latency = {"type", "route_id", "service_id", "consumer", "node",
        "request_type", "request_llm_model", "llm_model"},
    llm_prompt_tokens = {"route_id", "service_id", "consumer", "node",
        "request_type", "request_llm_model", "llm_model"},
    llm_completion_tokens = {"route_id", "service_id", "consumer", "node",
        "request_type", "request_llm_model", "llm_model"},
    llm_active_connections = {"route", "route_id", "matched_uri", "matched_host",
        "service", "service_id", "consumer", "node",
        "request_type", "request_llm_model", "llm_model"},
    llm_prompt_tokens_dist = {"route_id", "service_id", "consumer", "node",
        "request_type", "request_llm_model", "llm_model"},
    llm_completion_tokens_dist = {"route_id", "service_id", "consumer", "node",
        "request_type", "request_llm_model", "llm_model"},
    ai_cache_hits_total = {"layer", "route", "route_id", "service", "service_id",
        "consumer", "node", "request_type", "request_llm_model", "llm_model"},
    ai_cache_misses_total = {"route", "route_id", "service", "service_id",
        "consumer", "node", "request_type", "request_llm_model", "llm_model"},
    ai_cache_bypasses_total = {"route", "route_id", "service", "service_id",
        "consumer", "node", "request_type", "request_llm_model", "llm_model"},
    ai_cache_embedding_latency = {"route", "route_id", "service", "service_id",
        "consumer", "node", "request_type", "request_llm_model", "llm_model"},
}


local function append_tables(...)
    local res = {}
    for _, tab in ipairs({...}) do
        for _, v in ipairs(tab) do
            core.table.insert(res, v)
        end
    end
    return res
end


-- shared and read-only: avoids allocating in the log hot path
local empty_disabled_map = {}


local function build_disabled_label_metric_map(disabled_labels)
    local disabled_label_metric_map = {}
    for metric_name, labels in pairs(disabled_labels) do
        disabled_label_metric_map[metric_name] = {}
        for _, label in ipairs(labels) do
            disabled_label_metric_map[metric_name][label] = true
        end
    end
    return disabled_label_metric_map
end


-- Returns metric_name -> {label = true}, rebuilt only when the metadata changes.
local function get_disabled_label_metric_map()
    local metadata = plugin.plugin_metadata(plugin_name)
    if not (metadata and metadata.value and metadata.value.disabled_labels
            and metadata.modifiedIndex) then
        return empty_disabled_map
    end

    return lrucache(plugin_name, metadata.modifiedIndex,
                    build_disabled_label_metric_map, metadata.value.disabled_labels)
end


local function get_enabled_label_values_for_metric(metric_name, disabled_label_metric_map, ...)
    local label_values = gen_arr(...)

    -- fast path: nothing disabled for this metric
    local disabled_labels = disabled_label_metric_map[metric_name]
    if not disabled_labels then
        return label_values
    end

    -- iterate the ordered label list rather than `label_values`: a nil value
    -- must not end the scan early, and extra_labels after the built-ins stay untouched
    local metric_labels = metric_label_map[metric_name]
    for i = 1, #metric_labels do
        if disabled_labels[metric_labels[i]] then
            label_values[i] = ""
        end
    end

    return label_values
end


local _M = {
    metric_label_map = metric_label_map,
}


local function init_stream_metrics()
    -- service and service_id follow the http metrics: both hold the id unless
    -- prefer_name puts the name in service, and both are empty for a session
    -- that never got as far as a route with a service
    metrics.stream_connection_total = prometheus:counter("stream_connection_total",
        "Total number of connections handled per stream route in APISIX",
        {"route", "service", "service_id"})

    -- Keyed by listen_addr rather than by route: a session can end before any
    -- stream route is matched, and the byte counters come from nginx, which
    -- only knows the listening address. service and service_id split that
    -- total further.
    metrics.stream_active_connections = prometheus:gauge(
        "stream_active_connections",
        "Number of stream sessions currently being proxied per listening address and service",
        {"listen_addr", "service", "service_id"})

    metrics.stream_status = prometheus:counter("stream_status",
        "Stream sessions per termination status in APISIX",
        {"code", "listen_addr", "service", "service_id", "node"})

    metrics.stream_bandwidth = prometheus:counter("stream_bandwidth",
        "Total bandwidth in bytes proxied by the stream subsystem in APISIX",
        {"listen_addr", "service", "service_id", "type", "side"})

    xrpc.init_metrics(prometheus)
end


-- src/stream/ngx_stream.h; 403 is reachable through ngx_stream_access_module
-- and the stream ip-restriction plugin
local STREAM_NGINX_CODES = {
    [200] = true, [400] = true, [403] = true,
    [500] = true, [502] = true, [503] = true,
}

-- $stream_session_reason carries the fine grained termination reason; the
-- metric aggregates it onto the status codes nginx itself uses for stream
-- sessions, so no synthetic code ever shows up in apisix_stream_status.
local STREAM_REASON_TO_CODE = {
    closed = "200",
    -- a worker going away is a gateway side action, not a failed session
    shutdown = "200",
    client_rst = "400",
    client_read_error = "400",
    client_error = "400",
    upstream_rst = "502",
    upstream_read_error = "502",
    upstream_error = "502",
    connect_timeout = "502",
    connect_failed = "502",
    recv_timeout = "502",
    send_timeout = "502",
    upstream_timeout = "502",
}


-- Active session counts and byte counters are maintained by nginx in a shared
-- memory zone (apisix_stream_metrics_zone) so that they keep moving during a
-- long-lived session instead of only landing when it ends. The zone holds
-- process wide totals, so it is read while the exposition is built rather than
-- on a timer of its own -- which means once per refresh_interval, in the
-- privileged agent that fills the metrics cache.
local STREAM_BANDWIDTH_DIRECTIONS = {
    {"downstream_ingress", "ingress", "downstream"},
    {"downstream_egress", "egress", "downstream"},
    {"upstream_egress", "egress", "upstream"},
    {"upstream_ingress", "ingress", "upstream"},
}

-- How much of each zone total has already been added to the counter. This
-- lives in the metric dict rather than in worker memory so that every worker
-- reads the same value, and so that it is dropped together with the counters
-- it describes whenever that dict is flushed.
local STREAM_PUBLISHED_PREFIX = "stream_bytes_published:"

-- Advancing a baseline is a read-modify-write and shdict has no
-- compare-and-set, so only one reader converts totals to deltas at a time.
-- Whoever loses the race leaves the baselines alone and the delta it skipped
-- is picked up by the next read. The expiry keeps a worker that dies mid
-- publish from wedging the metric.
local STREAM_PUBLISH_LOCK = "stream_bytes_publishing"
local STREAM_PUBLISH_LOCK_TTL = 10


-- The same rule as the http metrics: the id, or the name with prefer_name.
-- Resolved once per session: preread labels the zone with it and the log
-- phase reuses it, so all four metrics name a session the same way even if
-- its service is renamed while it is open.
local function stream_service_labels(conf, ctx)
    local labels = ctx.prometheus_stream_service
    if labels then
        return labels[1], labels[2]
    end

    local service, service_id = "", ""
    local id = ctx.service_id
    local name = ctx.service_name
    if not id then
        -- a route with an upstream_id keeps its service_id without the service
        -- being merged in, and the http metrics still label it with it
        id = ctx.matched_route.value.service_id
        if id then
            local fetched = conf.prefer_name == true and service_fetch(id)
            name = fetched and fetched.value.name
        end
    end

    if id then
        service_id = tostring(id)
        service = conf.prefer_name == true and name or service_id
    end

    ctx.prometheus_stream_service = {service, service_id}
    return service, service_id
end


-- The zone is read where neither the session nor the plugin conf is at hand,
-- so a session carries its label values into the zone itself; "" on a slot
-- that was never labelled.
local function stream_zone_labels(entry)
    local labels = entry.labels
    return labels[1] or "", labels[2] or ""
end

local stream_metrics_lib
local stream_metrics_lib_checked = false
local stream_zone_unavailable = false


-- Only the runtime check is latched. Whether the zone itself is readable is
-- decided per read: it comes and goes with the configuration, and caching a
-- miss would leave the worker silently blind once it came back.
local function stream_metrics_zone()
    if stream_metrics_lib_checked then
        return stream_metrics_lib
    end
    stream_metrics_lib_checked = true

    local ok, lib = pcall(require, "resty.apisix.stream.metrics")
    if not ok then
        core.log.warn("stream bandwidth and active connection metrics need a ",
                      "runtime providing resty.apisix.stream.metrics")
        return nil
    end

    stream_metrics_lib = lib
    return lib
end


local function stream_bandwidth_counter_exists(dict, counter, values)
    -- Match lua-prometheus's unprefixed shared-dictionary keys. The prefix is
    -- only added when the metric is rendered.
    local labels = core.table.new(#values, 0)
    for i, name in ipairs(counter.label_names) do
        local value = values[i]
        local invalid = utf8_invalid_offset(value)
        if invalid then
            value = str_sub(value, 1, invalid - 1)
        end
        value = value:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n")
        labels[i] = name .. '="' .. value .. '"'
    end
    return dict:get(counter.name .. "{" .. core.table.concat(labels, ",") .. "}") ~= nil
end


local function publish_stream_bytes(dict, listen_addr, service, service_id, direction,
                                    total)
    local field = direction[1]

    if type(total) ~= "number" then
        core.log.error("stream metrics zone reported no ", field, " for ",
                       listen_addr, " service ", service_id)
        return
    end

    -- a service name can hold any character but this one
    local key = STREAM_PUBLISHED_PREFIX .. listen_addr .. "\31" .. service .. "\31"
                .. service_id .. "\31" .. field

    local published = dict:get(key)
    if total == published then
        return
    end

    local counter = metrics.stream_bandwidth
    local labels = gen_arr(listen_addr, service, service_id, direction[2], direction[3])
    if published == nil then
        local exists = stream_bandwidth_counter_exists(dict, counter, labels)
        if total == 0 and not exists then
            return
        end
        -- With a surviving counter, the missing delta cannot be recovered.
        -- Rebaseline at the current total to avoid replaying historical bytes.
        published = exists and total or 0
    end

    -- Advance the baseline before counting: a write that failed while the
    -- delta was counted would re-count the same range on every later read.
    local ok, err = dict:safe_set(key, total)
    if not ok then
        core.log.error("failed to advance the stream bandwidth baseline for ",
                       key, ": ", err)
        return
    end

    -- a total below what was published means the zone was recreated, which
    -- rebaselines rather than emitting a negative delta
    if total > published then
        counter:inc(total - published, labels)
    end
end


local function collect_stream_zone_metrics()
    if not metrics.stream_active_connections then
        return
    end

    local lib = stream_metrics_zone()
    if not lib then
        return
    end

    local dict = prometheus.dict

    -- Taken before the zone is sampled, not after: two readers that sampled at
    -- different instants would otherwise serialize in the opposite order, and
    -- the older sample would pull the baseline back over a range the fresher
    -- one had already counted. shdict has no compare-and-set, so this is an
    -- expiring key rather than a real mutex.
    local publishing, add_err = dict:safe_add(STREAM_PUBLISH_LOCK, true,
                                              STREAM_PUBLISH_LOCK_TTL)
    if not publishing and add_err ~= "exists" then
        core.log.error("failed to take the stream bandwidth lock: ", add_err)
    end

    local entries, err = lib.dump()
    if not entries then
        if publishing then
            dict:delete(STREAM_PUBLISH_LOCK)
        end

        -- report the transition, not every read: without the zone in the
        -- configuration this is a steady state, not an incident
        if not stream_zone_unavailable then
            stream_zone_unavailable = true
            core.log.warn("stream bandwidth and active connection metrics are off: ", err)
        end
        return
    end
    stream_zone_unavailable = false

    for _, entry in ipairs(entries) do
        local listen_addr = entry.listen_addr
        local service, service_id = stream_zone_labels(entry)

        -- the gauge carries no baseline and every reader writes the same
        -- value, so it is published whether or not this one took the lock
        metrics.stream_active_connections:set(entry.active,
            gen_arr(listen_addr, service, service_id))

        if publishing then
            for _, direction in ipairs(STREAM_BANDWIDTH_DIRECTIONS) do
                publish_stream_bytes(dict, listen_addr, service, service_id, direction,
                                     entry[direction[1]])
            end
        end
    end

    if publishing then
        -- Commit the buffered counter increments before another reader can
        -- use the shared counters to recover a missing baseline.
        prometheus._counter:sync()
        dict:delete(STREAM_PUBLISH_LOCK)
    end
end


local function get_refresh_interval()
    local attr = plugin.plugin_attr("prometheus")
    if attr and attr.refresh_interval then
        return attr.refresh_interval
    end
    return DEFAULT_REFRESH_INTERVAL
end


function _M.http_init(prometheus_enabled_in_stream)
    -- todo: support hot reload, we may need to update the lua-prometheus
    -- library
    if ngx.get_phase() ~= "init" and ngx.get_phase() ~= "init_worker"  then
        if prometheus_bkp then
            prometheus = prometheus_bkp
            process_metrics.start(get_refresh_interval())
        end
        return
    end

    clear_tab(metrics)
    -- Newly added metrics should follow the naming best practices described in
    -- https://prometheus.io/docs/practices/naming/#metric-names
    -- For example,
    -- 1. Add unit as the suffix
    -- 2. Add `_total` as the suffix if the metric type is counter
    -- 3. Use base unit
    -- We keep the old metric names for the compatibility.

    -- across all services
    local metric_prefix = "apisix_"
    local attr = plugin.plugin_attr("prometheus")
    if attr and attr.metric_prefix then
        metric_prefix = attr.metric_prefix
    end

    local status_metrics_exptime = core.table.try_read_attr(attr, "metrics",
                                   "http_status", "expire")
    local latency_metrics_exptime = core.table.try_read_attr(attr, "metrics",
                                   "http_latency", "expire")
    local bandwidth_metrics_exptime = core.table.try_read_attr(attr, "metrics",
                                   "bandwidth", "expire")
    local upstream_status_exptime = core.table.try_read_attr(attr, "metrics",
                                   "upstream_status", "expire")
    local llm_latency_exptime = core.table.try_read_attr(attr, "metrics", "llm_latency", "expire")
    local llm_prompt_tokens_exptime = core.table.try_read_attr(attr, "metrics",
                                                            "llm_prompt_tokens", "expire")
    local llm_completion_tokens_exptime = core.table.try_read_attr(attr, "metrics",
                                                            "llm_completion_tokens", "expire")
    local llm_active_connections_exptime = core.table.try_read_attr(attr, "metrics",
                                                            "llm_active_connections", "expire")
    local llm_prompt_tokens_dist_exptime = core.table.try_read_attr(attr, "metrics",
                                                            "llm_prompt_tokens_dist", "expire")
    local llm_completion_tokens_dist_exptime = core.table.try_read_attr(attr, "metrics",
                                                            "llm_completion_tokens_dist", "expire")
    local ai_cache_hits_exptime = core.table.try_read_attr(attr, "metrics",
                                                            "ai_cache_hits_total", "expire")
    local ai_cache_misses_exptime = core.table.try_read_attr(attr, "metrics",
                                                            "ai_cache_misses_total", "expire")
    local ai_cache_bypasses_exptime = core.table.try_read_attr(attr, "metrics",
                                                            "ai_cache_bypasses_total", "expire")
    local ai_cache_embedding_latency_exptime = core.table.try_read_attr(attr, "metrics",
                                                            "ai_cache_embedding_latency", "expire")

    prometheus = base_prometheus.init("prometheus-metrics", {
        prefix = metric_prefix,
        remove_expired_keys_interval = attr and attr.remove_expired_keys_interval,
    })

    metrics.connections = prometheus:gauge("nginx_http_current_connections",
            "Number of HTTP connections",
            {"state"})

    metrics.requests = prometheus:gauge("http_requests_total",
            "The total number of client requests since APISIX started")

    -- The first batch can arrive in the log phase, where registration cannot yield.
    metrics.batch_process_entries = prometheus:gauge("batch_process_entries",
            "batch process remaining entries", {"name", "route_id", "server_addr"})

    metrics.etcd_reachable = prometheus:gauge("etcd_reachable",
            "Config server etcd reachable from APISIX, 0 is unreachable")

    metrics.node_info = prometheus:gauge("node_info",
            "Info of APISIX node",
            {"hostname", "version"})

    metrics.etcd_modify_indexes = prometheus:gauge("etcd_modify_indexes",
            "Etcd modify index for APISIX keys",
            {"key"})

    metrics.shared_dict_capacity_bytes = prometheus:gauge("shared_dict_capacity_bytes",
            "The capacity of each nginx shared DICT since APISIX start",
            {"name"})

    metrics.shared_dict_free_space_bytes = prometheus:gauge("shared_dict_free_space_bytes",
            "The free space of each nginx shared DICT since APISIX start",
            {"name"})

    metrics.upstream_status = prometheus:gauge("upstream_status",
            "Upstream status from health check",
            {"name", "ip", "port"},
            upstream_status_exptime)

    -- per service

    -- The consumer label indicates the name of consumer corresponds to the
    -- request to the route/service, it will be an empty string if there is
    -- no consumer in request.
    metrics.status = prometheus:counter("http_status",
            "HTTP status codes per service in APISIX",
            append_tables(metric_label_map.http_status, extra_labels("http_status")),
            status_metrics_exptime)

    local buckets = DEFAULT_BUCKETS
    if attr and attr.default_buckets then
        buckets = attr.default_buckets
    end

    metrics.latency = prometheus:histogram("http_latency",
            "HTTP request latency in milliseconds per service in APISIX",
            append_tables(metric_label_map.http_latency, extra_labels("http_latency")),
            buckets, latency_metrics_exptime)

    metrics.bandwidth = prometheus:counter("bandwidth",
            "Total bandwidth in bytes consumed per service in APISIX",
            append_tables(metric_label_map.bandwidth, extra_labels("bandwidth")),
            bandwidth_metrics_exptime)

    local llm_latency_buckets = DEFAULT_BUCKETS
    if attr and attr.llm_latency_buckets then
        llm_latency_buckets = attr.llm_latency_buckets
    end

    -- The "type" label distinguishes latency kinds, mirroring apisix_http_latency:
    --   total - full response latency (both ai_chat and ai_stream)
    --   ttft  - time to first token (ai_stream only)
    metrics.llm_latency = prometheus:histogram("llm_latency",
            "LLM request latency in milliseconds",
            append_tables(metric_label_map.llm_latency, extra_labels("llm_latency")),
            llm_latency_buckets,
            llm_latency_exptime)

    metrics.llm_prompt_tokens = prometheus:counter("llm_prompt_tokens",
            "LLM service consumed prompt tokens",
            append_tables(metric_label_map.llm_prompt_tokens,
                          extra_labels("llm_prompt_tokens")),
            llm_prompt_tokens_exptime)

    metrics.llm_completion_tokens = prometheus:counter("llm_completion_tokens",
            "LLM service consumed completion tokens",
            append_tables(metric_label_map.llm_completion_tokens,
                          extra_labels("llm_completion_tokens")),
            llm_completion_tokens_exptime)

    metrics.llm_active_connections = prometheus:gauge("llm_active_connections",
            "Number of active connections to LLM service",
            append_tables(metric_label_map.llm_active_connections,
                          extra_labels("llm_active_connections")),
            llm_active_connections_exptime)

    local llm_prompt_tokens_buckets = DEFAULT_TOKEN_BUCKETS
    if attr and attr.llm_prompt_tokens_buckets then
        llm_prompt_tokens_buckets = attr.llm_prompt_tokens_buckets
    end
    metrics.llm_prompt_tokens_dist = prometheus:histogram("llm_prompt_tokens_dist",
        "LLM prompt tokens distribution per request",
        append_tables(metric_label_map.llm_prompt_tokens_dist,
                      extra_labels("llm_prompt_tokens_dist")),
        llm_prompt_tokens_buckets,
        llm_prompt_tokens_dist_exptime)

    local llm_completion_tokens_buckets = DEFAULT_TOKEN_BUCKETS
    if attr and attr.llm_completion_tokens_buckets then
        llm_completion_tokens_buckets = attr.llm_completion_tokens_buckets
    end
    metrics.llm_completion_tokens_dist = prometheus:histogram("llm_completion_tokens_dist",
        "LLM completion tokens distribution per request",
        append_tables(metric_label_map.llm_completion_tokens_dist,
                      extra_labels("llm_completion_tokens_dist")),
        llm_completion_tokens_buckets,
        llm_completion_tokens_dist_exptime)

    metrics.ai_cache_hits_total = prometheus:counter("ai_cache_hits_total",
            "Total AI cache hits served, per cache layer",
            append_tables(metric_label_map.ai_cache_hits_total,
                          extra_labels("ai_cache_hits_total")),
            ai_cache_hits_exptime)

    metrics.ai_cache_misses_total = prometheus:counter("ai_cache_misses_total",
            "Total AI cache misses",
            append_tables(metric_label_map.ai_cache_misses_total,
                          extra_labels("ai_cache_misses_total")),
            ai_cache_misses_exptime)

    metrics.ai_cache_bypasses_total = prometheus:counter("ai_cache_bypasses_total",
            "Total AI cache bypassed requests",
            append_tables(metric_label_map.ai_cache_bypasses_total,
                          extra_labels("ai_cache_bypasses_total")),
            ai_cache_bypasses_exptime)

    local ai_cache_embedding_latency_buckets = DEFAULT_BUCKETS
    if attr and attr.ai_cache_embedding_latency_buckets then
        ai_cache_embedding_latency_buckets = attr.ai_cache_embedding_latency_buckets
    end
    metrics.ai_cache_embedding_latency = prometheus:histogram("ai_cache_embedding_latency",
            "Latency of AI cache embedding calls in milliseconds",
            append_tables(metric_label_map.ai_cache_embedding_latency,
                          extra_labels("ai_cache_embedding_latency")),
            ai_cache_embedding_latency_buckets,
            ai_cache_embedding_latency_exptime)

    process_metrics.init(prometheus)

    if prometheus_enabled_in_stream then
        init_stream_metrics()
    end
end


function _M.stream_init()
    if ngx.get_phase() ~= "init" and ngx.get_phase() ~= "init_worker"  then
        process_metrics.start(get_refresh_interval())
        return
    end

    if not pcall(function() return C.ngx_meta_lua_ffi_shdict_udata_to_zone end) then
        core.log.error("need to build APISIX-Runtime to support L4 metrics")
        return
    end

    clear_tab(metrics)

    local metric_prefix = "apisix_"
    local attr = plugin.plugin_attr("prometheus")
    if attr and attr.metric_prefix then
        metric_prefix = attr.metric_prefix
    end

    prometheus = base_prometheus.init("prometheus-metrics", {
        prefix = metric_prefix,
        remove_expired_keys_interval = attr and attr.remove_expired_keys_interval,
    })

    init_stream_metrics()

    process_metrics.init(prometheus)
    process_metrics.start(get_refresh_interval())
end


local AI_CACHE_STATUS_METRICS = {
    HIT    = "ai_cache_hits_total",
    MISS   = "ai_cache_misses_total",
    BYPASS = "ai_cache_bypasses_total",
}


-- `layer` is only registered on ai_cache_hits_total, where it leads the label list
local function ai_cache_label_values(name, ctx, layer)
    local vars = ctx.var

    local route_id = ""
    local route_name = ""
    local balancer_ip = ctx.balancer_ip or ""
    local service_id = ""
    local service_name = ""
    local consumer_name = ctx.consumer_name or ""

    local matched_route = ctx.matched_route and ctx.matched_route.value
    if matched_route then
        route_id = matched_route.id
        route_name = matched_route.name or ""
        service_id = matched_route.service_id or ""
        if service_id ~= "" then
            local fetched_service = service_fetch(service_id)
            service_name = fetched_service and fetched_service.value.name or ""
        end
    end

    local disabled_label_metric_map = get_disabled_label_metric_map()

    if layer then
        return get_enabled_label_values_for_metric(name, disabled_label_metric_map,
            layer, route_name, route_id, service_name, service_id,
            consumer_name, balancer_ip,
            vars.request_type, model_to_label(vars.request_llm_model),
            model_to_label(vars.llm_model),
            unpack(extra_labels(name, ctx)))
    end

    return get_enabled_label_values_for_metric(name, disabled_label_metric_map,
        route_name, route_id, service_name, service_id,
        consumer_name, balancer_ip,
        vars.request_type, model_to_label(vars.request_llm_model),
        model_to_label(vars.llm_model),
        unpack(extra_labels(name, ctx)))
end


function _M.http_log(conf, ctx)
    local vars = ctx.var
    local disabled_label_metric_map = get_disabled_label_metric_map()

    local route_id = ""
    local balancer_ip = ctx.balancer_ip or ""
    local service_id = ""
    local consumer_name = ctx.consumer_name or ""

    local matched_route = ctx.matched_route and ctx.matched_route.value
    if matched_route then
        route_id = matched_route.id
        service_id = matched_route.service_id or ""
        if conf.prefer_name == true then
            route_id = matched_route.name or route_id
            if service_id ~= "" then
                local service = service_fetch(service_id)
                service_id = service and service.value.name or service_id
            end
        end
    end

    local matched_uri = ""
    local matched_host = ""
    if ctx.curr_req_matched then
        matched_uri = ctx.curr_req_matched._path or ""
        matched_host = ctx.curr_req_matched._host or ""
    end

    local response_source = core.response.get_response_source(ctx)

    -- Truncate model names before they become label values. vars.request_llm_model /
    -- vars.llm_model keep their full values for other consumers; only the metrics path
    -- is capped.
    local request_llm_model_label = model_to_label(vars.request_llm_model)
    local llm_model_label = model_to_label(vars.llm_model)

    metrics.status:inc(1,
        get_enabled_label_values_for_metric("http_status", disabled_label_metric_map,
            vars.status, route_id, matched_uri, matched_host,
            service_id, consumer_name, balancer_ip,
            vars.request_type, request_llm_model_label, llm_model_label,
            response_source,
            unpack(extra_labels("http_status", ctx))))

    local latency, upstream_latency, apisix_latency = latency_details(ctx)

    local latency_extra_label_values = extra_labels("http_latency", ctx)

    metrics.latency:observe(latency,
        get_enabled_label_values_for_metric("http_latency", disabled_label_metric_map,
            "request", route_id, service_id, consumer_name, balancer_ip,
            vars.request_type, request_llm_model_label, llm_model_label,
            unpack(latency_extra_label_values)))

    if upstream_latency then
        metrics.latency:observe(upstream_latency,
            get_enabled_label_values_for_metric("http_latency", disabled_label_metric_map,
                "upstream", route_id, service_id, consumer_name, balancer_ip,
                vars.request_type, request_llm_model_label, llm_model_label,
                unpack(latency_extra_label_values)))
    end

    metrics.latency:observe(apisix_latency,
        get_enabled_label_values_for_metric("http_latency", disabled_label_metric_map,
            "apisix", route_id, service_id, consumer_name, balancer_ip,
            vars.request_type, request_llm_model_label, llm_model_label,
            unpack(latency_extra_label_values)))

    local bandwidth_extra_label_values = extra_labels("bandwidth", ctx)

    metrics.bandwidth:inc(vars.request_length,
        get_enabled_label_values_for_metric("bandwidth", disabled_label_metric_map,
            "ingress", route_id, service_id, consumer_name, balancer_ip,
            vars.request_type, request_llm_model_label, llm_model_label,
            unpack(bandwidth_extra_label_values)))

    metrics.bandwidth:inc(vars.bytes_sent,
        get_enabled_label_values_for_metric("bandwidth", disabled_label_metric_map,
            "egress", route_id, service_id, consumer_name, balancer_ip,
            vars.request_type, request_llm_model_label, llm_model_label,
            unpack(bandwidth_extra_label_values)))

    if vars.request_type == "ai_stream" or vars.request_type == "ai_chat" then
        local llm_time_to_first_token = vars.llm_time_to_first_token
        -- error responses (429/5xx) also carry a real millisecond value in
        -- llm_time_to_first_token, so filter them out here: llm_latency has no
        -- status label and must keep measuring served responses only.
        if llm_time_to_first_token ~= "0" and (tonumber(vars.status) or 0) < 400 then
            -- type="total": full response latency. For non-streaming this equals
            -- llm_time_to_first_token; for streaming, that var holds only the
            -- TTFT, so use apisix_upstream_response_time (refreshed on every
            -- chunk) to capture the time until the whole response completes.
            metrics.llm_latency:observe(tonumber(vars.apisix_upstream_response_time),
                get_enabled_label_values_for_metric("llm_latency", disabled_label_metric_map,
                    "total", route_id, service_id, consumer_name, balancer_ip,
                    vars.request_type, request_llm_model_label, llm_model_label,
                    unpack(extra_labels("llm_latency", ctx))))

            -- type="ttft": time to first token, only streaming exposes a real one.
            if vars.request_type == "ai_stream" then
                metrics.llm_latency:observe(tonumber(llm_time_to_first_token),
                    get_enabled_label_values_for_metric("llm_latency", disabled_label_metric_map,
                        "ttft", route_id, service_id, consumer_name, balancer_ip,
                        vars.request_type, request_llm_model_label, llm_model_label,
                        unpack(extra_labels("llm_latency", ctx))))
            end
        end

        metrics.llm_prompt_tokens:inc(tonumber(vars.llm_prompt_tokens),
            get_enabled_label_values_for_metric("llm_prompt_tokens", disabled_label_metric_map,
                route_id, service_id, consumer_name, balancer_ip,
                vars.request_type, request_llm_model_label, llm_model_label,
                unpack(extra_labels("llm_prompt_tokens", ctx))))

        metrics.llm_prompt_tokens_dist:observe(tonumber(vars.llm_prompt_tokens),
            get_enabled_label_values_for_metric("llm_prompt_tokens_dist",
                disabled_label_metric_map,
                route_id, service_id, consumer_name, balancer_ip,
                vars.request_type, request_llm_model_label, llm_model_label,
                unpack(extra_labels("llm_prompt_tokens_dist", ctx))))

        metrics.llm_completion_tokens:inc(tonumber(vars.llm_completion_tokens),
            get_enabled_label_values_for_metric("llm_completion_tokens", disabled_label_metric_map,
                route_id, service_id, consumer_name, balancer_ip,
                vars.request_type, request_llm_model_label, llm_model_label,
                unpack(extra_labels("llm_completion_tokens", ctx))))

        metrics.llm_completion_tokens_dist:observe(tonumber(vars.llm_completion_tokens),
            get_enabled_label_values_for_metric("llm_completion_tokens_dist",
                disabled_label_metric_map,
                route_id, service_id, consumer_name, balancer_ip,
                vars.request_type, request_llm_model_label, llm_model_label,
                unpack(extra_labels("llm_completion_tokens_dist", ctx))))
    end

    local ai_cache_metric = ctx.ai_cache_status
                            and AI_CACHE_STATUS_METRICS[ctx.ai_cache_status]
    if ai_cache_metric then
        if ctx.ai_cache_status == "HIT" then
            metrics[ai_cache_metric]:inc(1,
                ai_cache_label_values(ai_cache_metric, ctx,
                                      ctx.ai_cache_hit_layer or "exact"))
        else
            metrics[ai_cache_metric]:inc(1,
                ai_cache_label_values(ai_cache_metric, ctx))
        end
    end

    if ctx.ai_cache_embedding_latency then
        metrics.ai_cache_embedding_latency:observe(ctx.ai_cache_embedding_latency,
            ai_cache_label_values("ai_cache_embedding_latency", ctx))
    end
end


-- Keeps the label inside the set of codes nginx itself uses for stream
-- sessions. A rejecting plugin can return anything -- limit-conn's
-- rejected_code is operator supplied -- and letting that through would put an
-- unbounded, user controlled value on the metric.
local function stream_reject_code(code)
    -- a rejection is never a success, whatever the plugin was configured to
    -- return; 200 has to keep meaning "the peer closed"
    if type(code) ~= "number" or code < 400 then
        return "500"
    end

    if STREAM_NGINX_CODES[code] then
        return tostring(code)
    end

    if code < 500 then
        return "400"
    end

    return "500"
end


local function stream_status_code(ctx)
    -- stream plugins reject by closing the session (plugin.lua run_plugin
    -- calls ngx_exit(1)), so the code they returned never reaches $status
    if ctx.stream_rejected_code then
        return stream_reject_code(ctx.stream_rejected_code)
    end

    local status = ctx.var.status

    -- nginx reports every post-connect failure as 200, so only a 200 needs
    -- the reason to tell a normal close from a timeout or a reset
    if status ~= "200" then
        return status or "200"
    end

    return STREAM_REASON_TO_CODE[ctx.var.stream_session_reason] or "200"
end


-- The metrics zone keys its slots by the configured listening address, so the
-- status metric has to use the same one. $server_addr is the address the
-- connection was accepted on, which differs on a wildcard listen; it is only
-- a fallback for a runtime without the apisix-nginx-module variable.
local function stream_listen_addr(ctx)
    local listen_addr = ctx.var.stream_listen_addr
    if listen_addr then
        return listen_addr
    end

    return ctx.var.server_addr .. ":" .. ctx.var.server_port
end


function _M.stream_log(conf, ctx)
    local route_id = ""
    local matched_route = ctx.matched_route and ctx.matched_route.value
    if matched_route then
        route_id = matched_route.id
        if conf.prefer_name == true then
            route_id = matched_route.name or route_id
        end
    end

    -- empty when the session ended before a route with a service matched
    local service, service_id = stream_service_labels(conf, ctx)

    metrics.stream_connection_total:inc(1, gen_arr(route_id, service, service_id))

    -- empty when the session ended before a node was picked
    local node = ""
    if ctx.balancer_ip and ctx.balancer_port then
        node = ctx.balancer_ip .. ":" .. ctx.balancer_port
    end

    metrics.stream_status:inc(1, gen_arr(stream_status_code(ctx),
        stream_listen_addr(ctx), service, service_id, node))
end


-- logged once per worker, it would otherwise repeat on every session
local stream_label_error_logged = false


-- Labels the session in the metrics zone as it starts, so that its active
-- count and every byte it moves from now on are accounted under its service
-- while it is still open. A session that never gets here -- it ended before
-- routing, its route has no service, or a plugin running before this one
-- rejected it -- stays in the unlabelled total of its listen_addr.
function _M.stream_preread(conf, ctx)
    local service, service_id = stream_service_labels(conf, ctx)
    if service_id == "" then
        return
    end

    local lib = stream_metrics_zone()
    if not lib then
        return
    end

    -- "not accounted" is a listening address the zone does not count, such as
    -- a unix socket. Anything else -- a full zone, or labels too long for it --
    -- leaves the session in the unlabelled total, while apisix_stream_status
    -- still has its service.
    local ok, err = lib.set_labels({service, service_id})
    if not ok and err ~= "not accounted" and not stream_label_error_logged then
        stream_label_error_logged = true
        core.log.warn("failed to label stream sessions, first seen on service ",
                      service_id, ", they are only counted in the listen_addr ",
                      "total: ", err)
    end
end


-- FFI definitions for nginx connection status
-- Based on https://github.com/nginx/nginx/blob/master/src/event/ngx_event.c#L61-L78
ffi.cdef[[
    typedef uint64_t ngx_atomic_uint_t;
    extern ngx_atomic_uint_t  *ngx_stat_accepted;
    extern ngx_atomic_uint_t  *ngx_stat_handled;
    extern ngx_atomic_uint_t  *ngx_stat_requests;
    extern ngx_atomic_uint_t  *ngx_stat_active;
    extern ngx_atomic_uint_t  *ngx_stat_reading;
    extern ngx_atomic_uint_t  *ngx_stat_writing;
    extern ngx_atomic_uint_t  *ngx_stat_waiting;
]]

local label_values = {}

-- Mapping of status names to FFI global variables and metrics
local status_mapping = {
    {name = "active", var = "ngx_stat_active"},
    {name = "accepted", var = "ngx_stat_accepted"},
    {name = "handled", var = "ngx_stat_handled"},
    {name = "total", var = "ngx_stat_requests"},
    {name = "reading", var = "ngx_stat_reading"},
    {name = "writing", var = "ngx_stat_writing"},
    {name = "waiting", var = "ngx_stat_waiting"},
}

-- Use FFI to get nginx status directly from global variables
local function nginx_status()
    for _, item in ipairs(status_mapping) do
        local ok, value = pcall(function()
            local stat_ptr = C[item.var]
            return stat_ptr and tonumber(stat_ptr[0]) or 0
        end)

        if not ok then
            core.log.error("failed to read ", item.name, " via FFI")
            return
        end

        if item.name == "total" then
            metrics.requests:set(value)
        else
            label_values[1] = item.name
            metrics.connections:set(value, label_values)
        end
    end
end


local key_values = {}
local function set_modify_index(key, items, items_ver, global_max_index)
    clear_tab(key_values)
    local max_idx = 0
    if items_ver and items then
        for _, item in ipairs(items) do
            if type(item) == "table" then
                local modify_index = item.orig_modifiedIndex or item.modifiedIndex
                if modify_index > max_idx then
                    max_idx = modify_index
                end
            end
        end
    end

    key_values[1] = key
    metrics.etcd_modify_indexes:set(max_idx, key_values)


    global_max_index = max_idx > global_max_index and max_idx or global_max_index

    return global_max_index
end


local function etcd_modify_index()
    clear_tab(key_values)
    local global_max_idx = 0

    -- routes
    local routes, routes_ver = get_routes()
    global_max_idx = set_modify_index("routes", routes, routes_ver, global_max_idx)

    -- services
    local services, services_ver = get_services()
    global_max_idx = set_modify_index("services", services, services_ver, global_max_idx)

    -- ssls
    local ssls, ssls_ver = get_ssls()
    global_max_idx = set_modify_index("ssls", ssls, ssls_ver, global_max_idx)

    -- consumers
    local consumers, consumers_ver = get_consumers()
    global_max_idx = set_modify_index("consumers", consumers, consumers_ver, global_max_idx)

    -- global_rules
    local global_rules, global_rules_ver = get_global_rules()
    if global_rules then
        global_max_idx = set_modify_index("global_rules", global_rules,
            global_rules_ver, global_max_idx)

        -- prev_index
        key_values[1] = "prev_index"
        local prev_index = get_global_rules_prev_index()
        metrics.etcd_modify_indexes:set(prev_index, key_values)

    else
        global_max_idx = set_modify_index("global_rules", nil, nil, global_max_idx)
    end

    -- upstreams
    local upstreams, upstreams_ver = get_upstreams()
    global_max_idx = set_modify_index("upstreams", upstreams, upstreams_ver, global_max_idx)

    -- stream_routes
    local stream_routes, stream_routes_ver = get_stream_routes()
    global_max_idx = set_modify_index("stream_routes", stream_routes,
        stream_routes_ver, global_max_idx)

    -- proto
    local protos, protos_ver = get_protos()
    global_max_idx = set_modify_index("protos", protos, protos_ver, global_max_idx)

    -- global max
    key_values[1] = "max_modify_index"
    metrics.etcd_modify_indexes:set(global_max_idx, key_values)

end


local function shared_dict_status()
    local name = {}
    for shared_dict_name, shared_dict in pairs(ngx.shared) do
        name[1] = shared_dict_name
        metrics.shared_dict_capacity_bytes:set(shared_dict:capacity(), name)
        metrics.shared_dict_free_space_bytes:set(shared_dict:free_space(), name)
    end
end


local function collect(yieldable)
    -- the other processes report their own values on a timer
    process_metrics.refresh()

    -- collect ngx.shared.DICT status
    shared_dict_status()

    -- the stream zone is process wide, reading it here keeps the exposition
    -- exact at the moment of the scrape
    collect_stream_zone_metrics()

    -- across all services
    nginx_status()

    local config = core.config.new()

    -- config server status
    local hostname = core.utils.gethostname() or ""
    local version = core.version.VERSION or ""

    local local_conf = core.config.local_conf()
    local stream_only = local_conf.apisix.proxy_mode == "stream"
    -- we can't get etcd index in metric server if only stream subsystem is enabled
    if config.type == "etcd" and not stream_only then
        -- etcd modify index
        etcd_modify_index()

        if yieldable then
            local version, err = config:server_version()
            if version then
                metrics.etcd_reachable:set(1)

            else
                metrics.etcd_reachable:set(0)
                core.log.error("prometheus: failed to reach config server while ",
                            "processing metrics endpoint: ", err)
            end

            -- Because request any key from etcd will return the "X-Etcd-Index".
            -- A non-existed key is preferred because it doesn't return too much data.
            -- So use phantom key to get etcd index.
            local res, _ = config:getkey("/phantomkey")
            if res and res.headers then
                clear_tab(key_values)
                -- global max
                key_values[1] = "x_etcd_index"
                metrics.etcd_modify_indexes:set(res.headers["X-Etcd-Index"], key_values)
            end
        end
    end

    metrics.node_info:set(1, gen_arr(hostname, version))

    -- update upstream_status metrics
    local stats = control.get_health_checkers()
    for _, stat in ipairs(stats) do
        for _, node in ipairs(stat.nodes) do
            metrics.upstream_status:set(
                    (node.status == "healthy" or node.status == "mostly_healthy") and 1 or 0,
                    gen_arr(stat.name, node.ip, node.port)
            )
        end
    end

    return core.table.concat(prometheus:metric_data())
end


local function exporter_timer(premature, yieldable, cache_exptime)
    if premature then
        return
    end

    if not prometheus then
        return
    end

    if exporter_timer_running then
        core.log.warn("Previous calculation still running, skipping")
        return
    end

    exporter_timer_running = true

    local ok, res = pcall(collect, yieldable)
    if not ok then
        core.log.error("Failed to collect metrics: ", res)
        exporter_timer_running = false
        return
    end

    -- Clear the cached data after cache_exptime to prevent stale data in case of an error.
    local _, err, forcible = shdict_prometheus_cache:set(CACHED_METRICS_KEY, res, cache_exptime)
    if err then
        core.log.error("Failed to save metrics to the `prometheus-cache` shared dict: ", err,
                    ". The size of the value being attempted to be saved is: ", #res)
    end

    if forcible then
        core.log.error("Shared dictionary used for prometheus cache " ..
  "is full. REPORTED METRIC DATA MIGHT BE INCOMPLETE. Please increase the " ..
  "size of the `prometheus-cache` shared dict or decrease metric cardinality.")
    end

    exporter_timer_running = false
end


local function init_exporter_timer()
    local refresh_interval = get_refresh_interval()

    process_metrics.start(refresh_interval)

    if process.type() ~= "privileged agent" then
        return
    end

    local cache_exptime = refresh_interval * 2

    exporter_timer(false, false, cache_exptime)

    if exporter_timer_created then
        core.log.info("Exporter timer already created, skipping")
        return
    end

    -- When the APISIX configuration `refresh_interval` is updated,
    -- the timer will not restart, and the new `refresh_interval` will not be applied.
    -- APISIX needs to be restarted to apply the changes.
    local ok, err = ngx_timer_every(refresh_interval, exporter_timer, true, cache_exptime)

    if ok then
        exporter_timer_created = true
    else
        core.log.error("Failed to start the exporter timer: ", err)
    end
end
_M.init_exporter_timer = init_exporter_timer


local function get_cached_metrics()
    if not prometheus or not metrics then
        core.log.error("prometheus: plugin is not initialized, please make sure ",
                     " 'prometheus_metrics' shared dict is present in nginx template")
        return 500, {message = "An unexpected error occurred"}
    end

    core.response.set_header("content_type", "text/plain")
    local cached_metrics_text, err = shdict_prometheus_cache:get(CACHED_METRICS_KEY)
    if err then
        core.log.error("Failed to retrieve cached metrics: err: ", err)
        return 500, {message = "Failed to retrieve metrics. err: " .. err}
    end
    if not cached_metrics_text then
        core.log.error("Failed to retrieve cached metrics: data is nil")
        return 500, {message = "Failed to retrieve metrics: no data available"}
    end

    return 200, cached_metrics_text
end


local function get_api(called_by_api_router)
    local export_uri = default_export_uri
    local attr = plugin.plugin_attr(plugin_name)
    if attr and attr.export_uri then
        export_uri = attr.export_uri
    end

    local api = {
        methods = {"GET"},
        uri = export_uri,
        handler = get_cached_metrics
    }

    if not called_by_api_router then
        return api
    end

    if attr.enable_export_server then
        return {}
    end

    return {api}
end
_M.get_api = get_api


function _M.export_metrics()
    if not prometheus then
        return core.response.exit(200, "{}")
    end
    local api = get_api(false)
    local uri = ngx.var.uri
    local method = ngx.req.get_method()

    if uri == api.uri and method == api.methods[1] then
        local code, body = api.handler()
        if code or body then
            core.response.exit(code, body)
        end
    end

    return core.response.exit(404)
end


function _M.metric_data()
    return prometheus:metric_data()
end


function _M.set_batch_process_entries(count, name, route_id, server_addr)
    if prometheus and metrics.batch_process_entries then
        metrics.batch_process_entries:set(count, gen_arr(name, route_id, server_addr))
    end
end


local function inc_llm_active_connections(ctx, value)
    if not metrics or not metrics.llm_active_connections then
        return
    end

    local vars = ctx.var

    local route_id = ""
    local route_name = ""
    local balancer_ip = ctx.balancer_ip or ""
    local service_id = ""
    local service_name = ""
    local consumer_name = ctx.consumer_name or ""

    local matched_route = ctx.matched_route and ctx.matched_route.value
    if matched_route then
        route_id = matched_route.id
        route_name = matched_route.name or ""
        service_id = matched_route.service_id or ""
        if service_id ~= "" then
            local fetched_service = service_fetch(service_id)
            service_name = fetched_service and fetched_service.value.name or ""
        end
    end

    local matched_uri = ""
    local matched_host = ""
    if ctx.curr_req_matched then
        matched_uri = ctx.curr_req_matched._path or ""
        matched_host = ctx.curr_req_matched._host or ""
    end

    local disabled_label_metric_map = get_disabled_label_metric_map()

    return metrics.llm_active_connections:inc(
        value,
        get_enabled_label_values_for_metric("llm_active_connections", disabled_label_metric_map,
            route_name, route_id, matched_uri,
            matched_host, service_name, service_id, consumer_name, balancer_ip,
            vars.request_type, model_to_label(vars.request_llm_model),
            model_to_label(vars.llm_model),
            unpack(extra_labels("llm_active_connections", ctx)))
    )
end


function _M.inc_llm_active_connections(ctx)
    return inc_llm_active_connections(ctx, 1)
end


function _M.dec_llm_active_connections(ctx)
    inc_llm_active_connections(ctx, -1)
end


function _M.get_prometheus()
    return prometheus
end


function _M.destroy()
    process_metrics.stop()

    if prometheus ~= nil then
        prometheus_bkp = prometheus
        prometheus = nil
    end
end


return _M
