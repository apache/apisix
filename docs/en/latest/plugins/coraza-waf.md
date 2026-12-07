---
title: coraza-waf
keywords:
  - Apache APISIX
  - API Gateway
  - Plugin
  - WAF
  - Coraza
  - OWASP CRS
description: The coraza-waf Plugin inspects requests with the Coraza WAF engine and the OWASP Core Rule Set inside APISIX, in detection-only mode, and records the results in variables for the access log.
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

## Description

The `coraza-waf` Plugin inspects requests with [Coraza](https://github.com/corazawaf/coraza) and the embedded [OWASP Core Rule Set](https://coreruleset.org/) (CRS). The engine runs inside each APISIX worker, through the [lua-resty-coraza-waf](https://github.com/api7/lua-resty-coraza-waf) library, so no request is sent to a separate inspection service.

The Plugin works in detection-only mode: a match never changes the response. The result of each inspection is stored in the `$coraza_waf_*` variables, which you can write to the access log or read in other Plugins.

The Plugin runs in the `rewrite` phase with priority `12005`, after `real-ip` and `request-id` and before authentication Plugins, so that requests rejected by authentication are inspected too. It inspects the request line, the request headers and the request body; responses are not inspected.

:::note

The Plugin needs the `lua-resty-coraza-waf` rock, a dependency of APISIX on Linux. The rock ships a prebuilt library for Linux x86_64 and aarch64 (glibc 2.28 or later). When the library cannot be loaded, the Plugin and its schema still load, and requests get `$coraza_waf_error` set to `module_unavailable`.

:::

## Attributes

| Name | Type | Required | Default | Valid values | Description |
|---|---|---|---|---|---|
| mode | string | False | `DetectionOnly` | `DetectionOnly` | The rule engine mode. Only detection is supported. |
| crs | object | False | | | OWASP CRS settings. |
| crs.enable | boolean | False | true | | If true, load the embedded CRS. If false, only `custom_rules` run. |
| crs.paranoia_level | integer | False | 1 | [1, 4] | The CRS blocking paranoia level. A higher level loads more rules and finds more attacks, with more false positives. |
| crs.detection_paranoia_level | integer | False | | [1, 4] | The CRS detection paranoia level: rules above `paranoia_level` and up to this level match and are logged without adding to the anomaly score. Must not be lower than `paranoia_level`. |
| crs.inbound_anomaly_score_threshold | integer | False | 5 | [1, 10000] | The inbound anomaly score at which the CRS considers a request an attack. `$coraza_waf_anomaly_score` is set only when the score reaches it. |
| crs.disabled_rule_ids | array[string] | False | | | Rule IDs (`"942100"`) or ID ranges (`"942100-942999"`) to remove. At most 500 entries. |
| crs.disabled_rule_tags | array[string] | False | | | Rule tags to remove, such as `"attack-sqli"`. At most 100 entries. |
| crs.target_exclusions | array[object] | False | | | Variables to exclude from given rules, for known false positives. At most 500 entries. |
| crs.target_exclusions.rule_ids | array[string] | True | | | Rule IDs or ID ranges the exclusion applies to. A single ID must be the ID of a loaded rule, otherwise the rules do not compile. |
| crs.target_exclusions.target | string | True | | | The variable to exclude: a collection (`ARGS`, `ARGS_GET`, `ARGS_POST`, `ARGS_NAMES`, `ARGS_GET_NAMES`, `ARGS_POST_NAMES`, `REQUEST_COOKIES`, `REQUEST_COOKIES_NAMES`, `REQUEST_HEADERS`, `REQUEST_HEADERS_NAMES`, `FILES`, `FILES_NAMES` or `XML`), optionally followed by `:name` or `:/regex/`, such as `ARGS:password` or `REQUEST_COOKIES:/^session_/`. |
| custom_rules | array[string] | False | | | Rules in [SecLang](https://coraza.io/docs/seclang/), one directive per item, loaded before the CRS so that runtime exclusions such as `ctl:ruleRemoveById` apply to it. See [Custom rules](#custom-rules). At most 200 rules of 8192 bytes each. |
| request_body | object | False | | | Request body inspection settings. |
| request_body.inspect | boolean | False | true | | If false, the request body is not read nor inspected. |
| request_body.max_size | integer | False | 131072 | [1, 10485760] | The maximum number of body bytes to inspect. See [Request body](#request-body). |
| request_body.content_types | array[string] | False | `application/x-www-form-urlencoded`, `multipart/form-data`, `application/json`, `application/*+json`, `application/xml`, `text/xml`, `application/soap+xml` | | Media types whose body is inspected. `*` matches any part of a subtype, as in `application/*+json`. |
| max_args | integer | False | 1000 | [1, 10000] | The maximum number of query arguments to inspect. When there are more, `$coraza_waf_limits` contains `args`. |
| max_json_depth | integer | False | 1024 | [1, 10000] | The maximum nesting depth of a JSON body. A deeper body is not parsed, and rule `200002` reports the body processing error. |
| inspection_budget_ms | integer | False | | [1, 60000] | The time in milliseconds one inspection may take. Once spent, the remaining rules are skipped, the matches so far are kept, and `$coraza_waf_error` is `budget_exhausted`. Not set by default. |
| log_matched_data | boolean | False | false | | If true, `$coraza_waf_matches` contains the data each rule matched. The data come from the request and may hold secrets. |
| on_build_pending | string | False | `wait` | `wait`, `pass`, `deny` | With the `async` build mode only: what a request does while the rule set of its configuration is being built. `wait` waits up to `build_wait_timeout`, then follows `on_inspection_error`. `pass` lets it through uninspected. `deny` responds with `503`. |
| build_wait_timeout | number | False | 5 | (0, 600] | With `on_build_pending` `wait`: how long a request waits for the rule set, in seconds. |
| on_inspection_error | string | False | `pass` | `pass`, `reject` | What a request does when it cannot be inspected completely. `pass` lets it through. `reject` responds with `503`. |

The Plugin is not supported on Consumers or Consumer Groups, whose Plugins run after authentication, so requests that fail authentication would not be inspected. The Admin API rejects it on a Consumer. On a Consumer Group, it does not inspect requests: they get `$coraza_waf_error` set to `consumer_scope` and follow `on_inspection_error`. When the Route or Service has the Plugin as well, its configuration inspects the request before authentication.

## Plugin attributes

The build mode is set in the `plugin_attr` of `config.yaml`. A change needs a reload.

```yaml
plugin_attr:
  coraza-waf:
    build: sync    # or async
```

| Name | Type | Default | Valid values | Description |
|---|---|---|---|---|
| build | string | `sync` | `sync`, `async` | How a worker builds the rule set of a configuration. |

Each worker builds a rule set for each distinct configuration when the configuration reaches it. Configurations that produce the same rules share one rule set. The full CRS takes about 0.1 seconds to build.

| `build` | When a rule set is built | Rules that do not compile |
|---|---|---|
| `sync` | Before the configuration is applied, blocking the worker for the build. | The configuration check fails in the worker: an update is not applied and the previous version keeps serving; a new resource is not loaded. An error is logged. |
| `async` | In the background, while the worker keeps serving. While the rule set is built, at first and after every update, requests follow `on_build_pending`. | The configuration is applied. Its requests get `configure_failed` and follow `on_inspection_error`. |

:::note

The Admin API checks the schema and `custom_rules`, but does not compile the rules. Rules with a syntax error, such as an invalid regular expression, are accepted by the Admin API and rejected by the workers as above. Check the error log after changing `custom_rules`.

A configuration with `$secret://` or `$env://` references, `custom_rules` included, is checked and built once the references are resolved, at its first request, in either mode. If a reference does not resolve, the resolved values are invalid or the rules do not compile, its requests get `configure_failed` and follow `on_inspection_error`.

:::

## Variables

The Plugin sets the following variables for each request it inspects. They are declared for every request, so `access_log_format` can use them whether or not the Plugin is enabled.

| Name | Description |
|---|---|
| `coraza_waf_status` | `pass`: no rule matched. `detected`: at least one rule matched. `error`: the request was not inspected completely, see `coraza_waf_error`. Empty when the Plugin did not run. |
| `coraza_waf_rule_ids` | The IDs of the matched rules, comma separated. |
| `coraza_waf_anomaly_score` | The CRS inbound anomaly score, set only when it reaches `crs.inbound_anomaly_score_threshold`. |
| `coraza_waf_matches` | The matched rules as a JSON array, with the ID, severity, message, tags and version of each rule, and the matched data when `log_matched_data` is true. |
| `coraza_waf_body` | What happened to the request body: `none` (no body, or `request_body.inspect` is false), `inspected`, `truncated` (the first `max_size` bytes were inspected), `skipped_type` (the media type is not in `content_types`), `skipped_encoding` (the body is compressed), `skipped_oversize` (the body is larger than `max_size` and its media type cannot be cut, such as JSON, XML or multipart), or `error`. |
| `coraza_waf_limits` | The inputs that were inspected only in part, comma separated: `headers` (more than `max_request_headers_readable`), `args` (more than `max_args`), `budget` (`inspection_budget_ms` ran out). |
| `coraza_waf_error` | Why the request was not inspected completely: `module_unavailable`, `configure_failed`, `not_ready`, `runtime_error`, `budget_exhausted` or `consumer_scope` (configured on a Consumer Group). `interruption_suppressed` when a rule would have blocked the request, such as the CRS anomaly score reaching the threshold or a `deny` in `custom_rules`, which detection-only mode does not do. |
| `coraza_waf_tx_id` | The Coraza transaction ID: `$apisix_request_id` when the `request-id` Plugin sets it, otherwise `$request_id`. |

A malformed or repeated `Content-Type` header is not trusted to skip the body: such a body is inspected whatever `content_types` says.

## Request body

The Plugin reads at most `request_body.max_size + 1` bytes of a body, from memory or from the temporary file nginx buffered it to. A body that is larger than `max_size` is cut and inspected in part when its media type allows it (`coraza_waf_body` is `truncated`). JSON, XML and multipart bodies cannot be parsed in part, so they are skipped (`skipped_oversize`).

Bodies are not decompressed. A body with a `Content-Encoding` of `gzip`, `x-gzip`, `deflate`, `br`, `zstd`, `compress` or `x-compress` is skipped (`skipped_encoding`).

Skipping or cutting a body is not an inspection error: `on_inspection_error` does not apply to it. To reject such requests, use `client_max_body_size` or another Plugin.

## Custom rules

`custom_rules` takes `SecRule`, `SecAction` and `SecMarker` directives. A rule must not:

- contain a line break,
- change the rule engine or the request body handling with `ctl:ruleEngine` or `ctl:requestBody*`,
- change the audit or debug log with `ctl:audit*` or `ctl:debugLog*`,
- use operators that read files or the network: `@rbl`, `@inspectFile`, `@pmFromFile` (`@pmf`), `@ipMatchFromFile` (`@ipMatchF`), `@validateDTD`, `@validateSchema` or `@geoLookup`,
- use a rule ID from 900000 to 999999, reserved for the CRS, or from 2147483000, reserved for the Plugin, nor the name `CORAZA_WAF_BUDGET`.

## Control API

`GET /v1/plugin/coraza-waf/stats` on the [Control API](../control-api.md) returns the counters of the worker that serves the request: the build mode, the number of live rule sets and of rule sets being built, and the memory and goroutines of the Coraza library.

```shell
curl "http://127.0.0.1:9090/v1/plugin/coraza-waf/stats"
```

```json
{"pid":245397,"build":"sync","loaded":true,"rule_sets":1,"held":1,"building":0,"heap_bytes":29192184,"runtime_bytes":50583816,"gc_cycles":10,"goroutines":28,"max_procs":20,"threads":19,"affinity_mismatch":0,"panics":0,"close_errors":0}
```

Each worker holds its own rule sets. Over 16 live rule sets in a worker, the Plugin runs a garbage collection at most once a minute and logs a warning if the count stays over 16: many distinct configurations use memory in every worker.

## Examples

The examples below show how to configure `coraza-waf` for different scenarios.

:::note
You can fetch the `admin_key` from `config.yaml` and save to an environment variable with the following command:

```bash
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
```

:::

### Log Detections to the Access Log

The following example inspects the requests to a Route with the CRS and writes the results to the access log.

Add the variables to `access_log_format` in `config.yaml` and reload APISIX:

```yaml
nginx_config:
  http:
    access_log_format: '$remote_addr "$request" $status waf_status=$coraza_waf_status rule_ids=$coraza_waf_rule_ids score=$coraza_waf_anomaly_score body=$coraza_waf_body error=$coraza_waf_error'
```

Create a Route with `coraza-waf`:

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "coraza-waf-route",
    "uri": "/anything",
    "plugins": {
      "coraza-waf": {}
    },
    "upstream": {
      "type": "roundrobin",
      "nodes": {
        "httpbin.org:80": 1
      }
    }
  }'
```

Send a request with an SQL injection in a query argument:

```shell
curl -i "http://127.0.0.1:9080/anything?id=1%27%20OR%20%271%27=%271" -H "Host: example.com"
```

The request reaches the Upstream and you should receive an `HTTP/1.1 200 OK` response. The access log shows the detection:

```text
127.0.0.1 "GET /anything?id=1%27%20OR%20%271%27=%271 HTTP/1.1" 200 waf_status=detected rule_ids=942100,949110,980170 score=5 body=none error=interruption_suppressed
```

Rule `942100` detected the SQL injection, `949110` found that the anomaly score reached the threshold, and `980170` reported the score. `interruption_suppressed` means the CRS would have blocked the request.

Send a request with a JSON body:

```shell
curl -i "http://127.0.0.1:9080/anything" -H "Host: example.com" \
  -H "Content-Type: application/json" -d '{"q":"<script>alert(1)</script>"}'
```

The access log shows that the body was inspected:

```text
127.0.0.1 "POST /anything HTTP/1.1" 200 waf_status=detected rule_ids=941100,941110,941160,941390,949110,980170 score=20 body=inspected error=interruption_suppressed
```

:::note

When the `Host` header is an IP address, as with `curl http://127.0.0.1:9080`, rule `920350` also matches.

:::

### Exclude Rules and Add Custom Rules

The following example removes a CRS rule that causes a false positive, excludes a query argument from the SQL injection rules, and adds a rule of its own.

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes/coraza-waf-route" -X PATCH \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "plugins": {
      "coraza-waf": {
        "crs": {
          "disabled_rule_ids": ["920350"],
          "target_exclusions": [
            { "rule_ids": ["942000-942999"], "target": "ARGS:query" }
          ]
        },
        "custom_rules": [
          "SecRule ARGS:user \"@streq admin\" \"id:10001,phase:1,pass,log,msg:'\''admin login'\''\""
        ]
      }
    }
  }'
```

Send a request with `user=admin` and an SQL injection in `query`:

```shell
curl -i "http://127.0.0.1:9080/anything?user=admin&query=1%27%20OR%20%271%27=%271" -H "Host: example.com"
```

The access log shows that only the custom rule matched:

```text
127.0.0.1 "GET /anything?user=admin&query=1%27%20OR%20%271%27=%271 HTTP/1.1" 200 waf_status=detected rule_ids=10001 score= body=none error=
```

### Fail Closed

By default, a request that cannot be inspected completely is let through. To reject it with `503` instead, set `on_inspection_error` to `reject`. With `inspection_budget_ms`, this also rejects the requests whose inspection takes too long:

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes/coraza-waf-route" -X PATCH \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "plugins": {
      "coraza-waf": {
        "inspection_budget_ms": 50,
        "on_inspection_error": "reject"
      }
    }
  }'
```

### Build Rule Sets in the Background

With the `sync` build mode, a worker stops serving requests while it builds a rule set. With many Routes or a high paranoia level, set `build` to `async` in `config.yaml` and reload APISIX:

```yaml
plugin_attr:
  coraza-waf:
    build: async
```

While the rule set of a Route is being built, its requests wait for it, up to `build_wait_timeout`. To let them through uninspected instead, set `on_build_pending` to `pass`; they are logged with `waf_status=error` and `error=not_ready`. To reject them with `503`, set it to `deny`.

In this mode, rules that do not compile do not keep the previous version: the Route's requests get `configure_failed` until its configuration is fixed.
