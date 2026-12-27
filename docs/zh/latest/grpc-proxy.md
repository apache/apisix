---
title: gRPC 代理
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

通过 APISIX 代理 gRPC 连接，并使用 APISIX 的大部分特性管理你的 gRPC 服务。

## 参数

* `scheme`: Route 对应的 Upstream 的 `scheme` 必须设置为 `grpc` 或者 `grpcs`
* `uri`: 格式为 /service/method 如：/helloworld.Greeter/SayHello

### 上游 authority

APISIX 根据上游配置中的 `pass_host` 决定转发 gRPC 请求时使用的 authority：

| `pass_host` | 上游 authority |
| --- | --- |
| `pass`（默认） | 沿用客户端请求中的 `Host`。 |
| `node` | 使用所选上游节点的主机地址。端口不是默认值时，也会带上端口。 |
| `rewrite` | 使用 `upstream_host` 指定的值。选择此模式时，必须设置 `upstream_host`。 |

使用 `grpcs` 时，APISIX 也会将按上述规则选出的主机名用作 `grpc_ssl_name`。启用证书验证后，NGINX 会用这个名称校验上游证书。如果还要在 TLS 握手中把该名称作为 SNI 发送，则需要启用默认关闭的 [`grpc_ssl_server_name`](https://nginx.org/en/docs/http/ngx_http_grpc_module.html#grpc_ssl_server_name) 指令。如果发往上游的 authority 和校验证书所用的名称需要与客户端请求中的主机名或上游节点地址不同，请将 `pass_host` 设为 `rewrite`，并通过 `upstream_host` 指定所需名称：

```json
{
  "scheme": "grpcs",
  "pass_host": "rewrite",
  "upstream_host": "grpc.example.com",
  "type": "roundrobin",
  "nodes": {
    "192.0.2.10:50052": 1
  }
}
```

如果使用自行编译的 OpenResty，请检查 `openresty -V` 的输出。若输出包含 `apisix-nginx-module`，APISIX 会直接设置 HTTP/2 的 `:authority` 伪标头。若未包含该模块，APISIX 会改用 `Host` 标头。遵循 gRPC 规范的服务在收到不含 `:authority` 的请求时会使用 `Host`。

模块版本号不足以判断实际行为。请检查部署使用的 OpenResty 程序及生成的 NGINX 配置：

```shell
openresty -V 2>&1 | grep -F "apisix-nginx-module"
grep -n "grpc_set_header" conf/nginx.conf
```

用每种计划启用的 `pass_host` 模式各发送一次请求，查看上游 gRPC 服务记录的 authority。Admin API 返回成功只表示资源通过了校验。实际生成的配置和上游收到的值需要分别确认。

## 示例

### 创建代理 gRPC 的 Route

在指定 Route 中，代理 gRPC 服务接口：

* 注意：这个 Route 对应的 Upstream 的 `scheme` 必须设置为 `grpc` 或者 `grpcs`。
* 注意：APISIX 使用 TLS 加密的 HTTP/2 暴露 gRPC 服务，所以需要先 [配置 SSL 证书](certificate.md)；
* 注意：APISIX 也支持通过纯文本的 HTTP/2 暴露 gRPC 服务，这不需要依赖 SSL，通常用于内网环境代理 gRPC 服务
* 下面例子所代理的 gRPC 服务可供参考：[grpc_server_example](https://github.com/api7/grpc_server_example)。

:::note

您可以这样从 `config.yaml` 中获取 `admin_key` 并存入环境变量：

```bash
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
```

:::

```shell
curl http://127.0.0.1:9180/apisix/admin/routes/1 -H "X-API-KEY: $admin_key" -X PUT -d '
{
    "methods": ["POST", "GET"],
    "uri": "/helloworld.Greeter/SayHello",
    "upstream": {
        "scheme": "grpc",
        "type": "roundrobin",
        "nodes": {
            "127.0.0.1:50051": 1
        }
    }
}'
```

### 测试 TLS 加密的 HTTP/2

访问上面配置的 Route：

```shell
grpcurl -insecure -import-path /pathtoprotos  -proto helloworld.proto  \
    -d '{"name":"apisix"}' 127.0.0.1:9443 helloworld.Greeter.SayHello
{
  "message": "Hello apisix"
}
```

> grpcurl 是一个 CLI 工具，类似于 curl，充当 gRPC 客户端并让您与 gRPC 服务器进行交互。安装方式请查看官方[文档](https://github.com/fullstorydev/grpcurl#installation)

这表示已成功代理。

### 测试纯文本的 HTTP/2

默认情况下，APISIX 只在 `9443` 端口支持 TLS 加密的 HTTP/2。你也可以支持纯本文的 HTTP/2，只需要修改 `conf/config.yaml` 文件中的 `node_listen` 配置即可。

```yaml
apisix:
    node_listen:
        - port: 9080
        - port: 9081
    enable_http2: true
```

访问上面配置的 Route：

```shell
grpcurl -plaintext -import-path /pathtoprotos  -proto helloworld.proto  \
    -d '{"name":"apisix"}' 127.0.0.1:9081 helloworld.Greeter.SayHello
{
  "message": "Hello apisix"
}
```

这表示已成功代理。

### gRPCS

如果你的 gRPC 服务使用了自己的 TLS 加密，即所谓的 `gPRCS` (gRPC + TLS)，那么需要修改 scheme 为 `grpcs`。继续上面的例子，50052 端口上跑的是 gPRCS 的服务，这时候应该这么配置：

```shell
curl http://127.0.0.1:9180/apisix/admin/routes/1 -H "X-API-KEY: $admin_key" -X PUT -d '
{
    "methods": ["POST", "GET"],
    "uri": "/helloworld.Greeter/SayHello",
    "upstream": {
        "scheme": "grpcs",
        "type": "roundrobin",
        "nodes": {
            "127.0.0.1:50052": 1
        }
    }
}'
```
