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

# Apache APISIX V4 Improvement Plan (Discussion Draft)

APISIX V4 plans to move the core of the data plane from Lua to Rust and to improve how NGINX processes requests. This document is a discussion draft. It lists, by topic, the improvements V4 currently intends to make and the benefits they bring; the details will be settled through community discussion. Each item maps to one community issue, and each entry under **Specific changes** roughly maps to one PR.

A V4 instance has two entries, a Rust entry and a Lua entry. When every plugin on a route has a native (Rust) implementation, requests take the Rust entry and never enter Lua. Otherwise they take the Lua entry, where the original Lua plugins run on the Rust core.

[APISIX 3.21.0](https://github.com/apache/apisix/releases/tag/3.21.0) is the 3.x baseline. Apart from the [features to be removed](#features-to-be-removed), V4 keeps the configuration, plugin behavior, operational capabilities and security defaults that 3.21.0 has. **Parity with 3.21.0** lists only the key points; the existing 3.21.0 test cases define the details. Changes are listed under **Compatibility and behavior changes**. Moving from 3.x to V4 is a major-version upgrade: we recommend a fresh deployment and then switching traffic over. Rolling back to 3.x after an upgrade is not covered.

## Categories and goals

Each category is labeled with its goals. A category can have more than one; the first is the main goal.

| Category | Labels | What V4 changes and the benefit | Issues |
|---|---|---|---:|
| [Runtime and external dependencies](#runtime-and-external-dependencies-refactoring) | Refactoring | Prepare the release build, a shared Tokio host in each worker, outbound clients and cross-worker interfaces for the Rust data plane | 5 |
| [Data plane and plugin compatibility](#data-plane-and-plugin-compatibility-refactoring-performance) | Refactoring, performance | Routing, configuration and plugin scheduling move to Rust with the same behavior as 3.21.0, and Lua plugins keep working; common routes run entirely outside Lua, with lower CPU cost | 8 |
| [Prometheus](#prometheus-performance-refactoring) | Performance, refactoring | Lower CPU and memory cost for metrics collection, with the same metrics and export format | 3 |
| [Log collection and delivery](#log-collection-and-delivery-performance-refactoring) | Performance, refactoring | Lower cost per log entry, with the same log content and receivers | 4 |
| [HTTP request path](#http-request-path-performance-bug-fix) | Performance, bug fix | Fix known inefficiencies in how NGINX and 3.x handle requests, and distribute new connections by actual worker load; upstream response headers over 4 KB and up to 32 KiB no longer return 502 | 12 |
| [Response phase, configuration sync and load balancing](#response-phase-configuration-sync-and-load-balancing-refactoring-bug-fix) | Refactoring, bug fix | Response rewriting can wait for external calls, each instance gets a local configuration relay, and load-balancing distribution is fixed | 3 |
| [Features to be removed](#features-to-be-removed) | Removal | Remove five 3.x features, including wasm plugin support and the xDS configuration source, and drop the modules and libraries they use from the runtime | — |

## Development approach and quality requirements

V4 is developed on a branch of the community repository, replacing one module at a time in small steps. Each PR is delivered on its own and carries its own quality; we do not rush a large batch of changes and then run one big regression at the end. The branch starts from 3.21.0 and is synced with the main branch only after each new APISIX release; behavior fixes made on the main branch after 3.21.0 (Consumer rewrite order, Stream worker respawn, log TLS and compressed bodies, and so on) come in with these syncs.

- **Low-level refactoring**: passes the existing end-to-end (E2E) test cases. Historical unit tests that are tied to the Lua implementation can be rewritten along with the refactoring.
- **New features**: pass the existing test cases and add new test cases that cover the feature.
- **Old test cases**: when making a change, also update old test cases that no longer fit, to a reasonable extent.
- **Performance improvements**: every PR attaches its test results, stating the environment, method, rounds and data. Other community members review them, and PMC members and others reproduce them in their own dedicated test environments. CI machines have unstable CPU, so CI is not used for performance benchmarks or for collecting gains. At saturation, report the highest successful QPS. At a fixed QPS, pick the round with the lowest P99 among the rounds that reach the target rate without errors, and take CPU, other latencies and memory from that same round. Keep all rounds.

## Delivery order

1. **Early · runtime foundation**. Work in parallel on the [runtime build](#unified-runtime-and-releasable-build), the [core library inventory](#inventory-core-libraries-and-their-replacement-order), the [shared Tokio host](#plug-a-shared-tokio-into-nginx-workers) and the [local configuration relay](#local-configuration-relay-apisix-config-relay). Use the same [`expr` library](#a-shared-expr-library-for-routes-and-plugins) early to compare a route's `vars` and a plugin's `_meta.filter` against 3.x. First pass the loading, outbound and configuration-change tests with the release build.
2. **Previews 1–2 · core**. First accept [HTTP route matching](#http-route-matching-in-rust). In parallel, check [configuration compilation and Service merging](#configuration-compilation-and-service-merging), [upstream selection](#upstream-selection-in-rust-handed-over-to-nginx-proxying) and [configuration updates](#configuration-sources-and-graceful-hot-updates). Then verify that the [two plugin entries](#lua-plugin-compatibility-and-dual-entries) work on the same port and in the same worker.
3. **Preview 3 · business features**. Add [native authentication](#native-key-auth) and [local quotas](#native-local-limit-count-with-shared-quota), and integrate [Prometheus](#prometheus-performance-refactoring) and [log field collection](#native-log-util-common-field-collection) first. Accept the [suspendable response phase](#native-suspendable-response-phase-and-response-rewrite) and the [local configuration relay](#local-configuration-relay-apisix-config-relay) in parallel. Each HTTP request path improvement is submitted and accepted on its own; [distributing new connections by load](#distribute-new-connections-by-actual-worker-load) is delivered separately once its design is settled.
4. **RC**. Sync with the main branch and publish the upgrade notes, including the [features to be removed](#features-to-be-removed).

The stages are open for discussion. They only show dependency order, not a schedule, and merges follow the prerequisites. Compact Prometheus collection can be delivered on its own, and common log field collection can first plug into the existing Lua delivery. Every PR is delivered on its own under the [quality requirements](#development-approach-and-quality-requirements).

### External interfaces to establish first

| Component | First delivery | When blocked |
| --- | --- | --- |
| OpenResty / APISIX Runtime | The [official build](#unified-runtime-and-releasable-build) loads the Rust module, and [cross-worker metric merging and asynchronous callbacks](#let-rust-plugins-merge-metrics-and-send-logs-asynchronously) are verified. | Reproduce 3.21.0 on the same Runtime, and submit changes to NGINX and OpenResty in batches by maintainer ownership. Fail at build or startup time when an interface is missing. |
| Routing and core libraries | [Check the dependencies and their callers](#inventory-core-libraries-and-their-replacement-order), keep a 3.x routing baseline in the release build, and settle the [library boundary of routing and `expr`](#library-boundary-of-routing-and-expr). | Keep libraries that TLS, Stream, the management API or plugins still use. Switch the callers of HTTP routing and shared expressions only after each passes equivalence acceptance. |
| Tokio and community clients | Verify a pinned SDK, then advance the [host driver and external I/O interfaces](#plug-a-shared-tokio-into-nginx-workers) separately. Integrate [Redis, HTTP/1.1 and HTTP/2](#outbound-redis-http11-and-http2-clients). | While official interfaces are missing, the shared host stays in preview. Evaluate minimal adaptations only for use cases that clearly block 4.0. |
| etcd | Run direct connection and the [local relay](#local-configuration-relay-apisix-config-relay) against a real etcd with one APISIX instance and two traffic-serving workers. | Direct connection is the default. The relay is off by default and is enabled only after dedicated tests, checking configuration versions and revocation results worker by worker. |
| Collectors and release channels | Keep [existing dashboards, alerts and metric samples](#rust-collection-entry-and-the-metrics-contract) and [log receiver samples](#evaluate-a-rust-http11-client-for-http-logger), and verify fresh deployments with packages, containers and Helm. | Release only after the collection protocols and release packages pass comparison. |

## Runtime and external dependencies (refactoring)

**Main goals** Refactoring: lay the foundation for the Rust data plane, including a unified build and release, a shared Tokio host in each worker, outbound clients, cross-worker metric and log interfaces, and an inventory of the Lua libraries to replace. User-facing behavior does not change.

### Unified runtime and releasable build

**Delivery stage** Early

- **Current state** 3.21.0 uses Runtime 1.4.3: it is based on OpenResty 1.31.8.1, upgrades the NGINX core to 1.31.9 at build time, and bundles the APISIX NGINX module and other components.
- **V4 improvement** The Rust components are built as an NGINX dynamic module and are built and released together with APISIX Runtime. Community APISIX and Runtime maintainers pin the versions of OpenResty, NGINX, LuaJIT, OpenSSL, PCRE, each module, the Rust toolchain and targets, and the Cargo dependencies. Changes to NGINX, OpenResty/ngx_lua and the APISIX modules are maintained separately by ownership, recording the source, license and upgrade responsibility. Modules and libraries used by the [features to be removed](#features-to-be-removed), such as `wasm-nginx-module` and its dependencies, are no longer built into the runtime.
- **Benefits** Users install V4 with packages, container images and Helm as before, without compiling Rust themselves. The version, license and upgrade owner of every component are on record.
- **Acceptance** Packages, containers and the dynamic module for the target Linux architectures build, load, pass `nginx -t` and reload together. Signatures, hashes, dependency lists and the full component matrix can be verified, and one OpenResty or Rust upgrade and rollback drill is done. The same process can build stock 3.21.0 for comparison.

**Specific changes**

- **Build the Rust components as an NGINX dynamic module**: the Rust workspace is built into one dynamic module that contains both entries, compiled in the same configure run as nginx; panics use unwind, and all dependencies are pinned. The Rust core and plugins read and write NGINX request structures directly, so they must be compiled with the same configuration as nginx. License review of the Rust toolchain, the Tokio dependency and third-party crates becomes part of the release process.
- **Drop the modules and libraries used by the features to be removed**: modules and libraries that only serve the [features to be removed](#features-to-be-removed), such as `wasm-nginx-module` and its dependencies, are no longer built into the runtime, so the build and release packages carry fewer dependencies.
- **Keep the other modules and build options in line with the official Runtime**: apart from the modules dropped above, include the modules and build options of the full official Runtime 1.4.3 build, and run a full regression of the NGINX changes on that combination, so the deployment shapes 3.21.0 users rely on do not regress.

**Parity with 3.21.0**

1. The modules and build options of the official Runtime 1.4.3 (including `mod_dubbo`, HTTP/3, SSL preread and real IP for stream; modules used by the features to be removed are excluded), the OpenSSL 3.5.9 and FIPS builds, the API7 fork of `lua-resty-limit-traffic`, and the official LuaJIT build options.
2. Every platform 3.21.0 supports builds and passes regression, including ARM64 (where header scanning uses byte-by-byte parsing) and builds with HTTP/3.

**Compatibility and behavior changes**

- 3.21.0 has no Rust components, so every release form (deb, rpm, container images) gains Rust build dependencies, and the Tokio fork must be available from a pinned source.
- The NGINX changes below add fields to NGINX structures (the last-use time of a connection, the lookup results and mask of upstream headers, upstream flag bits and callbacks, and so on). Third-party dynamic modules compiled against the original headers must be rebuilt, and the release notes must say so.

**Current leanings**

- Provide a fallback build without the modules bundled with APISIX Runtime, for reproducing and debugging on stock OpenResty. That build has no log delivery connector, so the log plugins are unavailable.
- New directives use the `apisix_rs_` prefix, the Lua code that accompanies the module lives under `apisix.native`, and shared memory zones keep the names 3.21.0 uses (for example `prometheus-metrics` and `prometheus-cache`).

**Prerequisites** —

### Inventory core libraries and their replacement order

**Delivery stage** Early

- **Current state** Core routing, configuration, upstream selection and request variables depend on separate Lua rocks and OpenResty interfaces. Besides HTTP routing, the Admin API, TLS SNI and Stream routing also use `lua-resty-radixtree` through `apisix.utils.router`. The expression and IP matching libraries also have plugin callers.
- **V4 improvement** Taking a chosen 3.x release and its package list as the baseline, record the callers, version, build method, license and maintenance owner of every direct and transitive dependency, and state for each one the conditions for keeping it, providing a compatibility adapter or replacing it with a Rust component; dependencies that only serve the [features to be removed](#features-to-be-removed) are dropped with them. Check the table below first. Interim releases may package the Lua and Rust libraries that are still in use side by side.
- **Benefits** There is a clear basis for when and why each Lua library is replaced. Libraries still used by TLS, Stream, the management API or plugins keep working, so replacing HTTP routing does not break other features.
- **Acceptance** After each replacement, run 3.x/V4 behavior comparisons for the affected callers from the official packages and images, and confirm that dependency installation, upgrade and rollback are reproducible. Remove an old library from the release packages only after all supported callers have moved to the new one.

| Caller | Dependency used by 3.21.0 | Check first |
| --- | --- | --- |
| Routing | `lua-resty-radixtree` 2.9.2-0 (built on the C `rax`), `lua-resty-expr` 1.3.2, `lua-resty-ipmatcher` 0.6.1-0 | Separate path indexing, `vars` evaluation and IP conditions. List the callers in HTTP, TLS SNI, Stream, the management API and plugins. |
| etcd configuration source | `lua-resty-etcd` | Verify full reads, watch renewal and deletes with the existing client, then evaluate how the configuration source plugs into Rust. |
| Upstream selection, health checks and DNS | `lua-resty-balancer`, `lua-resty-healthcheck-api7`, `api7-lua-resty-dns-client` | Settle the replacement scope for algorithms, probes and DNS separately. Verify consistent hashing, failed nodes and resolution updates. |
| Configuration validation and request variables | `jsonschema`, `lua-resty-ngxvar` | Keep the behavior of the CLI, validation and Lua plugins reading existing variables. |
| Lua plugins and SDK | `lua-resty-cookie` (the SDK itself needs it), `lua-resty-jit-uuid`, `lua-resty-ksuid`, `net-url`, `api7-lua-resty-jwt`, `lua-resty-session`, `lua-resty-template`, `lua-protobuf`, `xml2lua`, `graphql`, `jsonpath`, `lua-resty-hmac-ffi`, and others | When the Lua entry runs the original plugins, the Lua dependencies pinned in the 3.21.0 rockspec are installed with the runtime, at the same versions as 3.21.0. |

**Current leanings**

- Configuration validation keeps JSON Schema as the contract: the Lua Admin API and the Rust core share the same schemas, and the Rust side validates them with a JSON Schema library (for example `jsonschema` or `boon`). A generic layer handles writing back default values, skipping `$secret://` and `$ENV://` references, and error messages, matching the 3.21.0 jsonschema behavior without special code for individual configurations. Differential tests use the schemas of the existing 3.21.0 plugins and core resources.

### Plug a shared Tokio into NGINX workers

**Delivery stage** Early

- **Current state** In 3.21.0, only Lua can do asynchronous I/O inside a worker: ngx_lua connects cosockets and timers to the NGINX event loop.
- **V4 improvement** Each worker runs a Tokio runtime driven by NGINX events. The Tokio host driver and the interfaces for registering, readying and deregistering external sockets are advanced separately. First, a pinned SDK supports trusted plugins built in the same batch; during the preview, verify how independently built plugins link against the same runtime as the gateway. Before official support, confirm that the required official interfaces are available, remove the temporary patches and repackage.
- **Benefits** Rust plugins can do asynchronous I/O inside the worker without blocking other requests while they wait. Tokio and NGINX share one event loop, with no extra threads and no extra epoll.
- **Acceptance** Confirm which component owns network waits within a worker. Verify idle wake-ups, cross-thread notifications, early timers, request cancellation, socket retirement and reload, and observe event loop latency and queue limits. For an urgent SDK update, rebuild the affected plugins against the libraries actually loaded, and record the time from the fix being available until all old instances are gone.

**Specific changes**

- **A host-driven external I/O mode for the current-thread runtime**: add an "external I/O mode" to Tokio's current-thread runtime. The runtime never waits on its own; the host drives I/O readiness and progress. Listening sockets, signals, child processes and similar features explicitly report that they are unsupported. This is the prerequisite for the shared host and the community clients.
- **One Tokio host per worker, driven by NGINX events**: each worker creates one runtime whose sockets and timers are registered in NGINX's epoll and advanced by NGINX events.

**Compatibility and behavior changes**

- While depending on the Tokio fork, upstream fixes and security updates must be backported on time and the fork must keep up with upstream versions: when it falls behind, community libraries that require a newer Tokio cannot be used, and until the external I/O interfaces land in official Tokio, we cannot switch back to the crates.io release.
- Sockets of the host share the `worker_connections` limit with cosockets and upstream connections.
- It relies on epoll edge triggering; other event modules are not supported.

**Current leanings**

- Deliver on the Tokio fork first, and switch back to official Tokio once the external I/O interfaces land there.
- Multiple Rust plugins are built into the same module and share one runtime per worker.

**Prerequisites** [Unified runtime and releasable build](#unified-runtime-and-releasable-build)

### Outbound Redis, HTTP/1.1 and HTTP/2 clients

**Delivery stage** Early

- **Current state** 3.21.0 plugins reach external services through Lua clients, cosockets or existing NGINX adapters, and connections, timeouts and TLS settings each have established behavior.
- **V4 improvement** Three community clients, Redis, HTTP/1.1 and HTTP/2 over TLS, run on the shared Tokio host with their default connection handling. Request completion and cancellation follow how plugins actually use them, and DNS, reconnection, TLS roots and SNI, timeouts, limits and back pressure are defined. Outbound clients, `proxy_pass` upstream traffic and Redis-based rate limiting are delivered separately, and the asynchronous interface available to plugins is defined separately.
- **Benefits** Rust plugins use community-maintained clients directly instead of a cosocket client rewritten for NGINX, and the worker keeps serving other requests while waiting for replies.
- **Acceptance** In the target build, using both the Lua bridge and direct Rust calls, verify real Redis errors and timeouts, HTTP/1.1 reuse, HTTP/2 multiplexing and single-stream cancellation. Simulate slow dependencies, a full connection pool and tasks that stay ready, and check P99/P99.9, completion rate, file descriptors, memory and resource recovery with light tenant traffic on the same worker.

**Compatibility and behavior changes**

- HTTP/2 in the outbound client only uses ALPN over TLS and does not support cleartext h2c. The Redis client does not support TLS or clusters.

**Current leanings**

- Domain resolution on the host and in NGINX uses one shared mechanism. Whether it is the NGINX resolver or a Rust resolver will be discussed when the work starts.

**Prerequisites** [Plug a shared Tokio into NGINX workers](#plug-a-shared-tokio-into-nginx-workers)

### Let Rust plugins merge metrics and send logs asynchronously

**Delivery stage** Early

- **Current state** The 3.21.0 Prometheus plugin merges the metrics of multiple workers into one scrape result and exports it in the background, and log plugins deliver through asynchronous clients. These capabilities are only available to Lua plugins.
- **V4 improvement** Rust plugins can merge metrics across the workers of one instance, the export process produces the complete result, and the rules for who reads, writes and frees the data during process replacement are defined. After a log send completes, success or failure is reported back to the batch queue. A common delivery-completion interface comes first, and each protocol then adapts its own client. Where the existing C connector needs extending, patch ownership and upgrade responsibility are agreed with its upstream maintainers.
- **Benefits** Native Prometheus and log plugins get the foundation for cross-worker merging and asynchronous delivery, and slow receivers do not block proxying.
- **Acceptance** Confirm that metrics from multiple workers merge correctly across reloads and export process restarts. Simulate slow receivers, connection failures, timeouts and process exits, and verify that the queue receives delivery results, buffers can be freed, and proxied requests still complete normally.

**Current leanings**

- Extensions to the NGINX HTTP connector (`ngx_http_ffi_client`), namely native completion callbacks and raw TCP/UDP modes, are maintained as a copy within APISIX.

**Prerequisites** [Unified runtime and releasable build](#unified-runtime-and-releasable-build)

## Data plane and plugin compatibility (refactoring, performance)

**Main goals** Refactoring: move routing, configuration compilation, upstream selection and plugin scheduling from the Lua core to Rust, with the same behavior as 3.21.0, while Lua plugins keep running. Performance: once key-auth and limit-count are native, the whole request path of common routes stays out of Lua.

In 3.21.0, every request goes through the Lua core: route matching, plugin scheduling and upstream selection all happen in Lua. V4 moves them into the Rust core and makes key-auth, limit-count and others native plugins. On a route whose plugins all have native implementations, one call covers everything from authentication to upstream selection without entering Lua. Rewriting hundreds of Lua plugins at once is not possible, so Lua plugins run on the Rust core instead; the goal is to swap the core and keep the plugins.

### Library boundary of routing and `expr`

Route matching and conditional expressions are both in scope for 4.0, and each is delivered as an independent Rust library. The routing library and Rust plugins each depend on `expr` directly. Both libraries have their own Cargo manifest, public API and regression tests, and can be built and tested without APISIX, NGINX, Lua or a Tokio host. The gateway feeds the configuration and the data of the current request phase into the libraries, and callers are built with the official packages.

In the first release, both libraries live in the Cargo workspace of community APISIX with their dependencies pinned together, so compatibility changes across configuration, libraries and plugins can be verified in one PR. When projects outside the repository need to use one of them directly, it can be published on its own. Once a library has its own maintainer team and release cadence, it can move to a separate Git repository.

### A shared `expr` library for routes and plugins

**Delivery stage** Early · required for 4.0

- **Current state** `lua-resty-expr` has 12 calling files: HTTP route `vars` (also used to validate Admin API writes), plugin `_meta.filter`, the conditions of `traffic-split`, `workflow`, `fault-injection`, `traffic-label`, `chaitin-waf` and `response-rewrite`, the Logger `match` condition and the request/response body collection conditions, and Stream xRPC route conditions. It uses OpenResty's PCRE regex interface and `lua-resty-ipmatcher`, and evaluates the variables passed in by the caller.
- **V4 improvement** Conditional expressions are [delivered as an independent library](#library-boundary-of-routing-and-expr) that keeps the existing array expressions. Conditions are compiled when configuration takes effect, and at request time one evaluation API reads the variables of the current phase on demand. Routing, plugin filters, response rewriting and logging each provide their own value adapters and error handling. Mature PCRE and IP/CIDR libraries are reused. Lua plugins keep the existing `resty.expr.v1` interface, and callers switch one at a time after behavior comparison passes. The separation of compilation and evaluation can follow the Wirefilter API, while syntax and operators follow 3.21.0.
- **Benefits** Conditions are compiled once when configuration takes effect and evaluated directly at request time. Routes, plugins, response rewriting and logging share one implementation of conditions, so their semantics cannot drift apart.
- **Acceptance** Reuse the existing `lua-resty-expr` test cases and run 3.x/V4 differential tests. Cover nested logic and short-circuiting, shorthand forms, missing values and `null`, type conversion, `in` and `has`, PCRE regex and its options, `ipmatch` and IP boundaries, and invalid expressions. Check hits and error behavior separately for route `vars`, plugin `_meta.filter`, each plugin's conditions (`traffic-split`, `workflow` and so on), response status conditions, Logger record and body conditions, and xRPC conditions. Compiled results can be reused within one generation of valid configuration, and a failed update keeps the old generation.

**Prerequisites** [Inventory core libraries and their replacement order](#inventory-core-libraries-and-their-replacement-order)

### HTTP route matching in Rust

**Delivery stage** Preview 1 · required for 4.0

- **Current state** APISIX provides three HTTP routing modes, `radixtree_host_uri`, `radixtree_uri` and `radixtree_uri_with_parameter`, all calling the external library `lua-resty-radixtree`. APISIX chooses the matching mode and the effective configuration; the routing library builds its index with the C `rax` and applies conditions such as method, Host, source IP and expressions.
- **V4 improvement** An [independent routing library](#library-boundary-of-routing-and-expr) handles Host/URI order, path patterns and parameters, priority and candidate conditions: URIs go into a prefix index, candidates are then filtered by host, methods and remote_addrs, and `vars` uses the shared `expr`. The gateway passes in the normalized request, the effective routes with their Services merged, and an adapter that calls the existing `filter_func`, then hands the matched route, mode and parameters to the plugins.
- **Benefits** Route matching stays out of Lua, which is a prerequisite for common routes to run entirely outside Lua. The matching results of all three routing modes are the same as 3.21.0.
- **Acceptance** Use existing community test cases and real configurations to compare, in all three modes, the route ID, matched path, path parameters, match values seen by plugins, and no-match results. Cover exact, prefix and mid-path wildcards, overlapping Host/URI and priority, continuing to other candidates after a method or `vars` check fails, IPv4/IPv6 and CIDR, `filter_func`, encoded slashes and Service updates. With tens of thousands of routes and many candidates sharing a prefix, also measure P99, worker memory and configuration rebuild time.

**Parity with 3.21.0**

1. The matching capabilities of the three routing modes, in particular parameterized paths and `*` in the middle of a path, `vars`, `filter_func`, the `PURGE` method, and the two URI options `match_uri_encoded_slash` and `normalize_uri_like_servlet`.

**Compatibility and behavior changes**

- Routes with the same path and the same priority match in configuration order; in 3.21.0, their order depends on how radixtree sorts them. This goes into the upgrade notes.
- A host pattern with a port (`host:port`) is compared with the whole Host header only in `radixtree_uri` mode.

**Current leanings**

- The route index must enumerate candidates on demand: when a path matches but a method, `vars` or other condition fails, matching continues with other candidates. Reuse an existing library when it can do equivalent candidate traversal with a single index; `matchit::Router::at` returns only one path match at a time, which is not enough for this fallback. If reuse would require maintaining a second index, implement an index that supports candidate traversal inside the routing library. With the `rax`-based routing of 3.21.0 as the baseline, choose by correctness of matches, lookup latency, memory, rebuild cost and maintenance burden.
- During development, the 3.x router can provide match results to the new plugin entry first, and the switch to the Rust router happens after equivalence acceptance.

**Prerequisites** [Inventory core libraries and their replacement order](#inventory-core-libraries-and-their-replacement-order) · [Shared `expr` library](#a-shared-expr-library-for-routes-and-plugins) · [Configuration compilation and Service merging](#configuration-compilation-and-service-merging)

### Configuration compilation and Service merging

**Delivery stage** Preview

- **Current state** A route can reference a Service's plugins, upstream and Host. When a Service changes, the route index may be rebuilt, and the effective configuration is merged while handling requests.
- **V4 improvement** When configuration takes effect, the Rust core takes community schemas and the effective configuration as input, compiles the references among Route, Service and Upstream once, and merges Route and Service at the same time. The original override order, missing-reference and disable rules are kept, as is the boundary between HTTP and Stream configuration, and the merged conditions are handed to the HTTP routing module.
- **Benefits** The request path only looks up compiled structures, with no configuration merging and no merge cache lookups. Configuration errors surface when configuration takes effect instead of being silently ignored or partially applied.
- **Acceptance** The same sets of valid and invalid configurations produce the same effective fields, status or rejection reason in 3.x and V4. Cover references across resources, field overrides, Service updates and deletions, and long in-flight requests.

**Specific changes**

- **Configuration model: the Rust core compiles the 3.21.0 data model**: when configuration updates, routes, Services, upstreams, Consumers and native plugin configuration are compiled together into an immutable configuration generation. Unsupported content is reported at compile time with the object id and field name.
- **Route and Service merged at compile time**: they are merged once according to the 3.21.0 rules (plugins follow the route; upstream and hosts take the route's value first, then the Service's), and limit-count on a Service counts per Service.

**Parity with 3.21.0**

1. The configuration model: all resource types (including `global_rules`, `plugin_configs`, `consumer_groups`, `credentials`, `plugin_metadata`, `secrets`, `ssls`, `stream_routes` and `protos`), merge and override order, `$secret://` and `$ENV://` references, `data_encryption`, the source of the plugin registry and the default plugin list, and settings in config.yaml that affect request handling (for example `trusted_addresses`).
2. Unrecognized configuration must produce an error or a warning; it must not be silently ignored.

**Compatibility and behavior changes**

- When a route sets only the singular `host` and its Service sets `hosts`, the merged result that 3.21.0 shows to plugins keeps the Service's `hosts`.
- A missing referenced Service returns 404, and a missing upstream referenced by `upstream_id` returns 502, as in 3.21.0.
- All three 3.21.0 deployment modes (traditional, decoupled and standalone) must run on V4.

**Current leanings**

- If any object in the configuration is invalid, the whole generation is rejected, the configuration in effect keeps serving, and the reason goes to the error log. 3.21.0 skips the invalid object and applies the rest; this difference goes into the upgrade notes.

**Prerequisites** [Unified runtime and releasable build](#unified-runtime-and-releasable-build)

### Upstream selection in Rust, handed over to NGINX proxying

**Delivery stage** Preview

- **Current state** Lua performs upstream selection, retries and health feedback, NGINX does the actual proxying, and the configuration also covers several algorithms, service discovery and protocols.
- **V4 improvement** Upstream nodes are resolved at compile time, and Rust selects the node at request time (roundrobin, least_conn and ewma). It plugs into NGINX as a native balancer, so requests on the Rust entry do not go through `balancer_by_lua`. Selection algorithms and transport integration are submitted separately. The 3.21.0 semantics of health checks, discovery, chash, node lifecycle, TLS/mTLS, upstream attributes and Lua rewrites are kept, with the supported scope recorded item by item. The [distribution fixes](#load-balancing-distribution-fixes-and-shared-state) are submitted separately.
- **Benefits** Upstream selection stays out of Lua, and both entries share one balancer, so the same request gets the same selection.
- **Acceptance** Compare selections and retries with the same nodes, weights and failure sequences, covering failover, DNS and health changes, timeouts, SNI/Host, keepalive, WebSocket, gRPC and streaming proxying. Upstream retry counts and default timeouts when none are configured are the same as 3.21.0 (by default, 3.21.0 retries up to the number of nodes minus one, and uses NGINX's 60 seconds when no timeout is set).

**Parity with 3.21.0**

1. Upstream capabilities, with the same selection results on both entries. In particular: chash (with every `hash_on`), cross-worker EWMA, active and passive health checks, domain nodes and service discovery, the https, grpc, ws and other schemes with upstream TLS, `pass_host=node`, `warm_up_conf`, and per-upstream `keepalive_pool`.

**Compatibility and behavior changes**

- Smooth weighted round robin only guarantees the weight ratios, so the selection sequence differs from 3.21.0. On a least_conn tie, the first node is chosen, while 3.21.0 takes the top of its heap. Both go into the upgrade notes.

**Prerequisites** [Configuration compilation and Service merging](#configuration-compilation-and-service-merging) · [Inventory core libraries and their replacement order](#inventory-core-libraries-and-their-replacement-order)

### Lua plugin compatibility and dual entries

**Delivery stage** Required for 4.0

- **Current state** Lua runs built-in and custom plugins by phase and priority. The effective list can come from Global Rules, Plugin Configs, Services, Routes, Consumer Groups and the Consumer identified after authentication.
- **V4 improvement** One instance provides both the Rust entry and the Lua entry, and an entry is chosen for each route based on the plugins and phases actually in effect. Each native plugin has a single Rust implementation, which the Lua entry calls through a bridge. Merging after authentication, internal redirects, coroutine yields, errors and panic isolation are handled, and how the bridge obtains the original plugin configuration, the public SDK and variables is defined. Filters of Rust plugins use the shared `expr` and receive the variables of the original calling phase.
- **Benefits** Existing Lua plugins, including custom ones, run on V4 unchanged. Plugins can be replaced by native implementations one at a time, with old and new plugins side by side on the same instance and port, so the upgrade can go plugin by plugin.
- **Acceptance** Use the full 3.x plugin matrix plus representative custom Lua plugins to verify loading, schemas, every callback, priority, configuration precedence and cancellation. With mixed routes under concurrency and configuration changes, record that each request takes the right entry and that each side effect runs exactly once.

**Specific changes**

- **NGINX module skeleton: directives, phase hooks and the managed location**: one dynamic module registers its own directives and, in the managed location (the location in nginx.conf where APISIX proxies requests), dispatches requests per route to the Rust entry or the Lua entry. Every callback (phase handlers, filters, variable and upstream target callbacks, directive handlers) must catch panics. Both entries coexisting on the same instance and port is what allows replacing plugins one at a time.
- **Fully native pipeline**: on a route whose plugins all have native implementations, the Rust entry runs URI checks, authentication, rate limiting, forwarding headers and upstream selection in one access callback. Rejected requests never reach the upstream, and the whole request path stays out of Lua.
- **Lua entry engine protocol: the core schedules phases**: phase scheduling, routing and upstream selection happen in the Rust core, and Lua only runs plugin callbacks. The core runs each callback through a public function that APISIX Runtime adds to ngx_lua, declared in `ngx_http_apisix_api.h`: it runs a Lua function for the request as a coroutine that can yield, and tells the module when the function has finished. Callbacks therefore still run on the Lua stack and can still yield, and the core never touches the coroutine or context structures of ngx_lua. The value is compatibility; matching 3.21.0 performance is enough.
- **Request preparation and upstream selection on the Lua entry**: URI normalization, prefilling `ctx.var`, rewriting forwarding headers and upstream selection are done once by the core with 3.21.0 semantics. There is only one router and one balancer, so both entries see the same request and get the same selection.
- **Configuration view on the Lua side**: each configuration generation builds a read-only view in the 3.21.0 shape inside the Lua VM, so `matched_route`, configuration defaults and Consumer lookups seen by plugins are the same as in 3.21.0.
- **`apisix.core` SDK implemented in Rust, with protection against loading the original core**: the SDK is implemented in Rust. Functions called on every request are exposed through the LuaJIT FFI, which LuaJIT compiles; the Lua C API, which LuaJIT does not compile, is used only during initialization, for example to build module tables. At initialization, only the pure utility modules of the original core that do not touch the request pipeline are allowed; all other original core modules are refused, so the original Lua core cannot be loaded back indirectly.
- **SDK members and Lua dependencies on par with 3.21.0**: all members of `apisix.core`, schema definitions, `ctx.var` variables, and the framework modules and Lua libraries that plugins depend on. This determines compatibility coverage and is the bulk of the Lua compatibility work.
- **Plugin execution framework**: global rules, plugin configs, consumer groups, `_meta.filter`, plugin metadata, plugin hot reload and stream plugins. Without any one of them, a group of plugins either cannot be used or is configured without taking effect.
- **Response filter phases on the Lua entry**: dispatch the filter callbacks of global rules and route plugins in 3.21.0 order. Plugins can only modify responses in header_filter and body_filter, so without this, a whole class of plugins cannot be used.
- **Error propagation and panic protection in the Lua adapter layer**: native callbacks catch panics so that only the current request returns 500. Native functions exposed to Lua and host callbacks must catch them too, so a panic on the Rust side cannot bring down the worker.
- **Entry selection**: each configuration generation chooses an entry once per route. Routes whose plugins all have native implementations take the Rust entry, the others take the Lua entry as usual, and requests are dispatched directly.
- **Consumer-bound plugins merged after authentication (Lua entry)**: after authentication, Consumer and route plugins are merged the 3.21.0 way and the result is cached per generation, keeping the rule that Consumer plugins only apply to that Consumer.
- **Bridged plugins: one Rust implementation serves both entries**: the Lua entry calls, through the bridge, the same implementation and state as the Rust entry, so each native plugin is written once, and custom Lua plugins can sit on the same route as native plugins.

**Parity with 3.21.0**

1. The Lua entry provides an SDK API on par with 3.21.0 `apisix.core`, with the same members, signatures and behavior. Framework modules referenced directly by plugins and the Lua dependencies pinned in the rockspec ship with the runtime. The existing 3.21.0 plugins and test cases are the reference.
2. The plugin execution framework: global rules, plugin configs, plugins on consumer groups and Consumers, `_meta`, plugin metadata, plugin hot reload, stream plugins, and the callbacks of each phase (including `header_filter`, `body_filter` and `delayed_body_filter`). Until supported, these configurations must produce an error rather than be silently ignored.
3. The Lua-side interface of bridged plugins (`schema`, `check_schema` and `metadata_schema`) matches the original, and it also takes effect when attached to Consumers, plugin configs and global rules.

**Compatibility and behavior changes**

- Entry dispatch runs in the module's own phase handlers, registered through the standard NGINX module API. The managed location no longer uses `*_by_lua` entry points, and the phase handlers of ngx_lua are neither replaced nor wrapped. The order relative to other modules is fixed through the module order and checked by a test. `*_by_lua` directives in user configuration snippets keep working, outside the APISIX request pipeline.
- In 3.21.0, `access_by_lua` runs all APISIX logic in the location. In V4, the module chooses the entry first, and on the Lua entry the context seen by plugins is provided by the Lua runtime.

**Current leanings**

- Entry dispatch uses the module's own phase handlers, without replacing the handlers of ngx_lua or splitting the location. Where NGINX has no suitable hook, such as the response phase, APISIX Runtime adds a minimal hook and a function to register a handler for it, declared in `ngx_http_apisix_api.h`.
- Keep a purely native loading mode that does not depend on Lua, with the configuration path given by a module directive.
- When a Consumer carries plugins other than authentication, all key-auth routes take the Lua entry, and Consumer plugins are merged on the Lua entry after authentication.
- key-auth on the Lua entry keeps running the original Lua plugin.
- Pure Lua utility modules of the SDK that do not touch the request pipeline (`core.string`, `core.table` and `core.lrucache`) use the original code; the other members are implemented in Rust.
- Startup is refused when a plugin fails to load or plugin priorities collide. 3.21.0 skips that plugin and starts; this difference goes into the upgrade notes.

**Prerequisites** [HTTP route matching](#http-route-matching-in-rust) · [Shared `expr` library](#a-shared-expr-library-for-routes-and-plugins) · [Configuration compilation and Service merging](#configuration-compilation-and-service-merging) · [Upstream selection in Rust](#upstream-selection-in-rust-handed-over-to-nginx-proxying) · [Configuration sources and graceful hot updates](#configuration-sources-and-graceful-hot-updates) · The callback function and phase hooks that APISIX Runtime 2.x adds in `ngx_http_apisix_api.h`

### Configuration sources and graceful hot updates

**Delivery stage** Early (define the interfaces first)

- **Current state** 3.21.0 loads resources from etcd or a standalone configuration source, and the CLI generates nginx.conf. The management API, validation, worker observation and request-time configuration each have established behavior.
- **V4 improvement** Data from the standard configuration sources is converted into Rust configuration generations, starting with direct etcd connections and the standalone modes that are still maintained. Configuration carries versions and schemas, and additions, updates and deletions take effect for new requests after full validation. The existing CLI keeps generating nginx.conf from config.yaml, adding the module loading and directives, shared memory, managed location, upstream block and init-phase configuration that V4 needs, so users do not write nginx.conf by hand. The Admin API, sensitive field handling, deployment modes and configuration rollback follow 3.21.0 behavior.
- **Benefits** Configuration updates do not affect in-flight requests, and a bad configuration cannot replace a good one in effect. After changing nginx.conf or the plugin list, a graceful reload keeps in-flight requests running.
- **Acceptance** Using a real Admin API, etcd and file/API standalone, test configuration changes, bad resources, the old version after a rejection, cross-worker propagation, reload and draining of slow requests. Each worker can report the configuration version it uses. An unchanged 3.21.0 config.yaml generates the V4 nginx.conf and starts, with TLS listeners, IPv6, stream proxying, the Admin API and the Control API configured as in 3.21.0; anything that must change goes into the upgrade notes.

**Specific changes**

- **Configuration generations: whole-generation compilation, atomic switch, hot update**: a new configuration is switched in atomically only when it compiles completely, and any failure keeps the old generation. A request uses the generation that is current at its start, and an old generation is freed after its last request ends.
- **HUP reload for the native core**: the engine initializes once per Lua VM, and on reload the new master VM initializes it again; `nginx -t` and signal processes are not affected by the native module. During reload, old workers finish in-flight requests before exiting, which is also what keeps rate-limit quotas continuous across reloads.

**Parity with 3.21.0**

1. Configuration sources: etcd (traditional deployments and the decoupled data plane), the Admin API (including API-driven standalone), YAML standalone and the Control API, with incremental updates all going through the same generation switch. Provide upper bounds for compile time, memory and latency during the switch for large configurations.

**Prerequisites** [Configuration compilation and Service merging](#configuration-compilation-and-service-merging) · [Inventory core libraries and their replacement order](#inventory-core-libraries-and-their-replacement-order)

### Native key-auth

**Delivery stage** Required for 4.0

- **Current state** In 3.21.0, key-auth looks up Consumer credentials in Lua, reads the key from the configured request field, and sets identity headers, hides credentials or rejects the request.
- **V4 improvement** Consumer keys are indexed at compile time. At request time, the credential is read, the Consumer is looked up, and anonymous Consumers and credential hiding are handled with 3.21.0 semantics; interoperation between the Rust entry and Lua follows 3.21.0 behavior samples. Credential updates, Consumer association, secret references and the fields seen by the upstream are handled consistently. It is delivered on its own, and the change in log level and its impact on alerting rules are documented.
- **Benefits** The most common authentication plugin stays out of Lua, lowering the CPU cost per request. Keeping authentication out of Lua is key for common routes to run entirely outside Lua.
- **Acceptance** Check header and query keys, multiple values, empty values, anonymous and combined authentication, hiding and the identity headers the upstream receives, 401 behavior and revocation propagation. Confirm that invalid credentials never trigger later quota deductions, and that logs and metrics follow the existing security configuration.

**Parity with 3.21.0**

1. All key-auth capabilities, in particular secret references, `credentials` and `X-Credential-Identifier`, the `_meta` fields, running as a sub-authentication plugin under multi-auth, and merging Consumer and consumer group plugins after authentication.

**Compatibility and behavior changes**

- Rejections for ordinary invalid keys are logged at INFO instead of WARN, while lookup errors are still logged at WARN. Deployments that alert or audit on WARN logs will no longer see these rejections; the release notes must say so, and the 401 counts in the access log can be used instead.
- When hiding a query credential, the original parameter order is kept. 3.21.0 re-encodes the query string through a Lua table, so the order may change. This goes into the upgrade notes.

**Prerequisites** [Lua plugin compatibility and dual entries](#lua-plugin-compatibility-and-dual-entries)

### Native local limit-count with shared quota

**Delivery stage** Required for 4.0

- **Current state** The Lua plugin evaluates a single-variable, combined or constant key per request. The local policy stores instance quotas in a shared dict; Redis, Redis Cluster and Redis Sentinel policies also exist, and windows are fixed or sliding.
- **V4 improvement** The local policy is implemented in Rust and shared by both entries. Configuration defaults, group rules, route and Consumer precedence, when a request is counted, return codes, response headers and `allow_degradation` match 3.21.0. The Redis policies first keep the path that has passed compatibility checks, with performance and failure semantics verified separately.
- **Benefits** Rate limiting stays out of Lua, lowering the CPU cost per request, and while both entries coexist, each request is counted only once.
- **Acceptance** Verify multiple workers, both entries, fixed and sliding windows, group usage, capacity pressure, platforms without CAS128, reload and configuration changes. Reconcile with real requests so that each authenticated event that should be counted is counted exactly once. Before release, define how windows are handled across 3.x/V4 and on full process restarts.

**Specific changes**

- **Local limit-count in Rust, shared by both entries**: the local policy is implemented in Rust; keys, rules and response headers are fixed at compile time, and requests are counted with 3.21.0 semantics.
- **Instance-wide quota zone and quota continuity**: one shared memory zone serves all workers, with a lock-free fast table for fixed windows, and the quota zone is reused by name across reloads. Requests of the same tenant landing on different workers draw from the same quota, and quotas are not reset on configuration updates and reloads.
- **Counted once while both entries coexist**: both entries share the quota zone and key prefix. Each request enters only one entry and is counted once. During the transition, the same quota group may be attached to both Lua routes and native routes; counting on both sides would effectively halve the quota.

**Parity with 3.21.0**

1. All limit-count capabilities, in particular any variable as a key, the redis, redis-cluster and redis-sentinel policies with `sync_interval`, the `_meta` fields, limit-count on Consumers, and a configurable quota zone size.

**Compatibility and behavior changes**

- Counters live in V4's own shared memory zone and are not shared with the 3.21.0 limit-count shared dict, so counting starts from zero after upgrading from 3.x. On a binary upgrade (USR2), the new master does not inherit shared memory, so counting also starts from zero (as in 3.21.0). Both points must be documented.
- Rate-limit response header names can only be extension headers: they cannot be names that NGINX handles specially, such as Server, Content-Type or Content-Length, and cannot contain non-token characters. 3.21.0 has no such restriction. This goes into the upgrade notes.

**Current leanings**

- When the quota zone is full, an error is reported and active counters are not evicted. 3.21.0 evicts counters by least recent use, so an evicted key gets a fresh quota; this difference goes into the upgrade notes.
- No separate FFI module is provided for the original Lua framework; the Lua entry calls the same Rust implementation through the bridge.

**Prerequisites** [Lua plugin compatibility and dual entries](#lua-plugin-compatibility-and-dual-entries) · [Native key-auth](#native-key-auth)

## Prometheus (performance, refactoring)

**Main goals** Performance: rewrite collection, merging and export in Rust, lowering the metrics cost per request and shared memory usage, while keeping metrics, labels and the export format unchanged.

In 3.21.0, the prometheus plugin builds labels in Lua and updates the shared dict entry by entry on every request, and the cost grows with the number of routes and labels. V4 switches to native collection and background rendering, keeping the metrics and export format unchanged. The collection entry decides which events are recorded, storage and merging decide how data is aggregated, and export decides what users scrape. All three are compared against the same set of 3.21.0 metric samples.

### Rust collection entry and the metrics contract

**Delivery stage** Required for 4.0

- **Current state** The Lua Prometheus plugin can be configured in places such as Global Rules and routes, and records HTTP, Stream, runtime and extension metrics with their existing names, types, units, labels and expiry rules.
- **V4 improvement** Requests on both entries are recorded by a native collector, and the Lua plugin keeps only its schema and priority. Each 3.21.0 metric and its configuration behavior is recorded first. Support covers global plugins and override rules, registration and labels of HTTP, Stream and extension metrics, Gauge owners, the version field, upstream retries and response source semantics.
- **Benefits** On the Lua entry, the metrics cost per request drops to one native call. Existing scrape configurations, alerts and Grafana dashboards need no changes.
- **Acceptance** Feed a fixed number of request and connection events and reconcile 3.x with both V4 entries group by group. Compare labels, units, missing and zero values, duplicate counting and configuration changes, and verify against existing alerts and Grafana dashboards. The typical route used in end-to-end acceptance uses global Prometheus.

**Specific changes**

- **prometheus on routes or Services**: configured the same way as in 3.21.0, recording only the routes that have the plugin. Label values are precomputed per route and take effect right after a configuration update.
- **Each request recorded once across both entries**: both entries write to the same collector, and a request passes through the recording point of only one entry, so metrics are neither duplicated nor missed, with consistent label and bucket semantics.
- **prometheus Lua shell and per-process timers**: the Lua plugin keeps only its schema and priority and hands recording to native functions; each process reports its process metrics with a timer.
- **Export text compatible with 3.21.0 line by line, with all metric families**: the format, ordering and number formatting of the export text are the same as in 3.21.0, and all 3.21.0 metric families are present, so existing scrape configurations, alerts and dashboards need no changes.
- **prometheus plugin attributes and plugin metadata**: the public plugin attributes and metadata of 3.21.0 are used by existing deployments; without them, configurations stop taking effect or label cardinality gets out of control.

**Parity with 3.21.0**

1. All metric families of the prometheus plugin (including etcd, upstream health status, AI, stream and `apisix_batch_process_entries`), plugin attributes (custom buckets, `extra_labels`, expiry cleanup, disabling the standalone export server) and the plugin metadata `disabled_labels`; the version field comes from the official release version.
2. Scope of effect: prometheus on global rules and Consumers takes effect; when prometheus is not in the plugin list, nothing is collected or exported; timers stop and resume on plugin hot reload.

**Compatibility and behavior changes**

- Until they are supported, these plugin attributes must produce an error rather than be silently ignored; otherwise an upgrade would silently change behavior.
- Per-process metrics are reported every second (3.21.0 reports once per `refresh_interval`), so values are fresher with the same meaning.
- 500 responses of the export server keep the 3.21.0 form (`text/plain`, with a trailing newline after the JSON body).

**Prerequisites** [Lua plugin compatibility and dual entries](#lua-plugin-compatibility-and-dual-entries)

### Compact histograms, label reuse and batched merging

**Delivery stage** Required for 4.0

- **Current shortcomings** Each cumulative histogram bucket keeps its own key with the full label set, so longer labels and more buckets take more shared dict space, and every request builds the label key in Lua again. 3.21.0 already accumulates locally in each worker and syncs to the shared dict periodically.
- **V4 improvement** Each worker has one native collector. The first time a label combination appears, it is bound to the series to update; later requests only accumulate in worker memory, and the results are merged into the shared dict in batches every second. Explicit byte and cardinality budgets, expiry and slot reuse are set, and overflow and drops are observable. Concurrent first registration, publishing complete lines, reload and abnormal worker exits are handled; a worker does a final merge before exiting, and a failure to merge one series does not block the others. This item can be delivered independently of generic instance-wide atomic counters.
- **Benefits** Removes building label keys in Lua and writing the shared dict entry by entry on every request. Shared memory usage is smaller and has a clear upper bound.
- **Acceptance** Check bucket boundaries, `+Inf`, `_sum`, `_count` and the 3.x expiry behavior. Measure net CPU with metrics on and off, with hot keys, long labels, high cardinality and slow scrapes, and record shared zone usage, worker memory, cumulative completeness and drop counts separately.

**Compatibility and behavior changes**

- The storage layout of `prometheus-metrics` differs from nginx-lua-prometheus, so external tools that read this shared dict directly no longer work.
- 3.21.0 is limited only by dict capacity and has no limit on the number of series. The new limit is an intentional change and goes into the upgrade notes.

**Current leanings**

- Series limits are constants: 16,384 label sets and 32,768 series per worker, and 32,768 series in the shared directory. Beyond that, new series are no longer recorded and are counted in `nginx_metric_errors_total`.

**Prerequisites** [Let Rust plugins merge metrics and send logs asynchronously](#let-rust-plugins-merge-metrics-and-send-logs-asynchronously) · [Rust collection entry and the metrics contract](#rust-collection-entry-and-the-metrics-contract)

### Background export, caching and the scrape lifecycle

**Delivery stage** Required for 4.0

- **Current state** In 3.21.0, the privileged process renders the export text periodically and uses a separate `prometheus-cache`. Users can use the existing scrape address and sub-path, and the public API mode.
- **V4 improvement** The privileged process renders the export text in the background, and the module answers the export server directly from the cached text. The 3.21.0 export configuration, permissions and refresh behavior are kept, and cache freshness, size and failure responses are defined. Whether to keep the cumulative period is decided explicitly; when switching backends or bucket layouts, a reset window is marked and only one data source is published.
- **Benefits** Scrapes stay out of Lua, and no worker spends time on full rendering. With large export text, each scrape copies less.
- **Acceptance** Verify cold start, expiry, slow readers and cancellation during cache updates, large bodies, concurrent scrapes and reload. During scrapes, also monitor business tail latency, peak export memory and privileged process CPU.

**Specific changes**

- **Background rendering in the privileged process**: the privileged process renders the full export text once per `refresh_interval` and writes it to the cache, so scrape requests do not make a worker render everything.
- **Native responses from the export server**: keep the 3.21.0 export server's listener and path, and have the module return the cached export text directly. Scrapes stay out of Lua, and the export port stays separate from business ports.
- **Copy the cached body only once per scrape**: hand a copy of the cached body directly to the output chain, freed with the request, removing two intermediate copies. With large export text (hundreds of routes and Consumers), each scrape's copy cost is significant, and the gain scales with the actual scrape frequency.

**Compatibility and behavior changes**

- 3.21.0 uses the cache key `cached_metrics_text`; external tools that read `prometheus-cache` directly must adapt to the new key.
- Rendering is triggered by a timer of at most one second, so when `refresh_interval` is not a whole number of seconds, the actual period is aligned to whole seconds.

**Prerequisites** [Let Rust plugins merge metrics and send logs asynchronously](#let-rust-plugins-merge-metrics-and-send-logs-asynchronously) · [Compact histograms, label reuse and batched merging](#compact-histograms-label-reuse-and-batched-merging)

## Log collection and delivery (performance, refactoring)

**Main goals** Performance: common field collection, encoding, batching and delivery move to native code, lowering the cost per log entry while keeping log content and receivers unchanged. The choice of HTTP Logger client also considers handing protocol maintenance to community libraries.

In 3.21.0, log plugins build a table in Lua and encode it with cjson for every record, then send it from a batch processor timer, and throughput drops noticeably once logging is on. Native log field collection is required for 4.0: common collection, encoding and batching become native, and the other log plugins reuse native collection through a compatibility bridge. The queue and each protocol's acknowledgment and retry are accepted separately and delivered against real receivers.

### Native log-util common field collection

**Delivery stage** Required for 4.0

- **Current shortcomings** Several Loggers share the Lua `log-util`. Every log entry builds a table in Lua and is encoded with cjson, and custom variables, metadata formats, conditional collection, masking and request/response bodies all come through the Lua context.
- **V4 improvement** Common field collection and JSON encoding are done in native code shared by both entries, and records are written straight into the batch buffer. Field definitions, conditions, masking and encoding are handled separately, and conditional collection uses the shared `expr` to read values from the current request or response phase. Truncated and compressed bodies have defined handling, and fields that should be masked never leak. The handoff with Lua plugins is defined.
- **Benefits** Removes building tables and encoding in Lua for every log entry, so throughput drops less with logging on. Routes that log response bodies can also run entirely on the Rust entry.
- **Acceptance** Prepare normal, failed, retried and long-body samples, and compare the full JSON of the default and custom formats with 3.x, covering header and body masking, variables, transcoding, empty, oversized and compressed bodies, and request cancellation. Record the collection cost.

**Specific changes**

- **Native common log collection**: log-util field collection and JSON encoding are done in native code shared by both entries, and records go straight into the batch buffer, removing table building and encoding in Lua for every log entry.
- **Response bodies collected by a native body filter**: a native filter collects response bodies according to the plugin configuration, and conditions are evaluated once when the first body chunk arrives, so log routes that record response bodies can also take the Rust entry. The order of the native filter relative to the ngx_lua context and filters such as gzip must produce the same collected data as 3.x.
- **Micro-optimizations on the log record path**: JSON escaping uses SIMD scanning, the request header list is read directly, and temporary arrays are not pre-zeroed.
- **The other 13 log plugins use native common collection**: collection for kafka-logger, syslog and the others goes through native code, while each delivery protocol stays in Lua.

**Parity with 3.21.0**

1. Record content, in particular `log_format` and `log_format_extra` in plugin metadata, and APISIX context variables on both entries (for example `$balancer_ip`, `$consumer_group_id` and `$uri_param_*`); the version field comes from the official release version.
2. For the other 13 log plugins, record content, batching behavior and the payload passed to the send function are the same as in 3.21.0.

**Compatibility and behavior changes**

- The order of JSON keys is fixed (in 3.21.0, it is decided by cjson and is unstable). Receivers should not depend on key order.
- Number text differs from cjson: non-integers are written in scientific notation with 14 significant digits, keeping trailing zeros (cjson writes the shortest decimal form, such as 119.099), and DEL (0x7f) is not escaped. Parsed numbers and strings are the same as in 3.21.0.
- Response body decoding only looks at the response's Content-Encoding, and the decompressed body is truncated by `max_resp_body_bytes`; 3.21.0 limits only the bytes before decompression.

**Current leanings**

- Non-integers in log JSON use scientific notation with 14 significant digits.

**Prerequisites** [Lua plugin compatibility and dual entries](#lua-plugin-compatibility-and-dual-entries) · [Shared `expr` library](#a-shared-expr-library-for-routes-and-plugins)

### Generic queue, batching, acknowledgment and Lua adapter

**Delivery stage** Preview 3

- **Current shortcomings** The Lua batch processor stores every record in a table and creates a separate timer for every batch, with no limit on in-flight batches. It checks on the `inactive_timeout` period, so the actual flush can be up to two periods late. Each Logger handles its own transport.
- **V4 improvement** Batching, flushing, retries, and the limits on in-flight and pending entries are handled by a native batch stream. Destinations are isolated from each other, and resource limits, retries and failure visibility, batch ownership and acknowledgment granularity are all defined. Partial acknowledgment, ordering, duplication and data loss on exit for protocols such as Kafka are verified case by case.
- **Benefits** Lower queuing cost per log entry. When a receiver slows down, batches queue instead of all being sent at once, flushes land closer to the configured time, and backlogs and errors are visible through counters.
- **Acceptance** Audit entry by entry with logs that carry IDs. Cover backlog, slow receivers, partial delivery, configuration deletion, reload, abnormal exit, handover and retries, and expose observable backlog and error counters.

**Specific changes**

- **Native batch stream for log batching**: batching, flushing, retries, and the in-flight and pending limits are all handled in native code, removing the batch-processor cost of storing each record in a table and creating a timer for each batch.
- **Coroutine semaphore wake-ups for the Lua log delivery bridge**: the other log plugins send batches through Lua. When a batch is ready, a coroutine semaphore wakes the consumer, consecutive notifications are coalesced, and the consumer waits again once drained. No consumer starts when no sender is registered, and nothing polls on a timer while idle.

**Parity with 3.21.0**

1. All batch-processor capabilities, in particular the per-plugin backlog limit `max_pending_entries` with aggregated drop logs, the `apisix_batch_process_entries` metric, senders registered after worker start, and retrying only the failed entries after the send function reports partial success.

**Compatibility and behavior changes**

- 3.21.0 uses a separate Lua timer per batch with no in-flight limit. With the new `max_concurrent_requests`, batches queue instead of being sent concurrently when a receiver slows down.
- 3.21.0 checks on the `inactive_timeout` period, so the actual flush can be up to two periods late. The native batch stream checks every second, so flushes are closer to the configured value.
- Failure and drop log messages differ from 3.21.0 (which uses `Batch Processor[...] failed to process entries` and similar). Alerts that match log text must be adjusted.
- Native HTTP, TCP and UDP delivery succeeds or fails per whole batch, with no position for partial failure.

**Prerequisites** [Native log-util common field collection](#native-log-util-common-field-collection)

### Evaluate a Rust HTTP/1.1 client for HTTP Logger

**Delivery stage** Preview 3 · client to be evaluated

- **Current shortcomings** The 3.21.0 http-logger delivers through a Lua HTTP client, opens a new connection for every POST, and sends through a Lua coroutine. The plugin configuration controls the batch format, target, TLS, timeouts and connection parameters.
- **V4 improvement** HTTP Logger moves to native delivery, with two client candidates: Hyper with the `hyper-util` connection pool on the shared Tokio host (with `hyper-rustls` as an HTTPS comparison), or the existing NGINX event-driven `ngx_http_ffi_client`. Both are compared with the same log, batching and retry configuration and the same connection reuse conditions, plus a 3.x release build as a baseline.
- **Benefits** Delivery stays out of Lua and reuses keepalive connections by default, saving the cost of a new connection per batch. If the Rust client is chosen, the HTTP/1.1 protocol, the keepalive pool and TLS are maintained by community libraries.
- **Selection criteria** Keep the target URI, headers, DNS, TLS trust roots and SNI, certificate verification, connect and read/write timeouts, response status handling, retries and draining on exit. Adopt the Rust client only when the shared Tokio host reaches official support, the two options behave the same, and resource costs meet the bar. If blocked, keep the existing asynchronous connector. TCP and UDP are chosen separately.
- **Acceptance** Against real receivers, compare plaintext and HTTPS POST over keepalive connections, covering response status and body handling, authentication or certificate failures, partial sends, cancellation, identical content on retry, and draining on reload. At the same arrival rate and log volume, compare CPU, P99, resource peaks, received count, losses and duplicates. Also verify that normal proxying is not blocked when a receiver is too slow or the connection pool is full.

**Specific changes**

- **Native HTTP Logger delivery with keepalive by default**: batches are POSTed directly on NGINX events without Lua, keepalive connections are reused by default, and in-flight batches are limited (8 by default). These two defaults differ from 3.21.0. The client choice follows the comparison in this item.
- **The three Logger plugins on both entries**: the Lua shells of http-logger, tcp-logger and udp-logger keep the 3.21.0 schemas and priorities and load the native handlers. The Rust entry compiles Loggers per route, so typical routes with log plugins can run entirely on the Rust entry.

**Parity with 3.21.0**

1. The `metadata_schema` and security warnings of the three Logger plugins are the same as in 3.21.0, and metadata takes effect on both entries.

**Compatibility and behavior changes**

- 3.21.0 opens a new connection per batch and does not read the full response. With keepalive by default, receivers will see connection reuse and `Connection: keep-alive`.
- Natively delivered requests do not carry the default User-Agent of lua-resty-http.
- The NGINX connector requires `ngx_http_ffi_client` to be built in; builds without it have no native HTTP Logger.

**Current leanings**

- Keep the new defaults: reuse keepalive connections, with at most 8 in-flight batches.

**Prerequisites** [Shared Tokio host](#plug-a-shared-tokio-into-nginx-workers) · [Generic queue, batching, acknowledgment and Lua adapter](#generic-queue-batching-acknowledgment-and-lua-adapter)

### Native delivery for TCP/TLS and UDP Logger

**Delivery stage** Preview 3

- **Current shortcomings** The 3.21.0 TCP and UDP Loggers send batch by batch from Lua timers, so every batch runs Lua. Each has its own socket behavior, batch format and timeout unit.
- **V4 improvement** The TCP and UDP Loggers send through the native client of HTTP Logger, without new threads or runtimes. TCP opens a new connection per batch and closes it after a complete write, and optional TLS keeps the existing SNI and certificate verification behavior. UDP sends one datagram per batch and reports an error instead of splitting it when it is too large. TCP keeps milliseconds as its timeout unit and UDP keeps seconds. TLS options follow the community main branch, which added `tls_verify` to TCP Logger after 3.21.0. Partial TCP writes and failed UDP datagrams fall under their own retry rules.
- **Benefits** Neither the request path nor the delivery path runs Lua, so enabling TCP or UDP logging costs less.
- **Acceptance** Against real receivers, test split reads and writes, DNS failures, TLS verification and rejection, large messages and draining on close. Check content entry by entry, the ordering contract, acceptable duplicates and gaps, and how failures are exposed.

**Compatibility and behavior changes**

- 3.21.0 resolves domain names through the cosocket as modified by APISIX (reading `/etc/hosts` and `dns_resolver`). After switching to the NGINX resolver, names that exist only in `/etc/hosts` need that path added back.
- Error log messages differ from 3.21.0.

**Prerequisites** [Generic queue, batching, acknowledgment and Lua adapter](#generic-queue-batching-acknowledgment-and-lua-adapter)

## HTTP request path (performance, bug fix)

**Main goals** Performance: fix known inefficiencies in how NGINX and 3.x handle every request, and distribute new connections by actual worker load, while the bytes sent upstream and returned to clients stay the same. Bug fix: upstream response headers larger than one memory page (usually 4 KB) no longer return 502.

Everything in this chapter is a known shortcoming. NGINX is a general-purpose web server, with many processing steps and fixed-size buffers prepared for all kinds of uses. APISIX 3.x inherits them as they are, so every request pays CPU, memory and system calls for steps it does not need, and the fixed buffer sizes often do not fit: too small means extra reads or even errors, and too large wastes memory. Each item below first states what falls short today, then how V4 changes it and what users gain.

These improvements do not change external behavior: the bytes sent upstream and the responses returned to clients are byte-for-byte the same as before, and the few exceptions are listed under **Compatibility and behavior changes** in each item. Each change first verifies behavioral equivalence, then compares performance. Generic NGINX improvements and APISIX-specific improvements are submitted separately.

V4 makes performance-related choices automatically based on machine capabilities and load, so users no longer tune them: the header value scanning method, request header read buffers, output coalescing, upstream response header buffers, event grouping and so on. Policy settings such as size limits and timeouts stay. The original tuning directives remain as non-public diagnostic switches: when users set `client_header_buffer_size`, `postpone_output`, `proxy_buffer_size`, `request_pool_size` or similar directives through configuration snippets, the corresponding behavior falls back to fixed values, and a startup log message says so.

### Request view, variables and header writes

**Delivery stage** Preview 3

- **Current shortcomings** The 3.21.0 template rewrites the forwarding headers for every request, and key-auth then writes identity headers through a generic interface, even for requests that end up rejected. NGINX formats numbers such as Content-Length and `$server_port` through a generic formatting function, which costs several hundred instructions each time.
- **V4 improvement** Forwarding, identity and credential headers are written directly by Rust, only when the request continues, and are skipped when the value is already correct. Plugins on the Rust entry share a request view compiled per route: request headers are scanned once at the start of the request, and authentication, forwarding headers and rate limiting all read that result. Frequently read variables are bound when the worker starts, request IDs take random bytes in batches per worker, and numbers are written directly in decimal.
- **Benefits** Rejected requests no longer rewrite forwarding headers for nothing, and headers that are already correct are not rewritten. On the Rust entry, each request scans its headers only once, saving a batch of lookups and formatting. The bytes sent upstream do not change.
- **Acceptance** Check successful and rejected authentication, duplicate and mixed-case headers, cached original values, Lua rewrites, internal redirects, the original bytes sent upstream, values read by logs, original fields, request IDs and fallback paths, both with and without plugins.

**Specific changes**

- **Pre-bound fixed variables, variable flags written in one go**: when the worker starts, the fixed variables the module reads on every request are bound to their read entry points. Variable flag bits are written in one go, and the bit-field layout is checked when the module loads.
- **Request IDs from batched random bytes**: request IDs take random bytes in batches per worker, each request uses its own slice, the remainder is discarded on process switch, and there is a fallback when the random source fails.
- **Forwarding, identity and credential headers written directly by Rust**: the Rust entry writes the request header table directly with the same values as the template, only when the request continues, and skips headers whose value is already correct.
- **Compiled request view**: each route compiles a list of the request headers it needs. At the start of the request, they are scanned once into slots, and authentication, forwarding headers and rate limiting read this view, so a request's headers are no longer scanned several times.
- **Native response header filter for Server and X-APISIX-Upstream-Status**: the Rust entry writes these two response headers following 3.21.0 rules without Lua. Server is pre-rendered from configuration, and common successful responses do not read the upstream status. The version string in Server comes from the official release version.
- **Content-Length and `$server_port` written directly in decimal**: no generic formatting function, and the output bytes do not change.

**Compatibility and behavior changes**

- Rejected requests do not rewrite forwarding headers: for such requests, the access log and log plugins see the client's original X-Forwarded-* values, and third-party C modules that read them before the access phase also see the original values (3.21.0 has already rewritten them in the rewrite phase).
- The bit-field layout check makes the module sensitive to NGINX structure changes: after an NGINX upgrade, a changed layout makes the module refuse to load instead of corrupting memory.
- New native plugins that read request headers must register them in the read plan of the request view; otherwise they fall back to the original way of reading.

**Current leanings**

- Rejected requests (401 and 429) do not rewrite forwarding headers.

**Prerequisites** [Lua plugin compatibility and dual entries](#lua-plugin-compatibility-and-dual-entries)

### Parsing the request line, Host and request headers

**Delivery stage** Preview 3

- **Current shortcomings** NGINX parses the request line and request headers byte by byte with a generic state machine. For every header name, it converts each byte to lowercase and accumulates a hash, then allocates memory for a lowercase copy and looks up a handler table, even when APISIX never uses that header. Header values are also scanned byte by byte for the line end, so long values such as Cookie and User-Agent cost more the longer they are. The Host header is then validated character by character by another state machine.
- **V4 improvement** When the CPU supports it, vector instructions such as AVX2 and AVX-512BW scan many bytes at once; each worker benchmarks the available levels at startup and picks the fastest, and other CPUs keep the original byte-by-byte parsing. Header names that APISIX uses are registered when configuration loads, so parsing takes the handler directly by registration id, and unregistered headers no longer compute a hash or look up a table. Common request lines are parsed in one pass, common Host values are accepted through a lookup table, and unusual shapes still go to the original state machine.
- **Benefits** The more and longer the request headers, the more CPU is saved. Parsing results are byte-for-byte the same as before, and users do not need to tune anything.
- **Acceptance** Run differential fuzzing across instruction sets, ASan/UBSan, and regressions with real incomplete reads. Verify every header size policy, compatibility across protocols, and module reads and writes, testing third-party modules in both registered and unregistered cases.

**Specific changes**

- **Vectorized header value scanning**: when the CPU supports it, AVX2 and other vector instructions scan many bytes at once for the line end. Request headers and upstream response headers share it, with results byte-for-byte identical to the original state machine.
- **Scanning level chosen by benchmark at worker startup**: add an AVX-512BW level. At startup, each worker benchmarks the levels allowed by the CPU and operating system and picks the fastest, so users do not need to tune. Levels perform differently on different machines, so any fixed choice could lose.
- **Known header registry**: modules register the header names they use when configuration loads, and parsing takes the hash and handler directly by id; unregistered headers no longer compute a hash. The cost is that C modules outside the APISIX repository that look up request headers by hash must register too.
- **One-pass parsing per request header line**: one load validates the header name and converts it to lowercase, and the value is scanned with vector instructions.
- **Skip table lookups for unregistered request headers**: an unregistered header cannot be taken over by `proxy_set_header`, so building the upstream request skips the lookup.
- **One-pass request line parsing**: common methods and URI shapes are parsed in one pass, and unusual shapes go to the original state machine with the same results.
- **Fast Host validation**: common hosts are accepted through a classification table, without the state machine and without copying.

**Parity with 3.21.0**

1. Third-party C modules outside the APISIX repository that look up request headers by hash keep working: audit them one by one and register their names. Until the audit is done, a diagnostic switch can restore the 3.21.0 behavior.

**Compatibility and behavior changes**

- The contract for third-party C modules changes: for unregistered names in HTTP/1.x request headers, the hash field holds a public non-zero placeholder. Modules that use the request header hash for table lookups or comparisons must register their names at configuration time, or lookups silently fail. Modules that only check whether the hash is 0, or compare by name, are not affected. ngx_lua, headers-more, `$http_*` and the existing APISIX Runtime modules do not look up by hash, and fastcgi, scgi and uwsgi recompute it themselves. The core request header hash table stays, and HTTP/2 and HTTP/3 still use it.
- The fast path no longer computes the parser's "current line hash", so code that reads this field directly must take the hash from the registry instead.

**Current leanings**

- Lowercase request header names are still generated during parsing.
- C modules outside the APISIX repository that look up request headers by hash register their names at configuration time. A separate non-public diagnostic switch restores the real hash of unregistered names for troubleshooting.
- Each worker benchmarks the scanning levels once at startup and picks the narrower level when levels are within 2% of each other.

**Prerequisites** [Unified runtime and releasable build](#unified-runtime-and-releasable-build)

### Skip idle processing steps based on the actual configuration

**Delivery stage** Preview 3

- **Current shortcomings** For every request, NGINX calls the handlers of each module along a fixed phase chain, so requests pass through limit_req, limit_conn, auth_basic, mirror and other modules even when they are not configured. While parsing request headers, NGINX scans every User-Agent four times to detect the browser type, a result that only a few compatibility workarounds for old versions of IE use. The APISIX NGINX module allocates a context for every request up front, and even read-only queries create it.
- **V4 improvement** Modules that are not configured do not register phase handlers. When configuration loads, each location gets a short phase chain without idle handlers, falling back to the full chain when there are directives that change the flow or external modules that do not describe themselves. ngx_lua, headers-more, srcache and other modules describe their phase handlers by convention, and when ngx_lua moves its access handler to the end of the phase, the short chain must still be ordered correctly instead of every location falling back to the full chain. The main location can use the short chain only after the per-request `set` directives are removed from the template (see [on-demand template variables](#on-demand-template-variables-and-upstream-request-header-generation)). Browser flags are computed the first time they are read, and the module's request context is allocated on its first write.
- **Benefits** Each request skips a batch of handlers that do nothing, scans User-Agent fewer times, and saves a context allocation.
- **Acceptance** Check nested and named locations, internal redirects, if, authentication, mirroring, rate limiting and subrequests. Compare filtering, log suffixes and plugin order between builds with the optimization on and off, using the same configuration.

**Specific changes**

- **Unconfigured modules do not register phase handlers**: limit_req, limit_conn, auth_basic, try_files, mirror and similar modules attach phase handlers only when their directives are configured, so requests no longer ask each of them in turn.
- **ngx_lua's capture filter only handles subrequests**: main requests skip it directly; this is a small cleanup.
- **A short phase chain per location**: when configuration loads, each location drops its idle handlers, and falls back to the full chain when there are directives that change the flow.
- **User-Agent browser flags computed on read**: stock NGINX scans User-Agent several times for every request to detect the browser; now this happens the first time someone reads the flags.
- **apisix-nginx-module allocates its request context on write**: read-only state uses a static object, and the context is allocated on the first write. Error logs after internal redirects stay the same as in 3.x.

**Parity with 3.21.0**

1. For phase handlers that move themselves at runtime without describing themselves, ordering stays the same as in 3.21.0 (for example, by falling back to the shared chain as a whole when they are detected).

**Compatibility and behavior changes**

- A new public C interface lets modules describe their phase handlers, and modules that move themselves to the end of a phase at runtime must describe themselves. Patched ngx_lua, headers-more and srcache depend on the new core interface and cannot be mixed with the stock core.
- C modules that read the browser flag bits in the request directly will read an uncomputed 0 and must switch to the on-demand interface.
- The apisix-nginx-module change depends on the core exporting its default request error log function, and must be maintained together with the core patch.

**Current leanings**

- The suffix of error logs after internal redirects keeps the 3.x behavior.

**Prerequisites** [Unified runtime and releasable build](#unified-runtime-and-releasable-build)

### Request header read buffers and memory pool reuse

**Delivery stage** Preview 3

- **Current shortcomings** NGINX reads request headers into a 1 KB buffer by default. Common browser request headers are about 1.3 KB, so they take two reads, while raising `client_header_buffer_size` makes every connection hold more memory. The request memory pool defaults to 4 KB, so a typical request has to grow it several times, while raising it wastes memory on small requests. On top of that, every request allocates and frees its memory pool again.
- **V4 improvement** Request headers are first read into a per-worker scratch area and then allocated at their actual length. Keepalive connections keep request header buffers of up to 2 KB for the next request. The initial size of the request memory pool is chosen automatically between 4 and 32 KB from the actual usage each worker observes, and used memory pools are reused within the worker. The remaining settings and how sizes are chosen are documented, and slow requests holding buffers for a long time, process replacement and re-entrant cleanup callbacks are handled correctly.
- **Benefits** Common request headers are read in one go, typical requests no longer grow their memory pool repeatedly, there are fewer allocations and frees, and users no longer need to tune `client_header_buffer_size` or `request_pool_size`. The cost is one extra copy per request, and up to 2 KB more per idle keepalive connection.
- **Acceptance** Cover byte consistency with long and short headers, segmented input, pipelining, keepalive and reload. Measure allocation and copy counts, RSS/PSS and peaks under keepalive, and verify with ASan and the cleanup chain.

**Specific changes**

- **Request header read buffers sized by actual length**: the first read goes into a per-worker scratch area, then the buffer is allocated at the actual length, so common request headers of about 1.3 KB are read in one go and `client_header_buffer_size` no longer needs configuring. The cost is one extra copy per request.
- **Keepalive connections keep request header buffers of up to 2 KB**: when a request ends, a buffer of up to 2 KB is cleared and kept on the connection, so the next request on that keepalive connection needs no new allocation. Many idle keepalive connections use more memory (at most about 20 MB per 10,000 idle connections).
- **Request memory pool initial size adapted per worker**: each worker tracks the actual usage of finished requests and picks an initial size between 4 and 32 KB.
- **Request memory pools reused within the worker**: when a request ends, its first block stays in a bounded per-worker cache (at most 16 blocks) for later requests. After a re-entrant cleanup callback, the cache limit and exit state are checked again.

**Parity with 3.21.0**

1. The no-pool debug build supported by Runtime (used with valgrind) still compiles: memory pool changes do not read or write the pool's internal fields directly, or are conditionally compiled for that build.

**Compatibility and behavior changes**

- Acceptance, rejection and error codes are the same as in 3.21.0; only the number of reads and memory usage differ. Each idle keepalive connection uses up to 2 KB more.

**Current leanings**

- Request headers are first read into a per-worker scratch area, then allocated at their actual length.
- Keepalive connections keep request header buffers of up to 2 KB.
- When `request_pool_size` is set explicitly, all servers use that fixed size.

**Prerequisites** [Unified runtime and releasable build](#unified-runtime-and-releasable-build)

### On-demand template variables and upstream request header generation

**Delivery stage** Preview 3

- **Current shortcomings** The 3.x nginx.conf template runs about 29 `set` lines on every request to give variables default values, though most requests never read them. The upstream address and five request headers (Host, Upgrade, Connection, X-Real-IP and X-Forwarded-For) are evaluated through variable scripts every time, followed by URL parsing and a lookup of the upstream block by name. When building the upstream request, NGINX walks the request headers twice, looks up the `proxy_set_header` takeover table twice for each header, and runs the value scripts twice. Its hash tables compute bucket indexes with division and compare names byte by byte, and each request does many such lookups.
- **V4 improvement** Template variables are registered by the APISIX module and get their default values only when read. The upstream address and the five template request headers are provided directly by the module. Takeover results and value lengths are computed once, and upstream request headers on the APISIX template path are written in one pass. Hash table lookups compute bucket indexes with multiplication and compare names 8 bytes at a time. When users change these five lines in the template, the original scripts are used automatically.
- **Benefits** Each request skips dozens of variable assignments and several rounds of script evaluation, and building the upstream request costs less. The bytes sent upstream are the same as before.
- **Acceptance** Capture the bytes sent upstream with the stock template, the managed template and custom locations. Check order, duplicate headers, internal redirects, POST/chunked, WebSocket, non-template paths, and rewrites of Host, Upgrade and other variables by custom `set`, headers-more and Lua, with results identical to 3.x. Hash lookups, adaptive request memory pools and on-demand template variables are designed together, and their performance is measured together.

**Specific changes**

- **Template variables get default values only when read**: the module registers the variables and gives them default values only when read, so the template drops the roughly 29 `set` lines that run on every request.
- **Hash table lookup: multiplication for bucket indexes, 8-byte name comparison**: the multiplication constant is computed when the table is built, lookups compute bucket indexes with multiplication instead of division (modulo on the key truncated to 32 bits), and names are compared 8 bytes at a time. NGINX uses static hash tables everywhere, so this applies to every request.
- **Look up the takeover table only once per request header when building the upstream request**: the first pass over the request headers records whether each one is taken over by `proxy_set_header`, and the second pass reuses that result.
- **Compute each `proxy_set_header` value length only once**: the first pass records whether each header has a value, and the second pass reuses it.
- **Upstream target provided directly by the module**: in the managed location, the proxy module asks the APISIX module for the upstream address (already computed on the Rust side), instead of running variable scripts, parsing the URL and finding the upstream block by name on every request.
- **The five template upstream request headers valued by the module in one go**: the APISIX module provides the values of Host, Upgrade, Connection, X-Real-IP and X-Forwarded-For in one go, instead of evaluating each line through the script engine.
- **One-pass writing of upstream request headers on the template path**: the APISIX template path has its own writer that allocates once, writes in one pass and writes short strings quickly, producing the same bytes as the original writer.

**Parity with 3.21.0**

1. Setting built-in response headers through `ngx.header` in Lua behaves the same as in 3.21.0. When the bucket mapping changes, code that looks up tables by bucket index itself (for example, ngx_lua's built-in response header handler table) switches to the same mapping.
2. The fast path keeps working with the 3.21.0 template shape: the single `apisix_backend` upstream block with per-upstream connection pools, proxy-cache enabled by default (deciding per request whether to actually cache), and the `@disable_proxy_buffering` and `@grpc_pass` forwarding locations (the request context must be recoverable after a named redirect).
3. Upstream request headers are the same as in 3.21.0, including Upgrade and Connection when `enable_websocket` is set, and `$upstream_host` written by Lua plugins.

**Compatibility and behavior changes**

- The number of buckets chosen when building a table may differ from stock NGINX, so configurations close to the hash limits may need `*_hash_bucket_size` adjusted. The new bucket mapping relies on 128-bit multiplication and pointer-width constants, so 32-bit platforms either fail to compile or truncate the constants.
- Code that reads buckets by modulo directly finds the wrong bucket (ngx_lua's lookup of the built-in response header handler table does this; see item 1 above), and third-party modules with similar code are affected the same way.
- When the upstream target hook takes over, the `proxy_pass` variable script no longer runs, and all non-cacheable variables on the request are no longer marked stale as a side effect. Third-party code that reads cached values by index directly may get older values. For the grpc and grpcs schemes, the hook steps aside and the original logic runs.
- The template header hook uses variable values already cached on the request instead of recomputing them under the "refresh non-cacheable variables first" rule, so the cacheability of these variables must be confirmed one by one. When users change these five lines in the template, the script is used automatically.

**Current leanings**

- ngx_lua's lookup of the built-in response header handler table switches to the same bucket mapping, with the risk assessed in depth during implementation.
- The template path is detected automatically from the text of `proxy_set_header`, and when users change these five lines in the template, the script is used automatically.

**Prerequisites** [Upstream selection in Rust](#upstream-selection-in-rust-handed-over-to-nginx-proxying) · [Parsing the request line, Host and request headers](#parsing-the-request-line-host-and-request-headers)

### Parsing and copying upstream response headers

**Delivery stage** Preview 3

- **Current shortcomings** NGINX also parses upstream response headers byte by byte with a state machine. Each response header takes three hash lookups, one while parsing and two while copying it into the response sent to the client, and every line gets its own memory allocation with its name and value copied.
- **V4 improvement** Upstream response headers reuse the one-pass scanning and the known header registry of request headers. Handlers are recorded during parsing and reused during copying, and headers to hide are excluded first with a mask. For 2xx responses on the Rust entry, header bytes stay in the read buffer and are referenced directly instead of being copied line by line. Third-party modules must register the names they use and declare field ownership.
- **Benefits** The more response header lines, the more CPU is saved. The set and values of response headers are the same as before.
- **Acceptance** Cover 1xx, retries, hidden headers, caching, subrequests, X-Accel-Redirect, late bodies and interrupted responses. Ensure that later logging, filters, compression and output see the complete headers, and measure separately by the number of upstream and downstream header lines. Check srcache, the filters and the diagnostic switch.

**Specific changes**

- **One-pass scanning of upstream response headers with the known header registry**: reuse the one-pass scanning and known header registry of request headers, with the set and values of response headers the same as in stock NGINX.
- **Reuse lookup results when copying upstream response headers**: handlers recorded during parsing are used directly when copying, and hidden headers are excluded first with a mask.
- **No line-by-line copying of 2xx response headers on the Rust path**: for 2xx responses, header bytes stay in the read buffer and are referenced directly, with no separate memory allocation and no copying of the name and value of each line.

**Compatibility and behavior changes**

- The known header registry is closed: C modules that look up upstream response headers by hash, or look up headers copied from the upstream into the response, must register their names when configuration loads (third-party C modules must be audited one by one, and the diagnostic switch helps troubleshooting). This applies to all requests, not only the Rust path.
- Third-party modules can no longer assume that upstream response header names and values are separately allocated memory: modules that keep pointers after the headers are sent, or write bytes after a value, must be audited. Registered names share the lowercase name in the registry, so new memory must be allocated before changing a lowercase name.

**Current leanings**

- Skipping line-by-line copying of 2xx response headers only applies to 2xx responses on the Rust entry that have not run Lua and whose location has no `proxy_cache`; other responses are still copied line by line.

**Prerequisites** [Parsing the request line, Host and request headers](#parsing-the-request-line-host-and-request-headers)

### Grow the upstream response header buffer on demand

**Delivery stage** Preview 3

- **Current shortcomings** When upstream response headers exceed `proxy_buffer_size` (one memory page by default, usually 4 KB), NGINX returns 502 right away. This happens easily when the upstream sets many cookies or long header values. Users can only raise `proxy_buffer_size`, but then every request allocates a buffer of that size.
- **V4 improvement** The response header buffer starts slightly below one page and grows on demand, up to the limit set by the new `proxy_max_header_size` (32 KiB by default). The starting size is learned per route from the response header sizes of the last minute. The size policy and memory budget are public, and when there are many routes or large headers are rare, the per-worker statistics cost has an upper bound.
- **Benefits** Upstream response headers up to 32 KiB no longer return 502, users no longer need to tune `proxy_buffer_size`, and only requests with large headers use more memory.
- **Acceptance** With headers just over the default, close to the limit, large headers with late bodies, slow downstreams and limited disk space, check request completion, back pressure, temporary files and peak memory, then measure the gain of per-route learning.

**Specific changes**

- **Grow the upstream response header buffer on demand**: start slightly below one page and grow on demand, up to the limit set by the "maximum response header" policy (32 KiB by default). The cost is one extra read and copy for large response headers. The grown buffer may exceed `proxy_busy_buffers_size` and `proxy_temp_file_write_size`; when the body has to go through the event pipe, both values are adjusted to the buffer size for that request, otherwise the response stalls after the headers.
- **Starting size of the upstream response header buffer learned per route**: response header sizes over the last minute are tracked per worker and per route to decide the starting buffer. Cold starts and expired samples fall back to the default, a configuration generation switch restarts learning, and fixed buffers and cached responses are excluded.

**Compatibility and behavior changes**

- Intentional change: without `proxy_buffer_size` configured, 3.21.0 returns 502 for upstream response headers larger than one page, while V4 accepts them up to the limit (32 KiB). Each request with large headers uses up to about 32 KiB more, and on routes with large headers, the starting buffer of every request grows (for example to 8–24 KiB).

**Current leanings**

- The "maximum response header" policy is `proxy_max_header_size`, 32 KiB by default and configurable; requests with caching do not grow the buffer.

**Prerequisites** [Parsing and copying upstream response headers](#parsing-and-copying-upstream-response-headers)

### Early response header sending and an output filter fast path

**Delivery stage** Preview 3

- **Current shortcomings** NGINX coalesces output with a fixed threshold (`postpone_output`, 1,460 bytes by default). When the response headers are below the threshold and the body arrives late, the headers wait for the body, so the client gets its first byte late. When the headers are above the threshold, they are written separately even if the body has already arrived. Small responses whose body is already complete still build an event pipe, and the end marker goes through the filter chain once more on its own. Every response passes through many output filters that do nothing for that location, and because APISIX sets the default charset to utf-8, every response lowercases its content type, computes a hash and looks it up in a table.
- **V4 improvement** When to send is decided per response: if the body is complete, it is written together with the headers; if not, the headers are sent immediately. Upstream responses with a complete body skip the event pipe and go through the filter chain once. Idle filters are skipped per location, and `charset_types` matching first runs a quick exclusion. When a response has to wait for filtering or review, nothing is sent early, in line with the [suspendable response phase](#native-suspendable-response-phase-and-response-rewrite).
- **Benefits** Slow responses reach the client's first byte sooner, small responses need one write fewer, and each response skips a batch of idle filters. `postpone_output` no longer needs tuning.
- **Acceptance** Verify TTFB, HEAD/204, empty bodies, partial bodies, streaming, range/gzip, caching, Lua filters, proxy_store, subrequests and error retries item by item. When the conditions are not met, check the behavior of the full chain.

**Specific changes**

- **Send response headers depending on whether the body is complete**: when the body is complete, headers and body are written together; otherwise, the headers are sent immediately.
- **Output coalescing decided per response**: complete responses are written in one go, headers are sent immediately when the body is incomplete, and `postpone_output` no longer needs configuring.
- **One pass through the chain for upstream responses with a complete body**: small responses often read their headers and body in one go; then no event pipe is built, the end marker goes down with the body, and the filter chain runs once.
- **Output filter fast chain**: idle filters are skipped per location. Filters must declare their role, and when any undeclared filter is present, the fast chain is turned off as a whole.
- **Quick exclusion before `charset_types` matching**: a bitmap of type name lengths excludes most types first, with the same result as before.

**Parity with 3.21.0**

1. The HTTP/3, addition, sub, gunzip and other filters in the official Runtime build declare their roles, so the fast chain keeps working with the official module combination.

**Compatibility and behavior changes**

- Sending headers immediately when the body is incomplete is an intentional timing change: when response headers are under 1,460 bytes and the body arrives late, 3.21.0 waits for the body while V4 sends immediately. Unbuffered mode and chunked upstream responses send the headers on their own first, one more write than in 3.21.0. It also applies to HTTP/1.0 clients. Only proxy takes part in this decision; fastcgi, uwsgi, scgi and grpc keep the original threshold. For HTTP/2 downstreams, the HTTP/2 filter writes the response headers itself.
- Requests that have run Lua (all requests in 3.21.0 go through Lua), subrequests, and HTTP/2 and HTTP/3 requests always use the full filter chain; the fast chain and the one-pass chain only apply to requests on the Rust entry. Whether a request has run Lua is decided by whether an ngx_lua request context exists.

**Current leanings**

- Sending headers immediately when the body is incomplete applies to all HTTP/1.x; unbuffered and chunked responses send their headers on their own first.

**Prerequisites** [Unified runtime and releasable build](#unified-runtime-and-releasable-build) · [Output contract of the response phase](#native-suspendable-response-phase-and-response-rewrite)

### Ready-event grouping, batched writes and connection timers

**Delivery stage** Preview 3

- **Current shortcomings** NGINX handles a batch of ready events strictly in the order the kernel returns them, and makes a write system call as soon as there is something to write, so multiple writes to one connection within a batch cannot be combined. Every deletion or postponement of a connection timer changes the timer tree, so a request on a keepalive connection inserts and deletes timer tree nodes several times.
- **V4 improvement** Each batch of ready events is split into groups of 32, and within a group, client connections are handled before upstream connections. When a batch has multiple events, writes are queued and written together with `writev` at the end of the batch. Deleting a connection timer only marks it, postponing it only changes its deadline, and both are processed together during the expiry scan. Event grouping and end-of-batch writes are on by default.
- **Benefits** Fewer write system calls and timer tree operations under high concurrency. The bytes on the wire and their order do not change.
- **Acceptance** Cover high and low connection counts, partial writes, slow peers, asynchronous cancellation, reload and idle timeouts. Compare the tail latency of plain writes and batched sends, verify with existing eBPF probes that read/write and connection observability still work, and confirm the gains and side effects on multiple machines.

**Specific changes**

- **Ready epoll events handled in groups, inbound before outbound**: each batch of ready events is reordered in small groups (32 events), and within a group, client connections are handled before upstream connections, so later writes are easier to combine.
- **Writes queued in multi-event batches and written together at the end**: when a batch has multiple ready events, writes are recorded first and written together with `writev` at the end of the batch, with an upper bound; with a single event, the write still happens directly.
- **Delivery order, connection ownership and memory lifetime of queued writes**: queued data is not freed before it is written, write results are delivered in order, and a connection is not reused before its results are consumed. After a full buffer or `EAGAIN`, the write is retried based on the current socket state without losing write-event wake-ups. This is a correctness requirement with no performance gain.
- **Lazy deletion and lazy postponement of connection timers**: deletion only marks the timer and postponement only changes its deadline, with everything processed during the expiry scan.

**Parity with 3.21.0**

1. Queued writes stay correct on the other 3.21.0 write paths: stream TCP proxying (including TLS termination, preread and realip), gRPC upstreams, multiplexed upstreams (dubbo) and HTTP/2 downstreams. HTTP/3 and UDP sends do not use the queue.
2. On shared multiplexed connections, queued writes of requests that ended early do not reference freed memory, and write results go to the request that issued the write.
3. V4 starts normally in container environments with a very large file descriptor limit: internal tables such as the one for queued writes are allocated by actual need, not preallocated from the inherited file descriptor limit.

**Compatibility and behavior changes**

- Event grouping only changes the handling order within one batch of ready events, which is a behavior change for third-party modules that implicitly depend on kernel order. The analysis of skipping the `SO_ERROR` check also depends on this order.
- Queued writes do not change the bytes on the wire or their order, only the timing and segmentation of writes, so tests that assert on the number of writes will see differences. All connections written through the generic send chain are affected: HTTP downstream, HTTP upstream, frame output of HTTP/2 downstream, stream TCP proxying, gRPC upstream and native log delivery.
- After getting "temporarily not writable", callers must keep the output chain until they get the real result and continue on the write event; third-party modules must be checked. A connection with unfinished queued writes must be treated as not fully written (the connection-level low-level buffered flag takes one more bit). When a connection closes, data still in its queue is discarded.
- Timeout semantics of lazy timers do not change. Code that computes the remaining time from the timer key directly reads an old value on lazily postponed events, and there are a few more spurious wake-ups while idle.

**Current leanings**

- The per-batch write limit is fixed at 256 writes or 1 MiB.
- Connection timers use lazy deletion.
- io_uring is not used: it performs reads and writes through submission queues, so eBPF probes that rely on the traditional read and write system calls cannot see the same I/O details, which would affect existing monitoring in cloud-native environments.

**Prerequisites** [Unified runtime and releasable build](#unified-runtime-and-releasable-build)

### Upstream connection setup, checks and short request writes

**Delivery stage** Preview 3

- **Current shortcomings** When NGINX opens a new upstream connection, it makes two more system calls after `socket()` to set non-blocking mode and close-on-exec, and the second one is redundant. Every time a connection is taken from the keepalive cache, NGINX checks its state with `getsockopt(SO_ERROR)`, even if the connection was used a moment ago. Short requests without a body, such as GET, also go through the generic output chain.
- **V4 improvement** `socket()` sets `SOCK_NONBLOCK` and `SOCK_CLOEXEC` directly. Keepalive connections used within the last second skip the `SO_ERROR` check. Upstream requests with a single buffer are written directly with one `writev`. Platforms without these flags and unwritten remainders still take the original path, and the retry rules for failed requests, sends that may have started, and non-idempotent requests do not change.
- **Benefits** New connections save two system calls, reused connections save one system call per request, and short requests skip the generic output chain.
- **Acceptance** Check proxying and retries on new, reused, expired and closed connections. Test multiple upstreams, streamed uploads, TLS, slow reads and partial writes, and confirm resource recovery and observable failures.

**Specific changes**

- **Non-blocking flags passed directly to `socket()` for new upstream connections**: `socket()` is called with `SOCK_NONBLOCK` and `SOCK_CLOEXEC`, saving two system calls per new connection. With keepalive, new connections are rare.
- **No `SO_ERROR` check on recently used keepalive connections**: cached connections used less than one second ago skip `getsockopt(SO_ERROR)`, while connections idle for longer and new connections are still checked, saving one system call per request.
- **One `writev` when the upstream request has a single memory buffer**: requests without a body, such as GET, have a single buffer and are written directly with one iovec, skipping the generic output chain; any unwritten remainder is still continued by the chain writer.

**Compatibility and behavior changes**

- Skipping the `SO_ERROR` check only affects connections used within the last second. The following two points go into the release notes:
  - When an RST is already pending at the moment of reuse, in locations that retry (`proxy_next_upstream` includes error), POST, LOCK and PATCH (without `non_idempotent`) and requests with unbuffered bodies return 502, while stock NGINX would retry. Whether other requests retry does not change, and the error log changes from `connect() failed` to `writev()` or `recv() failed`.
  - When a soft error is recorded on the connection, the request is still sent: it succeeds if the path works, or waits until the read timeout if not, while stock NGINX would switch connections immediately.
- The connection structure gains a time field, which affects the binary compatibility of dynamic modules compiled against the original headers.

**Current leanings**

- Accept the behavior differences from skipping the `SO_ERROR` check, with a threshold of one second, and document them in the release notes.

**Prerequisites** [Unified runtime and releasable build](#unified-runtime-and-releasable-build)

### Optimize the NGINX build with C LTO and PGO

**Delivery stage** Preview 3

- **Current shortcomings** The 3.21.0 Runtime compiles NGINX the generic way. The compiler does not know which code runs most often under real traffic, so code layout and inlining on hot paths follow generic rules.
- **V4 improvement** Provide an optional two-stage build: compile with instrumentation, train with representative traffic, then recompile the C part of NGINX with LTO and PGO using the feedback. The optional packaging and training become part of the release process: artifacts are produced from the same source, compiler, target and object paths, inputs are strictly validated, and the existing installation is kept on failure. The training set is reproducible and representative, and the regular build is kept for comparison and fallback. PGO for the Rust part is evaluated separately.
- **Benefits** Hot code is optimized for real traffic, lowering CPU cost without changing any behavior. It can be used when needed.
- **Acceptance** Verify package validation and installation rollback, explicit failure on mismatched feedback, and loads both inside and outside the training set. Report code size, build cost, CPU and tail latency, and rule out mixing build identities.

**Compatibility and behavior changes**

- Only GCC is supported, and the feedback is tied to the source, compiler version and object file paths. Only the NGINX C object files are recompiled, and the Rust dynamic module does not need rebuilding. The code segment grows by about 148 KiB.

**Current leanings**

- Keep it as an optional build entry, not part of the default packaging.

**Prerequisites** [Unified runtime and releasable build](#unified-runtime-and-releasable-build)

### Distribute new connections by actual worker load

**Delivery stage** In design discussion, see [apache/apisix#14299](https://github.com/apache/apisix/issues/14299)

- **Current shortcomings** Each NGINX worker handles the connections it accepts on one event loop thread, and a connection stays on that worker once established. Connections differ greatly in request rate and processing cost, so even with connections evenly spread, worker CPU can differ widely, for example 60–70% on some workers and under 10% on others. AI streaming responses use long-lived connections, so a few connections can concentrate work on a few workers, and HTTP/2 carries many streams on one connection, concentrating it even more.
- **V4 improvement** New connections are distributed by the actual pressure on each worker instead of by connection count alone; established connections do not move. There are two candidates. The preferred one collects CPU and other pressure signals for each worker in user space, smooths them, adjusts each worker's weight for new connections, and uses `SO_ATTACH_REUSEPORT_CBPF` so the kernel picks a worker before the connection enters that worker's accept queue. The alternative has all workers share one listen queue: a worker under high pressure accepts fewer new connections while still serving existing ones, and resumes when the pressure drops. Fair scheduling of established streaming connections is designed separately.
- **Benefits** New connections no longer land on workers that are already busy, CPU is more even across workers, and requests and timers on busy workers are no longer slowed down. Workloads with many long-lived connections (AI streaming, HTTP/2) benefit most.
- **Selection criteria** It can be enabled in an ordinary Kubernetes Pod without extra host privileges or operator configuration. The cBPF option is Linux-only (TCP since 4.6) and needs a fallback when the container runtime or security policy forbids it. Pressure signals must account for cgroup throttling and scheduling delays (low CPU does not always mean spare capacity), and must handle sampling lag and threshold oscillation. Start with HTTP/1.1 and HTTP/2 over TCP; UDP and QUIC are designed separately.
- **Acceptance** After reload, worker count changes, listener replacement, binary upgrade and worker crashes, distribution stays correct or falls back to the kernel's default distribution. When the controlling process stops or a program replacement fails, there are explicit recovery and shutdown paths. When a worker accepts fewer new connections, health check, management and metrics listeners are not affected. Under uneven long-lived connection load, the CPU gap between workers shrinks noticeably.

**Prerequisites** —

## Response phase, configuration sync and load balancing (refactoring, bug fix)

**Main goals** Refactoring: make the response phase native (suspendable, starting with response-rewrite), and switch configuration sync to one local configuration relay per instance (off by default, with direct connection as the fallback). Bug fix: fix the start-point bias of round robin for small-weight nodes and the tie handling of least connections with multiple workers.

### Native suspendable response phase and response-rewrite

**Delivery stage** Required for 4.0

- **Current state** In 3.21.0, response rewriting runs through header and body filters and the plugin runner, changing status, headers and body according to configuration. The filter phases cannot wait for the result of an external call.
- **V4 improvement** An explicit response commit point is added before the native output chain. Rules can wait for external calls, and responses without handlers pass straight through. `response-rewrite` comes first, matching response conditions with the shared `expr` and making sure the old phases never repeat the same action. It is coordinated with cache hits, self-generated errors and the output fast chain. This item needs its own design, aligned with the [response filter phases of the Lua entry](#lua-plugin-compatibility-and-dual-entries) and the [output fast path](#early-response-header-sending-and-an-output-filter-fast-path).
- **Benefits** Response rules can wait for an external service (for example, content moderation) before deciding how to rewrite, without blocking other requests while they wait. Routes without response rules are not affected.
- **Acceptance** Run real `proxy_pass` with existing configurations and check status, headers, length and body. Separately test that nothing is sent downstream while suspended, that ordinary routes keep progressing, that resumption commits only once, and the policy results for timeouts, size limits, disconnects, caching and error paths.

**Prerequisites** [Lua plugin compatibility and dual entries](#lua-plugin-compatibility-and-dual-entries) · [Shared `expr` library](#a-shared-expr-library-for-routes-and-plugins) · [Outbound Redis, HTTP/1.1 and HTTP/2 clients](#outbound-redis-http11-and-http2-clients)

### Local configuration relay (APISIX Config Relay)

**Delivery stage** Early · required for 4.0

- **Current state** In 3.21.0, each worker connects to etcd on its own through the existing configuration sync path. The Admin API and resource schemas are provided by the community edition.
- **V4 improvement** Each APISIX instance runs one local configuration relay managed by the master process. The relay reads the full configuration from etcd and keeps one steady Watch, then syncs updates and deletions to the workers of the instance through a local Range/Watch. It is off by default, with direct worker connections to etcd as the fallback. 4.0 defines how long the configuration in effect may still be used after the connection is lost, verifiable worker by worker. Offline initialization, periodic snapshots and transactional persistence are evaluated separately. This item needs its own design.
- **Benefits** Each instance uses only one Watch to etcd, so the connections and Watches that etcd serves no longer grow with the number of workers. All workers of an instance take configuration from the same local source, and their versions can be checked one by one.
- **Acceptance** Verify direct connection first, then test five areas with a real etcd and at least two workers that serve traffic: (1) full revision, renewal, concurrent additions and deletions, and compaction recovery; (2) revocation after disconnection and the freshness window; (3) local service crashes, reload and cold node starts; (4) in-memory publishing on disk failure and the optional export boundary; (5) a lagging single worker, reconciliation with real authentication, and switching back to direct connection.

**Prerequisites** [Unified runtime and releasable build](#unified-runtime-and-releasable-build) · [Configuration sources and graceful hot updates](#configuration-sources-and-graceful-hot-updates)

### Load balancing distribution fixes and shared state

**Delivery stage** Preview 3

- **Current shortcomings** With multiple workers, each worker selects nodes on its own. Weighted round robin starts from the same point in every worker, so a small-weight node used for canary releases gets traffic that does not match its weight over short periods. With least connections, when several nodes have the same number of connections, the tie handling of the workers sends traffic to the same node.
- **V4 improvement** Fix these two distribution biases. The cross-worker counters used by the fix are off by default, and counter ownership during process replacement is defined. Until they are made native, limit-req, least_conn and other 3.21.0 capabilities keep working on V4.
- **Benefits** Small-weight nodes get traffic that matches their weight even over short periods, so canary traffic ratios are more accurate, and nodes with the same number of connections share requests evenly.
- **Acceptance** Check the traffic that small-weight nodes receive in short windows, tie distribution, the occupancy of slow backends across workers, and counter release after node removal or worker retirement. For example, with 32 workers and 1,000 requests, a node with 1% weight receives about 10 requests, and 5 nodes with equal weight receive 6 requests each out of 30. Semantic changes go into the upgrade notes.

**Prerequisites** [Upstream selection in Rust](#upstream-selection-in-rust-handed-over-to-nginx-proxying)

## Features to be removed

V4 removes the following 3.x features, and the runtime no longer ships the modules and libraries they use (for example, `wasm-nginx-module` and its dependencies). The removed features go into the upgrade notes, and the configuration precheck points out where they are used.

- wasm plugin support
- The xDS configuration source
- The `script` field of routes
- The `ai` route cache plugin
- The server-info plugin
