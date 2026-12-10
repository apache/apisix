---
title: gRPC Proxy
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

proxying gRPC traffic:
gRPC client -> APISIX -> gRPC/gRPCS server

## Parameters

* `scheme`: the `scheme` of the route's upstream must be `grpc` or `grpcs`.
* `uri`: format likes /service/method, Example：/helloworld.Greeter/SayHello

### Upstream authority

APISIX derives the gRPC upstream authority from the Upstream's `pass_host` setting:

| `pass_host` | Upstream authority |
| --- | --- |
| `pass` (default) | The client request's `Host` value. |
| `node` | The selected Upstream node's host or domain, including a non-default port. |
| `rewrite` | The configured `upstream_host`; this field is required with `rewrite`. |

For `grpcs`, APISIX also uses the selected host in `grpc_ssl_name`. NGINX uses that name for certificate verification when verification is enabled. Sending it in the TLS handshake requires [`grpc_ssl_server_name`](https://nginx.org/en/docs/http/ngx_http_grpc_module.html#grpc_ssl_server_name), which is off by default. Set `pass_host: rewrite` and `upstream_host` when the authority and certificate name must differ from the client-facing host or selected node address:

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

Custom OpenResty builds require an additional compatibility check. If you replace the bundled runtime, inspect `openresty -V`: when it reports `apisix-nginx-module`, APISIX sets the HTTP/2 `:authority` pseudo-header directly. Without the module, APISIX sets `Host` as the compatibility fallback; conforming gRPC servers use it when `:authority` is absent.

For a custom build, verify the target binary and generated configuration instead of assuming a minimum module version:

```shell
openresty -V 2>&1 | grep -F "apisix-nginx-module"
grep -n "grpc_set_header" conf/nginx.conf
```

Send a request through each intended `pass_host` mode and inspect the authority recorded by the gRPC upstream. An Admin API success only validates the resource; it does not prove what the target Runtime generated or what the upstream received.

### Example

#### create proxying gRPC route

Here's an example, to proxying gRPC service by specified route:

* attention: the `scheme` of the route's upstream must be `grpc` or `grpcs`.
* attention: APISIX use TLS‑encrypted HTTP/2 to expose gRPC service, so need to [config SSL certificate](certificate.md)
* attention: APISIX also support to expose gRPC service with plaintext HTTP/2, which does not rely on TLS, usually used to proxy gRPC service in intranet environment
* the grpc server example：[grpc_server_example](https://github.com/api7/grpc_server_example)

:::note
You can fetch the `admin_key` from `config.yaml` and save to an environment variable with the following command:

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

#### testing HTTP/2 with TLS‑encrypted

Invoking the route created before：

```shell
$ grpcurl -insecure -import-path /pathtoprotos  -proto helloworld.proto  -d '{"name":"apisix"}' 127.0.0.1:9443 helloworld.Greeter.SayHello
{
  "message": "Hello apisix"
}
```

> grpcurl is a CLI tool, similar to curl, that acts as a gRPC client and lets you interact with a gRPC server. For installation, please check out the official [documentation](https://github.com/fullstorydev/grpcurl#installation).

This means that the proxying is working.

#### testing HTTP/2 with plaintext

By default, the APISIX only listens to `9443` for TLS‑encrypted HTTP/2. You can support HTTP/2 with plaintext via the `node_listen` section under `apisix` in `conf/config.yaml`:

```yaml
apisix:
    node_listen:
        - port: 9080
        - port: 9081
    enable_http2: true
```

Invoking the route created before：

```shell
$ grpcurl -plaintext -import-path /pathtoprotos  -proto helloworld.proto  -d '{"name":"apisix"}' 127.0.0.1:9081 helloworld.Greeter.SayHello
{
  "message": "Hello apisix"
}
```

This means that the proxying is working.

### gRPCS

If your gRPC service encrypts with TLS by itself (so called `gPRCS`, gPRC + TLS), you need to change the `scheme` to `grpcs`. The example above runs gRPCS service on port 50052, to proxy gRPC request, we need to use the configuration below:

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
