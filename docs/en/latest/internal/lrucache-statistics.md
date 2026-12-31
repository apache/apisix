---
title: LRU Cache Statistics
---

<!--
#
# Licensed to the Apache Software Foundation (ASF) under one or more
# contributor license agreements.  See the NOTICE file distributed with
# this work for additional information regarding copyright ownership.
# The ASF licenses this file to You under the Apache License, Version 2.0
# (the "License"); you may not use this file except in compliance with
# the License.  You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
-->

## Inspect LRU caches

To collect statistics for HTTP caches created with `core.lrucache.new`, reserve
a dedicated shared memory zone in `conf/config.yaml` and reload APISIX.

```yaml
nginx_config:
  http:
    custom_lua_shared_dict:
      lrucache-stats: 1m
```

Open `http://127.0.0.1:9090/v1/lrucache` in a browser on the data plane.
The first worker is open by default. Each cache has its own row showing
entries, capacity and hit rate. Open any number of rows to compare their
details. Worker labels start at 01 and correspond to the zero-based
`worker_id` in JSON. The privileged agent has no worker ID.
The page is read-only and requires no Dashboard. Refresh it to fetch
another snapshot. For JSON, run the following command.

```shell
curl http://127.0.0.1:9090/v1/lrucache
```

Without the zone, the endpoint returns `enabled: false` and an empty process
list. No publisher runs. Keep the Control API accessible only to trusted clients.

## Read a snapshot

Each worker and the privileged agent publishes its PID, role and caches every
two seconds. Every worker reads the same snapshots. A new process replaces the
previous snapshot for its slot. A snapshot expires after six seconds without
an update. The page lists unavailable snapshots separately. In JSON,
`processes` contains the available snapshots and `missing` identifies each
unavailable worker by role and worker ID, or the privileged agent by role.
Missing snapshots have no PID or counters. With statistics disabled, both
lists are empty.

A cache disappears after garbage collection and the next update.
If a snapshot no longer fits, the process logs an error and lets its last
snapshot expire. Increase the zone size if needed.

The counters cover the last 30 sampling intervals (about 60 seconds), or the
time since the cache was created if shorter. The JSON fields `window_start`
and `sampled_at` give the actual bounds in Unix seconds. The page uses UTC.
A new PID or cache ID starts a new series.

| Field | Meaning |
| --- | --- |
| `name`, `id` | Static name or creation site and a process-local ID. |
| `capacity`, `occupied` | Maximum and used slots, including expired entries still occupying slots. |
| `ttl` | Configured lifetime in seconds. |
| `hits`, `misses` | Initial positive-cache lookups. Reused stale values count as hits. |
| `capacity_evictions` | Unexpired entries displaced when inserting into a full cache. |
| `loads_missing` | Loader calls for absent keys. |
| `loads_expired` | Loader calls after expiry, including background refresh attempts. |
| `loads_version` | Loader calls for a changed version, including expired entries with a different version. |

Load counts include failed calls. Two requests can miss while only one calls
the loader after locking. A negative-cache hit bypasses the positive cache.
The hit rate is hits divided by hits plus misses, and is undefined without
lookups. Occupancy and TTL are current values at the sampling time.

## Name a cache

Use a static name to distinguish caches created at the same location.

```lua
local get = core.lrucache.new({count = 256, ttl = 60, stats = {name = "routes"}})
```

An explicit `stats` option also enables local accounting without a shared zone.
`core.lrucache.get_stats(get)` returns a copy of the local totals since creation.
Without a name, the page uses a source file and line number when available.
Snapshots contain no keys or values. Each monitored cache tracks recency and
expiry for up to its configured capacity. Shared memory writes happen on the
timer, outside the request path.
