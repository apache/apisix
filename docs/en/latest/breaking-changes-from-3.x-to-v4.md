---
title: Breaking Changes from APISIX 3.x to V4
keywords:
  - APISIX
  - APISIX V4
  - Breaking Changes
description: Notable changes between APISIX 3.x and APISIX V4, and what users need to consider when migrating.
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

:::note

**First draft, for discussion.** V4 is still under development on the [`apisix-v4-dev`](https://github.com/apache/apisix/tree/apisix-v4-dev) branch, and most items below are proposals, not shipped behavior. Each entry states its status and links to its source. Items marked **TODO** are not known yet and must not be read as decisions.

:::

This document lists the notable changes between APISIX 3.x and APISIX V4, so that users can see what they need to consider before migrating. It complements the [behavioral compatibility tracking issue #14482](https://github.com/apache/apisix/issues/14482): intentional incompatibilities must be explicitly documented and agreed upon by the community.

## 1. Scope

- **Baseline:** [APISIX 3.21.0](https://github.com/apache/apisix/releases/tag/3.21.0). The [`apisix-v4-dev` branch starts from 3.21.0](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/en/latest/internal/apisix-runtime.md#branches) and is synced with the main branch only after a new APISIX release. Behavior fixes made on the main branch after 3.21.0 come in with these syncs ([improvement plan](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#development-approach-and-quality-requirements)).
- **Parity goal:** apart from the [features to be removed](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#features-to-be-removed), V4 keeps the configuration, plugin behavior, operational capabilities and security defaults of 3.21.0. Moving from 3.x to V4 is a major-version upgrade; a fresh deployment followed by switching traffic over is recommended, and rolling back to 3.x after an upgrade is not covered ([improvement plan](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md)).
- **TODO:** state the exact 3.x version V4 is finally compared against, once the branch has been synced with later 3.x releases.
- **Relation to the compatibility report:** [#14482](https://github.com/apache/apisix/issues/14482) plans a reproducible compatibility report recording the versions, configurations, test coverage, results and differences discovered. This document lists the intentional and proposed differences between 3.x and V4; a difference found by the compatibility validation is investigated, tracked and resolved, and an intentional incompatibility is documented here once the community agrees on it.

## 2. How to read an entry

### Status labels

| Label | Meaning |
|---|---|
| **Implemented** | Merged into `apisix-v4-dev`, or available in the runtime 2.x release pinned by the branch (then marked *runtime 2.x* or *runtime `2.0.0-alpha.1`*). |
| **Proposed (open PR)** | In an open pull request against `apisix-v4-dev`; may still change. |
| **Planned** | Described as an intended change in the [V4 improvement plan](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md) (discussion draft). If all or part of the change is also listed under its *Current leanings*, a qualifier says so. |
| **Leaning** | Listed under *Current leanings* in the improvement plan; not settled. |
| **Under discussion** | Raised in a V4 discussion issue, no decision recorded. |

A qualifier in parentheses refines the base label: which part is only a leaning (*limits: leaning*), that a choice is still open (*client to be evaluated*), or which runtime version is concerned.

### Columns

| Column | Content |
|---|---|
| Change | What differs from 3.21.0. |
| 3.21.0 behavior | What users rely on today, as described by the source. |
| Impact / migration | Who is affected and what to check or change. **TODO** where the source gives no migration path. |
| Status | See labels above. |
| Source | Link to the issue, PR or document. |

The area of an entry (API, plugin, routing, logging and so on) is given by the subsection it appears in under [Changes by area](#5-changes-by-area).

## 3. Fields expected to differ

Fields that are expected to differ between 3.x and V4 should be documented explicitly; the maintainers agreed to this ([#14482](https://github.com/apache/apisix/issues/14482#issuecomment-8245850108)). This section keeps that list in the document, so that readers can see exactly what was ignored ([#14482](https://github.com/apache/apisix/issues/14482#issuecomment-8287304674)). It was also suggested to keep the same list in the compatibility report ([#14482](https://github.com/apache/apisix/issues/14482#issuecomment-8194428863)).

Two kinds of differences should be kept apart:

1. **Non-deterministic or incidental fields**, which may differ between two runs of the same version. Candidates suggested for the allowlist: `Date`, `Server`, request IDs, header order and casing, and timing fields in logs ([#14482](https://github.com/apache/apisix/issues/14482#issuecomment-8194428863)). **TODO:** agree on the final allowlist.
2. **Intentional V4 differences**, which must be listed in this document and agreed by the community. Known candidates from the sources listed in [Changes by area](#5-changes-by-area):
   - order of JSON keys, number formatting and DEL escaping in log records ([log-util](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#native-log-util-common-field-collection));
   - log level of key-auth rejections, and batch processor failure messages ([key-auth](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#native-key-auth), [batching](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#generic-queue-batching-acknowledgment-and-lua-adapter));
   - timing of response header sending and segmentation of writes ([early response header sending](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#early-response-header-sending-and-an-output-filter-fast-path));
   - sequence of upstream selection for weighted round robin and least_conn ties ([upstream selection](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#upstream-selection-in-rust-handed-over-to-nginx-proxying)).

Any difference that is in neither list should be investigated, tracked and resolved ([#14482](https://github.com/apache/apisix/issues/14482)).

## 4. Changes seen only upstream

Some differences are visible only in the requests actually received by the upstream, for example headers added, changed or dropped on the way upstream, or retries where the upstream receives more requests than the client sees responses ([#14482](https://github.com/apache/apisix/issues/14482#issuecomment-8287304674)). The requests actually received by the upstream should therefore also be compared, not only downstream responses ([#14482](https://github.com/apache/apisix/issues/14482#issuecomment-8245850108)). A capturing upstream that records the exact request it receives catches more drift than comparing downstream responses alone ([#14482](https://github.com/apache/apisix/issues/14482#issuecomment-8194428863)).

Upstream-visible differences already identified:

| Difference | Source |
|---|---|
| Query parameter order when key-auth hides a query credential. | [Native key-auth](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#native-key-auth) |
| Which upstream node receives each request (weighted round robin sequence, least_conn ties, distribution fixes). | [Upstream selection](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#upstream-selection-in-rust-handed-over-to-nginx-proxying), [Load balancing distribution fixes](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#load-balancing-distribution-fixes-and-shared-state) |
| Retry behavior on reused upstream connections used within the last second, with a pending RST or a soft error. | [Upstream connection setup](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#upstream-connection-setup-checks-and-short-request-writes) |
| For log receivers: HTTP Logger connection reuse, `Connection: keep-alive` and User-Agent. | [HTTP Logger](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#evaluate-a-rust-http11-client-for-http-logger) |

The plan's acceptance criteria for key-auth explicitly include the identity headers the upstream receives ([Native key-auth](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#native-key-auth)).

- **TODO:** define the capture format and the comparison rules for upstream requests.

## 5. Changes by area

### APIs

The improvement plan states that the Admin API, sensitive field handling, deployment modes and configuration rollback follow 3.21.0 behavior ([Configuration sources and graceful hot updates](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#configuration-sources-and-graceful-hot-updates)). According to the maintainers, V4 will continue to work with the existing Ingress Controller, and users won't need to replace their controller or rewrite their configuration to upgrade ([#14292](https://github.com/apache/apisix/issues/14292#issuecomment-7611651908)); the validation changes and proposed removals below should still be reviewed.

The known API-visible changes are stricter validation of some inputs:

| Change | 3.21.0 behavior | Impact / migration | Status | Source |
|---|---|---|---|---|
| Regexes with lookaround assertions or back references, and invalid regexes, in route `vars` and plugin `_meta.filter` are rejected. The Admin API returns 400; a route synced from etcd without the Admin API is not loaded. The merged expression library also refuses other constructs that need backtracking (atomic groups, possessive quantifiers, recursion, conditionals), `\R`, `\X`, `\K` and Unicode properties. | lua-resty-expr accepts these regexes through PCRE, and accepts an invalid regex in a rule whose condition then never matches. | Rewrite such regexes. Plugin conditions that call `resty.expr.v1` directly, such as those of traffic-split and workflow, still use lua-resty-expr for now. `apisix.enable_rust_module: false` keeps the 3.x behavior on the branch. | Implemented | [#14377](https://github.com/apache/apisix/pull/14377), [runtime guide](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/en/latest/internal/apisix-runtime.md#releases-and-security-fixes), [apisix-expr compatibility notes](https://github.com/apache/apisix/blob/apisix-v4-dev/rust/expr/src/lib.rs) |
| IP prefix lengths must be standard (decimal integer without leading zeros, 0–32 for IPv4, 0–128 for IPv6). Non-standard values are rejected, for example `2001:db8::/129` or `2001:db8::/064` in `remote_addrs`, or `10.0.0.0/33` in an `ipmatch` rule. | The IPv6 network schema accepted any one to three digits; the IPv4 network schema already accepted only 0–32. `core.ip.validate_cidr_or_ip()` read the prefix length with `tonumber()`, so it accepted values such as `1.2.3.4/24.5`. | Fix non-standard prefix lengths in configuration. | Proposed (open PR) | [#14391](https://github.com/apache/apisix/pull/14391) |
| Text containing a NUL byte is not treated as an IP address. | lua-resty-ipmatcher reads an address up to its first NUL byte. | **TODO:** confirm whether any configuration path can carry such input. | Proposed (open PR) | [#14391](https://github.com/apache/apisix/pull/14391) |
| A user schema whose pattern is not supported (lookaround, back reference) or is rejected by PCRE is invalid. The Admin API rejects it with 400 (for example the `body_schema` of request-validation); a route synced with it is not loaded; openapi-to-mcp fails calls of a tool whose input schema has one; oas-validator fails requests checked by such a schema. | jsonschema accepted patterns rejected by PCRE and never matched them. | Rewrite such patterns. The patterns of datadog and loggly were rewritten without lookaround and match the same strings. | Proposed (open PR) | [#14400](https://github.com/apache/apisix/pull/14400) |
| A schema containing a table with an `__index` metamethod is invalid. Schemas nest at most 200 levels deep, and validation goes at most 250 levels deep. | **TODO:** describe the 3.21.0 behavior. | **TODO** | Proposed (open PR) | [#14400](https://github.com/apache/apisix/pull/14400) |
| With the Rust module enabled, the numeric keywords of a JSON Schema follow JSON Schema: a schema is invalid if `minimum`, `maximum`, `exclusiveMinimum`, `exclusiveMaximum` or `multipleOf` is not a number, if `multipleOf` is not above 0, or if `minLength`, `maxLength`, `minItems`, `maxItems`, `minProperties` or `maxProperties` is not a non-negative integer. Values are compared exactly with bounds and with the numbers of `enum`. `$ref` is resolved against the base URI set by `$id`, and its JSON pointer takes an array index or an object member name. | jsonschema accepted numbers given as strings and fractional counts, and compared bounds and `enum` numbers with 14 significant digits; it resolved `$ref` with location-independent identifiers, and read a reference token that looks like a number as an index whatever the table. | Review schemas that use numeric strings, fractional counts, a `multipleOf` of zero or below, or such references. | Proposed (open PR) | [#14400](https://github.com/apache/apisix/pull/14400) (later commits, described in its [runtime notes](https://github.com/apache/apisix/blob/c2626f76a0bdd837d6e512cf2298a61393be324d/docs/en/latest/internal/apisix-runtime.md#releases-and-security-fixes)) |
| Request data is validated without the secret-reference skip: a request value that looks like a `$secret://` or `$env://` reference is checked by the schema like any other value. Configuration fields keep the skip. | Configuration and runtime data went through the same validators, which skipped the checks of secret references. | Check request-validation, ai-rag, batch-requests, openapi-to-mcp and openid-connect inputs that could contain such strings. The same fix was merged into `master` in [#14326](https://github.com/apache/apisix/pull/14326), so later 3.x releases may already include it. | Proposed (open PR) | [#14400](https://github.com/apache/apisix/pull/14400), [#14326](https://github.com/apache/apisix/pull/14326) |
| If any object in the configuration is invalid, the whole configuration generation is rejected and the configuration in effect keeps serving; the reason goes to the error log. | 3.21.0 skips the invalid object and applies the rest. | **TODO:** migration guidance. | Leaning | [Configuration compilation and Service merging](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#configuration-compilation-and-service-merging) |

Notes:

- The changes proposed in [#14391](https://github.com/apache/apisix/pull/14391) and [#14400](https://github.com/apache/apisix/pull/14400) apply when the Rust module is loaded, which is the default. Both PRs state that `apisix.enable_rust_module: false` keeps the 3.x libraries (lua-resty-ipmatcher and jsonschema). The CLI keeps validating `config.yaml` with jsonschema, and `ipmatch` in plugin conditions that call `resty.expr.v1` directly still uses lua-resty-ipmatcher.
- The security discussion proposes configuration admission limits (object size, objects per resource type, nesting depth, expression and regex complexity), with the Admin API rejecting writes over a cap. These caps are a proposed direction in [#14353](https://github.com/apache/apisix/issues/14353); no decision is recorded.
- [#14391](https://github.com/apache/apisix/pull/14391) updates the Route and StreamRoute schemas of the Admin API OpenAPI document to the stricter IPv6 prefix rule; clients that validate locally against that document would need to update.
- **TODO:** confirm whether any Admin API endpoint, request or response format changes in V4. No endpoint or response-format change was found in the sources reviewed; the maintainer wrote that "the Admin API and observable plugin behavior will stay compatible" ([#14292](https://github.com/apache/apisix/issues/14292#issuecomment-7611651908)).

### Plugins

#### Removed plugins and plugin support

The improvement plan (a discussion draft) lists these removals, and community consensus on whether each feature can be removed is being sought in [#14349](https://github.com/apache/apisix/issues/14349).

| Change | Impact / migration | Status | Source |
|---|---|---|---|
| Wasm plugins are unavailable in the current V4 runtime, which no longer builds `wasm-nginx-module`. | **TODO:** migration path for wasm plugins. The final removal is still under discussion. | Implemented in runtime `2.0.0-alpha.1`; removal under discussion | [#14349](https://github.com/apache/apisix/issues/14349), [runtime guide](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/en/latest/internal/apisix-runtime.md#releases-and-security-fixes), [api7/apisix-build-tools#515](https://github.com/api7/apisix-build-tools/pull/515) |
| The `ai` route cache plugin is proposed for removal in 4.0. | The legacy `ai` plugin caches route matches, while `ai-cache` caches model responses, so one is not a drop-in replacement for the other. Removal and migration path are discussed in #14349. | Under discussion | [Improvement plan: features to be removed](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#features-to-be-removed), [#14292](https://github.com/apache/apisix/issues/14292#issuecomment-7578451112) |
| The `server-info` plugin is proposed for removal in 4.0. | **TODO:** migration path. | Under discussion | [#14349](https://github.com/apache/apisix/issues/14349) |

The removed features go into the upgrade notes, and a configuration precheck is expected to point out where they are used ([improvement plan](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#features-to-be-removed), [#14349](https://github.com/apache/apisix/issues/14349)).

#### Lua plugin compatibility

Compatibility with existing Lua plugins and users' custom Lua plugins is a stated goal of V4 ([#14292](https://github.com/apache/apisix/issues/14292)). APISIX 4.0 will continue to support existing Lua plugins; the AI plugins are not in the first batch of native plugins, but they will still work ([#14292](https://github.com/apache/apisix/issues/14292#issuecomment-7578451112)).

| Change | 3.21.0 behavior | Impact / migration | Status | Source |
|---|---|---|---|---|
| Startup is refused when a plugin fails to load or plugin priorities collide. | 3.21.0 skips that plugin and starts. | Check plugin loading and priorities before upgrading. | Leaning | [Lua plugin compatibility and dual entries](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#lua-plugin-compatibility-and-dual-entries), open question in [#14351](https://github.com/apache/apisix/issues/14351) |
| The `apisix.core` SDK is implemented in Rust. At initialization, only the pure utility modules of the original core that do not touch the request pipeline are allowed; other original core modules are refused. The current leaning is to keep the original Lua code of `core.string`, `core.table` and `core.lrucache`. | Plugins load the Lua core. | Custom plugins that load internal core modules directly may be affected. **TODO:** list affected modules and guidance. | Planned (modules kept in Lua: leaning) | [Lua plugin compatibility and dual entries](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#lua-plugin-compatibility-and-dual-entries) |
| The managed location no longer uses `*_by_lua` entry points; the module dispatches requests to the Rust or Lua entry in its own phase handlers. `*_by_lua` directives in user configuration snippets keep working, outside the APISIX request pipeline. | `access_by_lua` runs all APISIX logic in the location. | Relevant to custom nginx.conf snippets and third-party modules that hook the same phases. | Planned (dispatch in the module's phase handlers: also a leaning) | [Lua plugin compatibility and dual entries](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#lua-plugin-compatibility-and-dual-entries) |

**TODO:** the level of `apisix.core` SDK and dependency parity required for custom Lua plugins in 4.0 is an open question in [#14351](https://github.com/apache/apisix/issues/14351).

#### key-auth (native implementation)

| Change | 3.21.0 behavior | Impact / migration | Status | Source |
|---|---|---|---|---|
| Rejections for ordinary invalid keys are logged at INFO instead of WARN; lookup errors are still logged at WARN. | Logged at WARN. | Deployments that alert or audit on WARN logs will no longer see these rejections; the 401 counts in the access log can be used instead. | Planned | [Native key-auth](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#native-key-auth) |
| When hiding a query credential, the original parameter order is kept. | 3.21.0 re-encodes the query string through a Lua table, so the order may change. | Visible in the request received by the upstream. | Planned | [Native key-auth](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#native-key-auth) |

#### limit-count (native local policy)

| Change | 3.21.0 behavior | Impact / migration | Status | Source |
|---|---|---|---|---|
| Counters live in V4's own shared memory zone, not shared with the 3.21.0 limit-count shared dict, so counting starts from zero after upgrading from 3.x. | — | Expect local quotas to restart at upgrade; Redis-backed policies are handled separately. On a binary upgrade (USR2), counting also starts from zero, as in 3.21.0. | Planned | [Native local limit-count with shared quota](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#native-local-limit-count-with-shared-quota) |
| Rate-limit response header names can only be extension headers: not names NGINX handles specially (such as Server, Content-Type or Content-Length), and no non-token characters. | 3.21.0 has no such restriction. | Check custom rate-limit header names. | Planned | [Native local limit-count with shared quota](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#native-local-limit-count-with-shared-quota) |
| When the quota zone is full, an error is reported and active counters are not evicted. | 3.21.0 evicts counters by least recent use, so an evicted key gets a fresh quota. | **TODO:** migration guidance. | Leaning | [Native local limit-count with shared quota](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#native-local-limit-count-with-shared-quota) |

#### prometheus

The goal is to keep the metrics and the export format unchanged ([Prometheus](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#prometheus-performance-refactoring)).

| Change | 3.21.0 behavior | Impact / migration | Status | Source |
|---|---|---|---|---|
| The storage layout of `prometheus-metrics` differs from nginx-lua-prometheus. | — | External tools that read this shared dict directly no longer work. | Planned | [Compact histograms, label reuse and batched merging](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#compact-histograms-label-reuse-and-batched-merging) |
| A limit on the number of series is introduced. The current leaning is 16,384 label sets and 32,768 series per worker, and 32,768 series in the shared directory; beyond that, new series are no longer recorded and are counted in `nginx_metric_errors_total`. | Limited only by dict capacity, with no limit on the number of series. | High-cardinality deployments should check their series count. | Planned (limits: leaning) | [Compact histograms, label reuse and batched merging](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#compact-histograms-label-reuse-and-batched-merging) |
| The cache key used in `prometheus-cache` changes. | Cache key `cached_metrics_text`. | External tools that read `prometheus-cache` directly must adapt to the new key. **TODO:** new key name. | Planned | [Background export, caching and the scrape lifecycle](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#background-export-caching-and-the-scrape-lifecycle) |
| Rendering is triggered by a timer of at most one second, so a `refresh_interval` that is not a whole number of seconds is aligned to whole seconds. | — | Check non-integer `refresh_interval` values. | Planned | [Background export, caching and the scrape lifecycle](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#background-export-caching-and-the-scrape-lifecycle) |
| Per-process metrics are reported every second. | Reported once per `refresh_interval`. | Values are fresher with the same meaning. | Planned | [Rust collection entry and the metrics contract](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#rust-collection-entry-and-the-metrics-contract) |
| Until they are supported, prometheus plugin attributes must produce an error rather than be silently ignored. | — | Check custom buckets, `extra_labels`, expiry cleanup and disabling the standalone export server. | Planned | [Rust collection entry and the metrics contract](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#rust-collection-entry-and-the-metrics-contract) |

#### Loggers

| Change | 3.21.0 behavior | Impact / migration | Status | Source |
|---|---|---|---|---|
| The order of JSON keys in log records is fixed. | Decided by cjson and unstable. | Receivers should not depend on key order. | Planned | [Native log-util common field collection](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#native-log-util-common-field-collection) |
| Number text differs from cjson: non-integers are written in scientific notation with 14 significant digits, keeping trailing zeros; DEL (0x7f) is not escaped. | cjson writes the shortest decimal form (for example 119.099). | Parsed numbers and strings are the same as in 3.21.0; receivers or pipelines that compare raw text will see differences. | Planned (number format: also a leaning) | [Native log-util common field collection](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#native-log-util-common-field-collection) |
| Response body decoding only looks at the response's Content-Encoding, and the decompressed body is truncated by `max_resp_body_bytes`. | 3.21.0 limits only the bytes before decompression. | Logged response bodies may differ in length. | Planned | [Native log-util common field collection](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#native-log-util-common-field-collection) |
| With the new `max_concurrent_requests`, batches queue instead of being sent concurrently when a receiver slows down. | A separate Lua timer per batch, with no in-flight limit. | **TODO:** default value and migration guidance. | Planned | [Generic queue, batching, acknowledgment and Lua adapter](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#generic-queue-batching-acknowledgment-and-lua-adapter) |
| The native batch stream checks every second, so flushes are closer to the configured `inactive_timeout`. | Checks on the `inactive_timeout` period, so the actual flush can be up to two periods late. | Timing of partial-batch flushes changes. | Planned | [Generic queue, batching, acknowledgment and Lua adapter](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#generic-queue-batching-acknowledgment-and-lua-adapter) |
| Failure and drop log messages differ from 3.21.0. | 3.21.0 logs messages such as `Batch Processor[...] failed to process entries`. | Alerts that match the 3.21.0 log text must be adjusted. | Planned | [Generic queue, batching, acknowledgment and Lua adapter](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#generic-queue-batching-acknowledgment-and-lua-adapter) |
| Native HTTP, TCP and UDP delivery succeeds or fails per whole batch, with no position for partial failure. | The 3.21.0 send functions of http-logger, tcp-logger and udp-logger also return a single result for the whole batch. | **TODO:** confirm whether this is a behavior change or only a documented contract. | Planned | [Generic queue, batching, acknowledgment and Lua adapter](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#generic-queue-batching-acknowledgment-and-lua-adapter) |
| HTTP Logger: with keepalive by default, receivers see connection reuse and `Connection: keep-alive`. The current leaning is to keep keepalive and at most 8 in-flight batches. | Opens a new connection per batch and does not read the full response. | Log receivers must accept keep-alive connections. | Planned (client to be evaluated; keepalive and in-flight limit: leaning) | [Evaluate a Rust HTTP/1.1 client for HTTP Logger](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#evaluate-a-rust-http11-client-for-http-logger) |
| HTTP Logger: natively delivered requests do not carry the default User-Agent of lua-resty-http. | Default lua-resty-http User-Agent sent. | Receivers that filter on User-Agent must be checked. | Planned (client to be evaluated) | [Evaluate a Rust HTTP/1.1 client for HTTP Logger](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#evaluate-a-rust-http11-client-for-http-logger) |
| Native HTTP Logger requires `ngx_http_ffi_client` to be built in when the NGINX connector is used. | — | Builds without it have no native HTTP Logger. | Planned (client to be evaluated) | [Evaluate a Rust HTTP/1.1 client for HTTP Logger](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#evaluate-a-rust-http11-client-for-http-logger) |
| TCP/TLS and UDP Logger: after switching to the NGINX resolver, names that exist only in `/etc/hosts` need that path added back. | Domain names resolved through the cosocket as modified by APISIX (reading `/etc/hosts` and `dns_resolver`). | Check logger hosts defined only in `/etc/hosts`. | Planned | [Native delivery for TCP/TLS and UDP Logger](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#native-delivery-for-tcptls-and-udp-logger) |
| TCP/TLS and UDP Logger: error log messages differ from 3.21.0. | — | Alerts that match log text must be adjusted. | Planned | [Native delivery for TCP/TLS and UDP Logger](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#native-delivery-for-tcptls-and-udp-logger) |

#### Response phase

V4 plans a native, suspendable response phase so that response rules can wait for external calls; `response-rewrite` comes first. In 3.21.0, the Lua `header_filter` and `body_filter` phases cannot yield ([Native suspendable response phase and response-rewrite](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#native-suspendable-response-phase-and-response-rewrite), [#14292](https://github.com/apache/apisix/issues/14292#issuecomment-7578451112)).

- **TODO:** record any behavior change for existing `response-rewrite` configurations or Lua response filters once the design is settled.

### Other areas

#### Removed features (configuration)

| Change | Impact / migration | Status | Source |
|---|---|---|---|
| The xDS configuration source is proposed for removal in 4.0. | **TODO:** migration path. | Under discussion | [#14349](https://github.com/apache/apisix/issues/14349) |
| The `script` field of routes is proposed for removal in 4.0. | **TODO:** migration path. | Under discussion | [#14349](https://github.com/apache/apisix/issues/14349) |

#### Routing

| Change | 3.21.0 behavior | Impact / migration | Status | Source |
|---|---|---|---|---|
| Routes with the same path and the same priority match in configuration order. | Their order depends on how radixtree sorts them. | Deployments with duplicate path and priority should check which route matches. The acceptability of this difference is an open question in #14350. | Planned | [HTTP route matching in Rust](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#http-route-matching-in-rust), [#14350](https://github.com/apache/apisix/issues/14350) |
| A host pattern with a port (`host:port`) is compared with the whole Host header only in `radixtree_uri` mode. | In 3.21.0, both URI-first modes (`radixtree_uri` and `radixtree_uri_with_parameter`) compare a host pattern containing a colon with the full Host header (`http_host`). | Test routes using `host:port` in `radixtree_uri_with_parameter` mode. | Planned | [HTTP route matching in Rust](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#http-route-matching-in-rust), [radixtree v2.9.2](https://github.com/api7/lua-resty-radixtree/blob/v2.9.2/lib/resty/radixtree.lua#L743-L758) |
| A route with an entry in `remote_addrs` that is not an address (for example `:/8`) is not loaded, and an error is logged; the other routes keep working. | radixtree raises an error while building the router, and every request gets a 500. | Fix invalid `remote_addrs` entries. | Proposed (open PR) | [#14391](https://github.com/apache/apisix/pull/14391) |
| In `radixtree_uri` and `radixtree_uri_with_parameter` modes, `remote_addrs` are checked after the hosts. Matched routes are the same; a candidate route whose host matches but whose addresses do not leaves the host in `matched._host`, reported by the prometheus `matched_host` label. | In 3.x, the host was left in `matched._host` when `vars` did not match, not when the addresses did not match. The default `radixtree_host_uri` mode has no such difference. | Check dashboards or alerts using `matched_host`. | Proposed (open PR) | [#14391](https://github.com/apache/apisix/pull/14391) |

#### Upstream selection and load balancing

| Change | 3.21.0 behavior | Impact / migration | Status | Source |
|---|---|---|---|---|
| Smooth weighted round robin only guarantees the weight ratios, so the selection sequence differs from 3.21.0. | — | Visible in the sequence of upstreams receiving requests. | Planned | [Upstream selection in Rust, handed over to NGINX proxying](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#upstream-selection-in-rust-handed-over-to-nginx-proxying) |
| On a least_conn tie, the first node is chosen. | 3.21.0 takes the top of its heap. | Visible in which node is selected on ties. | Planned | [Upstream selection in Rust, handed over to NGINX proxying](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#upstream-selection-in-rust-handed-over-to-nginx-proxying) |
| Distribution fixes for weighted round robin (start point across workers) and least_conn ties with multiple workers. The cross-worker counters used by the fix are off by default. | Small-weight nodes can get traffic that does not match their weight over short periods; least_conn ties can send traffic to the same node. | Semantic changes go into the upgrade notes. | Planned | [Load balancing distribution fixes and shared state](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#load-balancing-distribution-fixes-and-shared-state) |

#### HTTP request path and proxy behavior

The improvement plan states that these improvements do not change external behavior: the bytes sent upstream and the responses returned to clients are byte-for-byte the same as before, and the exceptions are listed under *Compatibility and behavior changes* ([HTTP request path](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#http-request-path-performance-bug-fix)).

| Change | 3.21.0 behavior | Impact / migration | Status | Source |
|---|---|---|---|---|
| Without `proxy_buffer_size` configured, upstream response headers larger than one page and up to 32 KiB are accepted (intentional change). Requests with caching do not grow the buffer; the proposed limit is `proxy_max_header_size`, 32 KiB by default. | Returns 502 for upstream response headers larger than one page. | Requests that failed with 502 may now succeed. | Planned (limit and caching exception: leaning) | [Grow the upstream response header buffer on demand](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#grow-the-upstream-response-header-buffer-on-demand) |
| For HTTP/1.x downstreams, response headers are sent immediately when they are under 1,460 bytes and the body arrives late (intentional timing change). Only proxying takes part in this decision; fastcgi, uwsgi, scgi and grpc keep the original threshold. Unbuffered mode and chunked upstream responses send the headers on their own first, one more write than in 3.21.0. | Waits for the body. | Timing and segmentation of downstream writes change; the bytes do not, according to the plan. | Planned (HTTP/1.x scope, unbuffered and chunked handling: also a leaning) | [Early response header sending and an output filter fast path](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#early-response-header-sending-and-an-output-filter-fast-path) |
| For rejected requests, forwarding headers are not rewritten: the access log and log plugins see the client's original X-Forwarded-* values. | Already rewritten in the rewrite phase. | Log consumers that read X-Forwarded-* on rejected requests see different values. | Planned (also a leaning) | [Request view, variables and header writes](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#request-view-variables-and-header-writes) |
| On an upstream connection used within the last second, when an RST is already pending at reuse, in locations that retry (`proxy_next_upstream` includes `error`), POST, LOCK and PATCH (without `non_idempotent`) and requests with unbuffered bodies return 502; the error log changes from `connect() failed` to `writev()` or `recv() failed`. | Stock NGINX would retry. | Affects retries on reused upstream connections. | Planned (also a leaning) | [Upstream connection setup, checks and short request writes](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#upstream-connection-setup-checks-and-short-request-writes) |
| On an upstream connection used within the last second, when a soft error is recorded on it, the request is still sent: it succeeds if the path works, or waits until the read timeout if not. | Stock NGINX would switch connections immediately. | Latency or errors on reused connections may differ. | Planned (also a leaning) | [Upstream connection setup, checks and short request writes](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#upstream-connection-setup-checks-and-short-request-writes) |

Several other items in this category change contracts for **third-party C modules** rather than for APISIX users, for example request and upstream response header hash lookups, queued writes and event ordering. See the *Compatibility and behavior changes* subsections of [HTTP request path](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#http-request-path-performance-bug-fix). **TODO:** decide whether they belong in this document or in a separate note for module authors.

#### Runtime, build and dependencies

| Change | 3.21.0 behavior | Impact / migration | Status | Source |
|---|---|---|---|---|
| Third-party dynamic modules must be rebuilt against apisix-runtime-dev. NGINX changes add fields to NGINX structures, and NGINX rejects a module whose ABI fingerprint is missing or differs from that of the runtime. | — | Rebuild custom dynamic modules. | Implemented (runtime 2.x) | [runtime guide](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/en/latest/internal/apisix-runtime.md#releases-and-security-fixes), [Unified runtime and releasable build](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#unified-runtime-and-releasable-build), [#14348](https://github.com/apache/apisix/issues/14348) |
| Modules removed from the runtime can no longer be used in custom configuration snippets: nginx addition, auth_request, secure_link, random_index, gzip_static, sub, dav, flv, mp4, gunzip, ssi, userid, autoindex, empty_gif, browser, memcached, scgi, uwsgi, fastcgi; OpenResty xss, coolkit, set-misc, form-input, encrypted-session, srcache, lua_upstream, array-var, memc, redis2, redis; ngx_devel_kit; wasm-nginx-module. | Available in the 1.x runtime; the build-tools PR describes the first group (addition to gunzip) as optional nginx modules that the 1.x recipe enables. | Check configuration snippets. The improvement plan says V4 keeps the modules of Runtime 1.4.3 except those used by removed features; the final list is an open question in #14353. | Implemented in runtime `2.0.0-alpha.1`; final list under discussion | [api7/apisix-build-tools#515](https://github.com/api7/apisix-build-tools/pull/515), [runtime guide](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/en/latest/internal/apisix-runtime.md#releases-and-security-fixes), [#14353](https://github.com/apache/apisix/issues/14353) |
| APISIX loads `ngx_http_apisix_rs_module` by default. An installation from source has to build it with `make rust-module`, or set `apisix.enable_rust_module` to `false`. | No Rust module. | Source builds need the Rust toolchain, a C compiler, libclang and apisix-runtime-dev, or must disable the module. If the module is enabled and its file is missing, the CLI stops with an error. | Implemented | [#14377](https://github.com/apache/apisix/pull/14377), [runtime guide](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/en/latest/internal/apisix-runtime.md#releases-and-security-fixes) |
| After the module file is replaced, a reload keeps running the old module. Upgrading the module needs a restart or a binary upgrade (USR2). | — | Adjust upgrade procedures for the module. | Implemented (runtime 2.x) | [runtime guide](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/en/latest/internal/apisix-runtime.md#releases-and-security-fixes), [api7/apisix-build-tools#515](https://github.com/api7/apisix-build-tools/pull/515) |
| The Tokio host relies on epoll edge triggering; other event modules are not supported. | — | **TODO:** confirm impact on non-Linux platforms. | Planned | [Plug a shared Tokio into NGINX workers](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#plug-a-shared-tokio-into-nginx-workers) |
| Sockets of the Tokio host share the `worker_connections` limit with cosockets and upstream connections. | — | Review `worker_connections` for workloads with many outbound plugin connections. | Planned | [Plug a shared Tokio into NGINX workers](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#plug-a-shared-tokio-into-nginx-workers) |

#### Configuration sync and storage

- The local configuration relay (APISIX Config Relay) is off by default, with direct worker connections to etcd as the fallback ([improvement plan](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#local-configuration-relay-apisix-config-relay), [#14352](https://github.com/apache/apisix/issues/14352)).
- A relational database is proposed as the default configuration store for **new** V4 deployments that share configuration; existing users could keep native etcd, and standalone mode would remain unchanged ([#14406](https://github.com/apache/apisix/issues/14406)). Under discussion.
- **TODO:** record any configuration sync behavior change once these designs are settled.

#### Deployment and upgrade

- A fresh deployment followed by switching traffic over is recommended; rolling back to 3.x after an upgrade is not covered ([improvement plan](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md)).
- All three 3.21.0 deployment modes (traditional, decoupled and standalone) must run on V4 ([Configuration compilation and Service merging](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#configuration-compilation-and-service-merging)).
- An unchanged 3.21.0 `config.yaml` is expected to generate the V4 nginx.conf and start; anything that must change goes into the upgrade notes ([Configuration sources and graceful hot updates](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md#configuration-sources-and-graceful-hot-updates)).
- **TODO:** decide whether 2.x runtime packages get their own package repository channel ([runtime guide](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/en/latest/internal/apisix-runtime.md#planned-work)).

#### Security defaults

V4 keeps the security defaults of 3.21.0 ([#14353](https://github.com/apache/apisix/issues/14353)). Whether to tighten some defaults in 4.0 (certificate verification on existing outbound paths, default body budgets, the sample `data_encryption` keyring, accepting configuration-embedded code) is an open question.

- Proposed: `data_encryption` moves from AES-CBC to AES-256-GCM with a versioned ciphertext; 3.x ciphertexts stay readable during migration ([#14353](https://github.com/apache/apisix/issues/14353)).
- Proposed: consumer and credential identity headers set by authentication are reserved, and client-supplied copies are cleared at entry ([#14353](https://github.com/apache/apisix/issues/14353)).
- **TODO:** record the decisions once made.

## 6. Open questions

- Which of the five proposed removals are agreed, and what migration path do affected users get? ([#14349](https://github.com/apache/apisix/issues/14349))
- Is refusing startup on plugin load failure or priority collision acceptable? ([#14351](https://github.com/apache/apisix/issues/14351))
- Is the change in match order for routes with the same path and priority acceptable? ([#14350](https://github.com/apache/apisix/issues/14350))
- What is the final list of runtime modules removed in V4? ([#14353](https://github.com/apache/apisix/issues/14353))
- Will any security default change in 4.0? ([#14353](https://github.com/apache/apisix/issues/14353))
- Are the open PRs [#14391](https://github.com/apache/apisix/pull/14391) and [#14400](https://github.com/apache/apisix/pull/14400) accepted as described?
- Where should this document live, and should it follow the layout of the [upgrade guide from 2.15.x to 3.0.0](https://github.com/apache/apisix/blob/master/docs/en/latest/upgrade-guide-from-2.15.x-to-3.0.0.md)? **TODO**

## Sources

- [#14482 — Validate behavioral compatibility between APISIX 3.x and V4](https://github.com/apache/apisix/issues/14482)
- [#14292 — APISIX V4 Architecture: Bringing the Rust Ecosystem to the NGINX Event Loop](https://github.com/apache/apisix/issues/14292)
- [V4 improvement plan (discussion draft), `docs/v4-improvement-plan.md` on `apisix-v4-dev`](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/v4-improvement-plan.md), merged in [#14360](https://github.com/apache/apisix/pull/14360); earlier proposal [#14300](https://github.com/apache/apisix/pull/14300), still open but superseded by #14360
- [Runtime guide, `docs/en/latest/internal/apisix-runtime.md` on `apisix-v4-dev`](https://github.com/apache/apisix/blob/apisix-v4-dev/docs/en/latest/internal/apisix-runtime.md)
- V4 discussion issues: [#14348](https://github.com/apache/apisix/issues/14348), [#14349](https://github.com/apache/apisix/issues/14349), [#14350](https://github.com/apache/apisix/issues/14350), [#14351](https://github.com/apache/apisix/issues/14351), [#14352](https://github.com/apache/apisix/issues/14352), [#14353](https://github.com/apache/apisix/issues/14353), [#14406](https://github.com/apache/apisix/issues/14406), [#14299](https://github.com/apache/apisix/issues/14299)
- Pull requests: [#14377](https://github.com/apache/apisix/pull/14377) (merged), [#14391](https://github.com/apache/apisix/pull/14391) (open), [#14400](https://github.com/apache/apisix/pull/14400) (open), [api7/apisix-build-tools#515](https://github.com/api7/apisix-build-tools/pull/515) (merged)
