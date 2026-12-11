---
title: 集成服务发现注册中心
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

## 摘要

当业务量发生变化时，需要对上游服务进行扩缩容，或者因服务器硬件故障需要更换服务器。如果网关是通过配置来维护上游服务信息，在微服务架构模式下，其带来的维护成本可想而知。再者因不能及时更新这些信息，也会对业务带来一定的影响，还有人为误操作带来的影响也不可忽视，所以网关非常必要通过服务注册中心动态获取最新的服务实例信息。架构图如下所示：

![discovery through service registry](../../assets/images/discovery-cn.png)

1. 服务启动时将自身的一些信息，比如服务名、IP、端口等信息上报到注册中心；各个服务与注册中心使用一定机制（例如心跳）通信，如果注册中心与服务长时间无法通信，就会注销该实例；当服务下线时，会删除注册中心的实例信息；
2. 网关会准实时地从注册中心获取服务实例信息；
3. 当用户通过网关请求服务时，网关从注册中心获取的实例列表中选择一个进行代理；

常见的注册中心：Eureka, Etcd, Consul, Nacos, Zookeeper 等

## 如何扩展注册中心？

### 基本步骤

APISIX 要扩展注册中心其实是件非常容易的事情，其基本步骤如下：

1. 在 `apisix/discovery/` 目录中添加注册中心客户端的实现；
2. 实现用于初始化的 `_M.init_worker()` 函数以及用于获取服务实例节点列表的 `_M.nodes(service_name)` 函数；
3. 如果需要注册中心模块在线导出调试信息，实现 `_M.dump_data()` 函数；
4. 将注册中心数据转换为 APISIX 格式的数据；

### 以 my_registry 为例

下面的步骤会添加一个名为 `my_registry` 的注册中心客户端。名字很重要：APISIX 会按 `conf/config.yaml` 里 `discovery` 下面的 key 去加载同名的客户端模块，所以目录名、模块名和配置里的 key 必须一致。Eureka 已经是内置的注册中心了，写自己的注册中心时请用一个新名字，不要复用已有的名字。

首先，在 `apisix/discovery` 下创建 `my_registry` 目录；

其次，在 `apisix/discovery/my_registry` 目录中添加 `init.lua`。完整的实现可以参考 [Eureka 客户端](https://github.com/apache/apisix/blob/master/apisix/discovery/eureka/init.lua)；

然后在 `init.lua` 实现用于初始化的 `init_worker` 函数以及用于获取服务实例节点列表的 `nodes` 函数即可：

```lua
local _M = {
    version = 0.1,
}


function _M.nodes(service_name)
    ... ...
end


function _M.init_worker()
    ... ...
end


function _M.dump_data()
    return {config = your_config, services = your_services, other = ... }
end


return _M
```

最后，在 `apisix/discovery/my_registry` 下的 `schema.lua` 里面提供 YAML 配置的 schema。schema 声明了该客户端从 `conf/config.yaml` 读取的字段和默认值，例如 `host` 和 `fetch_interval`。

客户端写好后，在 `conf/config.yaml` 里用它自己的 key 启用：

```yaml
discovery:
  my_registry:
    host:
      - "http://127.0.0.1:8500"
```

注册中心返回的数据如何转成 APISIX 节点，可以看 [基于 Eureka 的服务发现](./discovery/eureka.md) 里面的完整例子，包括状态筛选、IP 和端口取值以及权重处理。

## 注册中心配置

### 初始化服务发现

首先要在 `conf/config.yaml` 文件中增加如下配置，添加不同的服务发现客户端，以便在使用过程中动态选择：

```yaml
discovery:
  eureka: ...
```

此名称要与 `apisix/discovery/` 目录中实现对应注册中心的文件名保持一致。

APISIX 自带的注册中心客户端有：

- Consul
- Consul KV
- [DNS](./discovery/dns.md)
- [Eureka](./discovery/eureka.md)
- [Kubernetes](./discovery/kubernetes.md)
- [Nacos](./discovery/nacos.md)

Tars 也在 `apisix/discovery/` 里提供，但还没有单独的文档页面。每个注册中心客户端有自己的配置项，详见上面各客户端的文档页面，例如 Eureka 的配置项见[基于 Eureka 的服务发现](./discovery/eureka.md)。

## upstream 配置

把 Upstream 指向注册中心时，设置 `discovery_type` 为客户端名字，`service_name` 为注册中心里的服务名：

```json
{
    "upstream": {
        "service_name": "USER-SERVICE",
        "type": "roundrobin",
        "discovery_type": "eureka"
    }
}
```

**注意**：配置 `upstream.service_name` 后 `upstream.nodes` 将不再生效，而是使用从注册中心的数据来替换，即使注册中心的数据是空的。

七层和四层路由都支持服务发现。完整的 Eureka 例子，包括七层和四层的写法，见[基于 Eureka 的服务发现](./discovery/eureka.md)。

## 在线调试接口

有时我们需要在运行时导出注册中心客户端内存里的数据快照来调试，如果实现了 `_M.dump_data()` 函数：

```lua
function _M.dump_data()
    return {config = your_config, services = your_services}
end
```

就可以调用下面的接口：

```shell
GET /v1/discovery/{discovery_type}/dump
```

例如：

```shell
curl http://127.0.0.1:9090/v1/discovery/eureka/dump
```
