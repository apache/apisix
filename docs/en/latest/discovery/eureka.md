---
title: eureka
keywords:
  - Apache APISIX
  - Eureka
  - Service Discovery
description: Configure Apache APISIX to discover healthy L7 or L4 upstream nodes from Eureka, including configuration, instance mapping, and debugging.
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

## Service discovery via Eureka

The Eureka discovery client lets an APISIX Upstream reference a Eureka service by name instead of listing nodes statically. APISIX polls the Eureka server for registered instances, converts the healthy ones into upstream nodes, and refreshes the cached node set every `fetch_interval`.

Eureka discovery works for HTTP and stream routes. For an overview of how discovery works in APISIX, see [Integration service discovery registry](../discovery.md).

### Prerequisites

- A Eureka server APISIX can reach, for example a Spring Cloud Eureka server listening on port 8761.
- Services registered with that Eureka server under the names you want to route to.

### Configuration for Eureka

Add the following configuration in `conf/config.yaml`:

```yaml
discovery:
  eureka:
    host:                            # it's possible to define multiple eureka hosts addresses of the same eureka cluster.
      - "http://${username}:${password}@${eureka_host1}:${eureka_port1}"
      - "http://${username}:${password}@${eureka_host2}:${eureka_port2}"
    prefix: "/eureka/"
    fetch_interval: 30               # 30s
    weight: 100                      # default weight for node
    ssl_verify: true                 # verify the certificate of https hosts, default true
    timeout:
      connect: 2000                  # 2000ms
      send: 2000                     # 2000ms
      read: 5000                     # 5000ms
```

| Name | Type | Required | Default | Description |
| ---- | ---- | -------- | ------- | ----------- |
| `host` | array of strings | Yes | - | Eureka server addresses. A username and password can be embedded in the URL, `http://user:pass@host:port`, and APISIX sends them as basic auth. When several hosts are listed, APISIX starts fetching from a random host and tries the next one when a fetch fails. |
| `prefix` | string | No | - | Path prefix of the Eureka API. APISIX requests `<host><prefix>apps`, so `"/eureka/"` fetches from `/eureka/apps`. |
| `fetch_interval` | integer | No | `30` | Seconds between registry refreshes. APISIX fetches once at startup and then on this interval. Minimum is 1. |
| `weight` | integer | No | `100` | Default weight for nodes whose instances carry no `weight` in their metadata. Minimum is 0. |
| `ssl_verify` | boolean | No | `true` | Whether to verify the certificate of `https` hosts. Has no effect on `http` hosts. |
| `timeout.connect` | integer | No | `2000` | Timeout in milliseconds for connecting to Eureka. |
| `timeout.send` | integer | No | `2000` | Timeout in milliseconds for sending a request to Eureka. |
| `timeout.read` | integer | No | `5000` | Timeout in milliseconds for reading a response from Eureka. |

For `https` hosts, APISIX verifies the Eureka server certificate against `apisix.ssl.ssl_trusted_certificate` by default. If the server uses a private CA, add the CA to `apisix.ssl.ssl_trusted_certificate`. Setting `ssl_verify` to `false` skips verification. `ssl_verify` has no effect on `http` hosts.

For a local Eureka server without authentication, the minimal configuration is:

```yaml
discovery:
  eureka:
    host:
      - "http://127.0.0.1:8761"
    prefix: "/eureka/"
```

### How APISIX converts Eureka instances to nodes

Each refresh, APISIX fetches the full registry and keeps one node per healthy instance:

1. Status. An instance is kept only when its effective status is `UP`. When `overriddenStatus` is set to anything other than `UNKNOWN`, it decides the status; otherwise the `status` field decides. APISIX also accepts the lowercase `overriddenstatus` field.
2. Host. The `ipAddr` is the IP address of the instance. It must be IPv4 or IPv6; when it is a domain name instead, APISIX resolves it and keeps the domain on the node.
3. Port. If `port["@enabled"]` is `"true"`, APISIX uses `port["$"]`. If `securePort["@enabled"]` is `"true"`, APISIX uses `securePort["$"]` instead. An instance with no enabled port is skipped.
4. Weight. APISIX uses `metadata.weight` when the instance sets it, otherwise the configured `eureka.weight`, otherwise `100`. The `weight` key is removed from the node metadata after use.
5. Metadata. The remaining instance metadata is attached to the node.

Here is an example of Eureka's data:

```json
{
  "applications": {
      "application": [
          {
              "name": "USER-SERVICE",                 # service name
              "instance": [
                  {
                      "instanceId": "192.168.1.100:8761",
                      "hostName": "192.168.1.100",
                      "app": "USER-SERVICE",          # service name
                      "ipAddr": "192.168.1.100",      # IP address
                      "status": "UP",
                      "overriddenStatus": "UNKNOWN",
                      "port": {
                          "$": 8761,
                          "@enabled": "true"
                      },
                      "securePort": {
                          "$": 443,
                          "@enabled": "false"
                      },
                      "metadata": {
                          "management.port": "8761",
                          "weight": 100               # Setting by 'eureka.instance.metadata-map.weight' of the spring boot application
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

The result of this example is as follows:

```json
[
  {
    "host" : "192.168.1.100",
    "port" : 8761,
    "weight" : 100,
    "metadata" : {
      "management.port": "8761"
    }
  }
]
```

### Upstream setting

#### L7

Here is an example of routing a request with a URL of "/user/*" to a service which named "user-service" and use eureka discovery client in the registry :

:::note
You can fetch the `admin_key` from `config.yaml` and save to an environment variable with the following command:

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

Because the upstream interface URL may have conflict, usually in the gateway by prefix to distinguish:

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

Suppose both A-SERVICE and B-SERVICE provide a `/test` API. The above configuration allows access to A-SERVICE's `/test` API through `/a/test` and B-SERVICE's `/test` API through `/b/test`.

**Notice**：When configuring `upstream.service_name`,  `upstream.nodes` will no longer take effect, but will be replaced by 'nodes' obtained from the registry.

#### L4

Eureka service discovery also supports use in L4, the configuration method is similar to L7.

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

### Debugging with the control API

The Eureka client exports its in-memory snapshot through `dump_data()`, so you can inspect the configuration APISIX loaded and the services it fetched:

```shell
curl http://127.0.0.1:9090/v1/discovery/eureka/dump
```

The response contains the Eureka configuration and the cached node list per service name.
