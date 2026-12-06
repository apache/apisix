---
title: API 网关后量子密码与抗量子 TLS（PQC）
keywords:
  - Apache APISIX
  - API 网关
  - 后量子密码学
  - 后量子密码
  - 抗量子
  - 抗量子加密
  - 抗量子 TLS
  - PQC
  - X25519MLKEM768
  - ML-KEM
  - ML-KEM-768
  - FIPS 203
  - TLS 1.3
  - OpenSSL 3.5
description: 了解 Apache APISIX API 网关 3.20.0+ 如何默认支持抗量子与后量子 TLS 1.3 混合密钥交换（X25519MLKEM768）、验证协商组并排查兼容性。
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

Apache APISIX 3.20.0 及以上版本默认在 TLS 1.3 连接中启用混合后量子密钥交换 `X25519MLKEM768`。该混合组将经典 `X25519` 与 NIST FIPS 203 `ML-KEM-768` 结合，在防御“先窃取、后解密（HNDL）”威胁的同时，对不支持 PQC 的客户端和上游服务自动回退至经典曲线。

## 版本要求

混合后量子密钥交换依赖 `apisix-runtime` 中内置的 **OpenSSL 3.5 及以上版本**：

| Apache APISIX 版本 | 内置 `apisix-runtime` | OpenSSL 版本 | 默认 PQC 状态 |
| --- | --- | --- | --- |
| `3.20.0` 及以上 | `1.4.2+` | `3.5.9+` | 默认启用（TLS 1.3 `X25519MLKEM768`） |
| `3.19.0` 及更早版本 | `1.3.x` 及更早 | `3.4.x` / `3.2.x` | 不支持，需升级至 `3.20.0` 或更高版本 |

:::note

如果使用自编译的 OpenResty 或 OpenSSL 运行 APISIX，请通过 `openresty -V` 确认 NGINX 链接的是 OpenSSL 3.5.0 或更高版本。

:::

## 逐跳链路覆盖范围

| 通信链路 | TLS 实现 | 混合 PQC 密钥交换 | 说明 |
| --- | --- | --- | --- |
| 客户端到 APISIX（HTTPS / TLS 1.3） | OpenSSL `3.5.9+` | `X25519MLKEM768`（默认） | 需在 `apisix.ssl.ssl_protocols` 中开启 `TLSv1.3`（默认已开启）。 |
| APISIX 到上游服务（HTTPS / TLS 1.3） | OpenSSL `3.5.9+` | `X25519MLKEM768`（默认） | 当上游支持 TLS 1.3 与 `X25519MLKEM768` 时自动协商，否则自动回退。 |
| APISIX 到 etcd（HTTPS / mTLS） | OpenSSL `3.5.9+` 与 etcd Go `crypto/tls` | etcd 运行于 Go 1.24+ 时协商 `X25519MLKEM768` | 若 etcd 基于较早 Go 版本构建，则自动回退到经典曲线。 |

## 支持范围：密钥交换与证书

- **TLS 1.3 密钥交换**：APISIX 通过混合组 `X25519MLKEM768`（NIST FIPS 203 `ML-KEM-768` 结合 `X25519`）保护 TLS 1.3 密钥协商；TLS 1.2 连接继续使用经典 ECDHE 曲线。
- **证书与数字签名**：在后量子数字签名标准（NIST FIPS 204 `ML-DSA` 与 FIPS 205 `SLH-DSA`）于公共 CA 和客户端生态普及之前，TLS 身份认证继续采用经典 RSA 与 ECDSA 证书。

## 验证 PQC 协商效果

### 使用 OpenSSL 验证握手

在安装有 **OpenSSL 3.5 及以上版本** 的客户端执行：

```shell
openssl s_client -connect "<apisix-host>:9443" -servername "<your-domain>" -tls1_3 -groups X25519MLKEM768:X25519 -brief </dev/null
```

预期输出包含：

```text
Protocol version: TLSv1.3
Negotiated TLS1.3 group: X25519MLKEM768
```

验证仅提供 `X25519` 时的经典曲线回退：

```shell
openssl s_client -connect "<apisix-host>:9443" -servername "<your-domain>" -tls1_3 -groups X25519 -brief </dev/null
```

预期输出包含类似 `Peer Temp Key: X25519, 253 bits` 的经典曲线信息。

### 在访问日志中记录协商组

在 `conf/config.yaml` 中将 `$ssl_protocol` 和 `$ssl_curve` 加入访问日志格式，以便持续观测 PQC 流量占比：

```yaml title="conf/config.yaml"
nginx_config:
  http:
    enable_access_log: true
    access_log_format: '$remote_addr - $remote_user [$time_local] $http_host "$request" $status $body_bytes_sent $request_time "$ssl_protocol" "$ssl_curve"'
    access_log_format_escape: default
```

使用混合 PQC 协商的连接会记录 `"TLSv1.3" "X25519MLKEM768"`，经典连接会记录 `"X25519"` 或 `"prime256v1"` 等曲线名称。

## 配置或禁用混合密钥交换

在 APISIX 3.20.0 及以上版本中使用 `X25519MLKEM768` 无需额外配置。若 APISIX 与上游之间的老旧网络设备丢弃了较大的出向 `ClientHello`，可在 `nginx_config.http_server_configuration_snippet` 中使用 `proxy_ssl_conf_command` 限制出向组；如需对入向执行策略控制或缩小 `ServerHello`，可配置 `ssl_ecdh_curve`（注意：服务端限制曲线无法阻止中间设备丢弃客户端先发出的入向 `ClientHello`，入向拦截需修复网络设备或调整客户端）：

```yaml title="conf/config.yaml"
nginx_config:
  http_server_configuration_snippet: |
    # 限制客户端到 APISIX 的 TLS 1.3 仅使用经典曲线：
    ssl_ecdh_curve X25519:prime256v1:secp384r1;

    # 限制 APISIX 到 HTTP 上游代理的 TLS 1.3 仅使用经典曲线：
    proxy_ssl_conf_command Groups X25519:prime256v1:secp384r1;
```

对于终结 TLS 或向上游发起 TLS（`scheme: tls`）的 L4 Stream 路由，可在 `nginx_config.stream_configuration_snippet` 中设置相应指令（`tls_passthrough` 路由会透传原始握手，不受这些指令影响）。

如需显式优先启用 `X25519MLKEM768` 并保留经典曲线回退：

```yaml title="conf/config.yaml"
nginx_config:
  http_server_configuration_snippet: |
    ssl_ecdh_curve X25519MLKEM768:X25519:prime256v1:secp384r1;
    # 使用 `*` 前缀同时发送 X25519MLKEM768 与 X25519 密钥共享，避免访问仅支持经典曲线的上游时触发 HelloRetryRequest：
    proxy_ssl_conf_command Groups *X25519MLKEM768:*X25519:prime256v1:secp384r1;
```

:::note

`proxy_ssl_conf_command` 仅适用于 NGINX `proxy_pass` HTTPS 上游；如需限制 `grpcs://` 上游（`grpc_pass`），请在 `http_server_configuration_snippet` 中同步添加 `grpc_ssl_conf_command Groups X25519:prime256v1:secp384r1;`；如需限制 APISIX 到 etcd 的 HTTPS / mTLS 以及其他 OpenResty Lua cosocket 连接（如 `wss://` 上游、`openid-connect` 或 `lua-resty-http` 插件），请在 `nginx_config.http_configuration_snippet` 中添加 `lua_ssl_conf_command Groups X25519:prime256v1:secp384r1;`（启用 Stream 代理时同步添加到 `nginx_config.stream_configuration_snippet`）；如需限制 HTTPS Admin API 监听器，请在 `nginx_config.http_admin_configuration_snippet` 中配置 `ssl_ecdh_curve`。

:::

## 排查老旧网络设备兼容性问题

携带 `ML-KEM-768` 密钥共享会使 TLS 1.3 `ClientHello` 从约 300–500 字节增大至约 1,200–1,500 字节，通常会跨两个 TCP 分片发送。老旧状态防火墙、负载均衡器或深度包检测（DPI）设备可能会丢弃或重置分片握手。

1. 在 APISIX 宿主机上对目标上游执行对比测试：

   ```shell
   openssl s_client -connect "<upstream-host>:443" -servername "<upstream-sni>" -tls1_3 -groups X25519MLKEM768 -brief </dev/null
   openssl s_client -connect "<upstream-host>:443" -servername "<upstream-sni>" -tls1_3 -groups X25519 -brief </dev/null
   ```

2. 若 `X25519` 成功而 `X25519MLKEM768` 超时或被重置，请升级或重新配置中间网络设备，允许放行多包 TLS 1.3 `ClientHello`。
3. 改造期间，可在 `nginx_config.http_server_configuration_snippet` 中临时加入 `proxy_ssl_conf_command Groups X25519:prime256v1:secp384r1;` 作为应急绕过方案。

## 常见问题

### 默认启用 X25519MLKEM768 会导致老旧客户端或上游断开吗？

不会。符合标准的 TLS 1.3 对端如果不支持 `X25519MLKEM768`，会自动回退到 `X25519` 或 `prime256v1` 等经典曲线，TLS 1.2 连接则继续走经典 ECDHE。只有在中间存在丢弃多包 `ClientHello` 的老旧防火墙、负载均衡器或 DPI 设备时，才会出现握手超时。

### Apache APISIX 目前支持后量子 TLS 证书（ML-DSA）吗？

暂不支持。Apache APISIX 现阶段通过混合 `X25519MLKEM768` 保护 TLS 1.3 密钥交换以防御“先窃取、后解密（HNDL）”威胁；在公共 CA 与客户端生态全面支持 NIST FIPS 204（`ML-DSA`）与 FIPS 205（`SLH-DSA`）之前，身份认证继续使用经典 RSA 与 ECDSA 证书。

### 开启混合后量子 TLS 1.3 对 API 网关性能影响大吗？

混合 `X25519MLKEM768` 仅在新建 TLS 1.3 握手时增加少量计算与约 1.1 KB 的密钥共享数据。在启用 HTTP Keep-Alive 与上游连接池的生产环境中，稳态吞吐与请求延迟几乎无感知变化。

## 相关文档

- [SSL 协议](./ssl-protocol.md)
- [双向认证](./mtls.md)
- [HTTPS 证书](./certificate.md)
- [自定义 NGINX 配置](./customize-nginx-configuration.md)
