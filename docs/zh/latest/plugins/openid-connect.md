---
title: openid-connect
keywords:
  - Apache APISIX
  - API 网关
  - OpenID Connect
  - OIDC
description: openid-connect 插件支持与 OpenID Connect (OIDC) 身份提供商集成，例如 Keycloak、Auth0、Microsoft Entra ID、Google、Okta 等。它允许 APISIX 在允许或拒绝客户端访问受保护的上游资源之前，先对客户端进行身份验证并从身份提供商获取相关信息。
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

## 描述

`openid-connect` 插件支持与 [OpenID Connect (OIDC)](https://openid.net/connect/) 身份提供商集成，例如 Keycloak、Auth0、Microsoft Entra ID、Google、Okta 等。它允许 APISIX 在允许或拒绝客户端访问受保护的上游资源之前，先对客户端进行身份验证并从身份提供商获取相关信息。

## 属性

| 名称 | 类型 | 必选项 | 默认值 | 有效值 | 描述 |
|------|------|--------|--------|--------|------|
| client_id | string | 是 | | | OAuth 客户端 ID。 |
| client_secret | string | 是 | | | OAuth 客户端密钥。 |
| discovery | string | 是 | | | OpenID 提供商的 well-known 发现文档 URL，包含 OP API 端点列表。插件可直接使用发现文档中的端点。你也可以单独配置这些端点，单独配置的值优先于发现文档中提供的端点。 |
| scope | string | 否 | openid | | 与认证用户相关信息对应的 OIDC 范围，也称为 [claims](https://openid.net/specs/openid-connect-core-1_0.html#StandardClaims)。用于授权具有适当权限的用户。默认值为 `openid`，这是 OIDC 返回唯一标识认证用户的 `sub` claim 所需的范围。可以附加额外的范围并以空格分隔，例如 `openid email profile`。 |
| required_scopes | array[string] | 否 | | | 访问令牌中必须存在的范围。如果缺少任何必需范围，插件将以 403 forbidden 错误拒绝请求。在授权码流程中，已授予的范围取自访问令牌的 `scope` 声明；当访问令牌中没有该声明时，回退到 ID 令牌的同名声明。两者都无法确定已授予范围的会话会被拒绝。 |
| realm | string | 否 | apisix | | 由于无效 bearer token 导致 401 未授权请求时，[`WWW-Authenticate`](https://www.rfc-editor.org/rfc/rfc6750#section-3) 响应头中的 Realm 值。 |
| bearer_only | boolean | 否 | false | | 如果为 true，则严格要求请求中携带 bearer 访问令牌进行身份验证。 |
| logout_path | string | 否 | /logout | | 触发注销的路径。 |
| post_logout_redirect_uri | string | 否 | | | `logout_path` 收到注销请求后重定向用户的 URL。 |
| redirect_uri | string | 否 | | | 与 OpenID 提供商完成身份验证后的重定向 URI。注意，重定向 URI 不应与请求 URI 相同，而应为请求 URI 的子路径。例如，如果路由的 `uri` 为 `/api/v1/*`，则 `redirect_uri` 可配置为 `/api/v1/redirect`。如果未配置 `redirect_uri`，APISIX 将在请求 URI 后追加 `/.apisix/redirect` 作为 `redirect_uri` 的值。 |
| timeout | integer | 否 | 3 | [1,...] | 请求超时时间，单位为秒。 |
| ssl_verify | boolean | 否 | true | | 如果为 true，则验证 OpenID 提供商的 SSL 证书。注意：该属性的默认值在 APISIX 3.16.0 中从 `false` 更改为 `true`，这是一个破坏性变更。如果你从早期版本升级，请确保你的 OpenID 提供商 SSL 证书有效，或显式将其设置为 `false` 以保持之前的行为。 |
| introspection_endpoint | string | 否 | | | OpenID 提供商用于内省访问令牌的[令牌内省](https://datatracker.ietf.org/doc/html/rfc7662)端点 URL。如果未设置，则使用 well-known 发现文档中提供的内省端点作为[备选项](https://github.com/zmartzone/lua-resty-openidc/commit/cdaf824996d2b499de4c72852c91733872137c9c)。 |
| introspection_endpoint_auth_method | string | 否 | client_secret_basic | | 令牌内省端点的认证方法。值应为 well-known 发现文档中 `introspection_endpoint_auth_methods_supported` [授权服务器元数据](https://www.rfc-editor.org/rfc/rfc8414.html)指定的认证方法之一，例如 `client_secret_basic`、`client_secret_post`、`private_key_jwt` 和 `client_secret_jwt`。 |
| token_endpoint_auth_method | string | 否 | client_secret_basic | | 令牌端点的认证方法。值应为 well-known 发现文档中 `token_endpoint_auth_methods_supported` [授权服务器元数据](https://www.rfc-editor.org/rfc/rfc8414.html)指定的认证方法之一，例如 `client_secret_basic`、`client_secret_post`、`private_key_jwt` 和 `client_secret_jwt`。如果配置的方法不受支持，则回退到 `token_endpoint_auth_methods_supported` 数组中的第一个方法。 |
| public_key | string | 否 | | | 使用非对称算法时用于验证 JWT 签名的公钥。提供此值进行令牌验证将跳过客户端凭证流中的令牌内省。可以以 `-----BEGIN PUBLIC KEY-----\n……\n-----END PUBLIC KEY-----` 格式传递公钥。 |
| use_jwks | boolean | 否 | false | | 如果为 true 且未设置 `public_key`，则使用 JWKS 验证 JWT 签名并跳过客户端凭证流中的令牌内省。JWKS 端点从发现文档中解析。 |
| use_pkce | boolean | 否 | false | | 如果为 true，则按照 [RFC 7636](https://datatracker.ietf.org/doc/html/rfc7636) 定义，在授权码流程中使用 PKCE（Proof Key for Code Exchange）。 |
| par | object | 否 | | | Pushed Authorization Requests (PAR) 配置。 |
| par.enabled | boolean | 否 | false | | 如果为 true，则按照 [RFC 9126](https://datatracker.ietf.org/doc/html/rfc9126) 使用 OAuth 2.0 Pushed Authorization Requests (PAR)。授权请求参数会发送到 PAR 端点，浏览器将使用返回的 `request_uri` 重定向。 |
| par.endpoint | string | 否 | | | PAR 端点 URL。未设置时使用发现文档中的端点。 |
| par.endpoint_auth_method | string | 否 | | ["client_secret_basic", "client_secret_post", "private_key_jwt", "client_secret_jwt"] | PAR 端点的认证方法。未设置时使用 `token_endpoint_auth_method`。`private_key_jwt` 需要 `client_rsa_private_key`，`client_secret_jwt` 需要 `client_secret`；与令牌端点不同，PAR 请求在认证方法不可用时会直接失败。 |
| dpop | object | 否 | | | Demonstrating Proof of Possession (DPoP) 配置。 |
| dpop.enabled | boolean | 否 | false | | 如果为 true，则按照 [RFC 9449](https://datatracker.ietf.org/doc/html/rfc9449) 使用 OAuth 2.0 DPoP。插件会向令牌端点发送 DPoP proof JWT，并在用户信息请求中使用 DPoP 绑定的访问令牌。 |
| dpop.signing_alg | string | 否 | ES256 | ["ES256", "RS256", "PS256"] | DPoP proof JWT 的签名算法。 |
| dpop.private_key | string | 否 | | | 用于签署 DPoP proof JWT 的 PEM 编码私钥。当 `dpop.enabled` 为 true 时必填。 |
| dpop.public_jwk | object | 否 | | | 与 `dpop.private_key` 匹配的公钥 JWK。当 `dpop.enabled` 为 true 时必填。该 JWK 不得包含私钥材料。 |
| token_signing_alg_values_expected | string | 否 | | | 用于签署 JWT 的算法，例如 `RS256`。 |
| set_access_token_header | boolean | 否 | true | | 如果为 true，则在请求标头中设置访问令牌。默认情况下，使用 `X-Access-Token` 标头。|
| access_token_in_authorization_header | boolean | 否 | false | | 如果为 true 并且 `set_access_token_header` 也为 true，则在 `Authorization` 标头中设置访问令牌。 |
| set_id_token_header | boolean | 否 | true | | 如果为 true 并且 ID 令牌可用，则在 `X-ID-Token` 请求标头中设置值。 |
| set_userinfo_header | boolean | 否 | true | | 如果为 true 并且用户信息数据可用，则在 `X-Userinfo` 请求标头中设置值。 |
| set_refresh_token_header | boolean | 否 | false | | 如果为 true 并且刷新令牌可用，则在 `X-Refresh-Token` 请求标头中设置值。 |
| upstream_headers | array[object] | 否 | | | 以请求头形式转发给上游的 claim。插件会先清除所有声明的请求头，再只用已校验的 claim 设置，因此客户端无法自行提供这些值，包括 `unauth_action` 为 `pass` 时放行的请求。使用 `bearer_only`、`public_key`、`use_jwks` 或令牌自省时，claim 来自已校验的访问令牌负载或自省响应。授权码流程中，claim 先从 ID 令牌读取，ID 令牌中没有的再从用户信息读取。值为 `null` 或 `false` 的 claim 视为不存在，会继续从下一个来源读取。 |
| upstream_headers.header | string | 是 | | | 上游请求头名称。 |
| upstream_headers.path | array[string] | 是 | | | 定位 claim 的键，每层嵌套一个键，例如 `["org", "id"]`。键按字面匹配，因此包含 `://`、`/` 或 `.` 的 claim 名称是一个键。字符串原样转发，数字和 `true` 转为文本，数组和对象（包括空数组和空对象）以 base64 编码的 JSON 转发。claim 不存在、为 `null`、`false` 或空字符串时不设置该请求头。 |
| session | object | 否 | | | 当 `bearer_only` 为 `false` 且插件使用 Authorization Code 流程时使用的 Session 配置。 |
| session.secret | string | 是 | | 16 个字符以上 | 当 `bearer_only` 为 `false` 时，用于 session 加密和 HMAC 运算的密钥。|
| session.cookie_name | string | 否 | | | 会话 Cookie 名称。作为 `cookie_name` 透传到 [lua-resty-session](https://github.com/bungle/lua-resty-session#configuration) 4.x。 |
| session.cookie_path | string | 否 | | | Cookie 路径范围。作为 `cookie_path` 透传到 lua-resty-session。 |
| session.cookie_domain | string | 否 | | | Cookie 域范围。作为 `cookie_domain` 透传到 lua-resty-session。 |
| session.cookie_secure | boolean | 否 | | | 若为 true，则设置 Cookie 的 `Secure` 属性。作为 `cookie_secure` 透传到 lua-resty-session。 |
| session.cookie_http_only | boolean | 否 | | | 若为 true，则设置 Cookie 的 `HttpOnly` 属性。作为 `cookie_http_only` 透传到 lua-resty-session。 |
| session.cookie_same_site | string | 否 | | ["Strict", "Lax", "None", "Default"] | Cookie 的 `SameSite` 属性。作为 `cookie_same_site` 透传到 lua-resty-session。 |
| session.cookie_prefix | string | 否 | | ["__Host-", "__Secure-"] | 会话 Cookie 名称的前缀。`__Host-` 要求设置 `cookie_secure` 且路径为 `/`。 |
| session.cookie_partitioned | boolean | 否 | | | 设置会话 Cookie 的 `Partitioned` 属性。 |
| session.idling_timeout | integer | 否 | | | 会话空闲超时时间（秒）。作为 `idling_timeout` 透传到 lua-resty-session。 |
| session.rolling_timeout | integer | 否 | | | 会话滚动超时时间（秒）。作为 `rolling_timeout` 透传到 lua-resty-session。 |
| session.absolute_timeout | integer | 否 | | | 会话绝对生存时间（秒）。作为 `absolute_timeout` 透传到 lua-resty-session。 |
| session.cookie.lifetime | integer | 否 | | | 已弃用。当未设置 `session.absolute_timeout` 时，运行时会将该值映射到 `session.absolute_timeout`。请改用 `session.absolute_timeout`。 |
| session.storage | string | 否 | cookie | ["cookie", "redis"] | 会话存储方式。 |
| session.storage_cache_ttl | integer | 否 | 0 | >= 0 | 当 `storage` 为 `redis` 时，worker 缓存会话数据的秒数，这样并非每个请求都读取 Redis。`0` 表示禁用。登出在其他 worker 上会在其缓存条目过期后生效。 |
| session.storage_cache_size | integer | 否 | 1024 | >= 1 | 与 `storage_cache_ttl` 配合使用，每个 worker 缓存的条目数。 |
| session.revocation | string | 否 | | ["redis"] | 会话吊销后端。设置为 `redis` 可为 Cookie 会话启用吊销功能。必须配置 `session.redis`，且不能在 `session.storage` 为 `redis` 时使用。 |
| session.revocation_fail_mode | string | 否 | open | ["open", "closed"] | 当吊销存储不可用时，`open` 将无法检查的会话视为未吊销，`closed` 则拒绝该会话以及会话的刷新。无论哪种模式，登录和登出都需要该存储。 |
| session.revocation_cache_ttl | integer | 否 | 5 | | 成功吊销查询的 worker 本地缓存 TTL（秒）。`0` 禁用。 |
| session.revocation_error_cache_ttl | integer | 否 | 5 | | 吊销存储错误的 worker 本地缓存 TTL（秒）。`0` 禁用。 |
| session.touch_threshold | integer | 否 | 60 | >= 0 | 会话 Cookie 两次 touch 之间的间隔（秒）。启用吊销后，每次 touch 都会检查吊销存储。 |
| session.hash_storage_key | boolean | 否 | 设置 `revocation` 时为 true | | 启用吊销后，在 Redis 中存储会话 ID 的哈希而不是会话 ID 本身，这样读取 Redis 也无法得知有效会话的 ID。 |
| session.exchange_once | boolean | 否 | | [true] | 设置 `revocation` 时由插件设为 `true`：会话只能被保存一次，这样登出才能吊销刷新所产生的 Cookie。 |
| session.stale_ttl | integer | 否 | 10 | >= 1 | 启用吊销后，会话以新的会话 ID 保存之后，旧的会话 Cookie 仍可被读取的时间（秒），之后将被拒绝。 |
| session.revoke_reuse | boolean | 否 | false | | 启用吊销后，将在 `stale_ttl` 之后再次使用的会话 Cookie 视为副本，并吊销由它保存出的所有 Cookie。详见 [Cookie 会话吊销](#cookie-会话吊销)。 |
| session.revocation_cache_size | integer | 否 | 1024 | >= 1 | 启用吊销后，每个 worker 本地缓存的条目数，同时用于吊销查询结果的缓存和吊销存储错误的缓存。 |
| session.redis | object | 否 | | | Redis 连接配置。当 `storage` 为 `redis`，或 `revocation` 为 `redis` 时必填。 |
| session.redis.host | string | 否 | 127.0.0.1 | | Redis 主机。 |
| session.redis.port | integer | 否 | 6379 | | Redis 端口。 |
| session.redis.username | string | 否 | | | Redis 用户名。 |
| session.redis.password | string | 否 | | | Redis 密码。 |
| session.redis.database | integer | 否 | 0 | | Redis 数据库索引。 |
| session.redis.prefix | string | 否 | sessions | | Redis 键前缀。 |
| session.redis.ssl | boolean | 否 | false | | 为 Redis 连接启用 SSL。 |
| session.redis.ssl_verify | boolean | 否 | true | | 验证 Redis 连接的 SSL 证书。 |
| session.redis.server_name | string | 否 | | | 用于 SNI 的 Redis 服务器名称。 |
| session.redis.connect_timeout | integer | 否 | 1000 | | 连接超时时间，单位为毫秒。 |
| session.redis.send_timeout | integer | 否 | 1000 | | 发送超时时间，单位为毫秒。 |
| session.redis.read_timeout | integer | 否 | 1000 | | 读取超时时间，单位为毫秒。 |
| session.redis.keepalive_timeout | integer | 否 | 10000 | | 保活超时时间，单位为毫秒。 |
| session_contents | object | 否 | | | 会话内容配置。如果未配置，所有数据将存储在会话中。 |
| session_contents.access_token | boolean | 否 | | | 如果为 true，则在会话中存储访问令牌。 |
| session_contents.id_token | boolean | 否 | | | 如果为 true，则在会话中存储 ID 令牌。 |
| session_contents.enc_id_token | boolean | 否 | | | 如果为 true，则在会话中存储加密的 ID 令牌。 |
| session_contents.user | boolean | 否 | | | 如果为 true，则在会话中存储用户信息。 |
| unauth_action | string | 否 | auth | ["auth", "deny", "pass"] | 未认证请求的处理方式。设置为 `auth` 时，重定向到 OpenID 提供商的认证端点。设置为 `pass` 时，允许请求不经认证通过。设置为 `deny` 时，返回 401 未认证响应而不启动授权码授权流程。 |
| proxy_opts | object | 否 | | | OpenID 提供商所在代理服务器的配置。 |
| proxy_opts.http_proxy | string | 否 | | | HTTP 请求的代理服务器地址，例如 `http://<proxy_host>:<proxy_port>`。 |
| proxy_opts.https_proxy | string | 否 | | | HTTPS 请求的代理服务器地址，例如 `http://<proxy_host>:<proxy_port>`。 |
| proxy_opts.http_proxy_authorization | string | 否 | | Basic [base64 username:password] | 与 `http_proxy` 一起使用的默认 `Proxy-Authorization` 头值。可以用自定义 `Proxy-Authorization` 请求头覆盖。 |
| proxy_opts.https_proxy_authorization | string | 否 | | Basic [base64 username:password] | 与 `https_proxy` 一起使用的默认 `Proxy-Authorization` 头值。由于 HTTPS 连接时已完成授权，不能用自定义 `Proxy-Authorization` 请求头覆盖。 |
| proxy_opts.no_proxy | string | 否 | | | 不需要代理的主机列表，以逗号分隔。 |
| authorization_params | object | 否 | | | 发送到授权端点请求中的额外参数。 |
| client_rsa_private_key | string | 否 | | | 用于签署客户端断言 JWT 的客户端私钥。只要 `token_endpoint_auth_method`、`introspection_endpoint_auth_method` 或 `par.endpoint_auth_method` 中任一选择了 `private_key_jwt` 就必填。密钥类型必须与 `client_jwt_assertion_alg` 匹配：`RS*` 算法用 RSA 密钥，`ES*` 算法用对应曲线的 EC 密钥。 |
| client_rsa_private_key_id | string | 否 | | | 用于计算已签名客户端断言 JWT 的客户端私钥 ID。任一端点选择 `private_key_jwt` 时可选。 |
| client_jwt_assertion_expires_in | integer | 否 | 60 | | 向 OP 进行身份验证的已签名 JWT 的有效期，单位为秒。令牌、内省或 PAR 端点中任一选择 `private_key_jwt` 或 `client_secret_jwt` 时使用。 |
| client_jwt_assertion_alg | string | 否 | | ["HS256", "HS512", "RS256", "RS512", "ES256", "ES512"] | 客户端断言 JWT 的签名算法。`private_key_jwt` 默认使用 `RS256`，`client_secret_jwt` 默认使用 `HS256`。`client_secret_jwt` 需使用 `HS*` 算法，`private_key_jwt` 需使用非对称算法。当发现文档声明 `token_endpoint_auth_signing_alg_values_supported` 时，配置值还必须受 OP 支持。 |
| client_jwt_assertion_audience | string | 否 | | | 客户端断言 JWT 的 audience。未设置时使用被调用的端点 URL。当 APISIX 通过内部 URL 访问令牌端点，但 OP 期望外部令牌端点 URL 作为 audience 时，请配置此项。 |
| renew_access_token_on_expiry | boolean | 否 | true | | 如果为 true，则在访问令牌过期或刷新令牌可用时尝试静默续期。如果令牌续期失败，则重定向用户重新认证。 |
| access_token_expires_in | integer | 否 | | | 当令牌端点响应中没有 `expires_in` 属性时，访问令牌的有效期，单位为秒。 |
| refresh_session_interval | integer | 否 | | | 无需重新认证即可刷新用户 ID 令牌的时间间隔，单位为秒。未设置时不检查网关向客户端签发的会话的过期时间。 |
| iat_slack | integer | 否 | 120 | | ID 令牌 `iat` claim 时钟偏差容忍度，单位为秒。 |
| accept_none_alg | boolean | 否 | false | | 如果 OpenID 提供商不对其 ID 令牌进行签名（例如签名算法设置为 `none`），则设置为 true。 |
| accept_unsupported_alg | boolean | 否 | true | | 如果为 true，则忽略 ID 令牌签名以接受不支持的签名算法。 |
| access_token_expires_leeway | integer | 否 | 0 | | 访问令牌续期的过期宽限时间，单位为秒。当设置为大于 0 的值时，令牌续期将在令牌过期前该时间量时进行。这可避免在访问令牌刚到达资源服务器时过期的错误。 |
| force_reauthorize | boolean | 否 | false | | 如果为 true，即使令牌已缓存也执行授权流程。 |
| use_nonce | boolean | 否 | false | | 如果为 true，则在授权请求中启用 nonce 参数。 |
| revoke_tokens_on_logout | boolean | 否 | false | | 如果为 true，则在注销时通知授权服务器之前获取的刷新令牌或访问令牌不再需要。 |
| jwk_expires_in | integer | 否 | 86400 | | JWK 缓存的过期时间，单位为秒。 |
| jwt_verification_cache_ignore | boolean | 否 | false | | 如果为 true，则强制重新验证 bearer 令牌并忽略任何现有的缓存验证结果。 |
| cache_segment | string | 否 | | | 缓存段的可选名称，用于分离和区分令牌内省或 JWT 验证使用的缓存。 |
| introspection_interval | integer | 否 | 0 | | 缓存和内省的访问令牌的 TTL，单位为秒。默认值为 0，表示不使用此选项，插件默认使用 `introspection_expiry_claim` 定义的过期 claim 传递的 TTL。如果 `introspection_interval` 大于 0 且小于 `introspection_expiry_claim` 定义的过期 claim 传递的 TTL，则使用 `introspection_interval`。 |
| introspection_expiry_claim | string | 否 | exp | | 过期 claim 的名称，用于控制缓存和内省的访问令牌的 TTL。 |
| introspection_addon_headers | array[string] | 否 | | | 用于向内省 HTTP 请求追加额外头值。如果指定的头在原始请求中不存在，则不会追加该值。 |
| claim_validator | object | 否 | | | JWT claim 验证配置。 |
| claim_validator.issuer.valid_issuers | array[string] | 否 | | | 受信任的 JWT 颁发者数组。如果未配置，将使用发现端点返回的颁发者；在发现文档无法获取期间令牌会被拒绝，因为此时没有已知的受信任颁发者。 |
| claim_validator.audience | object | 否 | | | [受众 claim](https://openid.net/specs/openid-connect-core-1_0.html) 验证配置。 |
| claim_validator.audience.claim | string | 否 | aud | | 包含受众的 claim 名称。 |
| claim_validator.audience.required | boolean | 否 | false | | 如果为 true，则受众 claim 为必填项，claim 名称为 `claim` 中定义的名称。 |
| claim_validator.audience.match_with_client_id | boolean | 否 | false | | 如果为 true，则要求受众与客户端 ID 匹配。如果受众是字符串，则必须与客户端 ID 完全匹配。如果受众是字符串数组，则至少一个值必须与客户端 ID 匹配。如果未找到匹配，将收到 `mismatched audience` 错误。不含受众声明的令牌同样会被拒绝，因为它无法与客户端 ID 匹配。OpenID Connect 规范规定了此要求，以确保令牌是为特定客户端颁发的。 |
| claim_schema | object | 否 | | | OIDC 响应 claim 的 JSON schema。示例：`{"type":"object","properties":{"access_token":{"type":"string"}},"required":["access_token"]}` - 验证响应包含必填的字符串字段 `access_token`。 |

注意：`par` 和 `dpop` 所对应的 `lua-resty-openidc` 扁平选项名（`use_par`、`pushed_authorization_request_endpoint`、`pushed_authorization_request_endpoint_auth_method`、`use_dpop`、`dpop_signing_alg`、`dpop_private_key`、`dpop_public_jwk`）会被拒绝。直接设置它们会绕过嵌套对象提供的校验以及 `dpop.private_key` 的加密存储，请改用嵌套属性。

注意：升级到此版本会改变向令牌内省端点发送客户端凭证的方式，即使插件配置没有变更。`lua-resty-openidc` 1.9.0 仅在 `introspection_endpoint_auth_method` 未设置时才将 `client_id` 和 `client_secret` 放入内省请求体，而本插件将该属性默认设置为 `client_secret_basic`，因此凭证现在只通过 `Authorization` 标头发送。如果你的 OP 从请求体中验证内省调用，请将 `introspection_endpoint_auth_method` 设置为 `client_secret_post`。

注意：schema 中还定义了 `encrypt_fields = {"client_secret", "client_rsa_private_key", "dpop.private_key"}`，这意味着这些字段将在 etcd 中加密存储。详见[加密存储字段](../plugin-develop.md#加密存储字段)。

此外，你可以使用环境变量或 APISIX Secret 来存储和引用插件属性。APISIX 目前支持两种存储密钥的方式——[环境变量和 HashiCorp Vault](../terminology/secret.md)。

例如，使用以下命令设置环境变量：

```bash
export KEYCLOAK_CLIENT_SECRET=abc
```

并在插件配置中引用：

```json
"client_secret": "$ENV://KEYCLOAK_CLIENT_SECRET"
```

## 示例

以下示例展示了如何针对不同场景配置 `openid-connect` 插件。

:::note

你可以使用以下命令从 `config.yaml` 中获取 `admin_key` 并保存到环境变量：

```bash
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
```

:::

### 授权码流程

授权码流程在 [RFC 6749 第 4.1 节](https://datatracker.ietf.org/doc/html/rfc6749#section-4.1)中定义。它涉及将临时授权码换取访问令牌，通常由机密客户端和公共客户端使用。

下图展示了实现授权码流程时不同实体之间的交互：

![授权码流程图](https://static.api7.ai/uploads/2026/04/21/YNKYPd8l_1-authorization-code-flow.webp)

当传入请求的头中或合适的会话 Cookie 中不包含访问令牌时，插件作为依赖方重定向到授权服务器以继续授权码流程。

认证成功后，插件将令牌保存在会话 Cookie 中，后续请求将使用 Cookie 中存储的令牌。

以下示例创建一个路由，并配置 `openid-connect` 插件以使用 Keycloak 作为身份提供商的授权码流程：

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

详见[实现授权码授权](../tutorials/keycloak-oidc.md#实现-authorization-code-grant)，获取使用 `openid-connect` 插件与 Keycloak 集成并使用授权码流程的完整示例。

### Cookie 会话吊销

Cookie 会话存储在客户端，APISIX 通常无法单独将其失效。要启用服务端吊销，请将 `session.revocation` 设置为 `redis` 并配置 Redis 拒绝列表：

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

`revocation_fail_mode` 默认为 `open`：接受无法检查的会话。`closed` 则拒绝这些会话，并拒绝会话的刷新。无论哪种模式，登录和登出都需要存储可写（否则返回 `503`），失败的登出会清除 Cookie。在 `closed` 模式下，会话刷新也是如此；在 `open` 模式下，无法写入的刷新会被跳过并保留旧 Cookie。各模式的行为请参见[选择会话模式](#选择会话模式)。每个 worker 将查询结果缓存 `revocation_cache_ttl` 秒、存储错误缓存 `revocation_error_cache_ttl` 秒；将两者设为 `0` 即可让每个请求都查询 Redis。省略 `revocation` 即不启用吊销。

每次刷新都会以新的会话 ID 保存会话，并发送新的 Cookie。启用吊销后，会话只能被保存一次：旧的 Cookie 在 `session.stale_ttl` 秒内仍可读取，因此并发请求可以继续工作，之后将被拒绝。登出会吊销当前提交的 Cookie，以及由它保存出的所有 Cookie。

登出在处理该请求的 worker 上立即生效，在其他 worker 上则在缓存条目过期后生效，因此 `revocation_cache_ttl` 限定了已吊销的会话仍可能被接受的最长时间。若要在每个请求中都检查 Redis，请将 `revocation_cache_ttl` 和 `revocation_error_cache_ttl` 都设置为 `0`。使用相同 `session.redis` 配置的路由共享同一份缓存。缓存以 Cookie 名称和会话 ID 为键，因此使用不同 `session.redis` 配置的路由应使用不同的 `session.cookie_name`，否则两个路由都接受的 Cookie 可能在最多 `revocation_cache_ttl` 秒内由另一个路由的缓存给出结果。

每个 worker 最多缓存 1024 条查询结果和 1024 条存储错误；`session.revocation_cache_size` 同时作用于两者。

#### 选择会话模式

默认情况下，Cookie 会话只保存在 Cookie 中，不需要 Redis，登出只会清除 Cookie，因此被复制的 Cookie 在超时之前仍然有效。要吊销会话，可以让会话保留在 Cookie 中并启用 `session.revocation`（无状态），由 `revocation_fail_mode` 决定无法读取 Redis 时的行为；也可以将 `session.storage` 设为 `redis`（有状态），把会话保存在 Redis 中。下表对这三种方式做了比较。

**请求**

| | 无状态，`open` | 无状态，`closed` | 有状态（`session.storage: redis`） |
|---|---|---|---|
| Redis 不可用时，带有效会话的请求 | 被接受，日志中有警告 | 返回 `503` 并拒绝 | 返回 `500` 失败 |
| Redis 不可用时，不带 Cookie 的请求 | 发送到登录 | 发送到登录，而不是 `503` | 返回 `500` 失败 |
| 只带 Bearer 令牌的请求（`bearer_only`） | 不受影响 | 不受影响 | 不受影响 |
| Redis 不可用或无法写入时的登录 | `503` | `503` | 失败 |
| Redis 无法写入时的会话 Cookie 刷新（滚动超时） | 请求通过；跳过刷新并保留旧 Cookie | `503`，保留旧 Cookie | 请求通过 |
| 登出前被复制、登出后使用的 Cookie | 被拒绝；其他 worker 最多可能在 `revocation_cache_ttl` 秒内仍接受 | 被拒绝；其他 worker 最多可能在 `revocation_cache_ttl` 秒内仍接受 | 被拒绝 |
| 多个实例对同一会话并发刷新令牌 | 每个实例各自协调，见下文 | 每个实例各自协调 | 每个实例各自协调 |

**登出、数据和开销**

| | 无状态，`open` | 无状态，`closed` | 有状态（`session.storage: redis`） |
|---|---|---|---|
| 会话数据和令牌 | 在加密的 Cookie 中 | 在加密的 Cookie 中 | 在 Redis 中，Cookie 只保存 ID |
| Redis 保存的内容 | 吊销记录和交换记录 | 吊销记录和交换记录 | 整个会话 |
| 无法写入的登出 | 返回 `503`，Cookie 被清除；被复制的 Cookie 在超时之前仍然有效，除非使用副本再次登出 | 返回 `503`，Cookie 被清除；被复制的 Cookie 在超时之前仍然有效，除非使用副本再次登出 | Redis 不可用：重定向到身份提供方，但保留 Cookie 和会话，会话仍然有效。Redis 仅拒绝写入：删除会话并登出 |
| Redis 丢失数据 | 已吊销的 Cookie 会再次被接受 | 已吊销的 Cookie 会再次被接受 | 所有用户被登出 |
| Redis 查询 | 每个请求一次，worker 缓存可减少查询 | 每个请求一次，worker 缓存可减少查询 | 每个请求至少一次 |
| Redis 内存 | 每次登录几条很小的记录 | 每次登录几条很小的记录 | 会话在其生命周期内占用 |

**安全**

| | 无状态，`open` | 无状态，`closed` | 有状态（`session.storage: redis`） |
|---|---|---|---|
| 令牌的位置 | 在浏览器中，位于 AES-256-GCM 加密的 Cookie 内，密钥由 `session.secret` 派生；较大的令牌会使 Cookie 被拆分成多个分块 | 在浏览器中，位于 AES-256-GCM 加密的 Cookie 内，密钥由 `session.secret` 派生；较大的令牌会使 Cookie 被拆分成多个分块 | 在服务器上；Cookie 只保存 ID |
| 会话有效期间被复制或窃取的 Cookie | 在会话结束前有效；启用 `session.revoke_reuse` 后，在 `stale_ttl` 之后使用的副本会被检测到，并吊销由它保存出的所有 Cookie | 在会话结束前有效；启用 `session.revoke_reuse` 后，在 `stale_ttl` 之后使用的副本会被检测到，并吊销由它保存出的所有 Cookie | 在会话结束前有效；没有重用检测 |
| Redis 不可用时已吊销的 Cookie | 在 Redis 恢复之前会被接受，除非 worker 仍缓存着该吊销记录 | 被拒绝 | 被拒绝 |
| 能读取 Redis 的人看到的内容 | 吊销记录和交换记录，默认使用会话 ID 的哈希；没有令牌 | 吊销记录和交换记录，默认使用会话 ID 的哈希；没有令牌 | 加密的会话数据 |

`open` 优先保证可用性：请求无需 Redis 即可通过。`closed` 拒绝无法检查的会话，因此与有状态会话一样每个请求都需要 Redis，但会话数据仍在 Cookie 中，Redis 故障不会丢失任何数据。如果令牌不应到达浏览器，或登出必须在服务器上删除会话，请使用有状态会话。只要登出无法吊销某个 Cookie，它的副本在超时之前就一直有效，因此请将 `session.absolute_timeout` 和 `session.rolling_timeout` 设置得较短，并妥善保管 `session.secret`：更改它会使所有用户登出。失败登出的细节请参见[登出行为与限制](#登出行为与限制)。

#### 并发刷新

同一会话的多个请求可能同时刷新已过期的访问令牌。启用刷新令牌轮换和重用检测时，身份提供商会拒绝刷新令牌的第二次使用，或吊销整个令牌族。`refresh` 共享字典会让这些请求等待第一次刷新完成，并使用其得到的令牌。启用 `revoke_tokens_on_logout` 的登出，还会吊销其他请求从所提交 Cookie 刷新出的令牌。

如果请求无法等待第一次刷新完成，或发现该刷新失败、未完成或结果未知，则会被重定向到身份提供商重新登录，而不会使用可能已被消耗的刷新令牌。

该字典会将刷新得到的令牌保存 `session.stale_ttl` 秒。其大小由 `config.yaml` 中的 `nginx_config.http.lua_shared_dict.refresh` 设置，默认为 `1m`。

**多实例的限制。** 该字典仅在单个 APISIX 实例内有效，因此共享同一会话 Cookie 的多个实例不会协调各自的刷新。如果同一会话的两个请求同时到达不同实例，两者会使用同一个刷新令牌。对于启用刷新令牌轮换和重用检测的身份提供商，第二次使用会被拒绝，或整个令牌族被吊销，用户需要重新登录。

要减轻这一问题，请在身份提供商上为刷新令牌配置较短的重用（宽限）时间，几秒即可覆盖同时到达的请求。例如，Keycloak 在启用 `Revoke Refresh Token` 后，领域令牌设置中有 `Refresh Token Max Reuse`（允许重用的次数，而非时间），Okta、Auth0 和 Amazon Cognito 则为刷新令牌轮换提供宽限时间或容差。很久之后才使用过期 Cookie 的请求不在此范围内。如果身份提供商没有此类设置，另一种做法是关闭刷新令牌轮换。

#### 会话复用

如果有人复制了会话 Cookie，并在用户下一次请求之前使用它，会话会以新的 ID 保存，用户的 Cookie 随之变成旧 Cookie。在 `stale_ttl` 之后提交的旧 Cookie 始终会被拒绝，插件会以 `warn` 级别记录 `an exchanged session was used again`，请对其进行监控。默认情况下不会有其他动作：使用用户的 Cookie 登出只能在副本保存后的 `stale_ttl` 秒内影响到副本，之后副本在超时之前一直有效。

将 `session.revoke_reuse` 设置为 `true` 后，被拒绝的旧 Cookie 会被视为副本：由它保存出的所有 Cookie 都会被吊销，因此副本在用户下一次请求时就会失效。用户会被登出并需要重新登录，这与会话过期无异。如果旧 Cookie 因无害的原因（例如响应未能到达浏览器）而迟到，也会出现同样的结果；对于会同时发送大量请求的应用，请调大 `session.stale_ttl`。

#### 登出行为与限制

- **登出会吊销当前提交的 Cookie，以及由它保存出的 Cookie。** 在它之前由其他人保存的 Cookie（例如最先被使用的副本），只有启用 `revoke_reuse`，或登出发生在该次保存后的 `stale_ttl` 秒内时才会被吊销。
- **启用吊销不会使现有会话失效。** 在未启用吊销时保存的 Cookie 仍然有效，登出时会像其他 Cookie 一样被吊销。
- **无法写入 Redis 的登出，在两种失败模式下都会返回 `503` 并清除 Cookie。** 登出不会继续到身份提供方。被复制的 Cookie 在超时之前仍然有效，除非使用仍然持有的 Cookie 再次登出；再次登出会完成上一次失败尝试遗留的吊销。
- **吊销标记只保存在 Redis 中。** 如果 Redis 丢失数据，已吊销的 Cookie 在过期之前会再次被接受。如果登出必须在重启后仍然有效，请启用持久化。

### 使用 PAR 和 DPoP 的授权码流程

如需使用 Pushed Authorization Requests (PAR)，请将 `par.enabled` 设置为 `true`。如果未配置 `par.endpoint`，插件将使用 well-known 发现文档中的 PAR 端点。

如需使用 DPoP 绑定的访问令牌，请将 `dpop.enabled` 设置为 `true`，并配置 DPoP 签名密钥材料。`dpop.public_jwk` 应只包含公钥 JWK 字段。

以下示例配置了使用 PAR、DPoP、PKCE 和 `private_key_jwt` 客户端认证的授权码流程：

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

### PKCE (Proof Key for Code Exchange)

PKCE 在 [RFC 7636](https://datatracker.ietf.org/doc/html/rfc7636) 中定义。PKCE 通过添加代码挑战和验证器来增强授权码流程，防止授权码截取攻击。

下图展示了实现带 PKCE 的授权码流程时不同实体之间的交互：

![带 PKCE 的授权码流程图](https://static.api7.ai/uploads/2026/04/21/LzQthDM5_2-pkce-flow.webp)

要使用 PKCE，在插件配置中将 `use_pkce` 设置为 `true`。同时确保已配置 IdP 客户端以使用 PKCE。

详见[实现授权码授权](../tutorials/keycloak-oidc.md#实现-authorization-code-grant)，获取使用 `openid-connect` 插件与 Keycloak 集成并使用带 PKCE 的授权码流程的示例。

### 客户端凭证流程

客户端凭证流程在 [RFC 6749 第 4.4 节](https://datatracker.ietf.org/doc/html/rfc6749#section-4.4)中定义。它涉及客户端使用自身凭证请求访问令牌以访问受保护资源，通常用于机器间认证，不代表特定用户。

下图展示了实现客户端凭证流程时不同实体之间的交互：

![客户端凭证流程图](https://static.api7.ai/uploads/2026/04/21/HvD0Qe34_3-client-credential-flow.webp)

详见[实现客户端凭证授权](../tutorials/keycloak-oidc.md#实现-client-credential-grant)，获取使用 `openid-connect` 插件与 Keycloak 集成并使用客户端凭证流程的示例。

### 内省流程

内省流程在 [RFC 7662](https://datatracker.ietf.org/doc/html/rfc7662) 中定义。它涉及通过查询授权服务器的内省端点来验证访问令牌的有效性和详细信息。

在此流程中，当客户端向资源服务器提供访问令牌时，资源服务器向授权服务器的内省端点发送请求，如果令牌有效，端点将返回令牌详细信息，包括令牌过期时间、关联范围以及令牌所属的用户或客户端等信息。

下图展示了实现带令牌内省的授权码流程时不同实体之间的交互：

![带内省的客户端凭证流程图](https://static.api7.ai/uploads/2026/04/21/LWQa6pFl_4-introspection-flow.webp)

详见[实现客户端凭证授权](../tutorials/keycloak-oidc.md#实现-client-credential-grant)，获取使用 `openid-connect` 插件与 Keycloak 集成并使用带令牌内省的客户端凭证流程的示例。

### 密码流程

密码流程在 [RFC 6749 第 4.3 节](https://datatracker.ietf.org/doc/html/rfc6749#section-4.3)中定义。它专为受信任的应用程序设计，允许它们直接使用用户的用户名和密码获取访问令牌。在此授权类型中，客户端应用程序将用户凭证连同其自身的客户端 ID 和密钥一起发送到授权服务器，授权服务器对用户进行身份验证，如果有效则颁发访问令牌。

尽管效率较高，但此流程仅适用于高度受信任的第一方应用程序，因为它要求应用程序直接处理敏感的用户凭证，如果在第三方场景中使用会带来重大安全风险。

下图展示了实现密码流程时不同实体之间的交互：

![密码流程图](https://static.api7.ai/uploads/2026/04/21/upuEwfeB_5-password-flow.webp)

详见[实现密码授权](../tutorials/keycloak-oidc.md#实施-password-grant)，获取使用 `openid-connect` 插件与 Keycloak 集成并使用密码流程的示例。

### 刷新令牌授权

刷新令牌授权在 [RFC 6749 第 6 节](https://datatracker.ietf.org/doc/html/rfc6749#section-6)中定义。它使客户端无需用户重新认证，即可使用之前颁发的刷新令牌请求新的访问令牌。此流程通常在访问令牌过期时使用，允许客户端在无需用户干预的情况下保持对资源的持续访问。刷新令牌与访问令牌一起在某些 OAuth 流程中颁发，其生命周期和安全要求取决于授权服务器的配置。

下图展示了实现带刷新令牌的密码流程时不同实体之间的交互：

![带刷新令牌的密码授权流程图](https://static.api7.ai/uploads/2026/04/21/Te2eJDus_6-refresh-token-grant-flow.webp)

详见[刷新令牌](../tutorials/keycloak-oidc.md#refresh-token)，获取使用 `openid-connect` 插件与 Keycloak 集成并使用带令牌刷新的密码流程的示例。

### 用户信息

OpenID Connect (OIDC) 中的 UserInfo 端点在 [OpenID Connect Core 1.0 第 5.3 节](https://openid.net/specs/openid-connect-core-1_0.html#UserInfo)中定义。它使客户端能够通过提供有效的访问令牌来检索已认证用户的额外 claim。此端点对于获取用户个人资料信息（如姓名、电子邮件和其他属性）特别有用，这些信息在用户认证后可通过该端点获取。UserInfo 端点返回的数据取决于访问令牌的范围以及授权服务器配置的 claim。

下图展示了在 APISIX 验证用户信息时，不同实体之间的交互过程。

![用户信息流程图](https://static.api7.ai/uploads/2026/04/21/WU7wdpMu_7-user-info-flow.webp)

当 `set_userinfo_header` 为 `true`（默认值）时，插件在 `X-Userinfo` 请求头中设置用户信息数据，上游服务可使用该数据进行进一步处理。

### 将 claim 转发给上游

以下示例将已校验 bearer 令牌中的部分 claim 以请求头形式转发给上游，上游无需解析令牌。

在插件中配置 `upstream_headers`，每一项指定请求头名称和定位 claim 的键路径 `path`：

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

对于负载为 `{"https://example.com/claims/profile/id": "profile-1", "org": {"id": 42}, "scope": ["read", "write"]}` 的令牌，上游收到以下请求头：

```text
X-Profile-Id: profile-1
X-Org-Id: 42
X-Client-Scopes: WyJyZWFkIiwid3JpdGUiXQ==
```

数组 `scope` 以 base64 编码的 JSON 转发，解码后为 `["read","write"]`。

令牌中不存在的 claim 不会产生对应请求头，即使客户端自带该请求头。

## 故障排除

本节涵盖使用此插件时常见的一些问题，以帮助你进行故障排查。

### APISIX 无法连接到 OpenID 提供商

如果 APISIX 无法解析或连接到 OpenID 提供商，请检查配置文件 `config.yaml` 中的 DNS 设置并根据需要进行修改。

### 授权回调中的 state 不匹配

会话中只保存一次登录流程的 state。如果同一浏览器在前一次流程完成之前又发起了新的流程（例如在另一个标签页中打开受保护页面），新流程会覆盖 state，此时第一个标签页的回调携带的 state 已不再匹配：

```text
state from argument does not match state restored from session
```

对于 `GET` 回调，插件会返回 `302` 重定向回用户最初访问的地址，从那里重新发起一次认证流程。当身份提供商仍保有 SSO 会话时，整个过程对用户无感。使用其他请求方法的回调，以及完全不携带会话的回调，仍然返回 `500`。

### 未找到会话状态

如果在使用[授权码流程](#授权码流程)时，日志中出现 `500 internal server error` 和以下消息，可能有多种原因。

```text
the error request to the redirect_uri path, but there's no session state found
```

#### 1. 重定向 URI 配置错误

一个常见的配置错误是将 `redirect_uri` 配置为与路由 URI 相同。当用户发起访问受保护资源的请求时，请求直接到达重定向 URI，但请求中没有会话 Cookie，导致未找到会话状态的错误。

要正确配置重定向 URI，确保 `redirect_uri` 与配置了插件的路由匹配，但不完全相同。例如，正确的配置是将路由的 `uri` 配置为 `/api/v1/*`，将 `redirect_uri` 的路径部分配置为 `/api/v1/redirect`。

同时确保 `redirect_uri` 包含协议，例如 `http` 或 `https`。

#### 2. 缺少会话密钥

如果你以[独立模式](../../../en/latest/deployment-modes.md#standalone-mode)部署 APISIX，请确保配置了 `session.secret`。

用户会话以 Cookie 形式存储在浏览器中，并使用会话密钥加密。如果未通过 `session.secret` 属性配置密钥，则会自动生成密钥并保存到 etcd。但在独立模式下，etcd 不再是配置中心。因此，你应在 YAML 配置中心 `apisix.yaml` 中为此插件显式配置 `session.secret`。

#### 3. Cookie 未发送或缺失

检查 [`SameSite`](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Set-Cookie#samesitesamesite-value) Cookie 属性是否正确设置（即你的应用程序是否需要跨站发送 Cookie），以判断这是否是阻止 Cookie 保存到浏览器 Cookie 存储或从浏览器发送的因素。

#### 4. 上游发送的头太大

如果你在 APISIX 前面使用 NGINX 代理客户端流量，请检查 NGINX 的 `error.log` 中是否出现以下错误：

```text
upstream sent too big header while reading response header from upstream
```

如果是，请尝试将 `proxy_buffers`、`proxy_buffer_size` 和 `proxy_busy_buffers_size` 调整为更大的值。

另一个选项是配置 `session_contents` 属性来调整存储在会话中的数据。例如，可以将 `session_contents.access_token` 设置为 `true`。

#### 5. 客户端密钥无效

验证 `client_secret` 是否有效且正确。无效的 `client_secret` 会导致认证失败，且不会返回令牌并存储在会话中。

#### 6. PKCE IdP 配置

如果你在授权码流程中启用了 PKCE，请确保你已配置 IdP 客户端以使用 PKCE。例如，在 Keycloak 中，你应在客户端的高级设置中配置 PKCE 挑战方法：

![PKCE IdP 配置](https://static.api7.ai/uploads/2026/04/21/YhDIbbBO_8-pkce-idp-configuration.webp)
