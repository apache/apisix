---
title: Control API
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

In Apache APISIX, the control API is used to:

* Expose the internal state of APISIX.
* Control the behavior of a single, isolated APISIX data plane.

To change the default endpoint (`127.0.0.1:9090`) of the Control API server, change the `ip` and `port` in the `control` section in your configuration file (`conf/config.yaml`):

```yaml
apisix:
  ...
  enable_control: true
  control:
    ip: "127.0.0.1"
    port: 9090
```

To enable parameter matching in plugin's control API, add `router: 'radixtree_uri_with_parameter'` to the control section.

**Note**: Never configure the control API server to listen to public traffic.

## Control API Added via Plugins

[Plugins](./terminology/plugin.md) can be enabled to add its control API.

Some Plugins have their own control APIs. See the documentation of the specific Plugin to learn more.

## Plugin Independent Control API

The supported APIs are listed below.

### GET /v1/schema

Introduced in [v2.2](https://github.com/apache/apisix/releases/tag/2.2).

Returns the JSON schema used by the APISIX instance:

```json
{
    "main": {
        "route": {
            "properties": {...}
        },
        "upstream": {
            "properties": {...}
        },
        ...
    },
    "plugins": {
        "example-plugin": {
            "consumer_schema": {...},
            "metadata_schema": {...},
            "schema": {...},
            "type": ...,
            "priority": 0,
            "version": 0.1
        },
        ...
    },
    "stream-plugins": {
        "mqtt-proxy": {
            ...
        },
        ...
    }
}
```

**Note**: Only the enabled `plugins` are returned and they may lack fields like `consumer_schema` or `type` depending on how they were defined.

### GET /v1/healthcheck

Introduced in [v2.3](https://github.com/apache/apisix/releases/tag/2.3).

Returns a [health check](./tutorials/health-check.md) of the APISIX instance.

```json
[
  {
    "nodes": [
      {
        "ip": "52.86.68.46",
        "counter": {
          "http_failure": 0,
          "success": 0,
          "timeout_failure": 0,
          "tcp_failure": 0
        },
        "port": 80,
        "status": "healthy"
      },
      {
        "ip": "100.24.156.8",
        "counter": {
          "http_failure": 5,
          "success": 0,
          "timeout_failure": 0,
          "tcp_failure": 0
        },
        "port": 80,
        "status": "unhealthy"
      }
    ],
    "name": "/apisix/routes/1",
    "type": "http"
  }
]

```

Each of the returned objects contain the following fields:

* name: resource id, where the health checker is reporting from.
* type: health check type: `["http", "https", "tcp"]`.
* nodes: target nodes of the health checker. It is an empty array (`[]`) until the
  health checker registers its targets, which happens the first time the upstream
  serves a request.
* nodes[i].ip: ip address.
* nodes[i].port: port number.
* nodes[i].status: health check result: `["healthy", "unhealthy", "mostly_healthy", "mostly_unhealthy"]`.
* nodes[i].counter.success: success health check count.
* nodes[i].counter.http_failure: http failures count.
* nodes[i].counter.tcp_failure: tcp connect/read/write failures count.
* nodes[i].counter.timeout_failure: timeout count.

A plugin can run active health checks of its own, on nodes that belong to no
upstream. [ai-proxy-multi](./plugins/ai-proxy-multi.md) does this: it probes
every LLM instance and skips the unhealthy ones when it picks a target. Such a
checker is reported with two extra fields:

```json
{
  "name": "/apisix/routes/1#plugins['ai-proxy-multi'].instances[0]",
  "plugin": "ai-proxy-multi",
  "meta": {
    "instance": "openai"
  },
  "type": "http",
  "nodes": [
    {
      "ip": "52.86.68.46",
      "port": 443,
      "status": "healthy",
      "counter": {
        "http_failure": 0,
        "success": 2,
        "timeout_failure": 0,
        "tcp_failure": 0
      }
    }
  ]
}
```

* plugin: name of the plugin owning the health checker. Absent for an upstream health checker.
* meta: filled by the plugin to describe what the checker stands for. Its content is plugin specific; `ai-proxy-multi` reports the instance name.

You can also use `/v1/healthcheck/$src_type/$src_id` to get the health status of specific nodes.

For example, `GET /v1/healthcheck/upstreams/1` returns:

```json
{
  "nodes": [
    {
      "ip": "52.86.68.46",
      "counter": {
        "http_failure": 0,
        "success": 2,
        "timeout_failure": 0,
        "tcp_failure": 0
      },
      "port": 80,
      "status": "healthy"
    },
    {
      "ip": "100.24.156.8",
      "counter": {
        "http_failure": 5,
        "success": 0,
        "timeout_failure": 0,
        "tcp_failure": 0
      },
      "port": 80,
      "status": "unhealthy"
    }
  ],
  "type": "http"
  "name": "/apisix/routes/1"
}

```

:::note

An upstream is shown in the result list as soon as it is configured with a health
checker. Its `nodes` stay empty until the upstream has served requests in any
worker process, because the health checker is only created then.

:::

If you use browser to access the control API URL, then you will get the HTML output:

![Health Check Status Page](https://raw.githubusercontent.com/apache/apisix/master/docs/assets/images/health_check_status_page.png)

### GET /v1/healthcheck/{src_type}/{src_id}/checkers

Returns every health checker one resource owns, as an array of the entries
described above. A resource can own more than one -- its upstream plus one per
plugin instance -- which `GET /v1/healthcheck/$src_type/$src_id` cannot express,
since it returns a single object.

For example, `GET /v1/healthcheck/routes/1/checkers` returns:

```json
[
  {
    "name": "/apisix/routes/1",
    "type": "http",
    "nodes": [...]
  },
  {
    "name": "/apisix/routes/1#plugins['ai-proxy-multi'].instances[0]",
    "plugin": "ai-proxy-multi",
    "meta": {
      "instance": "openai"
    },
    "type": "http",
    "nodes": [...]
  }
]
```

A resource with no health check at all is not an error here: it owns an empty
set of checkers, and the endpoint returns `[]`. `404` is returned only when the
resource itself does not exist.

### POST /v1/gc

Introduced in [v2.8](https://github.com/apache/apisix/releases/tag/2.8).

Triggers a full garbage collection in the HTTP subsystem.

**Note**: When stream proxy is enabled, APISIX runs another Lua VM for the stream subsystem. Full garbage collection is not triggered in this VM.

### GET /v1/routes

Introduced in [v2.10.0](https://github.com/apache/apisix/releases/tag/2.10.0).

Returns all configured [Routes](./terminology/route.md):

```json
[
  {
    "value": {
      "priority": 0,
      "uris": [
        "/hello"
      ],
      "id": "1",
      "upstream": {
        "scheme": "http",
        "pass_host": "pass",
        "nodes": [
          {
            "port": 1980,
            "host": "127.0.0.1",
            "weight": 1
          }
        ],
        "type": "roundrobin",
        "hash_on": "vars"
      },
      "status": 1
    },
    "has_domain": false,
    "orig_modifiedIndex": 1631193445,
    "modifiedIndex": 1631193445,
    "key": "/routes/1"
  }
]
```

### GET /v1/route/{route_id}

Introduced in [v2.10.0](https://github.com/apache/apisix/releases/tag/2.10.0).

Returns the Route with the specified `route_id`:

```json
{
  "value": {
    "priority": 0,
    "uris": [
      "/hello"
    ],
    "id": "1",
    "upstream": {
      "scheme": "http",
      "pass_host": "pass",
      "nodes": [
        {
          "port": 1980,
          "host": "127.0.0.1",
          "weight": 1
        }
      ],
      "type": "roundrobin",
      "hash_on": "vars"
    },
    "status": 1
  },
  "has_domain": false,
  "orig_modifiedIndex": 1631193445,
  "modifiedIndex": 1631193445,
  "key": "/routes/1"
}
```

### GET /v1/services

Introduced in [v2.11.0](https://github.com/apache/apisix/releases/tag/2.11.0).

Returns all the Services:

```json
[
  {
    "has_domain": false,
    "modifiedIndex": 671,
    "key": "/apisix/services/200",
    "createdIndex": 671,
    "value": {
      "upstream": {
          "scheme": "http",
          "hash_on": "vars",
          "pass_host": "pass",
          "type": "roundrobin",
          "nodes": [
            {
              "port": 1980,
              "weight": 1,
              "host": "127.0.0.1"
            }
          ]
      },
      "create_time": 1634552648,
      "id": "200",
      "plugins": {
        "limit-count": {
          "key": "remote_addr",
          "time_window": 60,
          "redis_timeout": 1000,
          "allow_degradation": false,
          "show_limit_quota_header": true,
          "policy": "local",
          "count": 2,
          "rejected_code": 503
        }
      },
      "update_time": 1634552648
    }
  }
]
```

### GET /v1/service/{service_id}

Introduced in [v2.11.0](https://github.com/apache/apisix/releases/tag/2.11.0).

Returns the Service with the specified `service_id`:

```json
{
  "has_domain": false,
  "modifiedIndex": 728,
  "key": "/apisix/services/5",
  "createdIndex": 728,
  "value": {
    "create_time": 1634554563,
    "id": "5",
    "upstream": {
      "scheme": "http",
      "hash_on": "vars",
      "pass_host": "pass",
      "type": "roundrobin",
      "nodes": [
        {
          "port": 1980,
          "weight": 1,
          "host": "127.0.0.1"
        }
      ]
    },
    "update_time": 1634554563
  }
}
```

### GET /v1/upstreams

Introduced in [v2.11.0](https://github.com/apache/apisix/releases/tag/2.11.0).

Dumps all Upstreams:

```json
[
   {
      "value":{
         "scheme":"http",
         "pass_host":"pass",
         "nodes":[
            {
               "host":"127.0.0.1",
               "port":80,
               "weight":1
            },
            {
               "host":"foo.com",
               "port":80,
               "weight":2
            }
         ],
         "hash_on":"vars",
         "update_time":1634543819,
         "key":"remote_addr",
         "create_time":1634539759,
         "id":"1",
         "type":"chash"
      },
      "has_domain":true,
      "key":"\/apisix\/upstreams\/1",
      "createdIndex":938,
      "modifiedIndex":1225
   }
]
```

### GET /v1/upstream/{upstream_id}

Introduced in [v2.11.0](https://github.com/apache/apisix/releases/tag/2.11.0).

Dumps the Upstream with the specified `upstream_id`:

```json
{
   "value":{
      "scheme":"http",
      "pass_host":"pass",
      "nodes":[
         {
            "host":"127.0.0.1",
            "port":80,
            "weight":1
         },
         {
            "host":"foo.com",
            "port":80,
            "weight":2
         }
      ],
      "hash_on":"vars",
      "update_time":1634543819,
      "key":"remote_addr",
      "create_time":1634539759,
      "id":"1",
      "type":"chash"
   },
   "has_domain":true,
   "key":"\/apisix\/upstreams\/1",
   "createdIndex":938,
   "modifiedIndex":1225
}
```

### GET /v1/plugin_metadatas

Introduced in [v3.0.0](https://github.com/apache/apisix/releases/tag/3.0.0).

Dumps all plugin_metadatas:

```json
[
    {
        "log_format": {
            "upstream_response_time": "$upstream_response_time"
        },
        "id": "file-logger"
    },
    {
        "ikey": 1,
        "skey": "val",
        "id": "example-plugin"
    }
]
```

### GET /v1/plugin_metadata/{plugin_name}

Introduced in [v3.0.0](https://github.com/apache/apisix/releases/tag/3.0.0).

Dumps the metadata with the specified `plugin_name`:

```json
{
    "log_format": {
        "upstream_response_time": "$upstream_response_time"
    },
    "id": "file-logger"
}
```

Both dumps replace the keys of the [ssl-session-ticket](./plugins/ssl-session-ticket.md) metadata with `<redacted>`.

### GET /v1/ssl_session_ticket

Reports the TLS session ticket keys of the business TLS listeners on this node, see [ssl-session-ticket](./plugins/ssl-session-ticket.md). The endpoint is there whether the Plugin is enabled or not. It only reads the state of the node, changes nothing, and always responds `200`: check `status` and `reason`. It never returns the keys, their names, or anything derived from them.

```shell
curl http://127.0.0.1:9090/v1/ssl_session_ticket
```

```json
{
    "status": "ok",
    "reason": null,
    "enabled": true,
    "key_count": 2,
    "effective_key_count": 2,
    "fully_applied": true,
    "version": "b0181944:3",
    "source": "external",
    "source_version": "222",
    "updated_at": "2026-10-28T06:53:04Z",
    "updated_at_sec_ago": 12,
    "workers": {"total": 4, "applied": 4, "pending": 0, "failed": 0},
    "subsystems": {
        "http": {"applicable": true, "status": "ok", "reason": null, "contexts": 1,
                 "workers": {"total": 4, "applied": 4, "pending": 0, "failed": 0},
                 "draining": {"total": 0, "applied": 0, "pending": 0, "failed": 0}},
        "stream": {"applicable": true, "status": "ok", "reason": null, "contexts": 2,
                   "workers": {"total": 4, "applied": 4, "pending": 0, "failed": 0},
                   "draining": {"total": 0, "applied": 0, "pending": 0, "failed": 0}}
    },
    "generator": {"executes": false, "state": "idle", "last_generated_at": null, "error": null},
    "warnings": [],
    "last_apply_error": null
}
```

| Field               | Description |
|---------------------|-------------|
| status, reason      | The conclusion for the node, see below. |
| enabled             | Whether this node allows its business TLS listeners to use the shared keys (`apisix.ssl.ssl_session_tickets`). It does not tell whether they do. |
| key_count           | The number of keys this node should use: 0 when the local switch is off, the keys are disabled, empty or unavailable. |
| effective_key_count | The number of keys every business TLS context of the node uses, once they all have converged; `null` otherwise. |
| fully_applied       | Whether every business TLS context of the node, including the ones of the workers still shutting down, uses the current target. |
| version             | The local version of the target published on this node. Do not compare it across nodes. |
| source, source_version | The source of the keys and the revision of their metadata (the etcd revision, the configuration version in the API-driven standalone mode, or the order in which the node loaded the configuration file). Nodes of the same etcd cluster can be compared with it. `null` when there are no keys to read. |
| updated_at, updated_at_sec_ago | When this node published the target (UTC) and how long ago. They are no health indicator. |
| workers             | The worker processes of the node, each counted once whatever the subsystems it serves, the ones still shutting down included: `applied` when all its business TLS contexts use the current target, `failed` when one of them failed, `pending` otherwise. |
| subsystems          | Per subsystem (`http`, `stream`): `applicable` (whether it has business TLS contexts), `status` and `reason`, `contexts` (the number of business TLS contexts of a worker), `workers` (the worker processes of the current configuration, the ones that have not reported yet included) and `draining` (the worker processes of a previous configuration that still run). A subsystem that is not enabled is `off` and not applicable. |
| generator           | On the `traditional` and `control_plane` nodes with etcd, which apply the local policy: `executes` (whether this node generates the keys), `state` (`idle` when it does not generate them, `ok`, `conflict` when the nodes do not have the same policy, or `failed`, also when the generator has not reported for 30 seconds), `last_generated_at` (when the keys were last generated, UTC) and `error`. `null` on the other nodes. |
| warnings            | Security warnings that do not change the status: `encryption_disabled` or `default_keyring`. |
| last_apply_error    | The reason of the latest failure, never containing any key. |

| status / reason | When |
|-----------------|------|
| `degraded` / `invalid_state`, `module_not_active` or `apply_failed` | Storing, loading or applying the keys failed, whatever the target. `module_not_active` means that nothing applies the keys to the TLS listeners of this node: the APISIX Runtime does not take them over, or could not register a listener. A listener that failed uses no shared key. |
| `degraded` / `worker_lag` | Some worker process has not applied the current target yet, for example a worker that still holds keys after they were disabled. |
| `off` / `local_switch_off`, `disabled_by_policy` or `empty_keys` | Every TLS listener has converged to not using shared keys. `empty_keys` also covers a node where the Plugin is not enabled. A node without any business TLS listener is `off` as well. |
| `ok` / `null` | Every TLS listener uses the current keys. |

The status only reads the state of the node, a bounded number of times: when the state keeps changing while it is read, it reports `worker_lag` rather than a mixed result. Querying it does not make the workers apply anything.

Without the HTTP subsystem (`proxy_mode: stream`), the Control API server only serves this endpoint.

### PUT /v1/plugins/reload

Introduced in [v3.9.0](https://github.com/apache/apisix/releases/tag/3.9.0)

Triggers a hot reload of the plugins.

```shell
curl "http://127.0.0.1:9090/v1/plugins/reload" -X PUT
```

### GET /v1/discovery/{service}/dump

Get memory dump of discovered service endpoints and configuration details:

```json
{
  "endpoints": [
    {
      "endpoints": [
        {
          "value": "{\"https\":[{\"host\":\"172.18.164.170\",\"port\":6443,\"weight\":50},{\"host\":\"172.18.164.171\",\"port\":6443,\"weight\":50},{\"host\":\"172.18.164.172\",\"port\":6443,\"weight\":50}]}",
          "name": "default/kubernetes"
        },
        {
          "value": "{\"metrics\":[{\"host\":\"172.18.164.170\",\"port\":2379,\"weight\":50},{\"host\":\"172.18.164.171\",\"port\":2379,\"weight\":50},{\"host\":\"172.18.164.172\",\"port\":2379,\"weight\":50}]}",
          "name": "kube-system/etcd"
        },
        {
          "value": "{\"http-85\":[{\"host\":\"172.64.89.2\",\"port\":85,\"weight\":50}]}",
          "name": "test-ws/testing"
        }
      ],
      "id": "first"
    }
  ],
  "config": [
    {
      "default_weight": 50,
      "id": "first",
      "client": {
        "token": "xxx"
      },
      "service": {
        "host": "172.18.164.170",
        "port": "6443",
        "schema": "https"
      },
      "shared_size": "1m"
    }
  ]
}
```

## GET /v1/discovery/{service}/show_dump_file

Get configured services details.

```json
{
  "services": {
    "service_a": [
      {
        "host": "172.19.5.12",
        "port": 8000,
        "weight": 120
      },
      {
        "host": "172.19.5.13",
        "port": 8000,
        "weight": 120
      }
    ]
  },
  "expire": 0,
  "last_update": 1615877468
}
```
