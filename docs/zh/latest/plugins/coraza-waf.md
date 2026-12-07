---
title: coraza-waf
keywords:
  - Apache APISIX
  - API 网关
  - Plugin
  - WAF
  - Coraza
  - OWASP CRS
description: coraza-waf 插件在 APISIX 内用 Coraza WAF 引擎和 OWASP Core Rule Set 检测请求，只检测不拦截，并把结果写入变量供访问日志使用。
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

## 描述

`coraza-waf` 插件使用 [Coraza](https://github.com/corazawaf/coraza) 和内置的 [OWASP Core Rule Set](https://coreruleset.org/)（CRS）检测请求。引擎通过 [lua-resty-coraza-waf](https://github.com/api7/lua-resty-coraza-waf) 库运行在每个 APISIX worker 内，请求不会发送到单独的检测服务。

插件只检测不拦截：规则命中不会改变响应。每次检测的结果写入 `$coraza_waf_*` 变量，可以写入访问日志，也可以在其他插件中读取。

插件在 `rewrite` 阶段运行，优先级为 `12005`，在 `real-ip` 和 `request-id` 之后、认证插件之前，因此被认证拒绝的请求也会被检测。插件检测请求行、请求头和请求体，不检测响应。

:::note

插件依赖 `lua-resty-coraza-waf` rock，它是 APISIX 在 Linux 上的依赖。该 rock 自带 Linux x86_64 和 aarch64 的预编译库（需要 glibc 2.28 或更高版本）。库无法加载时，插件及其 schema 仍会加载，请求的 `$coraza_waf_error` 为 `module_unavailable`。

:::

## 属性

| 名称 | 类型 | 必选项 | 默认值 | 有效值 | 描述 |
|---|---|---|---|---|---|
| mode | string | 否 | `DetectionOnly` | `DetectionOnly` | 规则引擎模式，只支持检测。 |
| crs | object | 否 | | | OWASP CRS 配置。 |
| crs.enable | boolean | 否 | true | | 为 true 时加载内置的 CRS；为 false 时只运行 `custom_rules`。 |
| crs.paranoia_level | integer | 否 | 1 | [1, 4] | CRS 的拦截偏执级别（blocking paranoia level）。级别越高，加载的规则越多，发现的攻击越多，误报也越多。 |
| crs.detection_paranoia_level | integer | 否 | | [1, 4] | CRS 的检测偏执级别：高于 `paranoia_level`、不超过该级别的规则会命中并记录，但不计入异常分数。不能低于 `paranoia_level`。 |
| crs.inbound_anomaly_score_threshold | integer | 否 | 5 | [1, 10000] | CRS 判定请求为攻击的入站异常分数阈值。只有分数达到该值时才设置 `$coraza_waf_anomaly_score`。 |
| crs.disabled_rule_ids | array[string] | 否 | | | 要移除的规则 ID（`"942100"`）或 ID 范围（`"942100-942999"`），最多 500 项。 |
| crs.disabled_rule_tags | array[string] | 否 | | | 要移除的规则标签，例如 `"attack-sqli"`，最多 100 项。 |
| crs.target_exclusions | array[object] | 否 | | | 从指定规则中排除的变量，用于处理已知的误报，最多 500 项。 |
| crs.target_exclusions.rule_ids | array[string] | 是 | | | 排除作用的规则 ID 或 ID 范围。单个 ID 必须是已加载规则的 ID，否则规则无法编译。 |
| crs.target_exclusions.target | string | 是 | | | 要排除的变量：一个集合（`ARGS`、`ARGS_GET`、`ARGS_POST`、`ARGS_NAMES`、`ARGS_GET_NAMES`、`ARGS_POST_NAMES`、`REQUEST_COOKIES`、`REQUEST_COOKIES_NAMES`、`REQUEST_HEADERS`、`REQUEST_HEADERS_NAMES`、`FILES`、`FILES_NAMES` 或 `XML`），后面可以跟 `:name` 或 `:/regex/`，例如 `ARGS:password` 或 `REQUEST_COOKIES:/^session_/`。 |
| custom_rules | array[string] | 否 | | | [SecLang](https://coraza.io/docs/seclang/) 规则，每项一条指令。在 CRS 之前加载，因此 `ctl:ruleRemoveById` 等运行时排除对 CRS 生效。参见[自定义规则](#自定义规则)。最多 200 条，每条最多 8192 字节。 |
| request_body | object | 否 | | | 请求体检测配置。 |
| request_body.inspect | boolean | 否 | true | | 为 false 时不读取也不检测请求体。 |
| request_body.max_size | integer | 否 | 131072 | [1, 10485760] | 检测的请求体最大字节数。参见[请求体](#请求体)。 |
| request_body.content_types | array[string] | 否 | `application/x-www-form-urlencoded`、`multipart/form-data`、`application/json`、`application/*+json`、`application/xml`、`text/xml`、`application/soap+xml` | | 检测请求体的媒体类型。`*` 匹配子类型中的任意部分，例如 `application/*+json`。 |
| max_args | integer | 否 | 1000 | [1, 10000] | 检测的查询参数最大个数。超过时 `$coraza_waf_limits` 包含 `args`。 |
| max_json_depth | integer | 否 | 1024 | [1, 10000] | JSON 请求体的最大嵌套深度。超过该深度的请求体不会被解析，由规则 `200002` 报告请求体处理错误。 |
| inspection_budget_ms | integer | 否 | | [1, 60000] | 单次检测可用的时间，单位为毫秒。用完后跳过其余规则，保留已有的命中，`$coraza_waf_error` 为 `budget_exhausted`。默认不设置。 |
| log_matched_data | boolean | 否 | false | | 为 true 时，`$coraza_waf_matches` 包含每条规则匹配到的数据。这些数据来自请求，可能包含敏感信息。 |
| on_build_pending | string | 否 | `wait` | `wait`、`pass`、`deny` | 仅在 `async` 构建模式下生效：配置的规则集正在构建时请求的处理方式。`wait` 最多等待 `build_wait_timeout`，超时后按 `on_inspection_error` 处理；`pass` 不经检测放行；`deny` 返回 `503`。 |
| build_wait_timeout | number | 否 | 5 | (0, 600] | `on_build_pending` 为 `wait` 时，请求等待规则集的时间，单位为秒。 |
| on_inspection_error | string | 否 | `pass` | `pass`、`reject` | 请求无法完整检测时的处理方式。`pass` 放行；`reject` 返回 `503`。 |

插件不支持配置在消费者或消费者组上：它们的插件在认证之后才执行，未通过认证的请求不会被检测。Admin API 拒绝消费者上的配置。配置在消费者组上时，插件不检测请求，`$coraza_waf_error` 为 `consumer_scope`，并按 `on_inspection_error` 处理。如果路由或服务上也配置了该插件，则由它们的配置在认证之前检测请求。

## 插件属性

构建模式在 `config.yaml` 的 `plugin_attr` 中设置，修改后需要 reload。

```yaml
plugin_attr:
  coraza-waf:
    build: sync    # 或 async
```

| 名称 | 类型 | 默认值 | 有效值 | 描述 |
|---|---|---|---|---|
| build | string | `sync` | `sync`、`async` | worker 构建配置规则集的方式。 |

配置下发到 worker 时，每个 worker 为每个不同的配置构建一个规则集。生成相同规则的配置共享同一个规则集。构建完整的 CRS 约需 0.1 秒。

| `build` | 何时构建规则集 | 规则无法编译时 |
|---|---|---|
| `sync` | 在配置生效之前构建，构建期间 worker 被阻塞。 | worker 中的配置检查失败：更新不会生效，旧版本继续服务；新资源不会加载。同时记录错误日志。 |
| `async` | 在后台构建，worker 继续处理请求。规则集构建期间（首次以及每次更新后），请求按 `on_build_pending` 处理。 | 配置会生效，其请求的错误为 `configure_failed`，并按 `on_inspection_error` 处理。 |

:::note

Admin API 会检查 schema 和 `custom_rules`，但不会编译规则。存在语法错误（例如正则表达式无效）的规则会被 Admin API 接受，然后按上表被 worker 拒绝。修改 `custom_rules` 后请检查错误日志。

包含 `$secret://` 或 `$env://` 引用的配置（包括 `custom_rules` 中的引用），在两种模式下都会在首个请求时解析引用，再检查并构建规则集。引用无法解析、解析后的值无效或规则无法编译时，其请求的错误为 `configure_failed`，并按 `on_inspection_error` 处理。

:::

## 变量

插件为每个被检测的请求设置以下变量。这些变量对所有请求都有声明，因此无论是否启用插件，`access_log_format` 都可以使用。

| 名称 | 描述 |
|---|---|
| `coraza_waf_status` | `pass`：没有规则命中。`detected`：至少一条规则命中。`error`：请求没有被完整检测，参见 `coraza_waf_error`。插件没有运行时为空。 |
| `coraza_waf_rule_ids` | 命中的规则 ID，以逗号分隔。 |
| `coraza_waf_anomaly_score` | CRS 入站异常分数，只在达到 `crs.inbound_anomaly_score_threshold` 时设置。 |
| `coraza_waf_matches` | 命中的规则，格式为 JSON 数组，包含每条规则的 ID、严重级别、消息、标签和版本；`log_matched_data` 为 true 时还包含匹配到的数据。 |
| `coraza_waf_body` | 请求体的处理结果：`none`（没有请求体，或 `request_body.inspect` 为 false）、`inspected`、`truncated`（检测了前 `max_size` 字节）、`skipped_type`（媒体类型不在 `content_types` 中）、`skipped_encoding`（请求体经过压缩）、`skipped_oversize`（请求体超过 `max_size`，且其媒体类型不能截断，例如 JSON、XML 或 multipart），或 `error`。 |
| `coraza_waf_limits` | 只检测了一部分的输入，以逗号分隔：`headers`（超过 `max_request_headers_readable`）、`args`（超过 `max_args`）、`budget`（`inspection_budget_ms` 用完）。 |
| `coraza_waf_error` | 请求没有被完整检测的原因：`module_unavailable`、`configure_failed`、`not_ready`、`runtime_error`、`budget_exhausted` 或 `consumer_scope`（配置在消费者组上）。当规则本应拦截请求时为 `interruption_suppressed`，例如 CRS 异常分数达到阈值，或 `custom_rules` 中的 `deny`，只检测模式不会执行拦截。 |
| `coraza_waf_tx_id` | Coraza 事务 ID：`request-id` 插件设置了 `$apisix_request_id` 时使用它，否则使用 `$request_id`。 |

格式错误或重复的 `Content-Type` 请求头不能用来跳过请求体：这样的请求体无论 `content_types` 如何配置都会被检测。

## 请求体

插件最多读取请求体的 `request_body.max_size + 1` 字节，读取来源为内存或 nginx 缓存请求体的临时文件。超过 `max_size` 的请求体，在其媒体类型允许时会被截断并检测一部分（`coraza_waf_body` 为 `truncated`）。JSON、XML 和 multipart 请求体不能部分解析，因此会被跳过（`skipped_oversize`）。

请求体不会被解压。`Content-Encoding` 为 `gzip`、`x-gzip`、`deflate`、`br`、`zstd`、`compress` 或 `x-compress` 的请求体会被跳过（`skipped_encoding`）。

跳过或截断请求体不属于检测错误，`on_inspection_error` 对其不生效。如需拒绝这类请求，请使用 `client_max_body_size` 或其他插件。

## 自定义规则

`custom_rules` 支持 `SecRule`、`SecAction` 和 `SecMarker` 指令。规则不能：

- 包含换行符；
- 通过 `ctl:ruleEngine` 或 `ctl:requestBody*` 修改规则引擎或请求体的处理方式；
- 通过 `ctl:audit*` 或 `ctl:debugLog*` 修改审计日志或调试日志；
- 使用读取文件或访问网络的操作符：`@rbl`、`@inspectFile`、`@pmFromFile`（`@pmf`）、`@ipMatchFromFile`（`@ipMatchF`）、`@validateDTD`、`@validateSchema` 或 `@geoLookup`；
- 使用 900000 到 999999 之间（为 CRS 保留）或不小于 2147483000（为插件保留）的规则 ID，也不能使用名称 `CORAZA_WAF_BUDGET`。

## Control API

[Control API](../control-api.md) 的 `GET /v1/plugin/coraza-waf/stats` 返回处理该请求的 worker 的统计信息：构建模式、存活的规则集个数和正在构建的规则集个数，以及 Coraza 库的内存和 goroutine。

```shell
curl "http://127.0.0.1:9090/v1/plugin/coraza-waf/stats"
```

```json
{"pid":245397,"build":"sync","loaded":true,"rule_sets":1,"held":1,"building":0,"heap_bytes":29192184,"runtime_bytes":50583816,"gc_cycles":10,"goroutines":28,"max_procs":20,"threads":19,"affinity_mismatch":0,"panics":0,"close_errors":0}
```

每个 worker 持有各自的规则集。一个 worker 中存活的规则集超过 16 个时，插件最多每分钟执行一次垃圾回收，回收后仍超过 16 个则记录警告：大量不同的配置会在每个 worker 中占用内存。

## 示例

以下示例展示了在不同场景下如何配置 `coraza-waf` 插件。

:::note
您可以使用以下命令从 `config.yaml` 中获取 `admin_key` 并保存到环境变量中：

```bash
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
```

:::

### 把检测结果写入访问日志

以下示例使用 CRS 检测路由上的请求，并把结果写入访问日志。

在 `config.yaml` 的 `access_log_format` 中加入变量，然后 reload APISIX：

```yaml
nginx_config:
  http:
    access_log_format: '$remote_addr "$request" $status waf_status=$coraza_waf_status rule_ids=$coraza_waf_rule_ids score=$coraza_waf_anomaly_score body=$coraza_waf_body error=$coraza_waf_error'
```

创建启用 `coraza-waf` 的路由：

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

发送查询参数中带有 SQL 注入的请求：

```shell
curl -i "http://127.0.0.1:9080/anything?id=1%27%20OR%20%271%27=%271" -H "Host: example.com"
```

请求会到达上游，您应该收到 `HTTP/1.1 200 OK` 响应。访问日志中记录了检测结果：

```text
127.0.0.1 "GET /anything?id=1%27%20OR%20%271%27=%271 HTTP/1.1" 200 waf_status=detected rule_ids=942100,949110,980170 score=5 body=none error=interruption_suppressed
```

规则 `942100` 检测到 SQL 注入，`949110` 发现异常分数达到阈值，`980170` 报告了分数。`interruption_suppressed` 表示 CRS 本应拦截该请求。

发送带有 JSON 请求体的请求：

```shell
curl -i "http://127.0.0.1:9080/anything" -H "Host: example.com" \
  -H "Content-Type: application/json" -d '{"q":"<script>alert(1)</script>"}'
```

访问日志显示请求体已被检测：

```text
127.0.0.1 "POST /anything HTTP/1.1" 200 waf_status=detected rule_ids=941100,941110,941160,941390,949110,980170 score=20 body=inspected error=interruption_suppressed
```

:::note

`Host` 请求头是 IP 地址时（例如 `curl http://127.0.0.1:9080`），规则 `920350` 也会命中。

:::

### 排除规则并添加自定义规则

以下示例移除一条引起误报的 CRS 规则，把一个查询参数从 SQL 注入规则中排除，并添加一条自定义规则。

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

发送带有 `user=admin`、并在 `query` 中带有 SQL 注入的请求：

```shell
curl -i "http://127.0.0.1:9080/anything?user=admin&query=1%27%20OR%20%271%27=%271" -H "Host: example.com"
```

访问日志显示只有自定义规则命中：

```text
127.0.0.1 "GET /anything?user=admin&query=1%27%20OR%20%271%27=%271 HTTP/1.1" 200 waf_status=detected rule_ids=10001 score= body=none error=
```

### 检测失败时拒绝请求

默认情况下，无法完整检测的请求会被放行。如需返回 `503`，请把 `on_inspection_error` 设置为 `reject`。配合 `inspection_budget_ms`，检测耗时过长的请求也会被拒绝：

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

### 在后台构建规则集

在 `sync` 构建模式下，worker 构建规则集期间不处理请求。路由较多或偏执级别较高时，请在 `config.yaml` 中把 `build` 设置为 `async`，然后 reload APISIX：

```yaml
plugin_attr:
  coraza-waf:
    build: async
```

路由的规则集构建期间，其请求最多等待 `build_wait_timeout`。如需不经检测直接放行，请把 `on_build_pending` 设置为 `pass`，这些请求会记录为 `waf_status=error` 和 `error=not_ready`。如需返回 `503`，请设置为 `deny`。

在该模式下，规则无法编译时不会保留旧版本：在配置修复之前，该路由的请求错误均为 `configure_failed`。
