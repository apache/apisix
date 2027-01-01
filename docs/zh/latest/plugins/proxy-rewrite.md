---
title: proxy-rewrite
keywords:
  - Apache APISIX
  - API 网关
  - Plugin
  - Proxy Rewrite
  - proxy-rewrite
description: proxy-rewrite 插件支持重写 APISIX 转发到上游服务的请求。使用此插件，你可以修改 HTTP 方法、请求目标上游地址、请求标头等。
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
  <link rel="canonical" href="https://docs.api7.ai/hub/proxy-rewrite" />
</head>

## 描述

`proxy-rewrite` 插件支持重写 APISIX 转发到上游服务的请求。使用此插件，你可以修改 HTTP 方法、请求目标上游地址、请求标头等。

## 属性

| 名称 | 类型 | 必需 | 默认值 | 有效值 | 描述 |
|-----------------------------|-----------|----------|---------|------------------------------------------------------------------------------------------------------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| uri | string | 否 | | | 新的上游 URI 路径。值支持 [NGINX 变量](https://nginx.org/en/docs/http/ngx_http_core_module.html)。例如，`$arg_name`。 |
| method | string | 否 | | ["GET", "POST", "PUT", "HEAD", "DELETE", "OPTIONS", "MKCOL", "COPY", "MOVE", "PROPFIND", "LOCK", "UNLOCK", "PATCH", "TRACE"] | 要使用的重写请求的 HTTP 方法。 |
| regex_uri | array[string] | 否 | | | 用正则表达式匹配客户端请求的 URI 路径，并生成转发给上游的新路径。同时配置 `uri` 和 `regex_uri` 时，以 `uri` 为准。在同一个数组中依次填写正则表达式及其替换值。插件按顺序匹配，使用第一个匹配的表达式及其替换值。例如，配置 `["^/test/(.*)/(.*)", "/$1-$2", "^/other/(.*)", "/other"]` 后，`/test/user/agent` 会被重写为 `/user-agent`，`/other/hello` 会被重写为 `/other`。如果所有表达式都不匹配，插件会保留当前 URI，继续按已选中的路由转发请求，不会因此报错。 |
| host | string | 否 | | | 设置 [`Host`](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Host) 请求标头。|
| headers | object | 否 | | | 要执行的标头操作。可以设置为动作动词 `add`、`remove` 和/或 `set` 的对象；或由要 `set` 的标头组成的对象。当配置了多个动作动词时，动作将按照 `add`、`set`、`remove` 的顺序执行。对于同名标头，`set` 会覆盖 `add` 添加的值，`remove` 会在这两个操作之后删除该标头。|
| headers.add | object | 否 | | | 要附加到请求的标头。如果请求中已经存在该标头，插件会追加配置值。值可以是常量、一个或多个 [NGINX 变量](https://nginx.org/en/docs/http/ngx_http_core_module.html)，或者 `$1-$2-$3` 等 `regex_uri` 捕获结果。值也可以是数组；插件会分别解析每个元素，并按数组顺序将其追加为单独的标头行。APISIX 3.18.0 及后续版本支持数组值。|
| headers.set | object | 否 | | | 要在请求中设置的标头。如果请求中已经存在该标头，插件会覆盖原有值。值可以是常量、一个或多个 [NGINX 变量](https://nginx.org/en/docs/http/ngx_http_core_module.html)，或者 `$1-$2-$3` 等 `regex_uri` 捕获结果。值也可以是数组；插件会分别解析每个元素，并用按数组顺序生成的多个标头行替换原有值。APISIX 3.18.0 及后续版本支持数组值。请勿使用此字段设置 `Host`。|
| headers.remove | array[string] | 否 | | | 从请求中删除的标头。
| args | object | 否 | | | 非空对象，至少配置 `add`、`set`、`remove` 中的一项。对已构造完成的上游 query 按 `add`、`set`、`remove` 的固定顺序执行操作。 |
| args.add | object | 否 | | | 非空对象，参数名为非空字符串。值支持字符串、数字或由字符串和数字组成的非空数组。保留已有值并追加配置值，不去重；参数不存在时创建。 |
| args.set | object | 否 | | | 支持与 `args.add` 相同的值类型。替换指定参数的全部同名值，不存在时创建，未指定的参数保留。空字符串生成 `name=`，不表示删除参数。 |
| args.remove | array[string] | 否 | | | 非空数组，每项为非空字符串参数名。删除该名称的全部值，不存在时不操作。 |
| use_real_request_uri_unsafe | boolean | 否 | false | | 如果为 True，则绕过 URI 规范化并允许完整的原始请求 URI。启用此选项被视为不安全。|

## 改写 Query 参数

在路由的 `plugins` 对象中配置以下片段：

```json
{
  "proxy-rewrite": {
    "args": {
      "add": {"tag": ["b", "c"]},
      "set": {"page": "1"},
      "remove": ["token"]
    }
  }
}
```

请求 `/demo?tag=a&page=2&page=3&token=tmp` 的上游参数等价于 `/demo?tag=a&tag=b&tag=c&page=1`。

参数名区分大小写，按 URL 解码后的名称匹配。同名参数的已有值保持顺序，追加值按配置数组顺序放在已有值之后。使用数组设置参数会替换该名称的整个值列表。数组编码为重复的 query 参数，不会编码成 JSON 或逗号分隔的字符串。不同参数名之间可能重新排序，原始百分号编码形式不保证保留。

配置值按常量处理，不展开变量或模板。允许空字符串，不支持空数组、布尔值、null、对象或嵌套数组作为配置值。向已有的无等号参数（如 `flag`）追加时，会保留其原有形式。删除操作按名称处理，不支持按值或数组下标删除。

参数操作在现有 URI 改写完成后、header 改写前执行。同名参数的 `set` 覆盖 `add`，`remove` 最后删除。不配置 `args` 时保持原有 URI 处理逻辑，不对 query 解码再编码。

## 示例

下面的示例说明如何在不同场景中在路由上配置 `proxy-rewrite`。

:::note

你可以这样从 `config.yaml` 中获取 `admin_key` 并存入环境变量：

```bash
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
```

:::

### 重写主机标头

以下示例演示了如何修改请求中的 `Host` 标头。请注意，你不应使用 `headers.set` 来设置 `Host` 标头。

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "proxy-rewrite-route",
    "methods": ["GET"],
    "uri": "/headers",
    "plugins": {
      "proxy-rewrite": {
        "host": "myapisix.demo"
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

向 `/headers` 发送请求以检查发送到上游的所有请求标头：

```shell
curl "http://127.0.0.1:9080/headers"
```

你应该看到类似于以下内容的响应：

```text
{
  "headers": {
    "Accept": "*/*",
    "Host": "myapisix.demo",
    "User-Agent": "curl/8.2.1",
    "X-Amzn-Trace-Id": "Root=1-64fef198-29da0970383150175bd2d76d",
    "X-Forwarded-Host": "127.0.0.1"
  }
}
```

### 重写 URI 并设置标头

以下示例重写上游 URI 并设置请求标头。标量值会设置一个标头行，数组值会按数组顺序设置多个同名标头行。在本例中，`X-Api-Engine` 仍为标量，而 `X-Api-Version` 会用两个值替换客户端传入的值。

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "proxy-rewrite-route",
    "methods": ["GET"],
    "uri": "/",
    "plugins": {
      "proxy-rewrite": {
        "uri": "/anything",
        "headers": {
          "set": {
            "X-Api-Version": [
              "v1",
              "v2"
            ],
            "X-Api-Engine": "apisix"
          }
        }
      }
    },
    "upstream": {
      "type": "roundrobin",
      "nodes": {
        "httpbingo.org:80": 1
      }
    }
  }'
```

发送请求以验证：

```shell
curl "http://127.0.0.1:9080/" -H "X-Api-Version: client"
```

你应该看到类似于以下内容的响应：

```json
{
  "headers": {
    "X-Api-Engine": [
      "apisix"
    ],
    "X-Api-Version": [
      "v1",
      "v2"
    ]
  }
}
```

插件会按配置顺序发送两个 `X-Api-Version` 标头行。由于 `headers.set` 会替换原有值，请求中的 `client` 不会保留。标量配置 `X-Api-Engine` 仍只设置一个标头行。

### 重写 URI 并附加标头

以下示例重写请求上游 URI 并附加其他标头值。如果客户端请求中存在相同标头，插件会保留传入值，并按数组顺序将每个配置元素追加为单独的标头行。

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "proxy-rewrite-route",
    "methods": ["GET"],
    "uri": "/",
    "plugins": {
      "proxy-rewrite": {
        "uri": "/anything",
        "headers": {
          "add": {
            "X-Api-Version": [
              "v1",
              "v2"
            ],
            "X-Api-Engine": "apisix"
          }
        }
      }
    },
    "upstream": {
      "type": "roundrobin",
      "nodes": {
        "httpbingo.org:80": 1
      }
    }
  }'
```

发送请求以验证：

```shell
curl "http://127.0.0.1:9080/" -H "X-Api-Version: client"
```

你应该会看到类似以下内容的响应：

```json
{
  "headers": {
    "X-Api-Engine": [
      "apisix"
    ],
    "X-Api-Version": [
      "client",
      "v1",
      "v2"
    ]
  }
}
```

请求中的 `client` 值会被保留，后面依次是配置的 `v1` 和 `v2`。标量配置 `X-Api-Engine` 会添加一个标头行。

### 删除现有标头

以下示例演示了如何删除现有标头 `User-Agent`。

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "proxy-rewrite-route",
    "methods": ["GET"],
    "uri": "/headers",
    "plugins": {
      "proxy-rewrite": {
        "headers": {
          "remove":[
            "User-Agent"
          ]
        }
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

发送请求来验证指定的标头是否被删除：

```shell
curl "http://127.0.0.1:9080/headers"
```

你应该看到类似以下的响应，其中 `User-Agen` 标头已被移除：

```text
{
  "headers": {
    "Accept": "*/*",
    "Host": "httpbin.org",
    "X-Amzn-Trace-Id": "Root=1-64fef302-07f2b13e0eb006ba776ad91d",
    "X-Forwarded-Host": "127.0.0.1"
  }
}
```

### 使用 RegEx 重写 URI

以下示例演示了如何解析原始上游 URI 路径中的文本并使用它们组成新的上游 URI 路径。在此示例中，APISIX 配置为将所有请求从 `/test/user/agent` 转发到 `/user-agent`。

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "proxy-rewrite-route",
    "uri": "/test/*",
    "plugins": {
      "proxy-rewrite": {
        "regex_uri": ["^/test/(.*)/(.*)", "/$1-$2"]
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

发送请求到 `/test/user/agent`，检查是否被重定向到 `/user-agent`：

```shell
curl "http://127.0.0.1:9080/test/user/agent"
```

你应该会看到类似以下内容的响应：

```text
{
  "user-agent": "curl/8.2.1"
}
```

### 添加 URL 参数

以下示例演示了如何向请求添加 URL 参数。

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "proxy-rewrite-route",
    "methods": ["GET"],
    "uri": "/get",
    "plugins": {
      "proxy-rewrite": {
        "uri": "/get?arg1=apisix&arg2=plugin"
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

发送请求来验证 URL 参数是否也转发给了上游：

```shell
curl "http://127.0.0.1:9080/get"
```

你应该会看到类似以下内容的响应：

```text
{
  "args": {
    "arg1": "apisix",
    "arg2": "plugin"
  },
  "headers": {
    "Accept": "*/*",
    "Host": "127.0.0.1",
    "User-Agent": "curl/8.2.1",
    "X-Amzn-Trace-Id": "Root=1-64fef6dc-2b0e09591db7353a275cdae4",
    "X-Forwarded-Host": "127.0.0.1"
  },
  "origin": "127.0.0.1, 103.248.35.148",
  "url": "http://127.0.0.1/get?arg1=apisix&arg2=plugin"
}
```

### 重写 HTTP 方法

以下示例演示如何将 GET 请求重写为 POST 请求。

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "proxy-rewrite-route",
    "methods": ["GET"],
    "uri": "/get",
    "plugins": {
      "proxy-rewrite": {
        "uri": "/anything",
        "method":"POST"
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

向 `/get` 发送 GET 请求，以验证它是否转换为向 `/anything` 发送 POST 请求：

```shell
curl "http://127.0.0.1:9080/get"
```

你应该会看到类似以下内容的响应：

```text
{
  "args": {},
  "data": "",
  "files": {},
  "form": {},
  "headers": {
    "Accept": "*/*",
    "Host": "127.0.0.1",
    "User-Agent": "curl/8.2.1",
    "X-Amzn-Trace-Id": "Root=1-64fef7de-0c63387645353998196317f2",
    "X-Forwarded-Host": "127.0.0.1"
  },
  "json": null,
  "method": "POST",
  "origin": "::1, 103.248.35.179",
  "url": "http://localhost/anything"
}
```

### 将消费者名称转发到上游

以下示例演示了如何将成功验证的消费者名称转发到上游服务。例如，你将使用 `key-auth` 作为身份验证方法。

创建消费者 `JohnDoe`：

```shell
curl "http://127.0.0.1:9180/apisix/admin/consumers" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "username": "JohnDoe"
  }'
```

为消费者创建 `key-auth` 凭证：

```shell
curl "http://127.0.0.1:9180/apisix/admin/consumers/JohnDoe/credentials" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "cred-john-key-auth",
    "plugins": {
      "key-auth": {
        "key": "john-key"
      }
    }
  }'
```

接下来，创建一个启用密钥认证的路由，配置 `proxy-rewrite` 以将消费者名称添加到标头，并删除认证密钥，以使其对上游服务不可见：

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "consumer-restricted-route",
    "uri": "/get",
    "plugins": {
      "key-auth": {},
      "proxy-rewrite": {
        "headers": {
          "set": {
            "X-Apisix-Consumer": "$consumer_name"
          },
          "remove": [ "Apikey" ]
        }
      }
    },
    "upstream" : {
      "nodes": {
        "httpbin.org":1
      }
    }
  }'
```

以消费者 `JohnDoe` 的身份向路由发送请求：

```shell
curl -i "http://127.0.0.1:9080/get" -H 'apikey: john-key'
```

你应该收到一个包含以下主体的 `HTTP/1.1 200 OK` 响应：

```text
{
  "args": {},
  "headers": {
    "Accept": "*/*",
    "Host": "127.0.0.1",
    "User-Agent": "curl/8.4.0",
    "X-Amzn-Trace-Id": "Root=1-664b01a6-2163c0156ed4bff51d87d877",
    "X-Apisix-Consumer": "JohnDoe",
    "X-Forwarded-Host": "127.0.0.1"
  },
  "origin": "172.19.0.1, 203.12.12.12",
  "url": "http://127.0.0.1/get"
}
```

向路由发送另一个请求，不带有有效凭证：

```shell
curl -i "http://127.0.0.1:9080/get"
```

你应该收到 `HTTP/1.1 403 Forbidden` 响应。

### 在 `radixtree_uri_with_parameter` 路由模式下动态转发请求

以下示例演示如何使用 `uri_param_*` 变量提取 URL 路径的一部分，并将其值转发到上游服务的新标头中。此示例假设 APISIX 运行在 `radixtree_uri_with_parameter` [路由模式](../router-radixtree.md)下。

创建如下路由：

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "httpbin",
    "uri": "/anything/user/:user_id/profile",
    "plugins": {
      "proxy-rewrite": {
        "headers": {
          "set": {
            "X-User-Id": "$uri_param_user_id"
          }
        }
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

`/anything/user/:user_id/profile` 匹配 `user_id` 为路由参数的请求。插件配置为将 `user_id` 参数值赋给新标头 `X-User-Id`。

发送请求到路由：

```shell
curl "http://127.0.0.1:9080/anything/user/123/profile"
```

你应该看到类似于以下内容的响应：

```text
{
  "args": {},
  "data": "",
  "files": {},
  "form": {},
  "headers": {
    "Accept": "*/*",
    "Host": "127.0.0.1",
    "User-Agent": "curl/8.6.0",
    "X-Amzn-Trace-Id": "Root=1-68873cf5-7248f64d19d607ea50aa9735",
    "X-Forwarded-Host": "127.0.0.1",
    "X-User-Id": "123"
  },
  ...
}
```

路由参数也支持 URL 编码字符串。例如，发送如下请求：

```shell
curl -i "http://127.0.0.1:9080/anything/user/123%20456/profile"
```

用户 ID 将被提取为 `123 456`：

```text
{
  "args": {},
  "data": "",
  "files": {},
  "form": {},
  "headers": {
    "Accept": "*/*",
    "Host": "127.0.0.1",
    "User-Agent": "curl/8.6.0",
    "X-Amzn-Trace-Id": "Root=1-68873d37-7634825b20d05dee3a852cb9",
    "X-Forwarded-Host": "127.0.0.1",
    "X-User-Id": "123 456"
  },
  ...
}
```
