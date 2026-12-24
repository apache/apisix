---
title: serverless
keywords:
  - Apache APISIX
  - API 网关
  - Plugin
  - Serverless
description: serverless-pre-function 和 serverless-post-function 插件支持在 APISIX 的指定阶段动态运行 Lua 函数。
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

<head>
  <link rel="canonical" href="https://docs.api7.ai/hub/serverless-functions" />
</head>

import Tabs from '@theme/Tabs';
import TabItem from '@theme/TabItem';

## 描述

无服务器函数由两个插件组成：`serverless-pre-function` 和 `serverless-post-function`。这些插件支持在[执行阶段](../terminology/plugin.md#plugins-execution-lifecycle)的开始和结束时执行用户定义的逻辑。

## 属性

| 名称      | 类型          | 必选项 | 默认值   | 有效值                                                                       | 描述                                                                            |
| --------- | ------------- | ----- | -------- | ---------------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| phase     | string        | 否    | "access" | ["rewrite", "access", "header_filter", "body_filter", "log", "before_proxy"] | 插件执行函数的阶段。                                           |
| functions | array[string] | 是    |          |                                                                              | 按顺序执行的函数列表。                                                          |

## 编写函数的提示

`functions` 数组中的每一项都是一段 Lua 代码。每段代码都必须返回一个函数。插件加载这段代码以获取函数，然后在指定阶段调用该函数。

这段代码可以先初始化局部变量。例如，以下函数会记录调用次数并将其写入错误日志。

```lua
local count = 0
return function()
    count = count + 1
    ngx.log(ngx.WARN, "worker ", ngx.worker.id(), " function calls: ", count)
end
```

每个 worker 都有独立的计数器。worker 重新加载函数或重启时，计数器会重置。

以下代码返回的是数字，插件会拒绝该配置。

```lua
local count = 1
return count
```

### 提前返回响应

在 `rewrite`、`access` 或 `before_proxy` 阶段，函数可以返回 HTTP 状态码和响应体，在请求转发到上游之前结束请求。如果函数没有返回值，插件会继续执行列表中的下一个函数。

在同时允许 `GET` 和 `POST` 请求的测试路由上，为 `serverless-pre-function` 插件添加以下配置。

```json
{
  "phase": "access",
  "functions": [
    "return function() if ngx.var.request_method == \"POST\" then return 403, \"POST is disabled\" end end",
    "return function() ngx.log(ngx.WARN, \"continued request\") end"
  ]
}
```

向该路由发送以下两个请求。请将示例 URL 替换为测试路由的地址。

```shell
ROUTE_URL="http://127.0.0.1:9080/anything/early-response"
curl -i -X POST "$ROUTE_URL"
curl -i "$ROUTE_URL"
```

- 对于 `POST` 请求，APISIX 返回状态码 `403` 和响应体 `POST is disabled`，跳过第二个函数，且不会将请求转发到上游。
- 对于 `GET` 请求，第二个函数会以 `warn` 级别将 `continued request` 写入错误日志，随后 APISIX 继续处理请求。

在 `header_filter`、`body_filter` 和 `log` 阶段，返回状态码和响应体会跳过本次调用中同一列表的后续函数，但不会发送新的 HTTP 响应。

## 示例

:::note

你可以这样从 `config.yaml` 中获取 `admin_key` 并存入环境变量：

```bash
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
```

请在独立的 APISIX 测试实例上运行 ADC 示例。每次执行 `adc sync` 前，先运行 `adc diff -f adc.yaml`，检查是否有意外的变更或删除操作。如果后续步骤依赖前面创建的资源，请在 `adc.yaml` 中保留这些资源。

:::

以下示例演示如何在不同场景中配置 `serverless-pre-function` 和 `serverless-post-function` 插件。

### 在阶段前后记录信息

以下示例演示如何配置 serverless 插件，在 `rewrite` [阶段](../terminology/plugin.md#plugins-execution-lifecycle)之前和之后执行自定义逻辑，将信息记录到错误日志中。

创建如下路由：

<Tabs
groupId="api"
defaultValue="admin-api"
values={[
{label: 'Admin API', value: 'admin-api'},
{label: 'ADC', value: 'adc'},
{label: 'Ingress Controller', value: 'aic'}
]}>

<TabItem value="admin-api">

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "serverless-pre-route",
    "uri": "/anything",
    "plugins": {
      "serverless-pre-function": {
        "phase": "rewrite",
        "functions" : [
          "return function() ngx.log(ngx.ERR, \"serverless pre function\"); end"
        ]
      },
      "serverless-post-function": {
        "phase": "rewrite",
        "functions" : [
          "return function(conf, ctx) ngx.log(ngx.ERR, \"match uri \", ctx.curr_req_matched and ctx.curr_req_matched._path); end"
        ]
      }
    },
    "upstream": {
      "type": "roundrobin",
      "nodes": {
        "httpbin.org:80": 1
      }
    }
  }'
```

</TabItem>

<TabItem value="adc">

```yaml title="adc.yaml"
services:
  - name: httpbin
    routes:
      - name: serverless-pre-route
        uris:
          - /anything
        plugins:
          serverless-pre-function:
            phase: rewrite
            functions:
              - |
                return function()
                  ngx.log(ngx.ERR, "serverless pre function")
                end
          serverless-post-function:
            phase: rewrite
            functions:
              - |
                return function(conf, ctx)
                  ngx.log(ngx.ERR, "match uri ", ctx.curr_req_matched and ctx.curr_req_matched._path)
                end
    upstream:
      type: roundrobin
      nodes:
        - host: httpbin.org
          port: 80
          weight: 1
```

同步配置到网关：

```shell
adc sync -f adc.yaml
```

</TabItem>

<TabItem value="aic">

<Tabs
groupId="k8s-api"
defaultValue="gateway-api"
values={[
{label: 'Gateway API', value: 'gateway-api'},
{label: 'APISIX CRD', value: 'apisix-crd'}
]}>

<TabItem value="gateway-api">

```yaml title="serverless-functions-ic.yaml"
apiVersion: v1
kind: Service
metadata:
  namespace: aic
  name: httpbin-external-domain
spec:
  type: ExternalName
  externalName: httpbin.org
---
apiVersion: apisix.apache.org/v1alpha1
kind: PluginConfig
metadata:
  namespace: aic
  name: serverless-functions-plugin-config
spec:
  plugins:
    - name: serverless-pre-function
      config:
        phase: rewrite
        functions:
          - |
            return function()
              ngx.log(ngx.ERR, "serverless pre function")
            end
    - name: serverless-post-function
      config:
        phase: rewrite
        functions:
          - |
            return function(conf, ctx)
              ngx.log(ngx.ERR, "match uri ", ctx.curr_req_matched and ctx.curr_req_matched._path)
            end
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  namespace: aic
  name: serverless-pre-route
spec:
  parentRefs:
    - name: apisix
  rules:
    - matches:
        - path:
            type: Exact
            value: /anything
      filters:
        - type: ExtensionRef
          extensionRef:
            group: apisix.apache.org
            kind: PluginConfig
            name: serverless-functions-plugin-config
      backendRefs:
        - name: httpbin-external-domain
          port: 80
```

</TabItem>

<TabItem value="apisix-crd">

```yaml title="serverless-functions-ic.yaml"
apiVersion: apisix.apache.org/v2
kind: ApisixUpstream
metadata:
  namespace: aic
  name: httpbin-external-domain
spec:
  ingressClassName: apisix
  externalNodes:
  - type: Domain
    name: httpbin.org
---
apiVersion: apisix.apache.org/v2
kind: ApisixRoute
metadata:
  namespace: aic
  name: serverless-pre-route
spec:
  ingressClassName: apisix
  http:
    - name: serverless-pre-route
      match:
        paths:
          - /anything
      upstreams:
        - name: httpbin-external-domain
      plugins:
        - name: serverless-pre-function
          config:
            phase: rewrite
            functions:
              - |
                return function()
                  ngx.log(ngx.ERR, "serverless pre function")
                end
        - name: serverless-post-function
          config:
            phase: rewrite
            functions:
              - |
                return function(conf, ctx)
                  ngx.log(ngx.ERR, "match uri ", ctx.curr_req_matched and ctx.curr_req_matched._path)
                end
```

</TabItem>

</Tabs>

应用配置：

```shell
kubectl apply -f serverless-functions-ic.yaml
```

</TabItem>

</Tabs>

向路由发送请求：

```shell
curl -i "http://127.0.0.1:9080/anything"
```

你应该会收到 `HTTP/1.1 200 OK` 响应，并在错误日志中看到以下条目：

```text
2024/05/09 15:07:09 [error] 51#51: *3963 [lua] [string "return function() ngx.log(ngx.ERR, "serverles..."]:1: func(): serverless pre function, client: 172.21.0.1, server: _, request: "GET /anything HTTP/1.1", host: "127.0.0.1:9080"
2024/05/09 15:16:58 [error] 50#50: *9343 [lua] [string "return function(conf, ctx) ngx.log(ngx.ERR, "..."]:1: func(): match uri /anything, client: 172.21.0.1, server: _, request: "GET /anything HTTP/1.1", host: "127.0.0.1:9080"
```

第一条记录由 pre-function 添加，第二条记录由 post-function 添加。

### 修改请求头

以下示例在代理请求前替换一个请求头并删除另一个请求头。同一阶段的 post-function 读取替换后的值，并将其复制到用于验证的请求头中。通过该示例可以验证后续插件和上游接收到的请求状态均已更新。

<Tabs
groupId="api"
defaultValue="admin-api"
values={[
{label: 'Admin API', value: 'admin-api'},
{label: 'ADC', value: 'adc'},
{label: 'Ingress Controller', value: 'aic'}
]}>

<TabItem value="admin-api">

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "serverless-request-headers",
    "uri": "/headers",
    "plugins": {
      "serverless-pre-function": {
        "phase": "rewrite",
        "functions": [
          "return function(conf, ctx) local core = require(\"apisix.core\"); core.request.set_header(ctx, \"X-Request-Source\", \"gateway\"); core.request.set_header(ctx, \"X-Legacy-Token\", nil) end"
        ]
      },
      "serverless-post-function": {
        "phase": "rewrite",
        "functions": [
          "return function(conf, ctx) local core = require(\"apisix.core\"); local source = core.request.header(ctx, \"X-Request-Source\"); core.request.set_header(ctx, \"X-Observed-Request-Source\", source) end"
        ]
      }
    },
    "upstream": {
      "type": "roundrobin",
      "nodes": {
        "httpbin.org:80": 1
      }
    }
  }'
```

</TabItem>

<TabItem value="adc">

```yaml title="adc.yaml"
services:
  - name: serverless-request-headers
    labels:
      docs-example: serverless-functions
    routes:
      - name: serverless-request-headers
        uris:
          - /headers
        plugins:
          serverless-pre-function:
            phase: rewrite
            functions:
              - |
                return function(conf, ctx)
                  local core = require("apisix.core")
                  core.request.set_header(ctx, "X-Request-Source", "gateway")
                  core.request.set_header(ctx, "X-Legacy-Token", nil)
                end
          serverless-post-function:
            phase: rewrite
            functions:
              - |
                return function(conf, ctx)
                  local core = require("apisix.core")
                  local source = core.request.header(ctx, "X-Request-Source")
                  core.request.set_header(ctx, "X-Observed-Request-Source", source)
                end
    upstream:
      type: roundrobin
      nodes:
        - host: httpbin.org
          port: 80
          weight: 1
```

将配置同步到 APISIX：

```shell
adc sync -f adc.yaml
```

</TabItem>

<TabItem value="aic">

<Tabs
groupId="k8s-api"
defaultValue="gateway-api"
values={[
{label: 'Gateway API', value: 'gateway-api'},
{label: 'APISIX CRD', value: 'apisix-crd'}
]}>

<TabItem value="gateway-api">

```yaml title="serverless-request-headers-ic.yaml"
apiVersion: v1
kind: Service
metadata:
  namespace: aic
  name: httpbin-external-domain
spec:
  type: ExternalName
  externalName: httpbin.org
---
apiVersion: apisix.apache.org/v1alpha1
kind: PluginConfig
metadata:
  namespace: aic
  name: serverless-request-headers
spec:
  plugins:
    - name: serverless-pre-function
      config:
        phase: rewrite
        functions:
          - |
            return function(conf, ctx)
              local core = require("apisix.core")
              core.request.set_header(ctx, "X-Request-Source", "gateway")
              core.request.set_header(ctx, "X-Legacy-Token", nil)
            end
    - name: serverless-post-function
      config:
        phase: rewrite
        functions:
          - |
            return function(conf, ctx)
              local core = require("apisix.core")
              local source = core.request.header(ctx, "X-Request-Source")
              core.request.set_header(ctx, "X-Observed-Request-Source", source)
            end
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  namespace: aic
  name: serverless-request-headers
spec:
  parentRefs:
    - name: apisix
  rules:
    - matches:
        - path:
            type: Exact
            value: /headers
      filters:
        - type: ExtensionRef
          extensionRef:
            group: apisix.apache.org
            kind: PluginConfig
            name: serverless-request-headers
      backendRefs:
        - name: httpbin-external-domain
          port: 80
```

</TabItem>

<TabItem value="apisix-crd">

```yaml title="serverless-request-headers-ic.yaml"
apiVersion: apisix.apache.org/v2
kind: ApisixUpstream
metadata:
  namespace: aic
  name: httpbin-external-domain
spec:
  ingressClassName: apisix
  externalNodes:
  - type: Domain
    name: httpbin.org
---
apiVersion: apisix.apache.org/v2
kind: ApisixRoute
metadata:
  namespace: aic
  name: serverless-request-headers
spec:
  ingressClassName: apisix
  http:
    - name: serverless-request-headers
      match:
        paths:
          - /headers
      upstreams:
        - name: httpbin-external-domain
      plugins:
        - name: serverless-pre-function
          enable: true
          config:
            phase: rewrite
            functions:
              - |
                return function(conf, ctx)
                  local core = require("apisix.core")
                  core.request.set_header(ctx, "X-Request-Source", "gateway")
                  core.request.set_header(ctx, "X-Legacy-Token", nil)
                end
        - name: serverless-post-function
          enable: true
          config:
            phase: rewrite
            functions:
              - |
                return function(conf, ctx)
                  local core = require("apisix.core")
                  local source = core.request.header(ctx, "X-Request-Source")
                  core.request.set_header(ctx, "X-Observed-Request-Source", source)
                end
```

</TabItem>

</Tabs>

应用配置：

```shell
kubectl apply -f serverless-request-headers-ic.yaml
```

</TabItem>

</Tabs>

pre-function 使用 `core.request.set_header(ctx, name, value)` 保持请求头与 APISIX 上下文缓存一致。将值设置为 `nil` 可以删除请求头。post-function 随后在 `rewrite` 阶段运行，读取更新后的 `X-Request-Source` 值，并将其复制到 `X-Observed-Request-Source`。

发送带有将被 pre-function 删除的请求头的请求：

```shell
curl -s "http://127.0.0.1:9080/headers" \
  -H "X-Request-Source: client" \
  -H "X-Legacy-Token: must-not-reach-upstream" \
  | jq '{
      request_source: .headers["X-Request-Source"],
      observed_request_source: .headers["X-Observed-Request-Source"],
      legacy_token: .headers["X-Legacy-Token"]
    }'
```

你应该会收到以下响应：

```json
{
  "request_source": "gateway",
  "observed_request_source": "gateway",
  "legacy_token": null
}
```

相同的 `request_source` 和 `observed_request_source` 值表明 post-function 读取到了更新后的请求状态。`null` 表明被删除的请求头没有到达上游。

`X-Forwarded-For` 是特殊情况。APISIX 在将该请求头代理到上游时会追加连接地址，而 [`apisix.trusted_addresses` 配置](real-ip.md#信任转发的客户端信息)可以在插件运行前丢弃传入的地址链。请根据部署版本和信任配置检查上游收到的完整值。在 serverless 函数中应使用请求头 API，而不是生成的 NGINX 变量。
