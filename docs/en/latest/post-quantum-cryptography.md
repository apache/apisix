---
title: Post-Quantum Cryptography for API Gateway
keywords:
  - Apache APISIX
  - API Gateway
  - Post-Quantum Cryptography
  - PQC
  - quantum-safe
  - X25519MLKEM768
  - ML-KEM
  - ML-KEM-768
  - FIPS 203
  - TLS 1.3
  - OpenSSL 3.5
  - hybrid key exchange
description: Enable hybrid post-quantum TLS 1.3 (X25519MLKEM768) in the Apache APISIX API gateway, verify negotiated groups, and handle legacy network devices.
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

Apache APISIX `3.20.0` and later support hybrid post-quantum key exchange (`X25519MLKEM768`) on TLS 1.3 connections by default. This hybrid group combines classical `X25519` with NIST FIPS 203 `ML-KEM-768` to protect data in transit against Harvest-Now, Decrypt-Later (HNDL) threats while automatically falling back to classical curves for peers that do not support PQC.

## Version Requirements

Hybrid post-quantum key exchange depends on **OpenSSL 3.5 or newer** bundled inside `apisix-runtime`:

| Apache APISIX Version | Bundled `apisix-runtime` | OpenSSL Version | Default PQC Status |
| --- | --- | --- | --- |
| `3.20.0` and later | `1.4.2+` | `3.5.9+` | Enabled by default (`X25519MLKEM768` in TLS 1.3) |
| `3.19.0` and earlier | `1.3.x` and earlier | `3.4.x` / `3.2.x` | Not available; upgrade to `3.20.0` or later |

:::note

If you build APISIX from source against a custom OpenResty or OpenSSL installation, verify that NGINX is linked against OpenSSL `3.5.0` or later by running `openresty -V`.

:::

## Connection Coverage by Hop

| Connection Hop | TLS Implementation | Hybrid PQC Key Exchange | Notes |
| --- | --- | --- | --- |
| Client to APISIX (HTTPS / TLS 1.3) | OpenSSL `3.5.9+` | `X25519MLKEM768` (default) | Requires `TLSv1.3` in `apisix.ssl.ssl_protocols` (enabled by default). |
| APISIX to Upstream (HTTPS / TLS 1.3) | OpenSSL `3.5.9+` | `X25519MLKEM768` (default) | Negotiated when the upstream supports TLS 1.3 and `X25519MLKEM768`; otherwise falls back automatically. |
| APISIX to etcd (HTTPS / mTLS) | OpenSSL `3.5.9+` and etcd Go `crypto/tls` | `X25519MLKEM768` when etcd runs on Go 1.24+ | Falls back to classical curves with older etcd binaries. |

## What PQC Covers: Key Exchange vs. Certificates

- **TLS 1.3 Key Exchange**: APISIX protects TLS 1.3 key agreement via hybrid `X25519MLKEM768` (NIST FIPS 203 `ML-KEM-768` combined with `X25519`). TLS 1.2 connections continue to use classical ECDHE curves.
- **Certificates and Signatures**: Classical RSA and ECDSA certificates are used for TLS authentication while post-quantum digital signature standards (NIST FIPS 204 `ML-DSA` and FIPS 205 `SLH-DSA`) mature across public certificate authorities and client ecosystems.

## Verify PQC Negotiation

### Test with OpenSSL

From a client with **OpenSSL 3.5 or newer**, verify that APISIX negotiates `X25519MLKEM768`:

```shell
openssl s_client -connect "<apisix-host>:9443" -servername "<your-domain>" -tls1_3 -groups X25519MLKEM768:X25519 -brief </dev/null
```

Expected output includes:

```text
Protocol version: TLSv1.3
Negotiated TLS1.3 group: X25519MLKEM768
```

Verify classical fallback by offering only `X25519`:

```shell
openssl s_client -connect "<apisix-host>:9443" -servername "<your-domain>" -tls1_3 -groups X25519 -brief </dev/null
```

Expected output includes a classical curve such as `Peer Temp Key: X25519, 253 bits`.

### Log Negotiated Groups in Access Logs

Record the NGINX `$ssl_protocol` and `$ssl_curve` variables in `conf/config.yaml` to monitor PQC traffic share:

```yaml title="conf/config.yaml"
nginx_config:
  http:
    enable_access_log: true
    access_log_format: '$remote_addr - $remote_user [$time_local] $http_host "$request" $status $body_bytes_sent $request_time "$ssl_protocol" "$ssl_curve"'
    access_log_format_escape: default
```

Connections negotiated with hybrid PQC log `"TLSv1.3" "X25519MLKEM768"`, while classical connections log curves such as `"X25519"` or `"prime256v1"`.

## Configure or Disable Hybrid Key Exchange

No configuration change is needed to use `X25519MLKEM768` on APISIX `3.20.0` and later. If an intermediate network appliance between APISIX and an upstream drops oversized outbound `ClientHello` packets, restrict outbound groups with `proxy_ssl_conf_command` in `nginx_config.http_server_configuration_snippet`. You can also set `ssl_ecdh_curve` for inbound group policy or to shrink `ServerHello` responses (restricting server-side groups cannot fix an appliance dropping an inbound client's `ClientHello`, which requires updating the network device or adjusting the client):

```yaml title="conf/config.yaml"
nginx_config:
  http_server_configuration_snippet: |
    # Restrict client-to-APISIX TLS 1.3 key exchange to classical curves:
    ssl_ecdh_curve X25519:prime256v1:secp384r1;

    # Restrict APISIX-to-upstream HTTP proxy TLS 1.3 key exchange to classical curves:
    proxy_ssl_conf_command Groups X25519:prime256v1:secp384r1;
```

For TLS-terminating or TLS-originating (`scheme: tls`) L4 Stream routes, place the equivalent directives in `nginx_config.stream_configuration_snippet` (`tls_passthrough` routes forward the raw handshake untouched).

To explicitly prioritize `X25519MLKEM768` with classical fallbacks:

```yaml title="conf/config.yaml"
nginx_config:
  http_server_configuration_snippet: |
    ssl_ecdh_curve X25519MLKEM768:X25519:prime256v1:secp384r1;
    # Prefix both X25519MLKEM768 and X25519 with `*` so OpenSSL 3.5+ sends both
    # key shares in ClientHello and avoids a HelloRetryRequest on classical-only upstreams:
    proxy_ssl_conf_command Groups *X25519MLKEM768:*X25519:prime256v1:secp384r1;
```

:::note

`proxy_ssl_conf_command` applies only to NGINX `proxy_pass` HTTPS upstreams. For `grpcs://` upstreams (`grpc_pass`), also add `grpc_ssl_conf_command Groups X25519:prime256v1:secp384r1;` in `http_server_configuration_snippet`. For APISIX-to-etcd HTTPS/mTLS and other OpenResty Lua cosocket connections (such as `wss://` upstreams, `openid-connect`, or `lua-resty-http` plugins), add `lua_ssl_conf_command Groups X25519:prime256v1:secp384r1;` in `nginx_config.http_configuration_snippet` (and in `nginx_config.stream_configuration_snippet` if Stream proxy is enabled). For the HTTPS Admin API listener, add `ssl_ecdh_curve` in `nginx_config.http_admin_configuration_snippet`.

:::

## Troubleshooting Legacy Network Devices

Adding an `ML-KEM-768` key share enlarges the TLS 1.3 `ClientHello` from roughly 300–500 bytes to roughly 1,200–1,500 bytes, which frequently spans two TCP segments. Older stateful firewalls, load balancers, or deep packet inspection devices may drop or reset fragmented `ClientHello` handshakes.

1. Run a comparative handshake test against the affected upstream from the APISIX host:

   ```shell
   openssl s_client -connect "<upstream-host>:443" -servername "<upstream-sni>" -tls1_3 -groups X25519MLKEM768 -brief </dev/null
   openssl s_client -connect "<upstream-host>:443" -servername "<upstream-sni>" -tls1_3 -groups X25519 -brief </dev/null
   ```

2. If `X25519` succeeds while `X25519MLKEM768` times out or resets, upgrade or reconfigure the intermediate network device to allow multi-packet TLS 1.3 `ClientHello` messages.
3. While remediating the network path, use `proxy_ssl_conf_command Groups X25519:prime256v1:secp384r1;` in `nginx_config.http_server_configuration_snippet` as a temporary workaround.

## Frequently Asked Questions

### Will enabling X25519MLKEM768 break legacy clients or upstreams?

No. Compliant TLS 1.3 peers that do not support `X25519MLKEM768` fall back automatically to classical curves such as `X25519` or `prime256v1`, and TLS 1.2 clients continue using classical ECDHE. Connection issues happen only when a legacy firewall, load balancer, or DPI appliance drops a multi-packet `ClientHello`.

### Does Apache APISIX support post-quantum TLS certificates (ML-DSA)?

Not yet. Apache APISIX protects TLS 1.3 key exchange with hybrid `X25519MLKEM768` against Harvest-Now, Decrypt-Later (HNDL) threats, while TLS authentication continues to use classical RSA and ECDSA certificates until NIST FIPS 204 (`ML-DSA`) and FIPS 205 (`SLH-DSA`) gain broad public CA and client support.

### What is the performance impact of hybrid post-quantum TLS 1.3?

Hybrid `X25519MLKEM768` adds modest CPU overhead and roughly 1.1 KB of key-share data per new TLS 1.3 handshake. With HTTP keep-alive and upstream connection pooling enabled, steady-state API gateway throughput and latency remain virtually unchanged.

## Related Documentation

- [SSL Protocol](./ssl-protocol.md)
- [mTLS](./mtls.md)
- [HTTPS Certificate](./certificate.md)
- [Customize NGINX Configuration](./customize-nginx-configuration.md)
