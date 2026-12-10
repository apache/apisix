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

APISIX 根据 Upstream 的 `pass_host` 配置生成 gRPC 上游 authority：

| `pass_host` | 上游 authority |
| --- | --- |
| `pass`（默认） | 客户端请求的 `Host` 值。 |
| `node` | 选中的上游节点主机名或域名；非默认端口也会包含在内。 |
| `rewrite` | 配置的 `upstream_host`；使用 `rewrite` 时必须设置该字段。 |

对于 `grpcs`，APISIX 还会将选定的主机值用于 `grpc_ssl_name`。启用证书验证时，NGINX 使用该名称验证上游证书。若要在 TLS 握手中发送该名称，还需要启用 [`grpc_ssl_server_name`](https://nginx.org/en/docs/http/ngx_http_grpc_module.html#grpc_ssl_server_name)，该指令默认关闭。当 authority 和证书名称需要与客户端主机名或节点地址不同时，设置 `pass_host: rewrite` 和 `upstream_host`：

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

自定义 OpenResty 构建需要额外检查兼容性。如果替换了随 APISIX 提供的运行时，请检查 `openresty -V`：当输出包含 `apisix-nginx-module` 时，APISIX 会直接设置 HTTP/2 `:authority` 伪标头；不包含该模块时，APISIX 会设置 `Host` 作为兼容回退，符合规范的 gRPC 服务会在缺少 `:authority` 时使用该值。

对于自定义构建，不要推测最低模块版本，应直接检查目标二进制和生成的配置：

```shell
openresty -V 2>&1 | grep -F "apisix-nginx-module"
grep -n "grpc_set_header" conf/nginx.conf
```

分别使用计划采用的 `pass_host` 模式发送请求，并检查 gRPC 上游记录的 authority。Admin API 成功只代表资源通过校验，不能证明目标 Runtime 生成了什么配置，也不能证明上游实际收到了哪个值。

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
