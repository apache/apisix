---
title: openid-connect
keywords:
  - Apache APISIX
  - API Gateway
  - OpenID Connect
  - OIDC
description: The openid-connect Plugin supports the integration with OpenID Connect (OIDC) identity providers, such as Keycloak, Auth0, Microsoft Entra ID, Google, Okta, and more. It allows APISIX to authenticate clients and obtain their information from the identity provider before allowing or denying their access to upstream protected resources.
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
  <link rel="canonical" href="https://docs.api7.ai/hub/openid-connect" />
</head>

import Tabs from '@theme/Tabs';
import TabItem from '@theme/TabItem';

## Description

The `openid-connect` Plugin supports the integration with [OpenID Connect (OIDC)](https://openid.net/connect/) identity providers, such as Keycloak, Auth0, Microsoft Entra ID, Google, Okta, and more. It allows APISIX to authenticate clients and obtain their information from the identity provider before allowing or denying their access to upstream protected resources.

## Attributes

| Name | Type | Required | Default | Valid values | Description |
|------|------|----------|---------|--------------|-------------|
| client_id | string | True | | | OAuth client ID. |
| client_secret | string | True | | | OAuth client secret. With `client_secret_jwt`, or when the ID token is signed with an `HS*` algorithm, it must not be empty or contain a PEM or DER key or certificate; otherwise, requests that sign or verify with it fail. |
| discovery | string | True | | | URL to the well-known discovery document of the OpenID provider, which contains a list of OP API endpoints. The Plugin can directly utilize the endpoints from the discovery document. You can also configure these endpoints individually, which takes precedence over the endpoints supplied in the discovery document. |
| scope | string | False | openid | | OIDC scope that corresponds to information that should be returned about the authenticated user, also known as [claims](https://openid.net/specs/openid-connect-core-1_0.html#StandardClaims). This is used to authorize users with proper permission. The default value is `openid`, the required scope for OIDC to return a `sub` claim that uniquely identifies the authenticated user. Additional scopes can be appended and delimited by spaces, such as `openid email profile`. |
| required_scopes | array[string] | False | | | Scopes required to be present in the access token. If any required scope is missing, the Plugin rejects the request with a 403 forbidden error. In the authorization code flow, the granted scopes are read from the `scope` claim of the access token, falling back to the claim of the ID token when the access token carries none; a session whose granted scopes cannot be determined either way is rejected. |
| realm | string | False | apisix | | Realm in [`WWW-Authenticate`](https://www.rfc-editor.org/rfc/rfc6750#section-3) response header accompanying a 401 unauthorized request due to invalid bearer token. |
| bearer_only | boolean | False | false | | If true, strictly require bearer access token in requests for authentication. |
| logout_path | string | False | /logout | | Path to activate the logout. |
| post_logout_redirect_uri | string | False | | | URL to redirect users to after the `logout_path` receives a request to log out. |
| redirect_uri | string | False | | | URI to redirect to after authentication with the OpenID provider. Note that the redirect URI should not be the same as the request URI, but a sub-path of the request URI. For example, if the `uri` of the Route is `/api/v1/*`, `redirect_uri` can be configured as `/api/v1/redirect`. If `redirect_uri` is not configured, APISIX will append `/.apisix/redirect` to the request URI to determine the value for `redirect_uri`. It is recommended to set `redirect_uri` to an absolute URL (with scheme and host). This makes the value fixed instead of assembled from request headers, so a forged `Host` or `Forwarded` header cannot influence the redirect URI sent to the identity provider. |
| timeout | integer | False | 3 | [1,...] | Request timeout time in seconds. |
| ssl_verify | boolean | False | true | | If true, verify the OpenID provider's SSL certificates. Note: The default value was changed from `false` to `true` in APISIX 3.16.0. This is a breaking change. If you are upgrading from an earlier version, ensure your OpenID provider's SSL certificate is valid or explicitly set this to `false` to preserve previous behavior. |
| introspection_endpoint | string | False | | | URL of the [token introspection](https://datatracker.ietf.org/doc/html/rfc7662) endpoint for the OpenID provider used to introspect access tokens. If this is unset, the introspection endpoint presented in the well-known discovery document is used [as a fallback](https://github.com/zmartzone/lua-resty-openidc/commit/cdaf824996d2b499de4c72852c91733872137c9c). |
| introspection_endpoint_auth_method | string | False | client_secret_basic | | Authentication method for the token introspection endpoint. The value should be one of the authentication methods specified in the `introspection_endpoint_auth_methods_supported` [authorization server metadata](https://www.rfc-editor.org/rfc/rfc8414.html) as seen in the well-known discovery document, such as `client_secret_basic`, `client_secret_post`, `private_key_jwt`, and `client_secret_jwt`. |
| token_endpoint_auth_method | string | False | client_secret_basic | | Authentication method for the token endpoint. The value should be one of the authentication methods specified in the `token_endpoint_auth_methods_supported` [authorization server metadata](https://www.rfc-editor.org/rfc/rfc8414.html) as seen in the well-known discovery document, such as `client_secret_basic`, `client_secret_post`, `private_key_jwt`, and `client_secret_jwt`. If the configured method is not supported, fall back to the first method in the `token_endpoint_auth_methods_supported` array. |
| public_key | string | False | | | Public key used to verify JWT signature if asymmetric algorithm is used. Providing this value to perform token verification will skip token introspection in client credentials flow. You can pass the public key in `-----BEGIN PUBLIC KEY-----\n……\n-----END PUBLIC KEY-----` format. |
| use_jwks | boolean | False | false | | If true and if `public_key` is not set, use the JWKS to verify JWT signature and skip token introspection in client credentials flow. The JWKS endpoint is parsed from the discovery document. |
| use_pkce | boolean | False | false | | If true, use the Proof Key for Code Exchange (PKCE) for Authorization Code Flow as defined in [RFC 7636](https://datatracker.ietf.org/doc/html/rfc7636). |
| par | object | False | | | Pushed Authorization Requests (PAR) configuration. |
| par.enabled | boolean | False | false | | If true, use OAuth 2.0 Pushed Authorization Requests (PAR) as defined in [RFC 9126](https://datatracker.ietf.org/doc/html/rfc9126). Authorization request parameters are sent to the PAR endpoint and the browser is redirected with the returned `request_uri`. |
| par.endpoint | string | False | | | URL of the PAR endpoint. If unset, the endpoint from the well-known discovery document is used. |
| par.endpoint_auth_method | string | False | | ["client_secret_basic", "client_secret_post", "private_key_jwt", "client_secret_jwt"] | Authentication method for the PAR endpoint. If unset, `token_endpoint_auth_method` is used. `private_key_jwt` requires `client_rsa_private_key` and `client_secret_jwt` requires `client_secret`; unlike the token endpoint, the PAR request fails outright when the method it is given cannot be used. |
| dpop | object | False | | | Demonstrating Proof of Possession (DPoP) configuration. |
| dpop.enabled | boolean | False | false | | If true, use OAuth 2.0 DPoP as defined in [RFC 9449](https://datatracker.ietf.org/doc/html/rfc9449). The Plugin sends DPoP proof JWTs to the token endpoint and uses DPoP-bound access tokens for user info requests. |
| dpop.signing_alg | string | False | ES256 | ["ES256", "RS256", "PS256"] | Signing algorithm for DPoP proof JWTs. |
| dpop.private_key | string | False | | | PEM-encoded private key used to sign DPoP proof JWTs. Required when `dpop.enabled` is true. |
| dpop.public_jwk | object | False | | | Public JWK that matches `dpop.private_key`. Required when `dpop.enabled` is true. The JWK must not contain private key material. |
| token_signing_alg_values_expected | string | False | | | Algorithm used for signing JWT, such as `RS256`. |
| set_access_token_header | boolean | False | true | | If true, set the access token in a request header. By default, the `X-Access-Token` header is used. |
| access_token_in_authorization_header | boolean | False | false | | If true and if `set_access_token_header` is also true, set the access token in the `Authorization` header. |
| set_id_token_header | boolean | False | true | | If true and if the ID token is available, set the value in the `X-ID-Token` request header. Note: this header contains `base64(JSON(decoded_claims))` and carries no cryptographic signature. |
| set_raw_id_token_header | boolean | False | false | | If true and if the raw signed ID token JWT is available, set the value in the `X-Raw-ID-Token` request header. Unlike `X-ID-Token`, this header contains the original RS256-signed JWT from the identity provider and can be verified against the provider's JWKS endpoint. The plugin automatically persists the raw JWT in the session when this option is enabled. |
| set_userinfo_header | boolean | False | true | | If true and if user info data is available, set the value in the `X-Userinfo` request header. |
| set_refresh_token_header | boolean | False | false | | If true and if the refresh token is available, set the value in the `X-Refresh-Token` request header. |
| upstream_headers | array[object] | False | | | Claims to forward to the Upstream as request headers. The Plugin clears every declared header first, including spellings that differ only in letter case or in `-` versus `_`, then sets it only from a verified claim, so a client cannot supply its own value, including on requests let through by `unauth_action` set to `pass`. With `bearer_only`, `public_key`, `use_jwks`, or introspection, claims come from the verified access token payload or the introspection response. In the authorization code flow, claims come from the ID token, then from the user info for claims the ID token does not contain. A claim set to `null` or `false` counts as not contained, so the next source is used. |
| upstream_headers.header | string | True | | | Name of the Upstream request header. |
| upstream_headers.path | array[string] | True | | | Keys leading to the claim, one key per nesting level, such as `["org", "id"]`. A key is matched literally, so a claim name containing `://`, `/`, or `.` is a single key. Strings are forwarded as is, numbers and `true` as text, and arrays and objects, including empty ones, as base64-encoded JSON. If the claim is missing, `null`, `false`, or an empty string, the header is not set. |
| session | object | False | | | Session configuration used when `bearer_only` is `false` and the Plugin uses Authorization Code flow. |
| session.secret | string | True | | 16 or more characters | Key used for session encryption and HMAC operation when `bearer_only` is `false`. |
| session.secret_fallbacks | array[string] | False | | each 16 or more characters | List of alternative secrets used for key rotation. Forwarded to lua-resty-session as `secret_fallbacks`. Cookies sealed with any of these secrets still decrypt, while new cookies are sealed with `session.secret`. See [Session key rotation](#session-key-rotation). |
| session.cookie_name | string | False | | | Session cookie name. Forwarded to [lua-resty-session](https://github.com/bungle/lua-resty-session#configuration) 4.x as `cookie_name`. |
| session.cookie_path | string | False | | | Cookie path scope. Forwarded to lua-resty-session as `cookie_path`. |
| session.cookie_domain | string | False | | | Cookie domain scope. Forwarded to lua-resty-session as `cookie_domain`. |
| session.cookie_secure | boolean | False | | | If true, set the `Secure` cookie attribute. Forwarded to lua-resty-session as `cookie_secure`. |
| session.cookie_http_only | boolean | False | | | If true, set the `HttpOnly` cookie attribute. Forwarded to lua-resty-session as `cookie_http_only`. |
| session.cookie_same_site | string | False | | ["Strict", "Lax", "None", "Default"] | `SameSite` cookie attribute. Forwarded to lua-resty-session as `cookie_same_site`. |
| session.cookie_prefix | string | False | | ["__Host-", "__Secure-"] | Prefix of the session cookie name. `__Host-` needs `cookie_secure` and the path `/`. |
| session.cookie_partitioned | boolean | False | | | Set the `Partitioned` attribute of the session cookie. |
| session.idling_timeout | integer | False | | | Idling timeout in seconds. Forwarded to lua-resty-session as `idling_timeout`. |
| session.rolling_timeout | integer | False | | | Rolling timeout in seconds. Forwarded to lua-resty-session as `rolling_timeout`. |
| session.absolute_timeout | integer | False | | | Absolute session lifetime in seconds. Forwarded to lua-resty-session as `absolute_timeout`. |
| session.cookie.lifetime | integer | False | | | Deprecated. Mapped to `session.absolute_timeout` at runtime when `absolute_timeout` is not set. Use `session.absolute_timeout` instead. |
| session.storage | string | False | cookie | ["cookie", "redis"] | Session storage method. |
| session.storage_cache_ttl | integer | False | 0 | >= 0 | With `storage` set to `redis`, the seconds that a worker caches the data of a session, so that not every request reads Redis. `0` disables it. A logout reaches other workers when their cached entry expires. |
| session.storage_cache_size | integer | False | 1024 | >= 1 | With `storage_cache_ttl`, the entries of the cache of each worker. The cache is shared by all routes of a worker, and the first configuration that uses it fixes its size, so a change takes effect after a reload. |
| session.revocation | string | False | | ["redis"] | Session revocation backend. Set to `redis` to enable revocation for cookie sessions. Requires `session.redis` and cannot be used when `session.storage` is `redis`. |
| session.revocation_fail_mode | string | False | open | ["open", "closed"] | When the revocation store is unreachable, `open` treats a session that cannot be checked as not revoked, while `closed` rejects it, and the refresh of a session. Logging in and logging out need the store in both modes. |
| session.revocation_cache_ttl | integer | False | 5 | | Worker-local TTL in seconds for successful revocation lookups. `0` disables. |
| session.revocation_error_cache_ttl | integer | False | 5 (`closed` only) | | Each worker caches revocation store errors for this many seconds in `closed` mode. `0` disables caching. `open` mode ignores this setting. |
| session.touch_threshold | integer | False | 60 | >= 0 | Seconds between the touches of a session cookie. With revocation, a touch checks the revocation store. |
| session.hash_storage_key | boolean | False | true with `revocation` | | With revocation, store hashes of the session IDs in Redis instead of the IDs themselves, so that reading Redis does not reveal the IDs of live sessions. |
| session.exchange_once | boolean | False | | [true] | Set to `true` by the Plugin when `revocation` is set: a session can be saved only once, so that logout revokes the cookies of a refresh. Not allowed without `revocation`. |
| session.stale_ttl | integer | False | 10 | >= 1 | With revocation, how long in seconds a session cookie can still be read after the session was saved under a new one. Afterwards the cookie is rejected. |
| session.revoke_reuse | boolean | False | false | | With revocation, treat a session cookie that is used again after `stale_ttl` as a copy, and revoke every cookie saved from it. See [Cookie Session Revocation](#cookie-session-revocation). |
| session.revocation_cache_size | integer | False | 1024 | >= 1 | With revocation, the entries of the worker-local cache of the revocation lookups, and of the cache of the revocation store errors. The caches are shared by all routes of a worker, and the first configuration that uses them fixes their size, so a change takes effect after a reload. |
| session.redis | object | False | | | Redis connection. Required when `storage` is `redis`, or when `revocation` is `redis`. |
| session.redis.host | string | False | 127.0.0.1 | | Redis host. |
| session.redis.port | integer | False | 6379 | | Redis port. |
| session.redis.username | string | False | | | Redis username. |
| session.redis.password | string | False | | | Redis password. |
| session.redis.database | integer | False | 0 | | Redis database index. |
| session.redis.prefix | string | False | sessions | | Redis key prefix. |
| session.redis.ssl | boolean | False | false | | Enable SSL for Redis connection. |
| session.redis.ssl_verify | boolean | False | true | | Verify SSL certificate for Redis connection. |
| session.redis.server_name | string | False | | | Redis server name for SNI. |
| session.redis.connect_timeout | integer | False | 1000 | | Connect timeout in milliseconds. |
| session.redis.send_timeout | integer | False | 1000 | | Send timeout in milliseconds. |
| session.redis.read_timeout | integer | False | 1000 | | Read timeout in milliseconds. |
| session.redis.keepalive_timeout | integer | False | 10000 | | Keepalive timeout in milliseconds. |
| session_contents | object | False | | | Session content configurations. If unconfigured, all data will be stored in the session. |
| session_contents.access_token | boolean | False | | | If true, store the access token in the session. |
| session_contents.id_token | boolean | False | | | If true, store the ID token in the session. |
| session_contents.enc_id_token | boolean | False | | | If true, store the encrypted ID token in the session. |
| session_contents.user | boolean | False | | | If true, store the user info in the session. |
| unauth_action | string | False | auth | ["auth", "deny", "pass"] | Action for unauthenticated requests. When set to `auth`, redirect to the authentication endpoint of the OpenID provider. When set to `pass`, allow the request without authentication. When set to `deny`, return 401 unauthenticated responses rather than start the authorization code grant flow. |
| proxy_opts | object | False | | | Configurations for the proxy server that the OpenID provider is behind. |
| proxy_opts.http_proxy | string | False | | | Proxy server address for HTTP requests, such as `http://<proxy_host>:<proxy_port>`. |
| proxy_opts.https_proxy | string | False | | | Proxy server address for HTTPS requests, such as `http://<proxy_host>:<proxy_port>`. |
| proxy_opts.http_proxy_authorization | string | False | | Basic [base64 username:password] | Default `Proxy-Authorization` header value to be used with `http_proxy`. Can be overridden with custom `Proxy-Authorization` request header. |
| proxy_opts.https_proxy_authorization | string | False | | Basic [base64 username:password] | Default `Proxy-Authorization` header value to be used with `https_proxy`. Cannot be overridden with custom `Proxy-Authorization` request header since with HTTPS, the authorization is completed when connecting. |
| proxy_opts.no_proxy | string | False | | | Comma-separated list of hosts that should not be proxied. |
| authorization_params | object | False | | | Additional parameters to send in the request to the authorization endpoint. |
| client_rsa_private_key | string | False | | | Client private key used to sign the client assertion JWT for authentication to the OP. Required whenever `private_key_jwt` is selected, by `token_endpoint_auth_method`, `introspection_endpoint_auth_method` or `par.endpoint_auth_method`. The key type has to match `client_jwt_assertion_alg`: RSA for the `RS*` algorithms, and an EC key on the matching curve for the `ES*` ones. |
| client_rsa_private_key_id | string | False | | | Client private key ID used to compute the signed client assertion JWT. Optional whenever `private_key_jwt` is selected. |
| client_jwt_assertion_expires_in | integer | False | 60 | | Life duration of the signed JWT for authentication to the OP, in seconds. Used whenever `private_key_jwt` or `client_secret_jwt` is selected, for the token, introspection or PAR endpoint. |
| client_jwt_assertion_alg | string | False | | ["HS256", "HS512", "RS256", "RS512", "ES256", "ES512"] | Signing algorithm for the client assertion JWT. Defaults to `RS256` for `private_key_jwt` and `HS256` for `client_secret_jwt`. Use a `HS*` algorithm with `client_secret_jwt` and an asymmetric one with `private_key_jwt`; an asymmetric algorithm also has to match `client_rsa_private_key`, which must be an EC key on P-256 for `ES256` and on P-521 for `ES512`. This is one algorithm for every endpoint, so a configuration cannot select `private_key_jwt` for one endpoint and `client_secret_jwt` for another while setting it. When the discovery document advertises `token_endpoint_auth_signing_alg_values_supported`, the configured value must also be supported by the OP. |
| client_jwt_assertion_audience | string | False | | | Audience for the client assertion JWT. If unset, the endpoint URL being called is used. Configure this when APISIX reaches the token endpoint through an internal URL but the OP expects its external token endpoint URL as the audience. |
| renew_access_token_on_expiry | boolean | False | true | | If true, attempt to silently renew the access token when it expires or if a refresh token is available. If the token fails to renew, redirect user for re-authentication. |
| access_token_expires_in | integer | False | | | Lifetime of the access token in seconds if no `expires_in` attribute is present in the token endpoint response. |
| refresh_session_interval | integer | False | | | Time interval in seconds to refresh user ID token without requiring re-authentication. When not set, it will not check the expiration time of the session issued to the client by the gateway. |
| iat_slack | integer | False | 120 | | Tolerance of clock skew in seconds with the `iat` claim in an ID token. |
| accept_none_alg | boolean | False | false | | Set to true if the OpenID provider does not sign its ID token, such as when the signature algorithm is set to `none`. |
| accept_unsupported_alg | boolean | False | true | | If true, ignore ID token signature to accept unsupported signature algorithm. |
| access_token_expires_leeway | integer | False | 0 | | Expiration leeway in seconds for access token renewal. When set to a value greater than 0, token renewal will take place the set amount of time before token expiration. This avoids errors in case the access token just expires when arriving to the resource server. |
| force_reauthorize | boolean | False | false | | If true, execute the authorization flow even when a token has been cached. |
| use_nonce | boolean | False | false | | If true, enable nonce parameter in authorization request. |
| revoke_tokens_on_logout | boolean | False | false | | If true, notify the authorization server that a previously obtained refresh or access token is no longer needed at the revocation endpoint. |
| jwk_expires_in | integer | False | 86400 | | Expiration time for JWK cache in seconds. |
| jwt_verification_cache_ignore | boolean | False | false | | If true, force re-verification for a bearer token and ignore any existing cached verification results. |
| cache_segment | string | False | | | Optional name of a cache segment, used to separate and differentiate caches used by token introspection or JWT verification. |
| introspection_interval | integer | False | 0 | | TTL of the cached and introspected access token in seconds. The default value is 0, which means this option is not used and the Plugin defaults to use the TTL passed by expiry claim defined in `introspection_expiry_claim`. If `introspection_interval` is larger than 0 and less than the TTL passed by expiry claim defined in `introspection_expiry_claim`, use `introspection_interval`. |
| introspection_expiry_claim | string | False | exp | | Name of the expiry claim, which controls the TTL of the cached and introspected access token. |
| introspection_addon_headers | array[string] | False | | | Used to append additional header values to the introspection HTTP request. If the specified header does not exist in the origin request, the value will not be appended. |
| claim_validator | object | False | | | JWT claim validation configurations. |
| claim_validator.issuer.valid_issuers | array[string] | False | | | An array of trusted JWT issuers. If unconfigured, the issuer returned by the discovery endpoint will be used, and a token is rejected while the discovery document cannot be fetched, since no trusted issuer is known then. |
| claim_validator.audience | object | False | | | [Audience claim](https://openid.net/specs/openid-connect-core-1_0.html) validation configurations. |
| claim_validator.audience.claim | string | False | aud | | Name of the claim that contains the audience. |
| claim_validator.audience.required | boolean | False | false | | If true, audience claim is required and the name of the claim will be the name defined in `claim`. |
| claim_validator.audience.match_with_client_id | boolean | False | false | | If true, require the audience to match the client ID. If the audience is a string, it must exactly match the client ID. If the audience is an array of strings, at least one of the values must match the client ID. If no match is found, you will receive a `mismatched audience` error. A token without the audience claim is rejected too, as it cannot match the client ID. This requirement is stated in the OpenID Connect specification to ensure that the token is intended for the specific client. |
| claim_schema | object | False | | | JSON schema of OIDC response claim. Example: `{"type":"object","properties":{"access_token":{"type":"string"}},"required":["access_token"]}` - validates that the response contains a required string field `access_token`. |

NOTE: With `public_key` or `use_jwks`, the bearer token must be a canonical compact JWT: exactly three non-empty parts separated by single dots, each encoded in base64url. Correct `=` padding is accepted. Any other token is rejected, even if its signature is valid. The one exception: when `accept_none_alg` is `true`, an unsigned token of the form `<header>.<payload>.` with `alg` set to `none` is accepted.

NOTE: The flat `lua-resty-openidc` option names that `par` and `dpop` own (`use_par`, `pushed_authorization_request_endpoint`, `pushed_authorization_request_endpoint_auth_method`, `use_dpop`, `dpop_signing_alg`, `dpop_private_key`, `dpop_public_jwk`) are rejected. Setting them directly would skip the validation and the `dpop.private_key` encryption the nested objects provide. Use the nested attributes instead.

NOTE: Upgrading to this version changes how the client credentials are sent to the token introspection endpoint, even for Plugin configurations that are not modified. `lua-resty-openidc` 1.9.0 only places `client_id` and `client_secret` in the introspection request body when `introspection_endpoint_auth_method` is unset, and this Plugin defaults that attribute to `client_secret_basic`, so the credentials are now sent only in the `Authorization` header. If your OP authenticates the introspection call from the request body, set `introspection_endpoint_auth_method` to `client_secret_post`.

NOTE: `encrypt_fields = {"client_secret", "client_rsa_private_key", "dpop.private_key"}` is also defined in the schema, which means that the fields will be stored encrypted in etcd. See [encrypted storage fields](../plugin-develop.md#encrypted-storage-fields).

In addition, you can use Environment Variables or APISIX Secret to store and reference Plugin attributes. APISIX currently supports storing secrets in two ways — [Environment Variables and HashiCorp Vault](../terminology/secret.md).

For example, use the following command to set an environment variable:

```bash
export KEYCLOAK_CLIENT_SECRET=abc
```

And reference it in the Plugin configuration:

```json
"client_secret": "$ENV://KEYCLOAK_CLIENT_SECRET"
```

## Examples

The examples below demonstrate how you can configure the `openid-connect` Plugin for different scenarios.

:::note

You can fetch the `admin_key` from `config.yaml` and save to an environment variable with the following command:

```bash
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
```

:::

### Authorization Code Flow

The authorization code flow is defined in [RFC 6749, Section 4.1](https://datatracker.ietf.org/doc/html/rfc6749#section-4.1). It involves exchanging a temporary authorization code for an access token, and is typically used by confidential and public clients.

The following diagram illustrates the interaction between different entities when you implement the authorization code flow:

![Authorization code flow diagram](https://static.api7.ai/uploads/2026/04/21/YNKYPd8l_1-authorization-code-flow.webp)

When an incoming request does not contain an access token in its header nor in an appropriate session cookie, the Plugin acts as a relying party and redirects to the authorization server to continue the authorization code flow.

After successful authentication, the Plugin keeps the token in the session cookie, and subsequent requests will use the token stored in the cookie.

The following example creates a Route with the `openid-connect` Plugin configured to use the authorization code flow with Keycloak as the identity provider:

<Tabs groupId="api">
<TabItem value="admin-api" label="Admin API">

```bash
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "openid-connect-route",
    "uri": "/api/v1/*",
    "plugins": {
      "openid-connect": {
        "client_id": "apisix",
        "client_secret": "your-client-secret",
        "discovery": "http://keycloak:8080/realms/master/.well-known/openid-configuration",
        "scope": "openid email profile",
        "redirect_uri": "http://127.0.0.1:9080/api/v1/redirect",
        "ssl_verify": false,
        "session": {
          "secret": "your-session-secret-min-16-chars"
        }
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
<TabItem value="adc" label="ADC">

```yaml
routes:
  - id: openid-connect-route
    uri: /api/v1/*
    plugins:
      openid-connect:
        client_id: apisix
        client_secret: your-client-secret
        discovery: http://keycloak:8080/realms/master/.well-known/openid-configuration
        scope: openid email profile
        redirect_uri: http://127.0.0.1:9080/api/v1/redirect
        ssl_verify: false
        session:
          secret: your-session-secret-min-16-chars
    upstream:
      type: roundrobin
      nodes:
        httpbin.org:80: 1
```

</TabItem>
<TabItem value="ingress" label="Ingress Controller">

<Tabs groupId="k8s-api">
<TabItem value="gateway-api" label="Gateway API">

```yaml
apiVersion: v1
kind: Service
metadata:
  name: httpbin
  namespace: default
spec:
  type: ExternalName
  externalName: httpbin.org
---
apiVersion: apisix.apache.org/v1alpha1
kind: PluginConfig
metadata:
  name: openid-connect-plugin-config
  namespace: default
spec:
  plugins:
    - name: openid-connect
      config:
        client_id: apisix
        client_secret: your-client-secret
        discovery: http://keycloak:8080/realms/master/.well-known/openid-configuration
        scope: openid email profile
        redirect_uri: http://127.0.0.1:9080/api/v1/redirect
        ssl_verify: false
        session:
          secret: your-session-secret-min-16-chars
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: openid-connect-route
  namespace: default
spec:
  parentRefs:
    - name: apisix
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /api/v1
      backendRefs:
        - name: httpbin
          port: 80
      filters:
        - type: ExtensionRef
          extensionRef:
            group: apisix.apache.org
            kind: PluginConfig
            name: openid-connect-plugin-config
```

</TabItem>
<TabItem value="apisix-ingress-controller" label="APISIX Ingress Controller">

```yaml
apiVersion: v1
kind: Service
metadata:
  name: httpbin
  namespace: default
spec:
  type: ExternalName
  externalName: httpbin.org
---
apiVersion: apisix.apache.org/v2
kind: ApisixRoute
metadata:
  name: openid-connect-route
  namespace: default
spec:
  http:
    - name: rule1
      match:
        paths:
          - /api/v1/*
      backends:
        - serviceName: httpbin
          servicePort: 80
      plugins:
        - name: openid-connect
          enable: true
          config:
            client_id: apisix
            client_secret: your-client-secret
            discovery: http://keycloak:8080/realms/master/.well-known/openid-configuration
            scope: openid email profile
            redirect_uri: http://127.0.0.1:9080/api/v1/redirect
            ssl_verify: false
            session:
              secret: your-session-secret-min-16-chars
```

</TabItem>
</Tabs>

</TabItem>
</Tabs>

See [Implement Authorization Code Grant](../tutorials/keycloak-oidc.md#implement-authorization-code-grant) for a complete example to use the `openid-connect` Plugin to integrate with Keycloak using the authorization code flow.

### Cookie Session Revocation

Cookie sessions are stored by the client and cannot normally be invalidated individually by APISIX. To enable server-side revocation, set `session.revocation` to `redis` and configure a Redis denylist:

```json
"session": {
  "secret": "your-session-secret-min-16-chars",
  "storage": "cookie",
  "revocation": "redis",
  "revocation_fail_mode": "closed",
  "revoke_reuse": true,
  "revocation_cache_ttl": 5,
  "revocation_error_cache_ttl": 1,
  "redis": {
    "host": "127.0.0.1",
    "port": 6379,
    "prefix": "oidc:session"
  }
}
```

`revocation_fail_mode` defaults to `open`, which accepts a session that cannot be checked. `closed` rejects it. Login and logout need a writable store in both modes and return `503` when it is not; a failed logout still clears the cookie. A refresh that cannot write is rejected with `503` in `closed` mode and skipped in `open` mode, which keeps the old cookie. See [Choosing a session mode](#choosing-a-session-mode) for what each mode does. To disable revocation, remove `revocation` and `exchange_once`, which the Plugin sets and the Admin API returns.

Each refresh saves the session under a new ID and sends a new cookie. With revocation, a session can be saved only once: the old cookie is readable for `session.stale_ttl` seconds, so concurrent requests keep working, and rejected afterwards. Logout revokes the presented cookie and every cookie saved from it.

Each worker caches successful lookups for `revocation_cache_ttl` seconds. In `closed` mode, it also caches store errors for `revocation_error_cache_ttl` seconds. In `open` mode, APISIX never caches a decision to allow a request after a Redis error. This prevents an earlier error from overriding a successful logout. During an outage, each cache miss retries Redis.

A logout takes effect at once on the worker that handled it, and on the others when their cached entry expires, so `revocation_cache_ttl` bounds how long a revoked session can still be accepted. To check Redis on every request, set both `revocation_cache_ttl` and `revocation_error_cache_ttl` to `0`. Routes with the same `session.redis` settings share their cache. The cache is keyed by the cookie name and the session ID, so routes that use different `session.redis` settings should use different `session.cookie_name` values, or a cookie that both accept can be answered from the cache of the other route for up to `revocation_cache_ttl` seconds.

Each worker caches up to 1024 lookups and 1024 store errors; `session.revocation_cache_size` sets both. These caches are shared by all routes of the worker, and the first configuration that uses them fixes their size, so a change of `revocation_cache_size` on a route takes effect after a reload.

#### Choosing a session mode

By default a cookie session lives in the cookie and needs no Redis. To revoke sessions, add `session.revocation` (stateless: the session stays in the cookie and Redis holds small revocation records) or set `session.storage` to `redis` (stateful: the session lives in Redis).

| | Stateless, `open` | Stateless, `closed` | Stateful |
|---|---|---|---|
| Session data | In the cookie, encrypted | In the cookie, encrypted | In Redis, encrypted |
| Redis down, valid session | Accepted | `503` | `500` |
| Redis down, revoked cookie | Accepted | Rejected | Rejected |
| Login, Redis unwritable | `503` | `503` | Fails |
| Session refresh, Redis unwritable | Skipped, old cookie kept | `503` | Goes through |
| Logout, Redis unwritable | `503`, cookie cleared | `503`, cookie cleared | Deleted; with Redis down, kept |
| Cookie copy after a logout | Rejected, on other workers after up to `revocation_cache_ttl` | Rejected, on other workers after up to `revocation_cache_ttl` | Rejected |
| Cookie copy while active | Valid; `session.revoke_reuse` detects reuse | Valid; `session.revoke_reuse` detects reuse | Valid; no reuse detection |
| Redis loses its data | Revoked cookies are valid again | Revoked cookies are valid again | Everyone is logged out |
| Reading Redis gives | Revocation records, no tokens | Revocation records, no tokens | Encrypted session data |

* **Stateless, `open`:** Requests go through without Redis, so a revoked cookie can be accepted while Redis is down.
* **Stateless, `closed`:** Requests need Redis, as with stateful sessions, but the tokens stay in the cookie and an outage loses nothing.
* **Stateful:** The tokens stay on the server, and a logout deletes the session. Every request needs Redis.

A copy of a cookie stays valid until it times out whenever a logout cannot revoke it, so keep the timeouts short. Changing `session.secret` logs everyone out. See [Logout behavior and limitations](#logout-behavior-and-limitations).

#### Concurrent refreshes

Requests with the same session can refresh an expired access token at once. With refresh token rotation and reuse detection, the identity provider rejects the second use of the refresh token, or revokes the whole token family. The `refresh` shared dictionary makes these requests wait for the first refresh and go on with its tokens. A logout with `revoke_tokens_on_logout` also revokes the tokens that other requests have refreshed from the cookie it presents.

A request fails with `503` when it cannot wait for the first refresh, or when that refresh failed, did not finish or has an unknown outcome. It does not use a refresh token that may already be spent, and the Plugin does not call the identity provider for it, so the first request can still save the new session cookie. The same applies to a request with an old cookie when no cached successor can be used; it works again with the latest cookie. A request of a session that is logged out fails with `401`.

The dictionary holds the refreshed tokens for `session.stale_ttl` seconds after the session is saved. Its size is `nginx_config.http.lua_shared_dict.refresh` in `config.yaml`, `1m` by default. A `custom_lua_shared_dict` named `refresh` conflicts with it and stops nginx from starting, so rename it.

**Limit with several instances.** The dictionary is local to an APISIX instance, so instances that share a session cookie do not coordinate their refreshes. If two requests of a session reach different instances at once, both use the same refresh token. An identity provider that rotates refresh tokens with reuse detection then rejects the second use, or revokes the whole token family, and the user has to log in again.

To reduce this, allow a short reuse (grace) period for refresh tokens at the identity provider. A few seconds cover requests that arrive together. For example, Keycloak has `Refresh Token Max Reuse` (a number of reuses, not a time) in the realm token settings once `Revoke Refresh Token` is on, and Okta, Auth0 and Amazon Cognito have a grace period or leeway for refresh token rotation. A request that uses a stale cookie long afterwards is not covered. If the identity provider has no such setting, the other option is to turn off refresh token rotation.

#### Reused sessions

If someone copies a session cookie and uses it before the user's next request, the session is saved under a new ID and the user's cookie becomes an old one. An old cookie presented after `stale_ttl` is always rejected, and the Plugin logs `an exchanged session was used again` at the `warn` level; monitor it. By default nothing else happens: a logout with the user's cookie reaches the copy only within `stale_ttl` seconds of that save, and the copy stays valid until it times out.

With `session.revoke_reuse` set to `true`, the rejected old cookie is treated as a copy: every cookie saved from it is revoked, so the copy stops working on the user's next request. The user is logged out and has to log in again, which looks like an expired session. The same happens when an old cookie arrives late for a harmless reason, such as a response that never reached the browser; raise `session.stale_ttl` for applications that send many requests at once.

#### Logout behavior and limitations

- **Logout revokes the presented cookie and the cookies saved from it.** A cookie saved by someone else before it, such as a copy that was used first, is revoked only with `revoke_reuse`, or when the logout comes within `stale_ttl` seconds of that save.
- **Enabling revocation does not end existing sessions.** A cookie saved while revocation was disabled stays valid, and a logout revokes it like any other.
- **A logout that cannot write to Redis returns `503` in both fail modes and clears the cookie.** The logout does not continue to the identity provider. A copied cookie stays valid until it times out, or until the logout is repeated with a cookie that is still held; a repeat finishes revoking the cookies that the failed attempt left.
- **Revocation markers live only in Redis.** If Redis loses its data, revoked cookies are accepted again until they expire. Use persistence if logouts must survive a restart.

### Authorization Code Flow with PAR and DPoP

To use Pushed Authorization Requests (PAR), set `par.enabled` to `true`. If `par.endpoint` is not configured, the Plugin uses the PAR endpoint from the well-known discovery document.

To use DPoP-bound access tokens, set `dpop.enabled` to `true` and configure the DPoP signing key material. The `dpop.public_jwk` value should contain only the public JWK fields.

The following example configures the authorization code flow with PAR, DPoP, PKCE, and `private_key_jwt` client authentication:

```json
{
  "openid-connect": {
    "client_id": "apisix",
    "discovery": "https://idp.example.com/realms/master/.well-known/openid-configuration",
    "scope": "openid email profile",
    "redirect_uri": "https://gateway.example.com/api/v1/redirect",
    "use_pkce": true,
    "token_endpoint_auth_method": "private_key_jwt",
    "client_rsa_private_key": "-----BEGIN RSA PRIVATE KEY-----\n...\n-----END RSA PRIVATE KEY-----",
    "client_jwt_assertion_alg": "RS512",
    "par": {
      "enabled": true,
      "endpoint_auth_method": "private_key_jwt"
    },
    "dpop": {
      "enabled": true,
      "signing_alg": "PS256",
      "private_key": "-----BEGIN PRIVATE KEY-----\n...\n-----END PRIVATE KEY-----",
      "public_jwk": {
        "kty": "RSA",
        "e": "AQAB",
        "n": "..."
      }
    },
    "session": {
      "secret": "your-session-secret-min-16-chars"
    }
  }
}
```

### Proof Key for Code Exchange (PKCE)

The Proof Key for Code Exchange (PKCE) is defined in [RFC 7636](https://datatracker.ietf.org/doc/html/rfc7636). PKCE enhances the authorization code flow by adding a code challenge and verifier to prevent authorization code interception attacks.

The following diagram illustrates the interaction between different entities when you implement the authorization code flow with PKCE:

![Authorization code flow with PKCE diagram](https://static.api7.ai/uploads/2026/04/21/LzQthDM5_2-pkce-flow.webp)

To use PKCE, set `use_pkce` to `true` in the Plugin configuration. Make sure you have also configured the IdP client to use PKCE.

See [Implement Authorization Code Grant](../tutorials/keycloak-oidc.md#implement-authorization-code-grant) for an example to use the `openid-connect` Plugin to integrate with Keycloak using the authorization code flow with PKCE.

### Client Credential Flow

The client credential flow is defined in [RFC 6749, Section 4.4](https://datatracker.ietf.org/doc/html/rfc6749#section-4.4). It involves clients requesting an access token with its own credentials to access protected resources, typically used in machine to machine authentication and is not on behalf of a specific user.

The following diagram illustrates the interaction between different entities when you implement the client credential flow:

![Client credential flow diagram](https://static.api7.ai/uploads/2026/04/21/HvD0Qe34_3-client-credential-flow.webp)

See [Implement Client Credentials Grant](../tutorials/keycloak-oidc.md#implement-client-credentials-grant) for an example to use the `openid-connect` Plugin to integrate with Keycloak using the client credentials flow.

### Introspection Flow

The introspection flow is defined in [RFC 7662](https://datatracker.ietf.org/doc/html/rfc7662). It involves verifying the validity and details of an access token by querying an authorization server's introspection endpoint.

In this flow, when a client presents an access token to the resource server, the resource server sends a request to the authorization server's introspection endpoint, which responds with token details if the token is active, including information like token expiration, associated scopes, and the user or client it belongs to.

When introspection confirms that a token is inactive, the Plugin returns `401 Unauthorized` with an `invalid_token` challenge. If introspection cannot be completed because the endpoint is unavailable, times out, or returns an invalid response, the Plugin returns `503 Service Unavailable` without an `invalid_token` challenge. Concurrent cache misses for the same token are coalesced while introspection caching is enabled; if coordination times out, the request falls back to direct introspection.

The following diagram illustrates the interaction between different entities when you implement the authorization code flow with token introspection:

![Client credential with introspection diagram](https://static.api7.ai/uploads/2026/04/21/LWQa6pFl_4-introspection-flow.webp)

See [Implement Client Credentials Grant](../tutorials/keycloak-oidc.md#implement-client-credentials-grant) for an example to use the `openid-connect` Plugin to integrate with Keycloak using the client credentials flow with token introspection.

### Password Flow

The password flow is defined in [RFC 6749, Section 4.3](https://datatracker.ietf.org/doc/html/rfc6749#section-4.3). It is designed for trusted applications, allowing them to obtain an access token directly using a user's username and password. In this grant type, the client app sends the user's credentials along with its own client ID and secret to the authorization server, which then authenticates the user and, if valid, issues an access token.

Though efficient, this flow is intended for highly trusted, first-party applications only, as it requires the app to handle sensitive user credentials directly, posing significant security risks if used in third-party contexts.

The following diagram illustrates the interaction between different entities when you implement the password flow:

![Password flow diagram](https://static.api7.ai/uploads/2026/04/21/upuEwfeB_5-password-flow.webp)

See [Implement Password Grant](../tutorials/keycloak-oidc.md#implement-password-grant) for an example to use the `openid-connect` Plugin to integrate with Keycloak using the password flow.

### Refresh Token Grant

The refresh token grant is defined in [RFC 6749, Section 6](https://datatracker.ietf.org/doc/html/rfc6749#section-6). It enables clients to request a new access token without requiring the user to re-authenticate, using a previously issued refresh token. This flow is typically used when an access token expires, allowing the client to maintain continuous access to resources without user intervention. Refresh tokens are issued along with access tokens in certain OAuth flows and their lifespan and security requirements depend on the authorization server's configuration.

The following diagram illustrates the interaction between different entities when implementing the password flow with refresh token flow:

![Password grant with refresh token flow diagram](https://static.api7.ai/uploads/2026/04/21/Te2eJDus_6-refresh-token-grant-flow.webp)

See [Refresh Token](../tutorials/keycloak-oidc.md#refresh-token) for an example to use the `openid-connect` Plugin to integrate with Keycloak using the password flow with token refreshes.

### User Info

The UserInfo endpoint in OpenID Connect (OIDC) is defined in [OpenID Connect Core 1.0, Section 5.3](https://openid.net/specs/openid-connect-core-1_0.html#UserInfo). It enables clients to retrieve additional claims about an authenticated user by presenting a valid access token. This endpoint is particularly useful for obtaining user profile information, such as name, email, and other attributes, after the user has been authenticated. The data returned by the UserInfo endpoint depends on the scope of the access token and the claims configured by the authorization server.

The following diagram illustrates the interaction between different entities when APISIX verifies the user info.

![User info flow diagram](https://static.api7.ai/uploads/2026/04/21/WU7wdpMu_7-user-info-flow.webp)

When `set_userinfo_header` is `true` (the default), the Plugin sets user info data in the `X-Userinfo` request header, which the Upstream can use for further processing.

### Session key rotation

When sessions are stored in the cookie (`session.storage` is `cookie`, the default), the cookie is sealed with a key derived from `session.secret`. Rotating `session.secret` on its own invalidates every existing cookie at once, forcing all users to re-authenticate. In a high-availability deployment where several APISIX instances are updated one by one, it also causes a window where an instance carrying the new secret cannot decrypt a cookie issued by an instance still using the old one.

Use `session.secret_fallbacks` to rotate the secret without disrupting active sessions. Cookies sealed with any secret listed in `session.secret_fallbacks` still decrypt, while new cookies are sealed with `session.secret`. Rotate in three stages, completing the rollout of each stage across all instances before starting the next:

1. Pre-seed: keep the current key as `session.secret` and add the new key to `session.secret_fallbacks`. Every instance can now decrypt cookies sealed with either key, but still seals new cookies with the current key.

   ```json
   {
     "session": {
       "secret": "current-secret-at-least-16-characters",
       "secret_fallbacks": ["new-secret-at-least-16-characters"]
     }
   }
   ```

2. Flip: make the new key the `session.secret` and keep the previous key in `session.secret_fallbacks`. New cookies are sealed with the new key; cookies still sealed with the previous key continue to decrypt and are re-sealed with the new key on their next write.

   ```json
   {
     "session": {
       "secret": "new-secret-at-least-16-characters",
       "secret_fallbacks": ["current-secret-at-least-16-characters"]
     }
   }
   ```

3. Retire: once no cookie can still be sealed with the previous key (after `session.absolute_timeout` has elapsed), remove it from `session.secret_fallbacks`.

   ```json
   {
     "session": {
       "secret": "new-secret-at-least-16-characters"
     }
   }
   ```
### Forward Claims to the Upstream

The following example forwards selected claims of a verified bearer token to the Upstream as request headers, so that the Upstream does not need to parse the token.

Configure `upstream_headers` in the Plugin, where each entry names a header and the `path` of keys leading to the claim:

```json
"openid-connect": {
  "client_id": "api",
  "discovery": "https://idp.example.com/.well-known/openid-configuration",
  "bearer_only": true,
  "use_jwks": true,
  "upstream_headers": [
    { "header": "X-Profile-Id", "path": ["https://example.com/claims/profile/id"] },
    { "header": "X-Org-Id", "path": ["org", "id"] },
    { "header": "X-Client-Scopes", "path": ["scope"] }
  ]
}
```

For a token with the payload `{"https://example.com/claims/profile/id": "profile-1", "org": {"id": 42}, "scope": ["read", "write"]}`, the Upstream receives the following headers:

```text
X-Profile-Id: profile-1
X-Org-Id: 42
X-Client-Scopes: WyJyZWFkIiwid3JpdGUiXQ==
```

The `scope` array is forwarded as base64-encoded JSON, which decodes to `["read","write"]`.

If a claim is not in the token, the Upstream does not receive the header, even when the client sent one.

## Troubleshooting

This section covers a few commonly seen issues when working with this Plugin to help you troubleshoot.

### APISIX Cannot Connect to OpenID Provider

If APISIX fails to resolve or cannot connect to the OpenID provider, double check the DNS settings in your configuration file `config.yaml` and modify as needed.

### State Mismatch in the Authorization Callback

The session holds the state of a single login flow. If the same browser starts a second flow before the first one completes — for example by opening a protected page in another tab — the second flow overwrites the state, and the first tab's callback arrives with a state that no longer matches:

```text
state from argument does not match state restored from session
```

For a `GET` callback, the Plugin responds with `302` back to the URL the user was originally trying to reach, so a fresh authentication flow starts from there. When the OpenID provider still holds an SSO session, this completes without any user interaction. Callbacks using other request methods, and callbacks carrying no session at all, still fail with `500`.

### No Session State Found

If you encounter a `500 internal server error` with the following message in the log when working with [authorization code flow](#authorization-code-flow), there could be a number of reasons.

```text
the error request to the redirect_uri path, but there's no session state found
```

#### 1. Misconfigured Redirection URI

A common misconfiguration is to configure the `redirect_uri` the same as the URI of the Route. When a user initiates a request to visit the protected resource, the request directly hits the redirection URI with no session cookie in the request, which leads to the no session state found error.

To properly configure the redirection URI, make sure that the `redirect_uri` matches the Route where the Plugin is configured, without being fully identical. For instance, a correct configuration would be to configure `uri` of the Route to `/api/v1/*` and the path portion of the `redirect_uri` to `/api/v1/redirect`.

You should also ensure that the `redirect_uri` includes the scheme, such as `http` or `https`.

It is recommended to set `redirect_uri` to an absolute URL (scheme and host). When it is left unset or set to a relative path, the host is assembled from request headers, so a forged `Host` or `Forwarded` header can point the redirect URI at an attacker-controlled host. An absolute `redirect_uri` bypasses header-based host assembly entirely.

#### 2. Missing Session Secret

If you deploy APISIX in the [standalone mode](../deployment-modes.md#standalone), make sure that `session.secret` is configured.

User sessions are stored in browser as cookies and encrypted with session secret. The secret is automatically generated and saved to etcd if no secret is configured through the `session.secret` attribute. However, in standalone mode, etcd is no longer the configuration center. Therefore, you should explicitly configure `session.secret` for this Plugin in the YAML configuration center `apisix.yaml`.

#### 3. Cookie Not Sent or Absent

Check if the [`SameSite`](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Set-Cookie#samesitesamesite-value) cookie attribute is properly set (i.e. if your application needs to send the cookie cross sites) to see if this could be a factor that prevents the cookie being saved to the browser's cookie jar or being sent from the browser.

#### 4. Upstream Sent Too Big Header

If you have NGINX sitting in front of APISIX to proxy client traffic, see if you observe the following error in NGINX's `error.log`:

```text
upstream sent too big header while reading response header from upstream
```

If so, try adjusting `proxy_buffers`, `proxy_buffer_size`, and `proxy_busy_buffers_size` to larger values.

Another option is to configure the `session_contents` attribute to adjust which data to store in session. For instance, you can set `session_contents.access_token` to `true`.

#### 5. Invalid Client Secret

Verify if `client_secret` is valid and correct. An invalid `client_secret` would lead to an authentication failure and no token shall be returned and stored in session.

#### 6. PKCE IdP Configuration

If you are enabling PKCE with the authorization code flow, make sure you have configured the IdP client to use PKCE. For example, in Keycloak, you should configure the PKCE challenge method in the client's advanced settings:

![PKCE IdP Configuration](https://static.api7.ai/uploads/2026/04/21/YhDIbbBO_8-pkce-idp-configuration.webp)
