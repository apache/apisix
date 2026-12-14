---
title: coraza-waf
keywords:
  - Apache APISIX
  - API 网关
  - Plugin
  - WAF
  - Coraza
  - OWASP CRS
description: coraza-waf 插件在 APISIX 内用 Coraza WAF 引擎和 OWASP Core Rule Set 检测请求，把结果写入变量供访问日志使用，也可以拦截攻击。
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

规则使用 [SecLang](https://coraza.io/docs/seclang/) 指令编写，与 ModSecurity 和 Envoy 的 Coraza filter 相同。每次检测的结果写入 `$coraza_waf_*` 变量，可以写入访问日志，也可以在其他插件中读取。默认的 `monitor` 模式下，规则命中不会改变响应；`block` 模式下，规则中断请求时（例如 `deny`，或 CRS 异常分数达到阈值）会拒绝该请求。

插件在 `rewrite` 阶段运行，优先级为 `12005`，在 `real-ip` 和 `request-id` 之后、认证插件之前，因此被认证拒绝的请求也会被检测。插件检测请求行、请求头和请求体，不检测响应。

:::note

插件依赖 `lua-resty-coraza-waf` rock，它是 APISIX 在 Linux 上的依赖。该 rock 自带 Linux x86_64 和 aarch64 的预编译库（需要 glibc 2.28 或更高版本）。库无法加载时，插件及其 schema 仍会加载，请求的 `$coraza_waf_error` 为 `module_unavailable`。

:::

## 属性

| 名称 | 类型 | 必选项 | 默认值 | 有效值 | 描述 |
|---|---|---|---|---|---|
| mode | string | 否 | `monitor` | `monitor`、`block` | `monitor` 只记录命中；`block` 还会以 `rejected_code` 拒绝被规则中断的请求。 |
| directives | array[string] | 否 | `Include @coraza.conf-recommended`、`Include @crs-setup.conf.example`、`Include @owasp_crs/*.conf` | | SecLang 指令，每项一条。设置后替换默认值（默认加载完整的 CRS）。参见[指令](#指令)。最多 1000 项，每项最多 8192 字节。 |
| rejected_code | integer | 否 | 403 | [200, 599] | `block` 模式下拒绝请求时返回的状态码。 |
| rejected_msg | string | 否 | | | `block` 模式下拒绝请求时返回的消息，格式为 `{"error_msg": "<rejected_msg>"}`。不设置时响应没有响应体。 |
| max_body_size | integer | 否 | 131072 | [0, 10485760] | 检测的请求体最大字节数。`0` 表示不检测请求体。参见[请求体](#请求体)。 |
| timeout | integer | 否 | | [1, 60000] | 单次检测可用的时间，单位为毫秒。用完后跳过其余规则，保留已有的命中，`$coraza_waf_error` 为 `budget_exhausted`。使用 `Include @owasp_crs/*.conf` 时在其规则之间的检查点检查是否超时，否则只在每个阶段结束后检查；执行中的慢规则不会被打断。默认不设置。 |
| allow_degradation | boolean | 否 | true | | 请求无法完整检测时的处理方式，例如规则无法编译或 `timeout` 用完。为 true 时放行；为 false 时返回 `503`。 |

插件不支持配置在消费者或消费者组上：它们的插件在认证之后才执行，未通过认证的请求不会被检测。Admin API 拒绝消费者上的配置。配置在消费者组上时，插件不检测请求，`$coraza_waf_error` 为 `consumer_scope`，并按 `allow_degradation` 处理。如果路由或服务上也配置了该插件，则由它们的配置在认证之前检测请求。

## 插件属性

构建相关的设置在 `config.yaml` 的 `plugin_attr` 中设置，修改后需要 reload。

```yaml
plugin_attr:
  coraza-waf:
    build: async          # 或 sync
    build_timeout: 5000
```

| 名称 | 类型 | 默认值 | 有效值 | 描述 |
|---|---|---|---|---|
| build | string | `async` | `async`、`sync` | worker 构建配置规则集的方式。 |
| build_timeout | integer | 5000 | [0, 600000] | 仅在 `async` 模式下生效：规则集构建期间，请求等待其配置规则集的时间，单位为毫秒。超时后按 `allow_degradation` 处理。`0` 表示不等待。构建本身会继续进行。 |

配置下发到 worker 时，每个 worker 为每个不同的配置构建一个规则集。生成相同规则的配置共享同一个规则集。构建完整的 CRS 约需 0.1 秒。

| `build` | 何时构建规则集 | 规则无法编译时 |
|---|---|---|
| `async` | 在后台构建，worker 继续处理请求。规则集构建期间（首次以及每次更新后），请求最多等待 `build_timeout`。 | 配置会生效，其请求的错误为 `configure_failed`，并按 `allow_degradation` 处理。 |
| `sync` | 在配置生效之前构建，构建期间 worker 被阻塞。 | worker 中的配置检查失败：更新不会生效，旧版本继续服务；新资源不会加载。同时记录错误日志。 |

Admin API 在保存配置之前会在后台线程中构建其规则集，拒绝无法编译的规则。处理该请求的 worker 随后可以直接使用这个规则集，无需再次构建。

:::note

`directives` 中包含 `$secret://` 或 `$env://` 引用的配置，在两种模式下都会在首个请求时解析引用，再检查并构建规则集。引用无法解析、解析后的指令不被允许或规则无法编译时，其请求的错误为 `configure_failed`，并按 `allow_degradation` 处理。

:::

## 指令

`directives` 会替换默认值，因此调整 CRS 的配置也需要列出默认的指令。指令的顺序有意义：设置和规则按列出的顺序生效。典型配置如下：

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

1. `@coraza.conf-recommended` 设置请求体解析器和参数个数限制。
2. `@crs-setup.conf.example` 设置 CRS 的默认值，其后的 `SecAction` 指令覆盖这些默认值：偏执级别（`tx.blocking_paranoia_level`）、异常分数阈值（`tx.inbound_anomaly_score_threshold`）以及 `crs-setup.conf.example` 中的其他设置。
3. 自定义规则放在 CRS 规则之前，这样 `ctl:ruleRemoveById` 等运行时排除对同一请求的 CRS 规则生效。
4. `@owasp_crs/*.conf` 加载 CRS 规则，也可以只加载其中一部分，例如 `@owasp_crs/REQUEST-942-APPLICATION-ATTACK-SQLI.conf`。
5. 对 CRS 规则的排除放在最后一条 CRS include 之后：`SecRuleRemoveById`、`SecRuleRemoveByTag` 和 `SecRuleUpdateTargetById` 只作用于在它之前加载的规则。Coraza 在 `SecRuleUpdateTargetById` 的一行中遇到单个 ID 后不再解析后面的 ID，因此每个 ID 或 ID 范围各写一行。

插件在指令之后，根据 `max_body_size` 和 `mode` 设置请求体处理、响应体访问、审计日志和规则引擎。指令可以使用：

- `SecRule`、`SecAction`、`SecMarker`、`SecDefaultAction`；
- `SecRuleRemoveById`、`SecRuleRemoveByTag`、`SecRuleRemoveByMsg`、`SecRuleUpdateTargetById`、`SecRuleUpdateTargetByTag`、`SecRuleUpdateTargetByMsg`、`SecRuleUpdateActionById`；
- `SecArgumentsLimit`、`SecRequestBodyJsonDepthLimit`、`SecComponentSignature`；
- `Include` 内置文件：`@coraza.conf-recommended`、`@crs-setup.conf.example` 和 `@owasp_crs/<file>.conf`；
- 以 `#` 开头的注释。

Admin API 拒绝以下指令：

- 不在上述列表中的指令，例如 `SecRuleEngine`（使用 `mode`）、`SecRequestBody*`（使用 `max_body_size`）或 `SecAuditLog`；
- 包含换行符；
- 通过 `ctl:ruleEngine=On`、`ctl:requestBodyAccess` 或 `ctl:requestBodyLimit` 开启规则引擎或修改请求体的处理方式；
- 通过 `ctl:audit*` 或 `ctl:debugLog*` 修改审计日志或调试日志；
- 使用读取文件或访问网络的操作符：`@rbl`、`@inspectFile`、`@pmFromFile`（`@pmf`）、`@ipMatchFromFile`（`@ipMatchF`）、`@validateDTD`、`@validateSchema` 或 `@geoLookup`；
- 使用、移除或修改不小于 2147483000（为插件保留）的规则 ID，或使用名称 `CORAZA_WAF_BUDGET`；
- 在最后一条 `Include @owasp_crs/...` 之前按 ID、标签或消息移除 CRS 规则；
- 没有加载任何规则，或无法编译。

## 变量

插件为每个被检测的请求设置以下变量。这些变量对所有请求都有声明，因此无论是否启用插件，`access_log_format` 都可以使用。

| 名称 | 描述 |
|---|---|
| `coraza_waf_status` | `pass`：没有规则命中。`detected`：至少一条规则命中。`blocked`：`block` 模式下规则中断了请求，请求被拒绝。`error`：请求没有被完整检测，参见 `coraza_waf_error`。插件没有运行时为空。 |
| `coraza_waf_rule_ids` | 命中的规则 ID，以逗号分隔。 |
| `coraza_waf_anomaly_score` | CRS 入站异常分数，大于 0 时设置。 |
| `coraza_waf_matches` | 命中的规则，格式为 JSON 数组，包含每条规则的 ID、严重级别、消息、标签和版本。 |
| `coraza_waf_body` | 请求体的处理结果：`none`（没有请求体，或 `max_body_size` 为 0）、`inspected`、`truncated`（检测了前 `max_body_size` 字节）、`skipped_type`（Coraza 不解析该媒体类型）、`skipped_encoding`（请求体经过压缩）、`skipped_oversize`（请求体超过 `max_body_size`，且其媒体类型不能截断，例如 JSON、XML 或 multipart），或 `error`。 |
| `coraza_waf_limits` | 只检测了一部分的输入，以逗号分隔：`headers`（超过 `max_request_headers_readable`）、`args`（超过 `SecArgumentsLimit`）、`budget`（`timeout` 用完）。 |
| `coraza_waf_error` | 请求没有被完整检测的原因：`module_unavailable`、`configure_failed`、`not_ready`、`runtime_error`、`budget_exhausted` 或 `consumer_scope`（配置在消费者组上）。`monitor` 模式下，当规则本应拦截请求时为 `interruption_suppressed`，例如 CRS 异常分数达到阈值，或 `deny` 规则。 |
| `coraza_waf_tx_id` | Coraza 事务 ID：`request-id` 插件设置了 `$apisix_request_id` 时使用它，否则使用 `$request_id`。 |

## 请求体

插件检测 Coraza 能解析的媒体类型的请求体：`application/x-www-form-urlencoded`、`multipart/form-data`、`application/json`、`application/*+json`、`application/xml`、`text/xml` 和 `application/soap+xml`。没有 `Content-Type`，或 `Content-Type` 格式错误或重复的请求体也会被检测。

插件最多读取请求体的 `max_body_size + 1` 字节，读取来源为内存或 nginx 缓存请求体的临时文件。超过 `max_body_size` 的请求体，在其媒体类型允许时会被截断并检测一部分（`coraza_waf_body` 为 `truncated`）。JSON、XML 和 multipart 请求体不能部分解析，因此会被跳过（`skipped_oversize`）。

请求体不会被解压。`Content-Encoding` 为 `gzip`、`x-gzip`、`deflate`、`br`、`zstd`、`compress` 或 `x-compress` 的请求体会被跳过（`skipped_encoding`）。

跳过或截断请求体不属于检测错误，`allow_degradation` 对其不生效。如需拒绝这类请求，请使用 `client_max_body_size` 或其他插件。

检测耗时主要随请求体中参数的个数增长，而不是随字节数增长。调大 `max_body_size` 时应同时设置 `timeout`。

## Control API

[Control API](../control-api.md) 的 `GET /v1/plugin/coraza-waf/stats` 返回处理该请求的 worker 的统计信息：构建模式、存活的规则集个数和正在构建的规则集个数，以及 Coraza 库的内存和 goroutine。

```shell
curl "http://127.0.0.1:9090/v1/plugin/coraza-waf/stats"
```

```json
{"pid":245397,"build":"async","loaded":true,"rule_sets":1,"held":1,"building":0,"heap_bytes":29192184,"runtime_bytes":50583816,"gc_cycles":10,"goroutines":28,"max_procs":20,"threads":19,"affinity_mismatch":0,"panics":0,"close_errors":0}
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

规则 `942100` 检测到 SQL 注入，`949110` 判定异常分数达到阈值，`980170` 报告分数。`interruption_suppressed` 表示 CRS 本应拦截该请求。

发送带有 JSON 请求体的请求：

```shell
curl -i "http://127.0.0.1:9080/anything" -H "Host: example.com" \
  -H "Content-Type: application/json" -d '{"q":"<script>alert(1)</script>"}'
```

访问日志显示请求体被检测：

```text
127.0.0.1 "POST /anything HTTP/1.1" 200 waf_status=detected rule_ids=941100,941110,941160,941390,949110,980170 score=20 body=inspected error=interruption_suppressed
```

:::note

当 `Host` 请求头是 IP 地址时（例如 `curl http://127.0.0.1:9080`），规则 `920350` 也会命中。

:::

### 调整 CRS 并添加自定义规则

以下示例移除一条产生误报的 CRS 规则，把一个查询参数从 SQL 注入规则中排除，并添加一条自定义规则。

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

发送 `user=admin` 且 `query` 中带有 SQL 注入的请求：

```shell
curl -i "http://127.0.0.1:9080/anything?user=admin&query=1%27%20OR%20%271%27=%271" -H "Host: example.com"
```

访问日志显示只有自定义规则命中：

```text
127.0.0.1 "GET /anything?user=admin&query=1%27%20OR%20%271%27=%271 HTTP/1.1" 200 waf_status=detected rule_ids=10001 score= body=none error=
```

### 拦截攻击

以下示例拒绝被 CRS 或自定义规则中断的请求。建议先在 `monitor` 模式下观察命中情况，并按上例排除误报。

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

发送带有 SQL 注入的请求：

```shell
curl -i "http://127.0.0.1:9080/anything?id=1%27%20OR%20%271%27=%271" -H "Host: example.com"
```

您应该收到 `HTTP/1.1 403 Forbidden` 响应，响应体为 `{"error_msg":"blocked by WAF"}`，请求不会到达上游。访问日志中记录：

```text
127.0.0.1 "GET /anything?id=1%27%20OR%20%271%27=%271 HTTP/1.1" 403 waf_status=blocked rule_ids=942100,949110,980170 score=5 body=none error=
```

拒绝时使用 `rejected_code`，规则的 `status` 动作不生效。`@coraza.conf-recommended` 中的规则会拒绝请求体无法解析（规则 `200002`）或参数过多（规则 `200004` 和 `200005`）的请求。如果客户端会发送这类请求，请用 `SecRuleRemoveById` 移除这些规则。

### 检测失败时拒绝请求

默认情况下，无法完整检测的请求会被放行。如需返回 `503`，请把 `allow_degradation` 设置为 `false`。配合 `timeout`，检测耗时过长的请求也会被拒绝：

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

请根据实际流量的检测耗时设置 `timeout`：检测一个包含 100 个字段的 JSON 请求体约需 10 毫秒。

### 规则集构建完成后再生效

在默认的 `async` 构建模式下，无法编译的规则仍会替换旧版本，配置修正之前其请求的错误为 `configure_failed`。Admin API 会拒绝这类规则，因此只有绕过 Admin API 写入时（例如由其他节点写入或通过引用）它们才会到达 worker。如需保留旧版本，请在 `config.yaml` 中把 `build` 设置为 `sync`，然后 reload APISIX：

```yaml
plugin_attr:
  coraza-waf:
    build: sync
```

在该模式下，worker 构建规则集期间会停止处理请求，构建完整的 CRS 约需 0.1 秒。
