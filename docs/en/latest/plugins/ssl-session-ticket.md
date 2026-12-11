---
title: ssl-session-ticket
keywords:
  - Apache APISIX
  - API Gateway
  - Plugin
  - ssl-session-ticket
  - TLS session ticket
description: The ssl-session-ticket Plugin shares the TLS session ticket keys of the business TLS listeners across the APISIX nodes.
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

## Description

With TLS session tickets, a client resumes a TLS session without a full handshake. The server encrypts the session into a ticket that the client keeps, so the client can resume on any node that holds the same ticket key. The `ssl-session-ticket` Plugin provides one ordered set of ticket keys to all the APISIX nodes that share a configuration: the first key issues tickets, and every key of the set decrypts them.

The keys are meant for the TLS listeners that carry the business traffic: HTTPS, and the Stream proxies that terminate TLS. The Admin API, the Control API and the other management listeners keep their own TLS configuration.

The Plugin is a global system Plugin. It is configured only through its plugin metadata, has no request phase, and cannot be bound to a Route, a Service or a Consumer. It is enabled by default in both `plugins` and `stream_plugins`, so that a Stream-only deployment receives the keys too.

APISIX needs [APISIX Runtime](../FAQ.md#how-do-i-build-the-apisix-runtime-environment) for this Plugin: the keys are kept in a shared memory zone of the main-level `lua {}` block, which is common to the HTTP and the Stream subsystems. The business TLS listeners only use them with an APISIX Runtime that takes over their session ticket keys, see [Business TLS Listeners](#business-tls-listeners).

## Deployments

The keys are submitted through the Admin API, see [Plugin Metadata](#plugin-metadata). APISIX never generates, rotates or removes a key by itself.

| Deployment                            | Keys |
|---------------------------------------|------|
| `traditional` with etcd               | Submitted through the Admin API of any node, used by every node that shares the etcd. |
| `control_plane` and `data_plane`      | Submitted through the Admin API of a `control_plane` node, used by every node. |
| Standalone (YAML, JSON or API-driven) | Taken from the configuration, see [Standalone Mode](#standalone-mode). |

## Business TLS Listeners

Every worker process applies the published keys to the TLS listeners of the business traffic, independently in the HTTP and the Stream subsystems:

* the HTTPS listeners of `apisix.ssl.listen`, HTTP/3 included,
* the Stream listeners of `apisix.stream_proxy.tcp` with `tls: true`, including the internal server that terminates TLS on a listen that also has `tls_passthrough: true`.

The Admin API, the Control API, the Status API, the Prometheus export server, the TLS passthrough of Stream, plain TCP and UDP, and the TLS connections to the upstreams keep their own configuration.

A worker applies a new set of keys within a second, then aligns each new connection with it when the connection reaches its ClientHello, without waiting for handshakes to happen. A listener issues stateless tickets only once the complete set of keys is in place, and stops issuing and accepting them before the keys are removed. Changing the keys closes no connection.

The local switch `apisix.ssl.ssl_session_tickets` decides whether the business listeners of a node use the shared keys. It is true unless it is set to false. When it is false, or when there is no key to use (the Plugin is not enabled, the keys are empty or cannot be loaded), the business listeners issue no stateless ticket:

* With TLS 1.2, a client then only resumes a session through the session cache of the node, which the HTTPS listeners (`shared:SSL:20m`, 10 minutes) and the Stream listeners (`shared:STREAM_SSL:20m`, 5 minutes) have.
* With TLS 1.3, a listener still sends the stateful tickets of its session cache, which only resume on the same node.

This takeover needs an APISIX Runtime whose `apisix-nginx-module` provides it. With an older APISIX Runtime, the listeners keep the behavior of the previous versions: the keys are published, but the TLS listeners do not use them and the Control API reports `module_not_active`.

These listeners ignore a native `ssl_session_ticket_key`, whether a snippet of `nginx_config` sets it or a file that a snippet includes: NGINX logs an error, `ignoring "ssl_session_ticket_key" (takeover configured at ...)`, and the listeners only use the shared keys. To keep the keys of such a file, submit them through the Admin API.

## Plugin Metadata

Submit the complete set of keys to the plugin metadata of `ssl-session-ticket`:

| Name | Type          | Required | Description |
|------|---------------|----------|-------------|
| keys | array[string] | True     | The complete ordered set of keys. Each key is the base64 encoding of 80 random bytes. The first key issues tickets, all the keys decrypt them. At most 256 keys. An empty array means that there is no shared key. |

The 80 bytes of a key are a 16-byte key name, a 32-byte HMAC key and a 32-byte AES key, in the layout of NGINX [ssl_session_ticket_key](https://nginx.org/en/docs/http/ngx_http_ssl_module.html#ssl_session_ticket_key) files. Generate each key with a cryptographically secure random generator, for example:

```shell
openssl rand 80 | base64 -w 0
```

The Admin API applies these rules to the `ssl-session-ticket` metadata:

* `PUT` replaces the whole set. The keys are used exactly as given: APISIX does not add, expire, rotate or remove any of them.
* The request body only accepts `keys`. Any other field, such as `id`, a reference or a per-key time, is rejected. So are a key that is not valid base64, a key that does not decode to 80 bytes, a duplicated key, two keys with the same 16-byte name and more than 256 keys. An invalid request is rejected as a whole: nothing is written and the saved keys stay as they are.
* The keys have no TTL, the `ttl` argument is rejected.
* No response contains the keys, neither in clear text nor encrypted: they are replaced with `<redacted>`. Keep the keys yourself, a `GET` result cannot be submitted again.
* Like the other encrypted fields, the keys are encrypted with `apisix.data_encryption.keyring` before they are saved to etcd when `apisix.data_encryption.enable_encrypt_fields` is true, see [Security](#security). If the encryption fails, the request fails and nothing is written.

## Example Usage

:::note
You can fetch the `admin_key` from `config.yaml` and save to an environment variable with the following command:

```bash
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
```

:::

Configure a private keyring to encrypt the keys, the same on all the nodes, then reload APISIX:

```yaml title="./conf/config.yaml"
apisix:
  data_encryption:
    keyring:
      - <a private key of 16 characters>
```

Submit a first key:

```shell
K1=$(openssl rand 80 | base64 -w 0)

curl http://127.0.0.1:9180/apisix/admin/plugin_metadata/ssl-session-ticket \
  -H "X-API-KEY: $admin_key" -X PUT -d '
{
    "keys": ["'"$K1"'"]
}'
```

```json
{
  "key": "/apisix/plugin_metadata/ssl-session-ticket",
  "value": {
    "id": "ssl-session-ticket",
    "keys": ["<redacted>"]
  }
}
```

To rotate, put a new key first and keep the previous one, so that the tickets issued with it can still be resumed:

```shell
K2=$(openssl rand 80 | base64 -w 0)

curl http://127.0.0.1:9180/apisix/admin/plugin_metadata/ssl-session-ticket \
  -H "X-API-KEY: $admin_key" -X PUT -d '
{
    "keys": ["'"$K2"'", "'"$K1"'"]
}'
```

The next rotation submits `[K3, K2]`, and so on. Each request carries the complete set. To distribute a new key before it issues tickets, submit `[K1, K2]` first, then `[K2, K1]`.

Check on every node that it uses them:

```shell
curl http://127.0.0.1:9090/v1/ssl_session_ticket
```

The response reports `"status": "ok"`, the number of keys, and in `source_version` the revision of the metadata.

To remove the keys, submit an empty array or delete the metadata:

```shell
curl http://127.0.0.1:9180/apisix/admin/plugin_metadata/ssl-session-ticket \
  -H "X-API-KEY: $admin_key" -X DELETE
```

## Standalone Mode

A standalone configuration carries the keys in the plugin metadata:

```yaml title="./conf/apisix.yaml"
plugin_metadata:
  - id: ssl-session-ticket
    keys:
      - <base64 of 80 random bytes>
#END
```

The changes are applied in the order the node loads them, so a configuration file restored from a backup is used even though its modification time is older.

The keys are in clear text in a standalone configuration, and APISIX does not encrypt them. Protect the configuration file. In the API-driven standalone mode, `GET /apisix/admin/configs` returns the configuration as it was given, the keys included, like the other secrets of that configuration.

## Status

The metadata only shows what is saved, not what the nodes use. The Control API of each node reports its own state in [`GET /v1/ssl_session_ticket`](../control-api.md#get-v1ssl_session_ticket): the revision of the keys, the number of keys, the local version and the time it was published, how many worker processes of each subsystem have applied it, and the security warnings. It never returns the keys.

* `ok`: every business TLS listener of the node uses the current keys.
* `off`: every business TLS listener of the node has stopped using shared keys, because of the local switch (`local_switch_off`), or because there is no key (`empty_keys`, also when the Plugin is not enabled). A node without any business TLS listener is `off` as well.
* `degraded`: some worker has not applied the current keys yet (`worker_lag`), or something failed (`invalid_state`, `module_not_active`, `apply_failed`). A listener that failed to apply the keys uses no shared key, and the node stays `degraded` until the failure is gone: `last_apply_error` tells why.

To check that new keys are in use, or that removed ones no longer are, query every node and compare `source_version` with the revision of the metadata, then check `status` and `fully_applied`. A worker of a previous configuration generation that is still running counts too, in `draining`.

Each subsystem runs the Plugin of its own list: `plugins` for HTTP, `stream_plugins` for Stream. A node uses the keys as long as the list of an enabled subsystem has the Plugin. When a hot reload leaves the Plugin out of the list of every enabled subsystem, the node stops using the keys, as if there were none.

A node that cannot reach etcd keeps the keys it has, without any time limit: nothing revokes the keys of a node that stops receiving updates. To withdraw keys urgently, delete or replace them, check that every node reports it, and stop or isolate the nodes that do not.

## Upgrade Notes

With an APISIX Runtime that takes over the session ticket keys:

* `apisix.ssl.ssl_session_tickets` changes meaning for the business HTTPS listeners. `true` used to turn on the native session tickets of NGINX, with random keys of each node; it now allows the shared keys, and without them these listeners issue no stateless ticket. Unset, it now means true: with no published keys, the HTTPS listeners still issue no stateless ticket, as with the previous default.
* The Stream TLS listeners used the native session tickets of NGINX, with random keys of each worker process. They now only issue tickets with the shared keys, and keep a session cache (`shared:STREAM_SSL:20m`): without keys, a Stream TLS session only resumes on the node that created it.
* The Admin API is not affected: it still uses the native session tickets of NGINX only when `apisix.ssl.ssl_session_tickets` is explicitly true.
* A configuration that had the session tickets on does not get them back by itself: submit keys, see [Example Usage](#example-usage).
* A native `ssl_session_ticket_key` of the business listeners is ignored, with an error in the log. Its keys can be submitted through the Admin API.

## Security

* A key decrypts every ticket that it has issued. With TLS 1.2, whoever obtains a key can also decrypt the recorded traffic of the sessions resumed with its tickets. Generate the keys with a secure random generator, rotate them, and restrict the access to the Admin API and to etcd.
* The same keys on all the nodes widen the impact of a single compromised node. A node keeps using the keys it has until it receives other ones, see [Status](#status).
* Like the other encrypted fields, the keys are saved to etcd encrypted with the first key of `apisix.data_encryption.keyring` when `apisix.data_encryption.enable_encrypt_fields` is true, and in clear text otherwise. The keyring of the default configuration is public: configure a private one before you submit keys, the same on all the nodes.
* The Control API reports `encryption_disabled` or `default_keyring` in `warnings` as long as encryption is off or the keyring contains a public example key.
* Except for the standalone configuration, see [Standalone Mode](#standalone-mode), the keys never appear in the responses of the Admin API, in the plugin metadata dumps of the Control API, or in the error log, even when a request is invalid or is not valid JSON.
