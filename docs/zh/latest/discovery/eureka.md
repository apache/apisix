---
title: eureka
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

## 基于 [Eureka](https://github.com/Netflix/eureka#eureka) 的服务发现

Eureka 服务发现客户端可以让 APISIX 的 Upstream 通过服务名引用 Eureka 中的服务，而不用静态写死节点列表。APISIX 会定期从 Eureka 服务端拉取已注册的实例，把健康的实例转成上游节点，并按 `fetch_interval` 刷新缓存的节点集合。

Eureka 服务发现支持七层和四层路由。关于服务发现在 APISIX 中如何工作的整体介绍，请阅读[集成服务发现注册中心](../discovery.md)。

### 前置条件

- 有一个 APISIX 可以访问的 Eureka 服务端，例如监听在 8761 端口的 Spring Cloud Eureka 服务端。
- 需要路由的服务已经注册到了该 Eureka 服务端。

### Eureka 的配置

在 `conf/config.yaml` 增加如下格式的配置：

```yaml
discovery:
  eureka:
    host: # it's possible to define multiple eureka hosts addresses of the same eureka cluster.
      - "http://${username}:${password}@${eureka_host1}:${eureka_port1}"
      - "http://${username}:${password}@${eureka_host2}:${eureka_port2}"
    prefix: "/eureka/"
    fetch_interval: 30 # 从 eureka 中拉取数据的时间间隔，默认 30 秒
    weight: 100 # default weight for node
    ssl_verify: true # 是否校验 https 地址的服务端证书，默认 true
    timeout:
      connect: 2000 # 连接 eureka 的超时时间，默认 2000ms
      send: 2000 # 向 eureka 发送数据的超时时间，默认 2000ms
      read: 5000 # 从 eureka 读数据的超时时间，默认 5000ms
```

| 名称 | 类型 | 是否必填 | 默认值 | 说明 |
| ---- | ---- | -------- | ------ | ---- |
| `host` | 字符串数组 | 是 | - | Eureka 服务端地址。可以在 URL 里写用户名和密码，形如 `http://user:pass@host:port`，APISIX 会用它们做 basic auth。配置多个地址时，APISIX 从随机一个地址开始拉取，拉取失败再试下一个。 |
| `prefix` | 字符串 | 否 | - | Eureka 接口的路径前缀。APISIX 请求的地址是 `<host><prefix>apps`，所以 `"/eureka/"` 对应 `/eureka/apps`。 |
| `fetch_interval` | 整数 | 否 | `30` | 刷新注册中心的间隔，单位为秒。APISIX 启动时拉取一次，之后按这个间隔刷新，最小为 1。 |
| `weight` | 整数 | 否 | `100` | 没有在实例 metadata 里设置 `weight` 的节点的默认权重，最小为 0。 |
| `ssl_verify` | 布尔值 | 否 | `true` | 是否校验 `https` 地址的服务端证书，对 `http` 地址不生效。 |
| `timeout.connect` | 整数 | 否 | `2000` | 连接 eureka 的超时时间，单位为毫秒。 |
| `timeout.send` | 整数 | 否 | `2000` | 向 eureka 发送数据的超时时间，单位为毫秒。 |
| `timeout.read` | 整数 | 否 | `5000` | 从 eureka 读数据的超时时间，单位为毫秒。 |

对于 `https` 地址，APISIX 默认使用 `apisix.ssl.ssl_trusted_certificate` 校验 eureka 的服务端证书。如果服务端使用私有 CA，请将该 CA 加入 `apisix.ssl.ssl_trusted_certificate`。将 `ssl_verify` 设置为 `false` 可跳过校验。`ssl_verify` 对 `http` 地址不生效。

本地无认证的 Eureka 服务端可以只用下面这个最简配置：

```yaml
discovery:
  eureka:
    host:
      - "http://127.0.0.1:8761"
    prefix: "/eureka/"
```

### Eureka 实例数据如何转成 APISIX 节点

每次刷新时，APISIX 会拉取完整的注册中心数据，并为每个健康的实例保留一个节点：

1. 状态：只有有效状态为 `UP` 的实例会被保留。`overriddenStatus` 不为 `UNKNOWN` 时以它为准，否则以 `status` 字段为准，APISIX 也接受小写的 `overriddenstatus` 字段。
2. IP 地址：以 `ipAddr` 的值为 IP，并且必须是 IPv4 或 IPv6 格式的。如果 `ipAddr` 是域名，APISIX 会解析它并把域名保留在节点上。
3. 端口：端口取值规则是，如果 `port["@enabled"]` 等于 `"true"` 那么使用 `port["$"]` 的值；如果 `securePort["@enabled"]` 等于 `"true"` 那么使用 `securePort["$"]` 的值，后者优先。两个端口都没有启用时该实例会被跳过。
4. 权重：权重取值顺序是，先判断 `metadata.weight` 是否有值，如果没有，则取配置中的 `eureka.weight` 的值，如果还没有，则取默认值 `100`。权重用完后会从节点 metadata 里删掉。
5. metadata：实例剩下的 metadata 会挂在节点上。

假如从 Eureka 获取如下数据：

```json
{
  "applications": {
      "application": [
          {
              "name": "USER-SERVICE",                 # 服务名称
              "instance": [
                  {
                      "instanceId": "192.168.1.100:8761",
                      "hostName": "192.168.1.100",
                      "app": "USER-SERVICE",          # 服务名称
                      "ipAddr": "192.168.1.100",      # 实例 IP 地址
                      "status": "UP",                 # 状态
                      "overriddenStatus": "UNKNOWN",  # 覆盖状态
                      "port": {
                          "$": 8761,                  # 端口
                          "@enabled": "true"          # 开始端口
                      },
                      "securePort": {
                          "$": 443,
                          "@enabled": "false"
                      },
                      "metadata": {
                          "management.port": "8761",
                          "weight": 100               # 权重，需要通过 spring boot 应用的 eureka.instance.metadata-map.weight 进行配置
                      },
                      "homePageUrl": "http://192.168.1.100:8761/",
                      "statusPageUrl": "http://192.168.1.100:8761/actuator/info",
                      "healthCheckUrl": "http://192.168.1.100:8761/actuator/health",
                      ... ...
                  }
              ]
          }
      ]
  }
}
```

这个例子转成 APISIX nodes 的结果如下：

```json
[
  {
    "host": "192.168.1.100",
    "port": 8761,
    "weight": 100,
    "metadata": {
      "management.port": "8761"
    }
  }
]
```

### upstream 配置

#### 七层

APISIX 是通过 `upstream.discovery_type` 选择使用的服务发现，`upstream.service_name` 与注册中心的服务名进行关联。下面是将 URL 为 "/user/\*" 的请求路由到注册中心名为 "USER-SERVICE" 的服务上例子：

:::note

您可以这样从 `config.yaml` 中获取 `admin_key` 并存入环境变量：

```bash
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
```

:::

```shell
$ curl http://127.0.0.1:9180/apisix/admin/routes/1 -H "X-API-KEY: $admin_key" -X PUT -i -d '
{
    "uri": "/user/*",
    "upstream": {
        "service_name": "USER-SERVICE",
        "type": "roundrobin",
        "discovery_type": "eureka"
    }
}'

HTTP/1.1 201 Created
Date: Sat, 31 Aug 2019 01:17:15 GMT
Content-Type: text/plain
Transfer-Encoding: chunked
Connection: keep-alive
Server: APISIX web server

{"node":{"value":{"uri":"\/user\/*","upstream": {"service_name": "USER-SERVICE", "type": "roundrobin", "discovery_type": "eureka"}},"createdIndex":61925,"key":"\/apisix\/routes\/1","modifiedIndex":61925}}
```

因为上游的接口 URL 可能会有冲突，通常会在网关通过前缀来进行区分：

```shell
$ curl http://127.0.0.1:9180/apisix/admin/routes/1 -H "X-API-KEY: $admin_key" -X PUT -i -d '
{
    "uri": "/a/*",
    "plugins": {
        "proxy-rewrite" : {
            "regex_uri": ["^/a/(.*)", "/${1}"]
        }
    },
    "upstream": {
        "service_name": "A-SERVICE",
        "type": "roundrobin",
        "discovery_type": "eureka"
    }
}'

$ curl http://127.0.0.1:9180/apisix/admin/routes/2 -H "X-API-KEY: $admin_key" -X PUT -i -d '
{
    "uri": "/b/*",
    "plugins": {
        "proxy-rewrite" : {
            "regex_uri": ["^/b/(.*)", "/${1}"]
        }
    },
    "upstream": {
        "service_name": "B-SERVICE",
        "type": "roundrobin",
        "discovery_type": "eureka"
    }
}'
```

假如 A-SERVICE 和 B-SERVICE 都提供了一个 `/test` 的接口，通过上面的配置，可以通过 `/a/test` 访问 A-SERVICE 的 `/test` 接口，通过 `/b/test` 访问 B-SERVICE 的 `/test` 接口。

**注意**：配置 `upstream.service_name` 后 `upstream.nodes` 将不再生效，而是使用从注册中心的数据来替换，即使注册中心的数据是空的。

#### 四层

eureka 服务发现也支持在四层中使用，配置方式与七层的类似。

```shell
$ curl http://127.0.0.1:9180/apisix/admin/stream_routes/1 -H "X-API-KEY: $admin_key" -X PUT -i -d '
{
    "remote_addr": "127.0.0.1",
    "upstream": {
        "scheme": "tcp",
        "discovery_type": "eureka",
        "service_name": "APISIX-EUREKA",
        "type": "roundrobin"
    }
}'
HTTP/1.1 200 OK
Date: Fri, 30 Dec 2022 03:52:19 GMT
Content-Type: application/json
Transfer-Encoding: chunked
Connection: keep-alive
Server: APISIX/3.0.0
Access-Control-Allow-Origin: *
Access-Control-Allow-Credentials: true
Access-Control-Expose-Headers: *
Access-Control-Max-Age: 3600
X-API-VERSION: v3

{"key":"\/apisix\/stream_routes\/1","value":{"remote_addr":"127.0.0.1","upstream":{"hash_on":"vars","type":"roundrobin","discovery_type":"eureka","scheme":"tcp","pass_host":"pass","service_name":"APISIX-EUREKA"},"id":"1","create_time":1672106762,"update_time":1672372339}}
```

### 调试接口

Eureka 客户端通过 `dump_data()` 导出内存里的数据快照，可以查看 APISIX 加载的配置和拉取到的服务数据：

```shell
curl http://127.0.0.1:9090/v1/discovery/eureka/dump
```

返回内容里有 Eureka 的配置和每个服务名对应的缓存节点列表。
