---
title: coraza-waf
keywords:
  - Apache APISIX
  - API Gateway
  - Plugin
  - WAF
  - Coraza
  - OWASP CRS
description: The coraza-waf Plugin inspects requests with the Coraza WAF engine and the OWASP Core Rule Set inside APISIX, records the results in variables for the access log, and can block attacks.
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

The rules are [SecLang](https://coraza.io/docs/seclang/) directives, as with ModSecurity or the Coraza filter of Envoy. The result of each inspection is stored in the `$coraza_waf_*` variables, which you can write to the access log or read in other Plugins. In `monitor` mode, the default, a match never changes the response. In `block` mode, a rule that interrupts the request, such as a `deny` or the CRS anomaly score reaching its threshold, rejects it.

The Plugin runs in the `rewrite` phase with priority `12005`, after `real-ip` and `request-id` and before authentication Plugins, so that requests rejected by authentication are inspected too. It inspects the request line, the request headers and the request body; responses are not inspected.

:::note

The Plugin needs the `lua-resty-coraza-waf` rock, a dependency of APISIX on Linux. The rock ships a prebuilt library for Linux x86_64 and aarch64 (glibc 2.28 or later). When the library cannot be loaded, the Plugin and its schema still load, and requests get `$coraza_waf_error` set to `module_unavailable`.

:::

## Attributes

| Name | Type | Required | Default | Valid values | Description |
|---|---|---|---|---|---|
| mode | string | False | `monitor` | `monitor`, `block` | `monitor` records the matches only. `block` also rejects a request that a rule interrupts, with `rejected_code`. |
| directives | array[string] | False | `Include @coraza.conf-recommended`, `Include @crs-setup.conf.example`, `Include @owasp_crs/*.conf` | | SecLang directives, one per item. Replaces the default, which loads the full CRS. See [Directives](#directives). At most 1000 items of 8192 bytes each. |
| rejected_code | integer | False | 403 | [200, 599] | The status code of a request rejected in `block` mode. |
| rejected_msg | string | False | | | The message of a request rejected in `block` mode, sent as `{"error_msg": "<rejected_msg>"}`. Without it, the response has no body. |
| max_body_size | integer | False | 131072 | [0, 10485760] | The maximum number of body bytes to inspect. `0` does not inspect the body. See [Request body](#request-body). |
| timeout | integer | False | | [1, 60000] | The time in milliseconds one inspection may take. Once spent, the remaining rules are skipped, the matches so far are kept, and `$coraza_waf_error` is `budget_exhausted`. The time is checked at checkpoints between the rules of `Include @owasp_crs/*.conf`, otherwise only after each phase: a slow rule is not interrupted. Not set by default. |
| allow_degradation | boolean | False | true | | What a request does when it cannot be inspected completely, such as when the rules do not compile or the `timeout` runs out. If true, it is let through. If false, it is rejected with `503`. |

The Plugin is not supported on Consumers or Consumer Groups, whose Plugins run after authentication, so requests that fail authentication would not be inspected. The Admin API rejects it on a Consumer. On a Consumer Group, it does not inspect requests: they get `$coraza_waf_error` set to `consumer_scope` and follow `allow_degradation`. When the Route or Service has the Plugin as well, its configuration inspects the request before authentication.

## Plugin attributes

The build settings are set in the `plugin_attr` of `config.yaml`. A change needs a reload.

```yaml
plugin_attr:
  coraza-waf:
    build: async          # or sync
    build_timeout: 5000
```

| Name | Type | Default | Valid values | Description |
|---|---|---|---|---|
| build | string | `async` | `async`, `sync` | How a worker builds the rule set of a configuration. |
| build_timeout | integer | 5000 | [0, 600000] | With `async` only: how long, in milliseconds, a request waits for the rule set of its configuration while it is built. Then the request follows `allow_degradation`. `0` does not wait. The build itself goes on. |

Each worker builds a rule set for each distinct configuration when the configuration reaches it. Configurations that produce the same rules share one rule set. The full CRS takes about 0.1 seconds to build.

| `build` | When a rule set is built | Rules that do not compile |
|---|---|---|
| `async` | In the background, while the worker keeps serving. While the rule set is built, at first and after every update, requests wait for it up to `build_timeout`. | The configuration is applied. Its requests get `configure_failed` and follow `allow_degradation`. |
| `sync` | Before the configuration is applied, blocking the worker for the build. | The configuration check fails in the worker: an update is not applied and the previous version keeps serving; a new resource is not loaded. An error is logged. |

The Admin API builds the rule set of a configuration before it saves it, on a background thread, and rejects rules that do not compile. Its worker can then use that rule set instead of building it again.

:::note

A configuration with `$secret://` or `$env://` references in `directives` is checked and built once the references are resolved, at its first request, in either mode. If a reference does not resolve, the resolved directives are not allowed or the rules do not compile, its requests get `configure_failed` and follow `allow_degradation`.

:::

## Directives

`directives` replaces the default, so a configuration that changes the CRS lists the default directives as well. Order matters: settings and rules apply in the order they are listed. A typical configuration is:

```json
"directives": [
  "Include @coraza.conf-recommended",
  "Include @crs-setup.conf.example",
  "SecAction \"id:900000,phase:1,pass,nolog,setvar:tx.blocking_paranoia_level=2\"",
  "SecAction \"id:900110,phase:1,pass,nolog,setvar:tx.inbound_anomaly_score_threshold=10\"",
  "SecRule REQUEST_HEADERS:User-Agent \"@contains sqlmap\" \"id:10001,phase:1,deny,log,msg:'scanner'\"",
  "Include @owasp_crs/*.conf",
  "SecRuleRemoveById 920350",
  "SecRuleUpdateTargetById 942100 \"!ARGS:query\""
]
```

1. `@coraza.conf-recommended` sets the request body processors and the argument limits.
2. `@crs-setup.conf.example` sets the CRS defaults. The `SecAction` directives after it override them: the paranoia level (`tx.blocking_paranoia_level`), the anomaly score threshold (`tx.inbound_anomaly_score_threshold`) and the other settings of `crs-setup.conf.example`.
3. Your own rules come before the CRS rules, so that runtime exclusions such as `ctl:ruleRemoveById` apply to the CRS rules of the same request.
4. `@owasp_crs/*.conf` loads the CRS rules. You can include a part of them, such as `@owasp_crs/REQUEST-942-APPLICATION-ATTACK-SQLI.conf`.
5. Exclusions of CRS rules come after the last CRS include: `SecRuleRemoveById`, `SecRuleRemoveByTag` and `SecRuleUpdateTargetById` apply to the rules loaded before them only. Coraza stops at the first single ID of a `SecRuleUpdateTargetById` line: give each ID or ID range its own line.

The Plugin sets the request body handling, the response body access, the audit log and the rule engine after the directives, from `max_body_size` and `mode`. The directives may use:

- `SecRule`, `SecAction`, `SecMarker`, `SecDefaultAction`,
- `SecRuleRemoveById`, `SecRuleRemoveByTag`, `SecRuleRemoveByMsg`, `SecRuleUpdateTargetById`, `SecRuleUpdateTargetByTag`, `SecRuleUpdateTargetByMsg`, `SecRuleUpdateActionById`,
- `SecArgumentsLimit`, `SecRequestBodyJsonDepthLimit`, `SecComponentSignature`,
- `Include` of the embedded files: `@coraza.conf-recommended`, `@crs-setup.conf.example` and `@owasp_crs/<file>.conf`,
- comments, starting with `#`.

The Admin API rejects directives that:

- are not in the list above, such as `SecRuleEngine` (see `mode`), `SecRequestBody*` (see `max_body_size`) or `SecAuditLog`,
- contain a line break,
- turn the rule engine on or change the request body handling with `ctl:ruleEngine=On`, `ctl:requestBodyAccess` or `ctl:requestBodyLimit`,
- change the audit or debug log with `ctl:audit*` or `ctl:debugLog*`,
- use operators that read files or the network: `@rbl`, `@inspectFile`, `@pmFromFile` (`@pmf`), `@ipMatchFromFile` (`@ipMatchF`), `@validateDTD`, `@validateSchema` or `@geoLookup`,
- use, remove or update the rule IDs from 2147483000, reserved for the Plugin, or use the name `CORAZA_WAF_BUDGET`,
- remove CRS rules, by ID, tag or message, before the last `Include @owasp_crs/...`,
- load no rules, or do not compile.

## Variables

The Plugin sets the following variables for each request it inspects. They are declared for every request, so `access_log_format` can use them whether or not the Plugin is enabled.

| Name | Description |
|---|---|
| `coraza_waf_status` | `pass`: no rule matched. `detected`: at least one rule matched. `blocked`: a rule interrupted the request in `block` mode, which was rejected. `error`: the request was not inspected completely, see `coraza_waf_error`. Empty when the Plugin did not run. |
| `coraza_waf_rule_ids` | The IDs of the matched rules, comma separated. |
| `coraza_waf_anomaly_score` | The CRS inbound anomaly score, when it is above 0. |
| `coraza_waf_matches` | The matched rules as a JSON array, with the ID, severity, message, tags and version of each rule. |
| `coraza_waf_body` | What happened to the request body: `none` (no body, or `max_body_size` is 0), `inspected`, `truncated` (the first `max_body_size` bytes were inspected), `skipped_type` (Coraza does not parse the media type), `skipped_encoding` (the body is compressed), `skipped_oversize` (the body is larger than `max_body_size` and its media type cannot be cut, such as JSON, XML or multipart), or `error`. |
| `coraza_waf_limits` | The inputs that were inspected only in part, comma separated: `headers` (more than `max_request_headers_readable`), `args` (more than `SecArgumentsLimit`), `budget` (`timeout` ran out). |
| `coraza_waf_error` | Why the request was not inspected completely: `module_unavailable`, `configure_failed`, `not_ready`, `runtime_error`, `budget_exhausted` or `consumer_scope` (configured on a Consumer Group). `interruption_suppressed` in `monitor` mode when a rule would have blocked the request, such as the CRS anomaly score reaching the threshold or a `deny` rule. |
| `coraza_waf_tx_id` | The Coraza transaction ID: `$apisix_request_id` when the `request-id` Plugin sets it, otherwise `$request_id`. |

## Request body

The Plugin inspects the bodies of the media types Coraza parses: `application/x-www-form-urlencoded`, `multipart/form-data`, `application/json`, `application/*+json`, `application/xml`, `text/xml` and `application/soap+xml`. A body without a `Content-Type`, or with a malformed or repeated one, is inspected as well.

The Plugin reads at most `max_body_size + 1` bytes of a body, from memory or from the temporary file nginx buffered it to. A body that is larger than `max_body_size` is cut and inspected in part when its media type allows it (`coraza_waf_body` is `truncated`). JSON, XML and multipart bodies cannot be parsed in part, so they are skipped (`skipped_oversize`).

Bodies are not decompressed. A body with a `Content-Encoding` of `gzip`, `x-gzip`, `deflate`, `br`, `zstd`, `compress` or `x-compress` is skipped (`skipped_encoding`).

Skipping or cutting a body is not an inspection error: `allow_degradation` does not apply to it. To reject such requests, use `client_max_body_size` or another Plugin.

The time an inspection takes grows with the number of arguments in the body more than with its size. A larger `max_body_size` should come with a `timeout`.

## Control API

`GET /v1/plugin/coraza-waf/stats` on the [Control API](../control-api.md) returns the counters of the worker that serves the request: the build mode, the number of live rule sets and of rule sets being built, and the memory and goroutines of the Coraza library.

```shell
curl "http://127.0.0.1:9090/v1/plugin/coraza-waf/stats"
```

```json
{"pid":245397,"build":"async","loaded":true,"rule_sets":1,"held":1,"building":0,"heap_bytes":29192184,"runtime_bytes":50583816,"gc_cycles":10,"goroutines":28,"max_procs":20,"threads":19,"affinity_mismatch":0,"panics":0,"close_errors":0}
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

### Tune the CRS and Add Custom Rules

The following example removes a CRS rule that causes a false positive, excludes a query argument from the SQL injection rules, and adds a rule of its own.

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes/coraza-waf-route" -X PATCH \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "plugins": {
      "coraza-waf": {
        "directives": [
          "Include @coraza.conf-recommended",
          "Include @crs-setup.conf.example",
          "SecRule ARGS:user \"@streq admin\" \"id:10001,phase:1,pass,log,msg:'\''admin login'\''\"",
          "Include @owasp_crs/*.conf",
          "SecRuleRemoveById 920350",
          "SecRuleUpdateTargetById 942000-942999 \"!ARGS:query\""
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

### Block Attacks

The following example rejects the requests that the CRS or a custom rule interrupts. Check the matches in `monitor` mode first, and exclude the false positives, as above.

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes/coraza-waf-route" -X PATCH \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "plugins": {
      "coraza-waf": {
        "mode": "block",
        "directives": [
          "Include @coraza.conf-recommended",
          "Include @crs-setup.conf.example",
          "SecRule REQUEST_HEADERS:User-Agent \"@contains sqlmap\" \"id:10002,phase:1,deny,log,msg:'\''scanner'\''\"",
          "Include @owasp_crs/*.conf"
        ],
        "rejected_code": 403,
        "rejected_msg": "blocked by WAF"
      }
    }
  }'
```

Send a request with an SQL injection:

```shell
curl -i "http://127.0.0.1:9080/anything?id=1%27%20OR%20%271%27=%271" -H "Host: example.com"
```

You should receive an `HTTP/1.1 403 Forbidden` response with `{"error_msg":"blocked by WAF"}`, and the request does not reach the Upstream. The access log shows:

```text
127.0.0.1 "GET /anything?id=1%27%20OR%20%271%27=%271 HTTP/1.1" 403 waf_status=blocked rule_ids=942100,949110,980170 score=5 body=none error=
```

The rejection uses `rejected_code`: the `status` action of a rule does not apply. The rules of `@coraza.conf-recommended` reject the requests whose body cannot be parsed (rule `200002`) or that have too many arguments (rules `200004` and `200005`). Remove them with `SecRuleRemoveById` if your clients send such requests.

### Fail Closed

By default, a request that cannot be inspected completely is let through. To reject it with `503` instead, set `allow_degradation` to `false`. With `timeout`, this also rejects the requests whose inspection takes too long:

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes/coraza-waf-route" -X PATCH \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "plugins": {
      "coraza-waf": {
        "timeout": 500,
        "allow_degradation": false
      }
    }
  }'
```

Set `timeout` from the inspection times of your traffic: an inspection of a JSON body with 100 fields takes about 10 milliseconds.

### Build Rule Sets Before Applying Them

With the default `async` build mode, rules that do not compile still replace the previous version, and the requests get `configure_failed` until the configuration is fixed. The Admin API rejects such rules, so they reach the workers only when written past it, such as by another node or through references. To keep the previous version instead, set `build` to `sync` in `config.yaml` and reload APISIX:

```yaml
plugin_attr:
  coraza-waf:
    build: sync
```

In this mode, a worker stops serving requests while it builds a rule set, about 0.1 seconds for the full CRS.
