---
title: Serverless Functions (serverless)
keywords:
  - Apache APISIX
  - API Gateway
  - Plugin
  - Serverless
description: The serverless plugins, `serverless-pre-function` and `serverless-post-function`, allow you to dynamically run Lua functions at specified phases in APISIX.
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
  <link rel="canonical" href="https://docs.api7.ai/hub/serverless-functions" />
</head>

import Tabs from '@theme/Tabs';
import TabItem from '@theme/TabItem';

## Description

The serverless functions consist of two plugins, `serverless-pre-function` and `serverless-post-function`. These plugins enable the execution of user-defined logic at the beginning and end of the [execution phases](../terminology/plugin.md#plugins-execution-lifecycle) the functions hook to.

## Attributes

| Name      | Type          | Required | Default  | Valid values                                                                 | Description                                                      |
|-----------|---------------|----------|----------|------------------------------------------------------------------------------|------------------------------------------------------------------|
| phase     | string        | False    | "access" | ["rewrite", "access", "header_filter", "body_filter", "log", "before_proxy"] | Phase in which the plugin runs the functions. |
| functions | array[string] | True     |          |                                                                              | List of functions that are executed sequentially.                |

## Tips for Writing Functions

Each entry in `functions` is a Lua chunk that must return a function. The plugin loads the chunk to obtain the function, then calls the function during the configured phase.

The chunk can initialize local variables. For example, this function counts calls and writes the count to the error log.

```lua
local count = 0
return function()
    count = count + 1
    ngx.log(ngx.WARN, "worker ", ngx.worker.id(), " function calls: ", count)
end
```

Each worker has its own counter. The counter resets when the worker reloads the function or restarts.

The plugin rejects the following chunk because it returns a number instead of a function.

```lua
local count = 1
return count
```

### Return an Early Response

During `rewrite`, `access`, or `before_proxy`, a function can return an HTTP status code and a response body to end the request before proxying. If it returns no values, the plugin runs the next function in the list.

Apply the following `serverless-pre-function` configuration to a test route that accepts both `GET` and `POST` requests.

```json
{
  "phase": "access",
  "functions": [
    "return function() if ngx.var.request_method == \"POST\" then return 403, \"POST is disabled\" end end",
    "return function() ngx.log(ngx.WARN, \"continued request\") end"
  ]
}
```

Send both requests to the route. Replace the URL with the address of your test route.

```shell
ROUTE_URL="http://127.0.0.1:9080/anything/early-response"
curl -i -X POST "$ROUTE_URL"
curl -i "$ROUTE_URL"
```

- For `POST`, APISIX returns `403` with the body `POST is disabled`. It skips the second function and does not forward the request to the upstream.
- For `GET`, the second function writes `continued request` to the error log at the `warn` level. APISIX continues processing the request.

In `header_filter`, `body_filter`, and `log`, returning a status code and body skips the remaining functions in the same list for that invocation. It does not send a new HTTP response.

## Examples

:::note

You can fetch the `admin_key` from `config.yaml` and save to an environment variable with the following command:

```bash
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
```

For the ADC examples, use an isolated APISIX instance. Run `adc diff -f adc.yaml` before each `adc sync` and check for unexpected changes or deletions. When an example builds on a previous step, keep the earlier resources in `adc.yaml`.

:::

The examples below demonstrate how you can configure the `serverless-pre-function` and `serverless-post-function` plugins for different scenarios.

### Log Information before and after a Phase

The example below demonstrates how you can configure the serverless plugins to execute custom logics to log information to error logs before and after the `rewrite` [phase](../terminology/plugin.md#plugins-execution-lifecycle).

Create a Route as such:

<Tabs
groupId="api"
defaultValue="admin-api"
values={[
{label: 'Admin API', value: 'admin-api'},
{label: 'ADC', value: 'adc'},
{label: 'Ingress Controller', value: 'aic'}
]}>

<TabItem value="admin-api">

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "serverless-pre-route",
    "uri": "/anything",
    "plugins": {
      "serverless-pre-function": {
        "phase": "rewrite",
        "functions" : [
          "return function() ngx.log(ngx.ERR, \"serverless pre function\"); end"
        ]
      },
      "serverless-post-function": {
        "phase": "rewrite",
        "functions" : [
          "return function(conf, ctx) ngx.log(ngx.ERR, \"match uri \", ctx.curr_req_matched and ctx.curr_req_matched._path); end"
        ]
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

</TabItem>

<TabItem value="adc">

```yaml title="adc.yaml"
services:
  - name: httpbin
    routes:
      - name: serverless-pre-route
        uris:
          - /anything
        plugins:
          serverless-pre-function:
            phase: rewrite
            functions:
              - |
                return function()
                  ngx.log(ngx.ERR, "serverless pre function")
                end
          serverless-post-function:
            phase: rewrite
            functions:
              - |
                return function(conf, ctx)
                  ngx.log(ngx.ERR, "match uri ", ctx.curr_req_matched and ctx.curr_req_matched._path)
                end
    upstream:
      type: roundrobin
      nodes:
        - host: httpbin.org
          port: 80
          weight: 1
```

Synchronize the configuration to the gateway:

```shell
adc sync -f adc.yaml
```

</TabItem>

<TabItem value="aic">

<Tabs
groupId="k8s-api"
defaultValue="gateway-api"
values={[
{label: 'Gateway API', value: 'gateway-api'},
{label: 'APISIX CRD', value: 'apisix-crd'}
]}>

<TabItem value="gateway-api">

```yaml title="serverless-functions-ic.yaml"
apiVersion: v1
kind: Service
metadata:
  namespace: aic
  name: httpbin-external-domain
spec:
  type: ExternalName
  externalName: httpbin.org
---
apiVersion: apisix.apache.org/v1alpha1
kind: PluginConfig
metadata:
  namespace: aic
  name: serverless-functions-plugin-config
spec:
  plugins:
    - name: serverless-pre-function
      config:
        phase: rewrite
        functions:
          - |
            return function()
              ngx.log(ngx.ERR, "serverless pre function")
            end
    - name: serverless-post-function
      config:
        phase: rewrite
        functions:
          - |
            return function(conf, ctx)
              ngx.log(ngx.ERR, "match uri ", ctx.curr_req_matched and ctx.curr_req_matched._path)
            end
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  namespace: aic
  name: serverless-pre-route
spec:
  parentRefs:
    - name: apisix
  rules:
    - matches:
        - path:
            type: Exact
            value: /anything
      filters:
        - type: ExtensionRef
          extensionRef:
            group: apisix.apache.org
            kind: PluginConfig
            name: serverless-functions-plugin-config
      backendRefs:
        - name: httpbin-external-domain
          port: 80
```

</TabItem>

<TabItem value="apisix-crd">

```yaml title="serverless-functions-ic.yaml"
apiVersion: apisix.apache.org/v2
kind: ApisixUpstream
metadata:
  namespace: aic
  name: httpbin-external-domain
spec:
  ingressClassName: apisix
  externalNodes:
  - type: Domain
    name: httpbin.org
---
apiVersion: apisix.apache.org/v2
kind: ApisixRoute
metadata:
  namespace: aic
  name: serverless-pre-route
spec:
  ingressClassName: apisix
  http:
    - name: serverless-pre-route
      match:
        paths:
          - /anything
      upstreams:
        - name: httpbin-external-domain
      plugins:
        - name: serverless-pre-function
          config:
            phase: rewrite
            functions:
              - |
                return function()
                  ngx.log(ngx.ERR, "serverless pre function")
                end
        - name: serverless-post-function
          config:
            phase: rewrite
            functions:
              - |
                return function(conf, ctx)
                  ngx.log(ngx.ERR, "match uri ", ctx.curr_req_matched and ctx.curr_req_matched._path)
                end
```

</TabItem>

</Tabs>

Apply the configuration:

```shell
kubectl apply -f serverless-functions-ic.yaml
```

</TabItem>

</Tabs>

Send the request to the Route:

```shell
curl -i "http://127.0.0.1:9080/anything"
```

You should receive an `HTTP/1.1 200 OK` response and see the following entries in the error log:

```text
2024/05/09 15:07:09 [error] 51#51: *3963 [lua] [string "return function() ngx.log(ngx.ERR, "serverles..."]:1: func(): serverless pre function, client: 172.21.0.1, server: _, request: "GET /anything HTTP/1.1", host: "127.0.0.1:9080"
2024/05/09 15:16:58 [error] 50#50: *9343 [lua] [string "return function(conf, ctx) ngx.log(ngx.ERR, "..."]:1: func(): match uri /anything, client: 172.21.0.1, server: _, request: "GET /anything HTTP/1.1", host: "127.0.0.1:9080"
```

The first entry is added by the pre-function and the second entry is added by the post-function.

### Modify Request Headers

The following example replaces one request header and removes another before proxying the request. A post-function in the same phase reads the replaced value and copies it to a verification header. This verifies that later plugins and the upstream receive the updated request state.

<Tabs
groupId="api"
defaultValue="admin-api"
values={[
{label: 'Admin API', value: 'admin-api'},
{label: 'ADC', value: 'adc'},
{label: 'Ingress Controller', value: 'aic'}
]}>

<TabItem value="admin-api">

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "serverless-request-headers",
    "uri": "/headers",
    "plugins": {
      "serverless-pre-function": {
        "phase": "rewrite",
        "functions": [
          "return function(conf, ctx) local core = require(\"apisix.core\"); core.request.set_header(ctx, \"X-Request-Source\", \"gateway\"); core.request.set_header(ctx, \"X-Legacy-Token\", nil) end"
        ]
      },
      "serverless-post-function": {
        "phase": "rewrite",
        "functions": [
          "return function(conf, ctx) local core = require(\"apisix.core\"); local source = core.request.header(ctx, \"X-Request-Source\"); core.request.set_header(ctx, \"X-Observed-Request-Source\", source) end"
        ]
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

</TabItem>

<TabItem value="adc">

```yaml title="adc.yaml"
services:
  - name: serverless-request-headers
    labels:
      docs-example: serverless-functions
    routes:
      - name: serverless-request-headers
        uris:
          - /headers
        plugins:
          serverless-pre-function:
            phase: rewrite
            functions:
              - |
                return function(conf, ctx)
                  local core = require("apisix.core")
                  core.request.set_header(ctx, "X-Request-Source", "gateway")
                  core.request.set_header(ctx, "X-Legacy-Token", nil)
                end
          serverless-post-function:
            phase: rewrite
            functions:
              - |
                return function(conf, ctx)
                  local core = require("apisix.core")
                  local source = core.request.header(ctx, "X-Request-Source")
                  core.request.set_header(ctx, "X-Observed-Request-Source", source)
                end
    upstream:
      type: roundrobin
      nodes:
        - host: httpbin.org
          port: 80
          weight: 1
```

Synchronize the configuration to APISIX:

```shell
adc sync -f adc.yaml
```

</TabItem>

<TabItem value="aic">

<Tabs
groupId="k8s-api"
defaultValue="gateway-api"
values={[
{label: 'Gateway API', value: 'gateway-api'},
{label: 'APISIX CRD', value: 'apisix-crd'}
]}>

<TabItem value="gateway-api">

```yaml title="serverless-request-headers-ic.yaml"
apiVersion: v1
kind: Service
metadata:
  namespace: aic
  name: httpbin-external-domain
spec:
  type: ExternalName
  externalName: httpbin.org
---
apiVersion: apisix.apache.org/v1alpha1
kind: PluginConfig
metadata:
  namespace: aic
  name: serverless-request-headers
spec:
  plugins:
    - name: serverless-pre-function
      config:
        phase: rewrite
        functions:
          - |
            return function(conf, ctx)
              local core = require("apisix.core")
              core.request.set_header(ctx, "X-Request-Source", "gateway")
              core.request.set_header(ctx, "X-Legacy-Token", nil)
            end
    - name: serverless-post-function
      config:
        phase: rewrite
        functions:
          - |
            return function(conf, ctx)
              local core = require("apisix.core")
              local source = core.request.header(ctx, "X-Request-Source")
              core.request.set_header(ctx, "X-Observed-Request-Source", source)
            end
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  namespace: aic
  name: serverless-request-headers
spec:
  parentRefs:
    - name: apisix
  rules:
    - matches:
        - path:
            type: Exact
            value: /headers
      filters:
        - type: ExtensionRef
          extensionRef:
            group: apisix.apache.org
            kind: PluginConfig
            name: serverless-request-headers
      backendRefs:
        - name: httpbin-external-domain
          port: 80
```

</TabItem>

<TabItem value="apisix-crd">

```yaml title="serverless-request-headers-ic.yaml"
apiVersion: apisix.apache.org/v2
kind: ApisixUpstream
metadata:
  namespace: aic
  name: httpbin-external-domain
spec:
  ingressClassName: apisix
  externalNodes:
  - type: Domain
    name: httpbin.org
---
apiVersion: apisix.apache.org/v2
kind: ApisixRoute
metadata:
  namespace: aic
  name: serverless-request-headers
spec:
  ingressClassName: apisix
  http:
    - name: serverless-request-headers
      match:
        paths:
          - /headers
      upstreams:
        - name: httpbin-external-domain
      plugins:
        - name: serverless-pre-function
          enable: true
          config:
            phase: rewrite
            functions:
              - |
                return function(conf, ctx)
                  local core = require("apisix.core")
                  core.request.set_header(ctx, "X-Request-Source", "gateway")
                  core.request.set_header(ctx, "X-Legacy-Token", nil)
                end
        - name: serverless-post-function
          enable: true
          config:
            phase: rewrite
            functions:
              - |
                return function(conf, ctx)
                  local core = require("apisix.core")
                  local source = core.request.header(ctx, "X-Request-Source")
                  core.request.set_header(ctx, "X-Observed-Request-Source", source)
                end
```

</TabItem>

</Tabs>

Apply the configuration:

```shell
kubectl apply -f serverless-request-headers-ic.yaml
```

</TabItem>

</Tabs>

The pre-function uses `core.request.set_header(ctx, name, value)` to keep the request and APISIX context caches consistent. Passing `nil` as the value removes a header. The post-function runs later in the `rewrite` phase, reads the updated `X-Request-Source` value, and copies it to `X-Observed-Request-Source`.

Send a request with the header that the pre-function removes:

```shell
curl -s "http://127.0.0.1:9080/headers" \
  -H "X-Request-Source: client" \
  -H "X-Legacy-Token: must-not-reach-upstream" \
  | jq '{
      request_source: .headers["X-Request-Source"],
      observed_request_source: .headers["X-Observed-Request-Source"],
      legacy_token: .headers["X-Legacy-Token"]
    }'
```

You should receive the following response:

```json
{
  "request_source": "gateway",
  "observed_request_source": "gateway",
  "legacy_token": null
}
```

The matching `request_source` and `observed_request_source` values show that the post-function read the changed request state. The `null` value shows that the removed header did not reach the upstream.

`X-Forwarded-For` is a special case. APISIX appends the connection address when proxying this header upstream, and the [`apisix.trusted_addresses` configuration](real-ip.md#trust-forwarded-client-information) can discard an inbound chain before plugins run. Verify the complete value received by the upstream for the deployed version and trust configuration. Use request-header APIs instead of generated NGINX variables in a serverless function.

### Register Custom Variables

The example below demonstrates how you can register custom built-in variables using the serverless plugins and use the newly created variable in logs.

:::info

This example cannot be completed with the Ingress Controller because it does not support configuring Route labels.

:::

Start an example rsyslog server:

```shell
docker run -d -p 514:514 --name example-rsyslog-server rsyslog/syslog_appliance_alpine
```

Create a [Service](../terminology/service.md) with a serverless function to register a custom variable `a6_route_labels`, enable a logging plugin to later log the custom variable, and configure an upstream:

<Tabs
groupId="api"
defaultValue="admin-api"
values={[
{label: 'Admin API', value: 'admin-api'},
{label: 'ADC', value: 'adc'}
]}>

<TabItem value="admin-api">

```shell
curl "http://127.0.0.1:9180/apisix/admin/services" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id":"srv_custom_var",
    "plugins": {
      "serverless-pre-function": {
        "phase": "rewrite",
        "functions": [
          "return function() local core = require \"apisix.core\" core.ctx.register_var(\"a6_route_labels\", function(ctx) local route = ctx.matched_route and ctx.matched_route.value if route and route.labels then return route.labels end return nil end); end"
        ]
      },
      "syslog": {
        "host" : "172.0.0.1",
        "port" : 514,
        "flush_limit" : 1
      }
    },
    "upstream": {
      "nodes": {
        "httpbin.org:80": 1
      }
    }
  }'
```

</TabItem>

<TabItem value="adc">

```yaml title="adc.yaml"
services:
  - name: srv-custom-var
    plugins:
      serverless-pre-function:
        phase: rewrite
        functions:
          - |
            return function()
              local core = require("apisix.core")
              core.ctx.register_var("a6_route_labels", function(ctx)
                local route = ctx.matched_route and ctx.matched_route.value
                if route and route.labels then
                  return route.labels
                end
                return nil
              end)
            end
      syslog:
        host: 172.0.0.1
        port: 514
        flush_limit: 1
    upstream:
      nodes:
        - host: httpbin.org
          port: 80
          weight: 1
```

Synchronize the configuration to the gateway:

```shell
adc sync -f adc.yaml
```

</TabItem>

</Tabs>

Next, update the log format for all `syslog` instances with the new variable by configuring the [Plugin metadata](../terminology/plugin-metadata.md):

<Tabs
groupId="api"
defaultValue="admin-api"
values={[
{label: 'Admin API', value: 'admin-api'},
{label: 'ADC', value: 'adc'}
]}>

<TabItem value="admin-api">

```shell
curl "http://127.0.0.1:9180/apisix/admin/plugin_metadata/syslog" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "log_format": {
      "host": "$host",
      "client_ip": "$remote_addr",
      "labels": "$a6_route_labels"
    }
  }'
```

</TabItem>

<TabItem value="adc">

```yaml title="adc.yaml"
plugin_metadata:
  syslog:
    log_format:
      host: "$host"
      client_ip: "$remote_addr"
      labels: "$a6_route_labels"
```

Synchronize the configuration to the gateway:

```shell
adc sync -f adc.yaml
```

</TabItem>

</Tabs>

Finally, create a Route:

<Tabs
groupId="api"
defaultValue="admin-api"
values={[
{label: 'Admin API', value: 'admin-api'},
{label: 'ADC', value: 'adc'}
]}>

<TabItem value="admin-api">

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id":"route_custom_var",
    "uri":"/get",
    "service_id": "srv_custom_var",
    "labels": {
      "key": "test_a6_route_labels"
    }
}'
```

</TabItem>

<TabItem value="adc">

```yaml title="adc.yaml"
# Other Configs
services:
  - name: srv-custom-var
    routes:
      - name: route-custom-var
        uris:
          - /get
        labels:
          key: test_a6_route_labels
```

Synchronize the configuration to the gateway:

```shell
adc sync -f adc.yaml
```

</TabItem>

</Tabs>

To verify the variable registration, send a request to the Route:

```shell
curl "http://127.0.0.1:9080/get"
```

You should see a log entry in your syslog server similar to the following:

```json
{
  "host":"127.0.0.1",
  "route_id":"route_custom_var",
  "client_ip":"172.19.0.1",
  "labels":{
    "key":"test_a6_route_labels"
  },
  "service_id":"srv_custom_var"
}
```

This verifies the custom variable was registered and it logs the `labels` information in a Route successfully.

### Modify a Specific Field in Response Body

The example below demonstrates how you can use the serverless plugins to remove a specific field from a JSON response body.

Before proceeding with the removal, first configure a Route as follows to see the unmodified response:

<Tabs
groupId="api"
defaultValue="admin-api"
values={[
{label: 'Admin API', value: 'admin-api'},
{label: 'ADC', value: 'adc'},
{label: 'Ingress Controller', value: 'aic'}
]}>

<TabItem value="admin-api">

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id":"serverless-remove-body-info",
    "uri": "/get",
    "upstream": {
      "type": "roundrobin",
      "nodes": {
        "httpbin.org:80": 1
      }
    }
  }'
```

</TabItem>

<TabItem value="adc">

```yaml title="adc.yaml"
services:
  - name: httpbin
    routes:
      - name: serverless-remove-body-info
        uris:
          - /get
    upstream:
      type: roundrobin
      nodes:
        - host: httpbin.org
          port: 80
          weight: 1
```

Synchronize the configuration to the gateway:

```shell
adc sync -f adc.yaml
```

</TabItem>

<TabItem value="aic">

<Tabs
groupId="k8s-api"
defaultValue="gateway-api"
values={[
{label: 'Gateway API', value: 'gateway-api'},
{label: 'APISIX CRD', value: 'apisix-crd'}
]}>

<TabItem value="gateway-api">

```yaml title="serverless-remove-body-ic.yaml"
apiVersion: v1
kind: Service
metadata:
  namespace: aic
  name: httpbin-external-domain
spec:
  type: ExternalName
  externalName: httpbin.org
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  namespace: aic
  name: serverless-remove-body-info
spec:
  parentRefs:
    - name: apisix
  rules:
    - matches:
        - path:
            type: Exact
            value: /get
      backendRefs:
        - name: httpbin-external-domain
          port: 80
```

</TabItem>

<TabItem value="apisix-crd">

```yaml title="serverless-remove-body-ic.yaml"
apiVersion: apisix.apache.org/v2
kind: ApisixUpstream
metadata:
  namespace: aic
  name: httpbin-external-domain
spec:
  ingressClassName: apisix
  externalNodes:
  - type: Domain
    name: httpbin.org
---
apiVersion: apisix.apache.org/v2
kind: ApisixRoute
metadata:
  namespace: aic
  name: serverless-remove-body-info
spec:
  ingressClassName: apisix
  http:
    - name: serverless-remove-body-info
      match:
        paths:
          - /get
      upstreams:
        - name: httpbin-external-domain
```

</TabItem>

</Tabs>

Apply the configuration:

```shell
kubectl apply -f serverless-remove-body-ic.yaml
```

</TabItem>

</Tabs>

Send a request to the Route:

```shell
curl "http://127.0.0.1:9080/get"
```

You should see a response similar to the following with your host and proxy's IP information:

```json
{
  "args": {},
  "headers": {
    "Accept": "*/*",
    "Host": "127.0.0.1",
    "User-Agent": "curl/8.4.0",
    "X-Amzn-Trace-Id": "Root=1-663db30f-51448a1b635f2f4338a4fcfc",
    "X-Forwarded-Host": "127.0.0.1"
  },
  "origin": "172.19.0.1, 43.252.208.84",
  "url": "http://127.0.0.1/get"
}
```

To remove the `origin` field from the response, update the Route with serverless plugins:

<Tabs
groupId="api"
defaultValue="admin-api"
values={[
{label: 'Admin API', value: 'admin-api'},
{label: 'ADC', value: 'adc'},
{label: 'Ingress Controller', value: 'aic'}
]}>

<TabItem value="admin-api">

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes/serverless-remove-body-info" -X PATCH \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "plugins": {
      "serverless-pre-function": {
        "phase": "header_filter",
        "functions" : [
          "return function(conf, ctx) local core = require(\"apisix.core\") core.response.clear_header_as_body_modified() end"
        ]
      },
      "serverless-post-function": {
        "phase": "body_filter",
        "functions" : [
          "return function(conf, ctx) local cjson = require(\"cjson\") local core = require(\"apisix.core\") local body = core.response.hold_body_chunk(ctx) if not body then return end body = cjson.decode(body) body.origin = nil body = cjson.encode(body) ngx.arg[1] = body end"
        ]
      }
    }
  }'
```

</TabItem>

<TabItem value="adc">

```yaml title="adc.yaml"
services:
  - name: httpbin
    routes:
      - name: serverless-remove-body-info
        uris:
          - /get
        plugins:
          serverless-pre-function:
            phase: header_filter
            functions:
              - |
                return function(conf, ctx)
                  local core = require("apisix.core")
                  core.response.clear_header_as_body_modified()
                end
          serverless-post-function:
            phase: body_filter
            functions:
              - |
                return function(conf, ctx)
                  local cjson = require("cjson")
                  local core = require("apisix.core")
                  local body = core.response.hold_body_chunk(ctx)
                  if not body then
                    return
                  end
                  body = cjson.decode(body)
                  body.origin = nil
                  body = cjson.encode(body)
                  ngx.arg[1] = body
                end
    upstream:
      type: roundrobin
      nodes:
        - host: httpbin.org
          port: 80
          weight: 1
```

Synchronize the configuration to the gateway:

```shell
adc sync -f adc.yaml
```

</TabItem>

<TabItem value="aic">

<Tabs
groupId="k8s-api"
defaultValue="gateway-api"
values={[
{label: 'Gateway API', value: 'gateway-api'},
{label: 'APISIX CRD', value: 'apisix-crd'}
]}>

<TabItem value="gateway-api">

```yaml title="serverless-remove-body-ic.yaml"
# Other Configs
# ---
apiVersion: apisix.apache.org/v1alpha1
kind: PluginConfig
metadata:
  namespace: aic
  name: serverless-remove-body-plugin-config
spec:
  plugins:
    - name: serverless-pre-function
      config:
        phase: header_filter
        functions:
          - |
            return function(conf, ctx)
              local core = require("apisix.core")
              core.response.clear_header_as_body_modified()
            end
    - name: serverless-post-function
      config:
        phase: body_filter
        functions:
          - |
            return function(conf, ctx)
              local cjson = require("cjson")
              local core = require("apisix.core")
              local body = core.response.hold_body_chunk(ctx)
              if not body then
                return
              end
              body = cjson.decode(body)
              body.origin = nil
              body = cjson.encode(body)
              ngx.arg[1] = body
            end
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  namespace: aic
  name: serverless-remove-body-info
spec:
  parentRefs:
    - name: apisix
  rules:
    - matches:
        - path:
            type: Exact
            value: /get
      filters:
        - type: ExtensionRef
          extensionRef:
            group: apisix.apache.org
            kind: PluginConfig
            name: serverless-remove-body-plugin-config
      backendRefs:
        - name: httpbin-external-domain
          port: 80
```

</TabItem>

<TabItem value="apisix-crd">

```yaml title="serverless-remove-body-ic.yaml"
# Other Configs
# ---
apiVersion: apisix.apache.org/v2
kind: ApisixRoute
metadata:
  namespace: aic
  name: serverless-remove-body-info
spec:
  ingressClassName: apisix
  http:
    - name: serverless-remove-body-info
      match:
        paths:
          - /get
      upstreams:
        - name: httpbin-external-domain
      plugins:
        - name: serverless-pre-function
          config:
            phase: header_filter
            functions:
              - |
                return function(conf, ctx)
                  local core = require("apisix.core")
                  core.response.clear_header_as_body_modified()
                end
        - name: serverless-post-function
          config:
            phase: body_filter
            functions:
              - |
                return function(conf, ctx)
                  local cjson = require("cjson")
                  local core = require("apisix.core")
                  local body = core.response.hold_body_chunk(ctx)
                  if not body then
                    return
                  end
                  body = cjson.decode(body)
                  body.origin = nil
                  body = cjson.encode(body)
                  ngx.arg[1] = body
                end
```

</TabItem>

</Tabs>

Apply the configuration:

```shell
kubectl apply -f serverless-remove-body-ic.yaml
```

</TabItem>

</Tabs>

The pre-function calls `clear_header_as_body_modified` to clear body-related response headers such as `Content-Length`. The post-function collects the response body with `hold_body_chunk`, decodes the JSON payload, removes the `origin` field, and writes the updated body back to the response.

Send another request to the Route:

```shell
curl "http://127.0.0.1:9080/get"
```

You should see a response without the `origin` information:

```json
{
  "url":"http://127.0.0.1/get",
  "args":{},
  "headers":{
    "X-Forwarded-Host":"127.0.0.1",
    "Host":"127.0.0.1",
    "Accept":"*/*",
    "User-Agent":"curl/8.4.0",
    "X-Amzn-Trace-Id":"Root=1-663db276-1c15276864294d963c6e1755"
  }
}
```

For simpler response modifications, such as modifying HTTP status codes, request headers, or the entire response body, please use the [`response-rewrite`](./response-rewrite.md) plugin.
