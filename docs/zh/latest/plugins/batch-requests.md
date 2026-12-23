---
title: batch-requests
keywords:
  - Apache APISIX
  - API 网关
  - Plugin
  - Batch Requests
description: 本文介绍了关于 Apache APISIX `batch-request` 插件的基本信息及使用方法。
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

在启用 `batch-requests` 插件后，用户可以通过将多个请求组装成一个请求的形式，把请求发送给网关，网关会从请求体中解析出对应的请求，再分别封装成独立的请求，以 [HTTP pipeline](https://en.wikipedia.org/wiki/HTTP_pipelining) 的方式代替用户向网关自身再发起多个 HTTP 请求，经历路由匹配，转发到对应上游等多个阶段，合并结果后再返回客户端。

![batch-request](https://static.apiseven.com/uploads/2023/06/27/ATzEuOn4_batch-request.png)

在客户端需要访问多个 API 的情况下，这将显著提高性能。

:::note

管道中的每个请求都会继承外层请求头，但会跳过 `Expect`、`Transfer-Encoding` 和以 `Content-` 开头的请求头（如 `Content-Type`）。APISIX 会对每个请求分别执行路由匹配和认证。

如果原始请求的请求头与插件中配置的请求头冲突，则以插件中配置的请求头优先（配置文件中指定的 real_ip_header 除外）。HTTP 客户端根据每项请求的正文确定其消息边界。APISIX 会忽略批次公共请求头或单项请求头中的 `Content-Length`、`Transfer-Encoding` 和 `Expect`。外层请求仍可使用 `Expect: 100-continue`。

:::

## 属性

无。

## 接口

该插件会增加 `/apisix/batch-requests` 接口。

:::note

你需要通过 [public-api](../../../zh/latest/plugins/public-api.md) 插件来暴露它。

如果将该接口暴露给不受信任的客户端，请在其路由上配置认证插件和限流插件（如 [limit-count](./limit-count.md)）。管道中的每个请求都会像普通请求一样进行路由匹配，因此指向批量请求接口自身的请求也会再次经过该路由及其插件。

:::

## 启用插件

该插件默认是禁用状态，你可以在配置文件（`./conf/config.yaml`）添加如下配置启用 `batch-requests` 插件：

```yaml title="conf/config.yaml"
plugins:
  - ...
  - batch-requests
```

## 配置插件

默认情况下，可以发送到 `/apisix/batch-requests` 的最大请求体和每个 pipeline 请求的最大响应体均为 1 MiB，单个 pipeline 的响应体总大小上限为 10 MiB，单个 pipeline 中所有请求的请求头和查询字符串的总大小上限为 64 MiB。你可以通过 `/apisix/admin/plugin_metadata/batch-requests` 更改这些全局插件元数据配置：

:::note

您可以这样从 `config.yaml` 中获取 `admin_key` 并存入环境变量：

```bash
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
```

:::

```shell
curl http://127.0.0.1:9180/apisix/admin/plugin_metadata/batch-requests \
-H "X-API-KEY: $admin_key" -X PUT -d '
{
    "max_body_size": 4194304,
    "max_response_body_size": 2097152,
    "max_response_body_size_total": 20971520
}'
```

这些元数据配置在全局范围内生效，并应用于 `batch-requests` 插件处理的所有请求。

## 元数据

| 名称                         | 类型    | 必选项 | 默认值   | 有效值   | 描述                                             |
| ---------------------------- | ------- | ------ | -------- | -------- | ------------------------------------------------ |
| max_body_size                | integer | 是     | 1048576  | [1, ...] | 请求体的最大大小，单位：bytes。                  |
| max_pipeline_items           | integer | 是     | 1000     | [1, ...] | 单个 pipeline 中允许的最大请求数量。             |
| max_request_header_size_total | integer | 否    | 67108864 | [1, ...] | 单个 pipeline 中所有请求的请求头和查询字符串的最大总大小，单位：bytes。参见[请求头和查询字符串的总大小](#请求头和查询字符串的总大小)。 |
| max_response_body_size       | integer | 否     | 1048576  | [1, ...] | 每个 pipeline 请求的最大响应体大小，单位：bytes。 |
| max_response_body_size_total | integer | 否     | 10485760 | [1, ...] | 单个 pipeline 的最大响应体总大小，单位：bytes。  |

### 请求头和查询字符串的总大小

APISIX 会将批次级别的 `headers` 和 `query`，以及从外层请求继承的请求头，应用到 pipeline 中的每个请求，因此它们的总大小会随请求数量增长。

`max_request_header_size_total` 限制 pipeline 中所有请求最终携带的请求头和查询字符串的总大小，包括各个请求自身设置的部分。每个请求头或查询参数按其名称与值的长度之和再加 4 字节计算。如果批量请求超出该限制，APISIX 会返回 `400`，且不会发送 pipeline 中的任何请求。

在 NGINX 默认配置下，APISIX 对每个请求最多接受约 33 KB 的请求头，每个连接最多处理 1000 个请求，因此 APISIX 能够完整处理的批量请求不会达到默认上限。如果你调大了 NGINX 的限制，例如 `large_client_header_buffers` 或 `keepalive_requests`，可能也需要调大 `max_request_header_size_total`。

## 请求和响应格式

该插件会为 `apisix` 创建一个 `/apisix/batch-requests` 的接口，用来处理批量请求。

### 请求参数

| 参数名   | 类型                                 | 必选项 | 默认值 |  描述                             |
| -------- |------------------------------------| ------ | ------ |  -------------------------------- |
| query    | object                             | 否     |        | 给所有请求都携带的 `query string`。 |
| headers  | object                             | 否     |        | 给所有请求都携带的 `header`。       |
| timeout  | number                             | 否     | 30000  | 聚合请求的超时时间，单位为 `ms`。    |
| pipeline | array[[HttpRequest](#httprequest)] | 是     |        | HTTP 请求的详细信息。               |

#### HttpRequest

| 参数名      | 类型    | 必选项    | 默认值  | 有效值                                                                            | 描述                                                                  |
| ---------- | ------- | -------- | ------- | -------------------------------------------------------------------------------- | --------------------------------------------------------------------- |
| version    | string  | 否       | 1.1     | [1.0, 1.1]                                                                       | 请求所使用的 HTTP 协议版本。                                              |
| method     | string  | 否       | GET     | ["GET", "POST", "PUT", "DELETE", "PATCH", "HEAD", "OPTIONS", "CONNECT", "TRACE"] | 请求使用的 HTTP 方法。                                                   |
| query      | object  | 否       |         |                                                                                  | 独立请求所携带的 `query string`, 如果 `Key` 和全局的有冲突，以此设置为主。 |
| headers    | object  | 否       |         |                                                                                  | 独立请求所携带的 `header`, 如果 `Key` 和全局的有冲突，以此设置为主。       |
| path       | string  | 是       |         |                                                                                  | HTTP 请求路径。                                                        |
| body       | string  | 否       |         |                                                                                  | HTTP 请求体。                                                          |
| ssl_verify | boolean | 否       | false   |                                                                                  | 验证 SSL 证书与主机名是否匹配。                                          |

### 响应参数

返回值是一个 [HttpResponse](#httpresponse) 的`数组`。

#### HttpResponse

| 参数名   | 类型    | 描述                 |
| ------- | ------- | ------------------- |
| status  | integer | HTTP 请求的状态码。   |
| reason  | string  | HTTP 请求的返回信息。 |
| body    | string  | HTTP 请求的响应体。   |
| headers | object  | HTTP 请求的响应头。   |

## 修改自定义 URI

你可以通过 [public-api](../../../en/latest/plugins/public-api.md) 插件设置自定义 URI。

只需要在创建路由时设置所需的 URI 并更改 `public-api` 插件的配置：

```shell
curl http://127.0.0.1:9180/apisix/admin/routes/br \
-H "X-API-KEY: $admin_key" -X PUT -d '
{
    "uri": "/batch-requests",
    "plugins": {
        "public-api": {
            "uri": "/apisix/batch-requests"
        }
    }
}'
```

## 测试插件

首先，你需要为 `batch-requests` 插件的 API 创建一个路由，它将使用 [public-api](../../../en/latest/plugins/public-api.md) 插件。

```shell
curl http://127.0.0.1:9180/apisix/admin/routes/1 \
-H "X-API-KEY: $admin_key" -X PUT -d '
{
    "uri": "/apisix/batch-requests",
    "plugins": {
        "public-api": {}
    }
}'
```

之后，你就可以将要访问的请求信息传到网关的批量请求接口（`/apisix/batch-requests`）了，网关会以 [http pipeline](https://en.wikipedia.org/wiki/HTTP_pipelining) 的方式自动帮你完成请求。

```shell
curl --location --request POST 'http://127.0.0.1:9080/apisix/batch-requests' \
--header 'Content-Type: application/json' \
--data '{
    "headers": {
        "Content-Type": "application/json",
        "admin-jwt":"xxxx"
    },
    "timeout": 500,
    "pipeline": [
        {
            "method": "POST",
            "path": "/community.GiftSrv/GetGifts",
            "body": "test"
        },
        {
            "method": "POST",
            "path": "/community.GiftSrv/GetGifts",
            "body": "test2"
        }
    ]
}'
```

正常返回结果如下：

```json
[
  {
    "status": 200,
    "reason": "OK",
    "body": "{\"ret\":500,\"msg\":\"error\",\"game_info\":null,\"gift\":[],\"to_gets\":0,\"get_all_msg\":\"\"}",
    "headers": {
      "Connection": "keep-alive",
      "Date": "Sat, 11 Apr 2020 17:53:20 GMT",
      "Content-Type": "application/json",
      "Content-Length": "81",
      "Server": "APISIX web server"
    }
  },
  {
    "status": 200,
    "reason": "OK",
    "body": "{\"ret\":500,\"msg\":\"error\",\"game_info\":null,\"gift\":[],\"to_gets\":0,\"get_all_msg\":\"\"}",
    "headers": {
      "Connection": "keep-alive",
      "Date": "Sat, 11 Apr 2020 17:53:20 GMT",
      "Content-Type": "application/json",
      "Content-Length": "81",
      "Server": "APISIX web server"
    }
  }
]
```

## 删除插件

如果你想禁用插件，可以将 `batch-requests` 从配置文件中的插件列表删除，重新加载 APISIX 后即可生效。

```yaml title="conf/config.yaml"
plugins:    # plugin list
  - ...
```
