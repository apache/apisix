---
title: Integration service discovery registry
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

## Summary

When system traffic changes, the number of servers of the upstream service also increases or decreases, or the server needs to be replaced due to its hardware failure. If the gateway maintains upstream service information through configuration, the maintenance costs in the microservices architecture pattern are unpredictable. Furthermore, due to the untimely update of these information, will also bring a certain impact for the business, and the impact of human error operation can not be ignored. So it is very necessary for the gateway to automatically get the latest list of service instances through the service registry. As shown in the figure below：

![discovery through service registry](../../assets/images/discovery.png)

1. When the service starts, it will report some of its information, such as the service name, IP, port and other information to the registry. The services communicate with the registry using a mechanism such as a heartbeat, and if the registry and the service are unable to communicate for a long time, the instance will be cancel.When the service goes offline, the registry will delete the instance information.
2. The gateway gets service instance information from the registry in near-real time.
3. When the user requests the service through the gateway, the gateway selects one instance from the registry for proxy.

## How to extend the discovery client?

### Basic steps

It is very easy for APISIX to extend the discovery client, the basic steps are as follows

1. Add the implementation of registry client in the 'apisix/discovery/' directory;

2. Implement the `_M.init_worker()` function for initialization and the `_M.nodes(service_name)` function for obtaining the list of service instance nodes;

3. If you need the discovery module to export the debugging information online, implement the `_M.dump_data()` function;

4. Convert the registry data into data in APISIX;

### A custom provider example

The steps below add a provider named `my_registry`. The name matters: APISIX loads the provider module that matches the key under `discovery` in `conf/config.yaml`, so the directory name, the module name, and the configuration key must all be the same. Eureka is already a built-in provider, so use a new name for your own registry instead of reusing an existing one.

First, create a directory `my_registry` under `apisix/discovery`;

After that, add `init.lua` in the `apisix/discovery/my_registry` directory. See [the Eureka client](https://github.com/apache/apisix/blob/master/apisix/discovery/eureka/init.lua) for a complete working implementation;

Then implement the `_M.init_worker()` function for initialization and the `_M.nodes(service_name)` function for obtaining the list of service instance nodes in `init.lua`:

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

Finally, provide the schema for YAML configuration in the `schema.lua` under `apisix/discovery/my_registry`. The schema declares the fields your provider reads from `conf/config.yaml` and their defaults, for example `host` and `fetch_interval`.

Once the provider is in place, enable it in `conf/config.yaml` under its own key:

```yaml
discovery:
  my_registry:
    host:
      - "http://127.0.0.1:8500"
```

To see how a registry response becomes APISIX nodes, read the worked example in [Service discovery via Eureka](./discovery/eureka.md), which covers status filtering, host and port selection, and weight handling.

## Configuration for discovery client

### Initial service discovery

Add the following configuration to `conf/config.yaml` to add different service discovery clients for dynamic selection during use:

```yaml
discovery:
  eureka:
      ...
```

This name should be consistent with the file name of the implementation registry in the `apisix/discovery/` directory.

The providers shipped with APISIX are:

- [Consul](./discovery/consul.md)
- [Consul KV](./discovery/consul_kv.md)
- [DNS](./discovery/dns.md)
- [Eureka](./discovery/eureka.md)
- [Kubernetes](./discovery/kubernetes.md)
- [Nacos](./discovery/nacos.md)

Tars is also available as a provider in `apisix/discovery/`, but it has no dedicated page yet. Each provider has its own configuration options; see the provider pages above, for example [Service discovery via Eureka](./discovery/eureka.md) for the Eureka options.

## Upstream setting

Point an Upstream at a registry by setting `discovery_type` to the provider name and `service_name` to the service name in the registry:

```json
{
    "upstream": {
        "service_name": "USER-SERVICE",
        "type": "roundrobin",
        "discovery_type": "eureka"
    }
}
```

**Notice**：When configuring `upstream.service_name`,  `upstream.nodes` will no longer take effect, but will be replaced by 'nodes' obtained from the registry.

Both HTTP and stream routes support discovery. For a full walkthrough with Eureka, including L7 and L4 examples, see [Service discovery via Eureka](./discovery/eureka.md).

## Embedded control api for debugging

Sometimes we need the discovery client to export online data snapshot in memory when running for debugging, and if you implement the `_M. dump_data()` function:

```lua
function _M.dump_data()
    return {config = your_config, services = your_services}
end
```

Then you can call its control api as below:

```shell
GET /v1/discovery/{discovery_type}/dump
```

eg:

```shell
curl http://127.0.0.1:9090/v1/discovery/eureka/dump
```
