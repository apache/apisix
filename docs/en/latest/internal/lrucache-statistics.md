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

Plugin developers can opt into worker-local statistics when creating a cache:

```lua
local lrucache = require("apisix.core.lrucache")
local cached_lookup = lrucache.new({
    count = 1024,
    ttl = 60,
    stats = {
        name = "example-lookup",
        config = "plugin_attr.example.cache_count",
    },
})

local value, err = cached_lookup(key, version, create_value, arg)
local stats = lrucache.get_stats(cached_lookup)
```

`get_stats` returns a snapshot of `name`, `config`, `capacity`, `window_start`,
`elapsed`, `hits`, `misses`, and `capacity_evictions` for the current reporting
window. It returns `nil` for a cache without statistics. Changing the snapshot
does not change the cache or its counters. Counts are per cache instance and
worker; equal names do not combine caches.

A hit means the positive cache served the lookup, including a reusable stale
value. A miss means the initial positive lookup required creation or a lock
wait. A request is counted once even if the second lookup after acquiring the
lock finds the value. Negative-cache hits bypass these counters.

`capacity_evictions` counts replacements of live least-recently-used entries
when capacity is exhausted. Replacing an expired entry, updating the same key
or its version, refreshing a stale value, and deleting an inactive entry do not
count as capacity evictions. Failed value creation does not insert an entry.
The accounting follows public cache operations and does not inspect the
underlying library's private fields.

APISIX's worker timer reports each cache after its interval and resets its
counters. A warning requires both frequent live-entry evictions and a high miss
rate in consecutive reporting windows. A full cache with a high hit rate stays
quiet. An idle or healthy reporting window resets the pressure streak.

| `stats` option | Default | Meaning |
| --- | --- | --- |
| `name` | Required | Static cache name for diagnostics. |
| `config` | `cache count` | Configuration setting to mention in the warning. |
| `interval` | `60` | Minimum reporting window in seconds. |
| `min_requests` | `1000` | Minimum positive lookups per window. |
| `min_evictions` | `100` | Minimum live-entry evictions per window. |
| `miss_ratio` | `0.5` | Minimum fraction of positive lookups that miss. |
| `consecutive_windows` | `2` | Consecutive unhealthy windows before warning. |
| `warning_interval` | `300` | Minimum seconds between warnings for this cache. |

Warnings include the static cache name, capacity, elapsed window, hit and miss
counts, live-entry eviction count, and configuration hint. Use static names and
configuration paths, never request-derived names. Cache keys, values and request
URIs are not included in these diagnostics.

Statistics are disabled by default. Enabled caches maintain an additional
bounded queue with at most `count` entries and perform constant-time accounting
on cache operations. The reporting timer holds weak references, so a cache that
is no longer used can be collected. This feature does not resize caches or
change their TTL or invalidation policy.
