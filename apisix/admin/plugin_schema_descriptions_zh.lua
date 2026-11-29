--
-- Licensed to the Apache Software Foundation (ASF) under one or more
-- contributor license agreements.  See the NOTICE file distributed with
-- this work for additional information regarding copyright ownership.
-- The ASF licenses this file to You under the Apache License, Version 2.0
-- (the "License"); you may not use this file except in compliance with
-- the License.  You may obtain a copy of the License at
--
--     http://www.apache.org/licenses/LICENSE-2.0
--
-- Unless required by applicable law or agreed to in writing, software
-- distributed under the License is distributed on an "AS IS" BASIS,
-- WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
-- See the License for the specific language governing permissions and
-- limitations under the License.
--

-- Chinese annotations keyed by the original schema description.
return {
    ["            realtime: batched checks during streaming | final_packet: append "
        .. "risk_level at end\n            "] =
        "realtime 在流式传输期间分批审核。final_packet 在末尾追加 risk_level。",
    ["            which message roles to moderate on the request side. user/tool follow"
        .. "\n            request_check_mode; system is checked on every request because it can"
        .. "\n            be poisoned by malicious ToolCall arguments. Note: tool-result"
        .. "\n            moderation applies to OpenAI-compatible formats where the tool output"
        .. "\n            is a distinct \"tool\" role/item; for Anthropic/Bedrock (tool results"
        .. "\n            are nested blocks inside user messages) tool content is not "
        .. "extracted.\n            "] =
        "指定要审核的请求消息角色。user/tool 按 request_check_mode 审核。由于 system 消息可能受到恶意 ToolCall "
        .. "参数的污染，每次请求都会审核该角色。工具结果审核适用于与 OpenAI 兼容的格式，其中工具输出以独立的 \"tool\" "
        .. "角色或条目表示。Anthropic/Bedrock 的工具结果以内容块嵌套在 user 消息中，插件不会提取其中的工具内容。",
    ["            which user/tool messages to moderate: last (only the latest "
        .. "consecutive\n            block of selected-role messages) | all (every "
        .. "selected-role message).\n            Does not apply to the system role, which is "
        .. "always checked.\n            "] =
        "指定要审核哪些 user/tool 消息。last 仅审核所选角色最近的一段连续消息，all 审核所选角色的所有消息。system 角色始终接受审核。",
    ["A background thread flushes the output buffer every N milliseconds (async flush). "
        .. "Useful when the upstream bursts multiple tokens at once and you need to bound "
        .. "client latency. Set to 0 to disable the background thread and flush each chunk "
        .. "synchronously inline."] =
        "后台线程每隔 N 毫秒异步刷新一次输出缓冲区。适用于上游一次性发送多个 token 且需要限制客户端等待时间的场景。设为 0 "
        .. "时禁用后台线程，在处理每个数据块时立即同步刷新。",
    ["A boolean value telling the plugin to enable body validation"] =
        "是否启用请求体校验（布尔值）。",
    ["a group of filters that modify response bodyby replacing one specified string by "
        .. "another"] =
        "一组用于修改响应体的过滤器，将指定字符串替换为其他字符串。",
    ["a key for caching"] =
        "用于缓存的键",
    ["Absolute external ACS URL, unset derives it from the request"] =
        "外部可访问的绝对 ACS URL。未设置时根据请求推导。",
    ["absolute session lifetime in seconds"] =
        "会话的绝对有效期，单位为秒。",
    ["Accepted assertion audiences, unset means sp_issuer"] =
        "接受的断言受众。未设置时使用 sp_issuer。",
    ["Accepted IdP issuers, unset accepts any, empty accepts none"] =
        "接受的 IdP 签发者。未设置时接受任意签发者，列表为空时拒绝所有签发者。",
    ["access key id from from aws iam console"] =
        "从 AWS IAM 控制台获取的访问密钥 ID。",
    ["Additional upstream HTTP status codes that make the request fall back to another "
        .. "instance, on top of the http_429 / http_5xx entries of fallback_strategy. Use it "
        .. "for statuses that mean the instance's credential is unusable rather than the "
        .. "request being wrong, e.g. [401, 402] when an API key is expired or out of quota. "
        .. "It is opt-in per status because most 4xx responses are caused by the request "
        .. "itself and retrying them on another instance would only burn quota. max_retries "
        .. "and retry_on_failure_within_ms bound these retries the same way they bound the "
        .. "fallback_strategy ones."] =
        "在 fallback_strategy 的 http_429 和 http_5xx 之外，额外指定可触发请求回退到其他实例的上游 HTTP "
        .. "状态码。适用于表示实例凭证不可用的状态码，例如 API 密钥已过期或配额耗尽时的 [401, 402]。需逐个启用状态码，因为大多数 4xx "
        .. "响应源于请求本身，换用其他实例重试只会消耗配额。max_retries 和 retry_on_failure_within_ms 对此类重试的限制与对 "
        .. "fallback_strategy 所触发重试的限制相同。",
    ["algorithms of load balancing"] =
        "负载均衡算法",
    ["allow client append credential. according to CORS specification,if you set this "
        .. "option to 'true', you can not use '*' for other options."] =
        "允许客户端携带凭据。根据 CORS 规范，此选项设为 'true' 时，其他选项不能使用 '*'。",
    ["audience claim is required"] =
        "必须提供 audience 声明。",
    ["audience claim value to validate"] =
        "待校验的 audience 声明值。",
    ["Audience for the client assertion JWT."] =
        "客户端断言 JWT 的受众。",
    ["audience must euqal to or includes client_id"] =
        "audience 必须等于或包含 client_id。",
    ["Authentication method for the PAR endpoint."] =
        "PAR 端点的身份验证方式。",
    ["authorization response header that will be sent to the upstream"] =
        "转发给上游的授权响应头。",
    ["authorization response header that will be sent tothe client when authorizing "
        .. "failed"] =
        "授权失败时返回给客户端的授权响应头。",
    ["auto append '.apisix/redirect' to ngx.var.uri if not configured"] =
        "未配置时，自动在 ngx.var.uri 末尾追加 '.apisix/redirect'。",
    ["AWS IAM credentials for SigV4 signing."] =
        "用于 SigV4 签名的 AWS IAM 凭证。",
    ["base severity log level"] =
        "基础日志严重级别。",
    ["Base URL of the external service"] =
        "外部服务的基础 URL。",
    ["Basic [base64 username:password]."] =
        "格式为 Basic [base64 username:password]。",
    ["Behavior when the request protocol/format is not supported by this AI plugin (e.g."
        .. " non-AI HTTP traffic on a Consumer-bound plugin, or a request that did not pass "
        .. "through ai-proxy). skip: pass the request through unchecked; warn: pass through "
        .. "and log a warning; error: reject the request."] =
        "此 AI 插件不支持请求的协议或格式时的处理方式（例如，绑定到 Consumer 的插件收到非 AI 的 HTTP 流量，或收到未经过 ai-proxy "
        .. "的请求）。skip 直接放行，warn 放行并记录警告，error 拒绝请求。",
    ["Binding method for authentication protocol, setting to HTTP-POST will set cookie "
        .. "samesite to None and cookie secure to true"] =
        "认证协议的绑定方式。设为 HTTP-POST 时，Cookie 的 samesite 设为 None，secure 设为 true。",
    ["body after the modification of filter phase."] =
        "过滤阶段修改后的响应体内容。",
    ["body before the filter phase."] =
        "过滤阶段之前的响应体内容。",
    ["body to replace upstream response."] =
        "用于替换上游响应的响应体。",
    ["CA certificates used to verify the upstream certificate"] =
        "用于验证上游证书的 CA 证书",
    ["CAS callback location. Either a relative path (the CAS service URL is then built "
        .. "from the request scheme/host/port) or an absolute URL (e.g. "
        .. "https://app.example.com/cas_callback), which is used verbatim as the CAS service "
        .. "URL."] =
        "CAS 回调地址。使用相对路径时，根据请求的协议、主机和端口构建 CAS 服务 URL。使用绝对 URL（例如 "
        .. "https://app.example.com/cas_callback）时，直接将其作为 CAS 服务 URL。",
    ["client request header that will be sent to the authorization service"] =
        "转发给授权服务的客户端请求头。",
    ["Client RSA private key ID used to compute a signed JWT."] =
        "签署 JWT 时所用的客户端 RSA 私钥 ID。",
    ["Client RSA private key used to sign JWT."] =
        "用于签署 JWT 的客户端 RSA 私钥。",
    ["Comma separated list of hosts that should not be proxied."] =
        "以逗号分隔的主机列表，访问这些主机时绕过代理。",
    ["Comprehend request timeout in milliseconds"] =
        "Comprehend 请求的超时时间，单位为毫秒。",
    ["connect timeout in milliseconds"] =
        "连接超时时间，单位为毫秒。",
    ["cookie domain scope"] =
        "Cookie 的域名作用范围。",
    ["cookie path scope"] =
        "Cookie 的路径作用范围。",
    ["custom claim name"] =
        "自定义声明名称。",
    ["custom HTTP headers to include when fetching spec_url"] =
        "从 spec_url 获取规范时携带的自定义 HTTP 请求头。",
    ["deadline for grpc, millisecond"] =
        "gRPC 调用时限（毫秒）。",
    ["Deep-merged into the outgoing request body when the target protocol is "
        .. "'anthropic-messages'."] =
        "目标协议为 'anthropic-messages' 时，将此配置深度合并到发往上游的请求体中。",
    ["Deep-merged into the outgoing request body when the target protocol is "
        .. "'bedrock-converse'."] =
        "目标协议为 'bedrock-converse' 时，将此配置深度合并到发往上游的请求体中。",
    ["Deep-merged into the outgoing request body when the target protocol is "
        .. "'openai-chat'."] =
        "目标协议为 'openai-chat' 时，将此配置深度合并到发往上游的请求体中。",
    ["Deep-merged into the outgoing request body when the target protocol is "
        .. "'openai-embeddings'."] =
        "目标协议为 'openai-embeddings' 时，将此配置深度合并到发往上游的请求体中。",
    ["Deep-merged into the outgoing request body when the target protocol is "
        .. "'openai-responses'."] =
        "目标协议为 'openai-responses' 时，将此配置深度合并到发往上游的请求体中。",
    ["Deep-merged into the outgoing request body when the target protocol is "
        .. "'passthrough'."] =
        "目标协议为 'passthrough' 时，将此配置深度合并到发往上游的请求体中。",
    ["default is $server_addr, you can specify your external ip address"] =
        "默认为 $server_addr，可指定外部 IP 地址。",
    ["default values option"] =
        "默认值选项。",
    ["Demonstrating Proof-of-Possession (DPoP) configuration."] =
        "持有证明（DPoP）配置。",
    ["Deprecated. Kept for backward compatibility with the lua-resty-session 3.x schema."
        .. " Use the flat session.* options (cookie_name, absolute_timeout, etc.) instead."] =
        "已弃用。保留此项以向后兼容 lua-resty-session 3.x 的配置结构。请改用扁平的 session.* 选项（如 "
        .. "cookie_name、absolute_timeout）。",
    ["Deprecated. Mapped to absolute_timeout at runtime when absolute_timeout is not "
        .. "set."] =
        "已弃用。若未设置 absolute_timeout，运行时会将此值映射到 absolute_timeout。",
    ["discovery type"] =
        "服务发现类型",
    ["DPoP proof JWT signing algorithm."] =
        "DPoP 证明 JWT 的签名算法。",
    ["Embedding API endpoint. Optional for openai (defaults to the public API). Required"
        .. " for azure-openai, where it must be the full URL, e.g. https://{resource}.openai.a"
        .. "zure.com/openai/deployments/{deployment}/embeddings?api-version=..."] =
        "嵌入 API 端点。openai 可选，默认使用公共 API。azure-openai 必填，且必须提供完整 URL，例如 https://{resource}.o"
        .. "penai.azure.com/openai/deployments/{deployment}/embeddings?api-version=...",
    ["Embedding model name, e.g. text-embedding-3-small."] =
        "嵌入模型名称，例如 text-embedding-3-small。",
    ["Embedding provider used by the semantic algorithm."] =
        "语义路由算法使用的嵌入服务提供商。",
    ["Embedding request timeout in milliseconds. The query prompt is embedded "
        .. "synchronously on every request, so this bounds the latency added to each request "
        .. "when the embedding endpoint is slow or down (the request then fails open to the "
        .. "fallback)."] =
        "嵌入请求超时时间，单位为毫秒。每次请求都会同步生成查询提示词的嵌入向量。此值限制嵌入端点响应缓慢或不可用时给每次请求增加的延迟。嵌入请求失败时，原请求仍会通过回退路"
        .. "由继续处理。",
    ["enable or disable upstream certificate verification, fall back to the nginx "
        .. "configuration when not set"] =
        "是否验证上游证书。未设置时沿用 NGINX 配置。",
    ["enable ssl"] =
        "启用 SSL。",
    ["enum as result"] =
        "枚举（enum）结果的表示方式。",
    ["Event's properties, used to attach information to an event, this allows you to "
        .. "send certain information on a event to Lago, such as sending HTTP status to take a"
        .. " failed request off the bill, or sending the AI token consumption in the response "
        .. "body for accurate billing, its keys are fixed strings and its values can be string"
        .. " templates containing APISIX and NGINX variables, like \"${status}\""] =
        "事件属性，用于向 Lago 发送与事件相关的信息。例如，可发送 HTTP 状态码以将失败的请求排除在计费之外，或发送响应体中的 AI token "
        .. "用量以准确计费。键为固定字符串，值可使用包含 APISIX 和 NGINX 变量的字符串模板，例如 \"${status}\"。",
    ["Event's subscription ID, which is automatically generated or specified by you when"
        .. " you assign the plan to the customer on Lago, used to associate API consumption to"
        .. " a customer subscription, it supports string templates containing APISIX and NGINX"
        .. " variables, like \"cus_${consumer_name}\", which allows you to use values returned "
        .. "by upstream services or APISIX consumer"] =
        "事件的订阅 ID，用于将 API 用量关联到客户订阅。在 Lago 中为客户分配计费方案时，该 ID 可自动生成或手动指定。支持包含 APISIX 和 NGINX "
        .. "变量的字符串模板，例如 \"cus_${consumer_name}\"，以便使用上游服务返回的值或 APISIX 消费者信息。",
    ["Event's transaction ID, it is used to identify and de-duplicate the event, it "
        .. "supports string templates containing APISIX and NGINX variables, like "
        .. "\"req_${request_id}\", which allows you to use values returned by upstream services "
        .. "or request-id plugin integration"] =
        "事件的事务 ID，用于识别事件并去重。支持包含 APISIX 和 NGINX 变量的字符串模板，例如 "
        .. "\"req_${request_id}\"，以便使用上游服务返回的值或与 request-id 插件集成。",
    ["Example utterances representing this instance's intent; each is embedded into its "
        .. "own reference vector for the semantic algorithm. Required for every instance when "
        .. "the balancer algorithm is semantic, including the one named by "
        .. "semantic_opts.fallback."] =
        "表达此实例所处理意图的示例语句。每条语句都会单独转换为参考向量，供 semantic 算法使用。负载均衡算法为 semantic 时，每个实例都必须提供示例，包括 "
        .. "semantic_opts.fallback 指定的实例。",
    ["Expiration leeway in seconds for access token renewal."] =
        "访问令牌续期时使用的到期时间容差（秒）。",
    ["Expiration time for JWK cache in seconds."] =
        "JWK 缓存的有效期，单位为秒。",
    ["Expire the access token early by specified seconds to avoid edge cases"] =
        "让访问令牌提前指定秒数失效，以避免临界情况。",
    ["expires time(s) for csrf token"] =
        "CSRF 令牌的有效期，单位为秒。",
    ["explicit schema introspection endpoint, derived from the upstream when unset"] =
        "显式指定的模式内省端点。未设置时根据上游配置推导。",
    ["Extra authorization params to the authorize endpoint"] =
        "发送给授权端点的额外授权参数。",
    ["extra headers sent to the authorization service; values must be strings and can "
        .. "include variableslike $remote_addr, $request_uri."] =
        "发送给授权服务的额外请求头。值必须为字符串，可包含 $remote_addr、$request_uri 等变量。",
    ["Extra http headers in introspection"] =
        "令牌内省请求附加的 HTTP 请求头。",
    ["filter determines whether the plugin needs to be executed at runtime"] =
        "设置插件的执行条件。请求满足条件时才执行此插件。",
    ["filter that modifies response body"] =
        "用于修改响应体的过滤器",
    ["forward a compressed body upstream instead of the decompressed one; the plugins on"
        .. " the route still read the decompressed body"] =
        "向上游转发压缩后的请求体，路由上的插件仍读取解压后的请求体。",
    ["function to be executed in each phase before execution of plugins. The "
        .. "pre_function will have access to two arguments: `conf` and `ctx`."] =
        "在插件的每个执行阶段之前调用的函数，接收 `conf` 和 `ctx` 两个参数。",
    ["GCP project ID (vertex-ai)"] =
        "GCP 项目 ID（vertex-ai）。",
    ["GCP service account JSON content for authentication"] =
        "用于身份验证的 GCP 服务账号 JSON 内容。",
    ["Global minimum cosine similarity for the semantic algorithm. When no instance "
        .. "clears its threshold the request falls back to the `fallback` instance, or the "
        .. "first instance if none is named. The default of 0 admits essentially any prompt, "
        .. "so the fallback only ever runs if a threshold above 0 is set."] =
        "语义路由算法的全局最低余弦相似度。若所有实例均未达到各自阈值，请求将回退到 `fallback` 指定的实例。未指定时使用第一个实例。默认值 0 "
        .. "基本上允许任意提示词通过，因此只有将阈值设为大于 0 的值才会触发回退。",
    ["Google OAuth2 Authorization Scopes"] =
        "Google OAuth2 授权范围。",
    ["group name"] =
        "组名",
    ["Header name to extract authorization code from."] =
        "用于提取授权码的请求头名称。",
    ["header value as a string; may contain variableslike $remote_addr, $request_uri"] =
        "请求头的值为字符串，可包含 $remote_addr、$request_uri 等变量。",
    ["headers sent on the schema introspection request, for an upstream whose "
        .. "introspection needs credentials"] =
        "模式内省请求携带的请求头，适用于上游要求提供凭据的情况。",
    ["Headers to include in requests to the external service"] =
        "向外部服务发送请求时携带的请求头。",
    ["hooks option"] =
        "钩子选项。",
    ["Hosts an http(s) $ref inside the OpenAPI document may point at, besides the origin"
        .. " of openapi_url itself. Each entry is a hostname or a `*.example.com` wildcard, "
        .. "optionally followed by `:port`; without a port it matches any port."] =
        "除 openapi_url 自身的来源外，OpenAPI 文档中的 http(s) $ref 可指向的主机。每项可填写主机名或 `*.example.com` "
        .. "形式的通配符，并可附加 `:port`。省略端口时匹配任意端口。",
    ["How a flagged verdict is handled: block = deny the request; alert = log-only "
        .. "shadow mode that passes the request through. Affects flagged verdicts only; Lakera"
        .. " API errors/timeouts stay governed by fail_open even in alert mode."] =
        "指定检测命中时的处理方式。block 拒绝请求，alert 以影子模式放行请求并仅记录日志。此设置仅适用于检测命中。即使在 alert 模式下，Lakera API"
        .. " 报错或超时也仍由 fail_open 决定如何处理。",
    ["HTTP header name to extract dingtalk authorization code from."] =
        "用于提取钉钉授权码的 HTTP 请求头名称。",
    ["HTTP method"] =
        "HTTP 方法。",
    ["HTTP proxy like: http://proxy-server:80."] =
        "HTTP 代理地址，例如 http://proxy-server:80。",
    ["HTTP proxy server be used to access identity server."] =
        "用于访问身份服务器的 HTTP 代理服务器。",
    ["HTTP request timeout in milliseconds for fetching spec_url"] =
        "从 spec_url 获取规范时的 HTTP 请求超时时间（毫秒）。",
    ["http response status"] =
        "HTTP 响应状态码",
    ["HTTP status code to return when request validation fails"] =
        "请求校验失败时返回的 HTTP 状态码。",
    ["HTTP status returned on a block. Defaults to 200 so the provider-compatible "
        .. "refusal parses as a normal completion in client SDKs; set a 4xx to surface blocks "
        .. "as HTTP errors instead."] =
        "拦截时返回的 HTTP 状态码。默认值为 200，以便客户端 SDK 将符合提供方格式的拒绝响应解析为正常的补全响应。设为 4xx 时，拦截将以 HTTP "
        .. "错误呈现。",
    ["HTTP status returned on a deny. Defaults to 200 so the provider-compatible refusal"
        .. " parses as a normal completion in client SDKs; set a 4xx to surface denies as HTTP"
        .. " errors instead."] =
        "拒绝时返回的 HTTP 状态码。默认值为 200，以便客户端 SDK 将符合提供方格式的拒绝响应解析为正常的补全响应。设为 4xx 时，拒绝将以 HTTP "
        .. "错误呈现。",
    ["HTTPS proxy like: http://proxy-server:80."] =
        "HTTPS 代理地址，例如 http://proxy-server:80。",
    ["idle time in milliseconds before a pooled Comprehend connection is closed"] =
        "连接池中的 Comprehend 连接在关闭前可空闲的时长，单位为毫秒。",
    ["idling timeout in seconds"] =
        "空闲超时时间，单位为秒。",
    ["ids of the kubernetes discovery clusters to get nodes from"] =
        "用于获取节点的 Kubernetes 服务发现集群 ID",
    ["If true and if `public_key` is not set, use the JWKS to verify JWT signature and "
        .. "skip token introspection in client credentials flow. The JWKS endpoint is parsed "
        .. "from the discovery document."] =
        "设为 true 且未设置 `public_key` 时，使用 JWKS 验证 JWT 签名，并在客户端凭据流程中跳过令牌自省。JWKS 端点从发现文档中解析。",
    ["if true, keep the Comprehend connection alive for reuse"] =
        "设为 true 时，保持 Comprehend 连接以供复用。",
    ["if true, set the HttpOnly cookie attribute"] =
        "设为 true 时，设置 Cookie 的 HttpOnly 属性。",
    ["if true, set the Secure cookie attribute"] =
        "设为 true 时，设置 Cookie 的 Secure 属性。",
    ["Ignore ID token signature to accept unsupported signature algorithm."] =
        "忽略 ID token 的签名，以接受不受支持的签名算法。",
    ["Include the raw Lakera detector_types in the deny response."] =
        "在拒绝响应中包含 Lakera 返回的原始 detector_types。",
    ["int64 as result"] =
        "int64 结果的表示方式。",
    ["JSON schema of OIDC response claim"] =
        "用于描述 OIDC 响应声明的 JSON Schema。",
    ["keepalive timeout in milliseconds"] =
        "长连接超时时间，单位为毫秒。",
    ["key/value pairs to specify attributes"] =
        "用于指定属性的键值对",
    ["Key/value settings for the model"] =
        "模型的键值配置。",
    ["keys are HTTP status code, values are severity"] =
        "键为 HTTP 状态码，值为日志严重级别。",
    ["Keys leading to the claim, one per nesting level."] =
        "访问目标声明所需的键，每个嵌套层级对应一个键。",
    ["Lago API address, like http://127.0.0.1:3000, it supports both self-hosted and "
        .. "cloud. If multiple endpoints are configured, the log will be pushed to a randomly "
        .. "determined endpoint from the list."] =
        "Lago API 地址，例如 http://127.0.0.1:3000，支持自托管和云端部署。配置多个端点时，会随机选择其中一个推送日志。",
    ["Lago API endpoint, it needs to be set to the batch send endpoint."] =
        "Lago API 端点，需设为批量发送端点。",
    ["Lago API key, create one for your organization on dashboard."] =
        "Lago API 密钥，可在控制台为你的组织创建。",
    ["Lago billable metric's code for associating an event to a specifiedbillable item"] =
        "Lago 计费指标的代码，用于将事件关联到指定计费项。",
    ["Lakera Guard API key, sent as 'Authorization: Bearer'."] =
        "Lakera Guard 的 API 密钥，以 'Authorization: Bearer' 形式发送。",
    ["Lakera Guard v2 endpoint."] =
        "Lakera Guard v2 端点。",
    ["Lakera project whose policy (detectors + thresholds) to apply."] =
        "要应用其策略（检测器和阈值）的 Lakera 项目。",
    ["Lakera request timeout in milliseconds."] =
        "Lakera 请求的超时时间，单位为毫秒。",
    ["Life duration of the signed JWT in seconds."] =
        "已签名 JWT 的有效期，单位为秒。",
    ["Lifetime of the access token in seconds if expires_in is not present."] =
        "缺少 expires_in 时，访问令牌的有效期（秒）。",
    ["list of headers to pass to upstream in request"] =
        "转发给上游的请求头列表。",
    ["List of scopes that are required to be granted to the access token"] =
        "访问令牌必须获授的权限范围列表。",
    ["List of secrets for alternative secrets used when doing key rotation"] =
        "密钥轮换时使用的备用机密值列表。",
    ["Load-balancing algorithm. Note: 'semantic' picks an instance by prompt similarity "
        .. "and does not participate in health checks or fallback_strategy / retry — an "
        .. "upstream failure on the chosen instance is returned to the client. It only falls "
        .. "back (to the semantic_opts.fallback, else the first instance) when no instance "
        .. "clears its threshold or embedding fails. Configure it under `semantic_opts`."] =
        "负载均衡算法。'semantic' 根据提示词相似度选择实例。该算法不参与健康检查，也不使用 fallback_strategy "
        .. "或重试机制，所选实例的上游错误会直接返回客户端。仅当没有实例达到各自的阈值，或生成嵌入向量失败时，才会回退到 semantic_opts.fallback "
        .. "指定的实例，未指定时使用第一个实例。在 `semantic_opts` 中配置该算法。",
    ["lowest effective weight, as a percentage of the original weight"] =
        "最低有效权重，以原始权重的百分比表示。",
    ["Lua arithmetic expression for dynamic token cost calculation. Variables are "
        .. "injected from the LLM API raw usage response fields. Missing variables default to "
        .. "0. Only valid when limit_strategy is 'expression'. Example: input_tokens + "
        .. "cache_creation_input_tokens + output_tokens"] =
        "用于动态计算 token 消耗量的 Lua 算术表达式。变量取自 LLM API 原始响应中的用量字段，缺失的变量按 0 处理。仅当 limit_strategy "
        .. "为 'expression' 时有效，例如 input_tokens + cache_creation_input_tokens + output_tokens。",
    ["lua_shared_dict name recording accepted assertions on this node"] =
        "用于记录本节点已接受断言的 lua_shared_dict 名称",
    ["match pattern on response body"] =
        "用于匹配响应体的模式",
    ["max bytes of request content per Comprehend text segment; longer content is split "
        .. "into several segments"] =
        "发送给 Comprehend 的每个文本分段所含请求内容的最大字节数。超出上限的内容会拆成多个分段。",
    ["max bytes of response content per Comprehend text segment; longer content is split"
        .. " into several segments"] =
        "发送给 Comprehend 的每个文本分段所含响应内容的最大字节数。超出上限的内容会拆成多个分段。",
    ["max characters per moderation batch in realtime mode"] =
        "realtime 模式下每批审核的最大字符数。",
    ["max number of requests allowed in the pipeline"] =
        "批次内允许的最大请求数。",
    ["max pipeline body size in bytes"] =
        "批量请求体大小上限，单位为字节。",
    ["max response body size in bytes for each pipeline request"] =
        "批次内单个请求的响应体大小上限，单位为字节。",
    ["max size, in bytes, of a single WebSocket message this route will accept from the "
        .. "downstream client"] =
        "此路由可从下游客户端接收的单条 WebSocket 消息大小上限，单位为字节。",
    ["max size, in bytes, of a single WebSocket message this route will accept from the "
        .. "upstream"] =
        "此路由可从上游接收的单条 WebSocket 消息大小上限，单位为字节。",
    ["max total response body size in bytes for a pipeline"] =
        "批次内所有响应体的总大小上限，单位为字节。",
    ["Maximum message body size in bytes. No restriction when set to 0."] =
        "消息体大小上限，单位为字节。设为 0 时不限制。",
    ["Maximum number of fallback retries after the initial request fails. Bounds how "
        .. "many additional instances a single request tries, so it does not exhaust every "
        .. "configured instance. Only takes effect together with fallback_strategy. Unset "
        .. "means no explicit cap (retry until an instance succeeds or all are tried)."] =
        "初次请求失败后允许的最大回退重试次数。此值限制单个请求可额外尝试的实例数，避免逐一尝试所有已配置的实例。仅与 fallback_strategy "
        .. "一起使用时生效。未设置时无明确上限，将重试至某个实例成功或所有实例均已尝试。",
    ["Maximum number of nodes one $ref expansion may produce in the tool input schemas. "
        .. "Past it every $ref still being expanded, and every one after it, degrades to a "
        .. "generic object."] =
        "在工具输入模式中，单次 $ref 展开可生成的节点数上限。超过上限后，仍在展开的 $ref 及后续所有 $ref 都会退化为通用对象。",
    ["Maximum number of output tokens. APISIX automatically maps this to the correct "
        .. "field name for the target provider (e.g. max_completion_tokens for OpenAI, "
        .. "max_output_tokens for Responses API). Always force-overwrites the client value."] =
        "最大输出 token 数。APISIX 会自动映射到目标提供方的对应字段，如 OpenAI 的 max_completion_tokens 和 Responses "
        .. "API 的 max_output_tokens。此设置始终覆盖客户端提供的值。",
    ["maximum number of seconds the results can be cached.-1 means no cached, the max "
        .. "value is depend on browser,more details plz check MDN. default: 5."] =
        "结果的最长缓存时间，单位为秒。-1 表示不缓存。上限取决于浏览器，详情见 MDN。默认值为 5。",
    ["maximum request body size in bytes buffered and forwarded to the authorization "
        .. "service when request_method is POST"] =
        "当 request_method 为 POST 时，缓存并转发给授权服务的请求体大小上限（字节）。",
    ["maximum request body size in bytes buffered into memory; larger request bodies are"
        .. " rejected"] =
        "可缓冲到内存中的请求体大小上限，单位为字节。超出上限的请求体会被拒绝。",
    ["maximum request body size in bytes the plugin reads into memory to validate the "
        .. "digest when validate_request_body is true; larger requests are rejected with 413. "
        .. "Prevents unbounded memory buffering of large bodies."] =
        "当 validate_request_body 为 true 时，插件为校验摘要而读入内存的请求体大小上限（字节）。超出上限的请求会收到 413 "
        .. "响应。此限制可避免缓存大型请求体时无限占用内存。",
    ["maximum request body size in bytes the plugin reads into memory; larger request "
        .. "bodies are rejected. Prevents unbounded memory buffering of large bodies."] =
        "插件读取到内存中的请求体大小上限，单位为字节。超出上限的请求体会被拒绝，以防缓冲大型请求体时无限占用内存。",
    ["maximum response body size in bytes buffered into memory by the memory cache "
        .. "strategy; larger responses are streamed through without being cached"] =
        "内存缓存策略可缓冲到内存中的响应体大小上限，单位为字节。超出上限的响应将以流式方式转发，且不予缓存。",
    ["maximum response body size in bytes buffered into memory for transcoding; larger "
        .. "responses are truncated"] =
        "转码时缓存在内存中的响应体大小上限（字节）。超出上限的响应体会被截断。",
    ["maximum response body size in bytes buffered into memory when filters are applied;"
        .. " larger responses are truncated"] =
        "应用过滤器时可缓冲到内存中的响应体大小上限，单位为字节。超出上限的响应体将被截断。",
    ["maximum response body size in bytes buffered into memory; larger responses are "
        .. "truncated"] =
        "响应体可缓存在内存中的最大字节数。超出上限的响应体将被截断。",
    ["maximum size in bytes of the decompressed request body; a body inflating beyond it"
        .. " is rejected with 413"] =
        "解压后的请求体大小上限，单位为字节。超出上限时返回 413。",
    ["Maximum size in bytes of the OpenAPI document, and of any document an http(s) $ref"
        .. " pulls in."] =
        "OpenAPI 文档以及通过 http(s) $ref 引入的各个文档的大小上限（字节）。",
    ["Maximum size, in bytes, of an upstream response body read into a tool result. A "
        .. "larger response fails the call."] =
        "读入工具调用结果的上游响应体大小上限（字节）。响应体超限时，调用失败。",
    ["Maximum total bytes read from the upstream for a single AI response (streaming or "
        .. "non-streaming). If exceeded, the connection is closed. Unset means no cap."] =
        "单次 AI 响应（流式或非流式）可从上游读取的最大总字节数。超过上限时关闭连接。未设置时不限制。",
    ["Maximum TTL (in seconds) for GCP access token caching"] =
        "GCP 访问令牌缓存的最大 TTL，单位为秒。",
    ["Maximum wall-clock duration (in milliseconds) for a streaming AI response. If the "
        .. "upstream keeps sending data past this deadline, the connection is closed. Unset "
        .. "means no cap. Use this to protect the gateway from upstream bugs that produce "
        .. "tokens indefinitely."] =
        "流式 AI 响应的最长实际持续时间，单位为毫秒。超过时限后，若上游仍在发送数据，则关闭连接。未设置时不限制。可防止上游因故障持续生成 token，影响网关。",
    ["Message returned when a request is blocked."] =
        "请求被拦截时返回的消息。",
    ["Message returned when an LLM response is blocked."] =
        "LLM 响应被拦截时返回的消息。",
    ["metadata of node"] =
        "节点元数据",
    ["mod of host passing"] =
        "向上游传递 Host 的方式",
    ["Model to execute. Examples: \"gpt-3.5-turbo\" for openai, \"deepseek-chat\" for "
        .. "deekseek, or \"qwen-turbo\" for openai-compatible services"] =
        "要使用的模型。openai 可用 \"gpt-3.5-turbo\"，deekseek 可用 \"deepseek-chat\"，兼容 openai 的服务可用 "
        .. "\"qwen-turbo\"。",
    ["Model to execute. For Bedrock, this can be a model ID (e.g., "
        .. "anthropic.claude-3-5-sonnet-20240620-v1:0) or an inference profile ARN (e.g., "
        .. "arn:aws:bedrock:us-east-1:123456789012:application-inference-profile/abc123)."] =
        "要运行的模型。对于 Bedrock，可以是模型 ID（例如 anthropic.claude-3-5-sonnet-20240620-v1:0）或推理配置文件 "
        .. "ARN（例如 "
        .. "arn:aws:bedrock:us-east-1:123456789012:application-inference-profile/abc123）。",
    ["multiple header use ',' to split. default: content-type,x-grpc-web,x-user-agent."] =
        "多个请求头用 ',' 分隔，默认值为 content-type,x-grpc-web,x-user-agent。",
    ["multiple header use ',' to split.If not specified, no custom headers are exposed."] =
        "多个响应头用 ',' 分隔。未指定时不公开任何自定义响应头。",
    ["Name of a cache segment to differentiate caches."] =
        "用于区分不同缓存的缓存分段名称。",
    ["Name of the AI service instance. Must be unique within `instances`: it identifies "
        .. "the instance in the balancer, in its health checker and in other plugins that "
        .. "reference it, such as ai-rate-limiting."] =
        "AI 服务实例的名称。必须在 `instances` 中唯一，用于在负载均衡器、实例的健康检查器以及引用该实例的其他插件（如 "
        .. "ai-rate-limiting）中标识该实例。",
    ["Name of the AI service provider."] =
        "AI 服务提供商的名称。",
    ["Name of the expiry claim that controls the cached access token TTL."] =
        "用于确定访问令牌缓存有效期（TTL）的过期时间声明名称。",
    ["Name of the instance to route to when no instance clears its threshold or the "
        .. "embedding request fails. It is otherwise a normal ranked instance and needs "
        .. "`examples` like the rest. Defaults to the first instance when unset."] =
        "当所有实例均未达到各自阈值或嵌入请求失败时，路由到此名称指定的实例。正常评分排序时，该实例与其他实例一样需要配置 `examples`。未设置时默认使用第一个实例。",
    ["Name of the upstream request header."] =
        "发往上游的请求头名称。",
    ["namespace id"] =
        "命名空间 ID",
    ["new body for response"] =
        "新的响应体",
    ["new headers for request"] =
        "新的请求头",
    ["new headers for response"] =
        "要设置的新响应头。",
    ["new host for upstream"] =
        "发送给上游的新 Host",
    ["new status code for response"] =
        "新的响应状态码",
    ["new uri for upstream"] =
        "发送给上游的新 URI",
    ["new uri that substitute from client uri for upstream, lower priority than uri "
        .. "property"] =
        "将客户端 URI 改写为发送给上游的新 URI，优先级低于 uri 字段。",
    ["Notify authorization server a previous token is no longer needed."] =
        "通知授权服务器先前的令牌已不再需要。",
    ["On Lakera error/timeout: false = fail-closed (deny), true = allow."] =
        "Lakera 报错或超时时，false 表示拒绝，true 表示放行。",
    ["Only fall back to another instance when the upstream fails within this many "
        .. "milliseconds. Fast failures (e.g. connection errors, quick 429/5xx) are retried; a"
        .. " slow failure that takes longer than this is returned to the client directly to "
        .. "avoid doubling the wait time. Only takes effect together with fallback_strategy. "
        .. "Unset means retry regardless of how long the failed attempt took."] =
        "仅当上游在指定毫秒数内失败时，才回退到其他实例。快速失败（例如连接错误或迅速返回 "
        .. "429/5xx）时会重试。若失败耗时超过此值，则直接将失败结果返回客户端，避免等待时间翻倍。仅与 fallback_strategy "
        .. "一起使用时生效。未设置时，无论失败尝试耗时多久，均可重试。",
    ["Origin header values accepted on MCP requests, as scheme://host[:port]. A request "
        .. "with no Origin header is always accepted. When unset, an Origin is accepted only "
        .. "if its host is a literal host the route declares in host/hosts -- a wildcard entry"
        .. " does not count -- or if both it and the request are on a loopback address. [\"*\"] "
        .. "accepts any origin."] =
        "MCP 请求允许使用的 Origin 请求头值，格式为 scheme://host[:port]。始终接受未携带 Origin 请求头的请求。未设置此项时，仅在 "
        .. "Origin 的主机名与路由通过 host/hosts 显式声明的主机名完全匹配，或 Origin 和请求均使用环回地址时接受该 "
        .. "Origin。路由中的通配符条目不参与匹配。设置为 [\"*\"] 可接受任意来源。",
    ["Override the endpoint of the AI Instance. Typically used for custom hosts (e.g., "
        .. "AWS PrivateLink, reverse proxies). You may provide only the scheme + host, in "
        .. "which case the plugin computes the provider-specific path, or provide a full "
        .. "endpoint including path and query, in which case the plugin uses the supplied "
        .. "path/query. If your custom path or query contains reserved characters (e.g., "
        .. "Bedrock inference profile ARNs containing ':' or '/'), they must be URL-encoded."] =
        "覆盖 AI 实例的端点，通常用于自定义主机（如 AWS PrivateLink 或反向代理）。仅提供 URL "
        .. "方案和主机时，插件会生成对应提供方的路径。提供包含路径和查询字符串的完整端点时，插件会使用指定的路径和查询字符串。自定义路径或查询字符串中的保留字符（例如 "
        .. "Bedrock 推理配置文件 ARN 中的 ':' 或 '/'）必须进行 URL 编码。",
    ["params for generating new uri that substitute from client uri, first param is "
        .. "regular expression, the second one is uri template"] =
        "根据客户端 URI 生成新 URI 的参数。第一个参数为正则表达式，第二个参数为 URI 模板。",
    ["parent_base root sampler"] =
        "parent_base 的根采样器",
    ["password"] =
        "密码。",
    ["Per target-protocol request body overrides. Keys are target protocol names; values"
        .. " are partial request bodies that are deep-merged into the outgoing body (objects "
        .. "merged recursively, arrays and scalars replaced wholesale)."] =
        "按目标协议配置请求体覆盖项。键为目标协议名称，值为要深度合并到发往上游的请求体中的部分请求体内容。对象递归合并，数组和标量整体替换。",
    ["Per-instance minimum cosine similarity for the semantic algorithm; overrides "
        .. "semantic_opts.threshold."] =
        "semantic 算法在此实例上要求的最低余弦相似度。此值覆盖 semantic_opts.threshold。",
    ["port of node"] =
        "节点端口",
    ["prefix for keys stored in redis"] =
        "存储在 Redis 中的键的前缀。",
    ["prefix for rate limit headers"] =
        "限流响应头的前缀。",
    ["priority of node"] =
        "节点优先级",
    ["priority of plugins by customized order"] =
        "设置此插件实例的执行优先级。数值越大，同一阶段内越早执行。",
    ["Priority of the provider for load balancing"] =
        "提供方在负载均衡中的优先级。",
    ["Private key used to sign DPoP proof JWTs."] =
        "用于签署 DPoP 证明 JWT 的私钥。",
    ["proxy route method"] =
        "代理路由使用的 HTTP 方法",
    ["Public JWK matching dpop.private_key."] =
        "与 dpop.private_key 匹配的公钥 JWK。",
    ["Pushed Authorization Requests (PAR) configuration."] =
        "推送授权请求（PAR）配置。",
    ["Query parameter name to extract authorization code from."] =
        "用于提取授权码的查询参数名称。",
    ["Query parameter name to extract dingtalk authorization code from."] =
        "用于提取钉钉授权码的查询参数名称。",
    ["read timeout in milliseconds"] =
        "读取超时时间，单位为毫秒。",
    ["realtime: moderate batches while the response streams, replacing the rest of the "
        .. "stream on a hit | final_packet: moderate the assembled response and annotate the "
        .. "last chunk with risk_level."] =
        "realtime 在响应流式传输期间分批审核，命中时替换流的剩余部分。final_packet 审核拼接后的完整响应，并在最后一个数据块中标注 "
        .. "risk_level。",
    ["Record user request and response payload"] =
        "记录用户请求和响应的载荷。",
    ["Record user request llm model, duration, req/res token"] =
        "记录用户请求使用的 LLM 模型、耗时以及请求和响应的 token 数。",
    ["Redirect URI for initiating Feishu OAuth flow"] =
        "用于发起飞书 OAuth 流程的重定向 URI。",
    ["redis database index"] =
        "Redis 数据库索引。",
    ["regex options"] =
        "正则表达式选项",
    ["regex substitution content"] =
        "正则匹配后的替换内容",
    ["regex substitution range"] =
        "正则替换范围",
    ["regex uri"] =
        "用于 URI 改写的正则配置项",
    ["Region. For vertex-ai: GCP region. For bedrock: AWS region (required, used for "
        .. "SigV4)."] =
        "区域。vertex-ai 使用 GCP 区域。bedrock 使用 AWS 区域，该值必填，用于 SigV4。",
    ["reject with 403 above this cost, 0 disables the check"] =
        "查询成本超过此值时返回 403。设为 0 可禁用此检查。",
    ["resolve GraphQL variables and schema argument defaults when computing the cost, "
        .. "instead of treating them as absent"] =
        "启用后，计算成本时会解析 GraphQL 变量并应用模式中的参数默认值。关闭时，两者均视为缺省。",
    ["rolling timeout in seconds"] =
        "滚动超时时间，单位为秒。",
    ["SameSite cookie attribute"] =
        "Cookie 的 SameSite 属性。",
    ["sampling strategy"] =
        "采样策略",
    ["sasl config"] =
        "SASL 配置。",
    ["scaling applied to the raw cost before the quota is charged"] =
        "计入配额前应用于原始成本的缩放系数。",
    ["schema against which the request/response will be validated"] =
        "用于校验请求和响应的模式。",
    ["seconds a new node takes to reach its full weight"] =
        "新节点达到完整权重所需的时间，单位为秒。",
    ["seconds after the data plane started during which a node observed for the first "
        .. "time is considered mature"] =
        "数据平面启动后的宽限期，单位为秒。在此期间首次发现的节点视为已完成慢启动。",
    ["seconds between batch checks in realtime mode"] =
        "realtime 模式下批次审核之间的间隔，单位为秒。",
    ["seconds between two effective weight refreshes"] =
        "两次刷新有效权重之间的间隔，单位为秒。",
    ["Seconds to record an assertion without expiry, unset means 600"] =
        "无过期时间的断言的保留时长，单位为秒。未设置时为 600。",
    ["secret access key from from aws iam console"] =
        "从 AWS IAM 控制台获取的秘密访问密钥。",
    ["Secret used for key derivation."] =
        "用于派生密钥的机密值。",
    ["send timeout in milliseconds"] =
        "发送超时时间，单位为毫秒。",
    ["service name for zipkin reporter"] =
        "Zipkin 上报器使用的服务名称",
    ["session cookie name"] =
        "会话 Cookie 的名称。",
    ["set allowed origins by referencing origins in plugin metadata"] =
        "引用插件元数据中的来源，设置允许的来源。",
    ["Set to true if the OpenID provider does not sign its ID token."] =
        "如果 OpenID 提供方未对其 ID token 签名，则设为 true。",
    ["shape of the ramp: 1 is linear, above 1 ramps up faster at the beginning, below 1 "
        .. "slower"] =
        "权重增长曲线。等于 1 时线性增长，大于 1 时初期增长较快，小于 1 时初期增长较慢。",
    ["show decoded grpc-status-details-bin in response body"] =
        "在响应体中显示解码后的 grpc-status-details-bin。",
    ["Signing algorithm for the client assertion JWT."] =
        "客户端断言 JWT 的签名算法。",
    ["slow start: ramp a newly observed node up to its configured weight"] =
        "慢启动配置，用于将新发现节点的权重逐步提升至配置值。",
    ["supported http method"] =
        "支持的 HTTP 方法",
    ["The action performed when client is not authorized. Use auth to redirect user to "
        .. "identity provider, deny to respond with 401 Unauthorized, and pass to allow the "
        .. "request regardless."] =
        "客户端未获授权时执行的操作。auth 将用户重定向到身份提供方，deny 返回 401 Unauthorized，pass 直接放行请求。",
    ["the aws region that is receiving the request"] =
        "接收请求的 AWS 区域。",
    ["the concatenation mode for custom path"] =
        "自定义路径的拼接方式",
    ["the csrf token name"] =
        "CSRF 令牌的名称。",
    ["the grpc service name"] =
        "gRPC 服务名称。",
    ["the host of kafka broker"] =
        "Kafka Broker 的主机地址。",
    ["the key of chash for dynamic load balancing"] =
        "动态负载均衡中 chash 使用的哈希键。",
    ["the key used for the encrypt and HMAC calculation"] =
        "用于加密和计算 HMAC 的密钥。",
    ["the message type of the grpc-status-details-bin's details part, if not given, the "
        .. "details part will not be decoded"] =
        "grpc-status-details-bin 中 details 部分的消息类型。留空时跳过该部分的解码。",
    ["the method for client to request the authorization service"] =
        "向授权服务发送请求时使用的 HTTP 方法。",
    ["the method name in the grpc service."] =
        "gRPC 服务中的方法名。",
    ["the port of kafka broker"] =
        "Kafka Broker 的端口。",
    ["The prompt to rewrite client request."] =
        "用于改写客户端请求的提示词。",
    ["The scheme of the upstream. For L7 proxy, it can be one of "
        .. "grpc/grpcs/http/https/ws/wss. For L4 proxy, it can be one of tcp/tls/udp. For "
        .. "specific protocols, it can be kafka."] =
        "上游协议。L7 代理可选 grpc/grpcs/http/https/ws/wss。L4 代理可选 tcp/tls/udp。对于特定协议，可设为 kafka。",
    ["The separator(regex) of the segmented_text parser"] =
        "segmented_text 解析器使用的分隔符（正则表达式）。",
    ["The server name for the new TLS SNI extension."] =
        "新的 TLS SNI 扩展使用的服务器名称。",
    ["the service that is receiving the request"] =
        "接收请求的服务。",
    ["The strategy to limit the tokens"] =
        "token 限制策略。",
    ["The transport mechanisms for client-server communication"] =
        "客户端与服务端通信所用的传输方式。",
    ["the URI will be redirect when request logout_path"] =
        "请求 logout_path 时重定向到的 URI。",
    ["Time interval to refresh user ID token without re-authentication."] =
        "无需重新认证即可刷新用户 ID 令牌的时间间隔。",
    ["timeout in milliseconds"] =
        "超时时间，单位为毫秒。",
    ["timeout in seconds"] =
        "超时时间，单位为秒。",
    ["tls config for connecting to kafka brokers"] =
        "连接 Kafka Broker 时使用的 TLS 配置。",
    ["To be specified to override the endpoint of the AI service provider."] =
        "指定此值以覆盖 AI 服务提供商的端点。",
    ["Tolerance of clock skew in seconds with the iat claim in an ID token."] =
        "校验 ID 令牌的 iat 声明时允许的时钟偏差，单位为秒。",
    ["Tolerated clock difference with the IdP in seconds, unset means 60"] =
        "与 IdP 之间允许的时钟偏差，单位为秒。未设置时为 60。",
    ["Total timeout in milliseconds for requests to LLM service, including connect, "
        .. "send, and read timeouts."] =
        "向 LLM 服务发起请求的总超时时间，单位为毫秒，包含连接、发送和读取超时。",
    ["trace_id_ratio fraction"] =
        "trace_id_ratio 的采样比例",
    ["trace_id_ratio fraction parameter"] =
        "trace_id_ratio 的采样比例参数",
    ["TTL of the cached and introspected access token in seconds."] =
        "经内省的访问令牌在缓存中的有效期（TTL），单位为秒。",
    ["Type of the AI service instance."] =
        "AI 服务实例的类型。",
    ["upstream response code vs syslog severity mapping"] =
        "上游响应状态码到 syslog 严重级别的映射。",
    ["URL of the OpenAPI specification document"] =
        "OpenAPI 规范文档的 URL。",
    ["URL of the Pushed Authorization Requests endpoint."] =
        "推送授权请求端点的 URL。",
    ["URL to fetch the OpenAPI spec from"] =
        "获取 OpenAPI 规范的 URL。",
    ["use real_request_uri instead, THIS IS VERY UNSAFE."] =
        "改用 real_request_uri。此操作非常不安全。",
    ["use to generate csrf token"] =
        "用于生成 CSRF 令牌。",
    ["used to split traffic between differentupstreams for plugin configuration"] =
        "在插件配置中用于按权重将流量分配给不同的上游。",
    ["user"] =
        "用户名。",
    ["Valid duration (in seconds) for the authorization cookie.This value defines how "
        .. "long the cookie remains valid after creation."] =
        "授权 Cookie 自创建起的有效期，单位为秒。",
    ["value of label"] =
        "标签值",
    ["Verified claims to forward to the upstream as request headers."] =
        "以请求头形式转发给上游的已验证声明。",
    ["verify ssl certificate"] =
        "验证 SSL 证书。",
    ["Verify the TLS certificate of the Lakera endpoint."] =
        "验证 Lakera 端点的 TLS 证书。",
    ["weight of node"] =
        "节点权重",
    ["When false (default), client request body fields take priority and request_body "
        .. "override values only fill in missing fields. When true, request_body override "
        .. "values forcefully overwrite client fields."] =
        "设为 false（默认）时，优先使用客户端请求体中的字段，request_body 中的覆盖值仅填充缺失字段。设为 true 时，request_body "
        .. "中的覆盖值会强制覆盖客户端字段。",
    ["when set to true the PKCE(Proof Key for Code Exchange) will be used."] =
        "设为 true 时，启用 PKCE（Proof Key for Code Exchange，授权码交换证明密钥）。",
    ["When true, the semantic algorithm exposes per-instance scores and the routing "
        .. "decision via X-AI-Semantic-* response headers, for debugging."] =
        "设为 true 时，语义路由算法通过 X-AI-Semantic-* 响应头公开各实例的评分和路由决策，便于调试。",
    ["When true, use DPoP proof JWTs."] =
        "设为 true 时，使用 DPoP 证明 JWT。",
    ["When true, use Pushed Authorization Requests (PAR)."] =
        "设为 true 时，使用推送授权请求（PAR）。",
    ["whether new body for response need base64 decode before return"] =
        "是否在返回前对新的响应体进行 Base64 解码。",
    ["Whether path parameter values may contain slash or backslash characters, which are"
        .. " percent-encoded before the upstream request. Separator-delimited empty and dot "
        .. "components remain forbidden."] =
        "是否允许路径参数值包含正斜杠或反斜杠。向上游发送请求前会对这些字符进行百分号编码。由分隔符划分的空路径段和点路径段仍被禁止。",
    ["Whether the access token should be added as a header to the request for downstream"] =
        "是否将访问令牌作为请求头发送给下游。",
    ["Whether the access token should be added in the Authorization header as opposed to"
        .. " the X-Access-Token header."] =
        "是否改用 Authorization 请求头传递访问令牌。关闭时使用 X-Access-Token 请求头。",
    ["Whether the ID token should be added in the X-ID-Token header to the request for "
        .. "downstream."] =
        "是否通过 X-ID-Token 请求头将 ID 令牌发送给下游。",
    ["Whether the raw signed ID token JWT should be added in the X-Raw-ID-Token header "
        .. "to the request for downstream."] =
        "是否通过 X-Raw-ID-Token 请求头将原始的已签名 ID 令牌 JWT 发送给下游。",
    ["Whether the refresh token should be added in the X-Refresh-Token header to the "
        .. "request for downstream."] =
        "是否通过 X-Refresh-Token 请求头将刷新令牌发送给下游。",
    ["Whether the user info token should be added in the X-Userinfo header to the "
        .. "request for downstream."] =
        "是否通过 X-Userinfo 请求头将用户信息令牌发送给下游。",
    ["Whether to attempt silently renewing the access token."] =
        "是否尝试静默续期访问令牌。",
    ["Whether to execute the authorization flow when a token has been cached."] =
        "已有缓存令牌时，是否仍执行授权流程。",
    ["Whether to flatten query and path parameters in the tool inputSchema. When false "
        .. "(default), parameters are nested under queryParameters or pathParameters. When "
        .. "true, parameters are placed directly in properties."] =
        "是否在工具的 inputSchema 中平铺查询参数和路径参数。设为 false（默认值）时，参数嵌套在 queryParameters 或 "
        .. "pathParameters 下。设为 true 时，参数直接放在 properties 中。",
    ["Whether to ignore cached verification and re-verify."] =
        "是否忽略缓存的验证结果并重新验证。",
    ["Whether to include nonce parameter in authorization request."] =
        "是否在授权请求中包含 nonce 参数。",
    ["Whether to set dingtalk user information in request headers"] =
        "是否在请求头中写入钉钉用户信息。",
    ["Whether to set feishu user information in request headers"] =
        "是否在请求头中写入飞书用户信息。",
    ["Whether to use GCP service account for authentication, support set env "
        .. "GCP_SERVICE_ACCOUNT."] =
        "是否使用 GCP 服务账号进行身份验证。支持设置环境变量 GCP_SERVICE_ACCOUNT。",
    ["whether to verify SSL certificate when fetching spec_url"] =
        "从 spec_url 获取规范时是否验证 SSL 证书。",
    ["which message roles to moderate on the request side. user, tool and assistant "
        .. "follow request_check_mode; system is checked on every request because it can be "
        .. "poisoned by malicious ToolCall arguments. assistant messages are client-supplied "
        .. "history, so they are moderated by default too. Note: tool-result moderation "
        .. "applies to OpenAI-compatible formats where the tool output is a distinct tool "
        .. "role/item; for Anthropic/Bedrock (tool results are nested blocks inside user "
        .. "messages) tool content is not extracted."] =
        "指定要审核的请求消息角色。user、tool 和 assistant 按 request_check_mode 审核。由于 system 消息可能受到恶意 "
        .. "ToolCall 参数的污染，每次请求都会审核该角色。assistant 消息是客户端提供的历史记录，因此默认也会接受审核。工具结果审核适用于与 OpenAI "
        .. "兼容的格式，其中工具输出以独立的 tool 角色或条目表示。Anthropic/Bedrock 的工具结果以内容块嵌套在 user "
        .. "消息中，插件不会提取其中的工具内容。",
    ["Which traffic to scan: input (request), output (response), or both."] =
        "要扫描的流量范围，可选 input（请求）、output（响应）或 both（两者）。",
    ["which user/tool/assistant messages to moderate: last (only the latest consecutive "
        .. "block of selected-role messages) | all (every selected-role message). Does not "
        .. "apply to the system role, which is always checked. Note that selecting assistant "
        .. "together with last widens the block, since assistant turns no longer end it."] =
        "指定要审核哪些 user/tool/assistant 消息。last 仅审核所选角色最近的一段连续消息，all 审核所选角色的所有消息。system "
        .. "角色始终接受审核。在 last 模式下选中 assistant 会扩大审核范围，因为 assistant 消息不再中断这段连续消息。",
    ["Whitelist the vetted issuers of the jwt.\n                    When not passed by "
        .. "the user, the issuer returned by\n                    discovery endpoint will be "
        .. "used. In case both are missing,\n                    the issuer will not be "
        .. "validated."] =
        "将经审核的 JWT 签发者加入允许列表。用户未配置时，使用发现端点返回的签发者。两者均未提供时，跳过签发者校验。",
    ["you can use '*' to allow all header when no credentials,'**' to allow "
        .. "forcefully(it will bring some security risks, be carefully),multiple header use "
        .. "',' to split. default: *."] =
        "无凭据时可用 '*' 允许所有请求头。也可用 '**' 强制允许所有请求头，但存在安全风险，请谨慎使用。多个请求头用 ',' 分隔。默认值为 *。",
    ["you can use '*' to allow all methods when no credentials,'**' to allow "
        .. "forcefully(it will bring some security risks, be carefully),multiple method use "
        .. "',' to split. default: *."] =
        "无凭据时可用 '*' 允许所有方法。也可用 '**' 强制允许所有方法，但存在安全风险，请谨慎使用。多个方法用 ',' 分隔。默认值为 *。",
    ["you can use '*' to allow all origins when no credentials,'**' to allow "
        .. "forcefully(it will bring some security risks, be carefully),multiple origin use "
        .. "',' to split. default: *."] =
        "无凭据时可用 '*' 允许所有来源。也可用 '**' 强制允许所有来源，但存在安全风险，请谨慎使用。多个来源用 ',' 分隔。默认值为 *。",
    ["you can use '*' to allow all origins which can view timing information when no "
        .. "credentials,'**' to allow forcefully (it will bring some security risks, be "
        .. "careful),multiple origin use ',' to split. default: nil"] =
        "无凭据时可用 '*' 允许所有来源查看计时信息。也可用 '**' 强制允许所有来源查看计时信息，但存在安全风险，请谨慎使用。多个来源用 ',' 分隔。默认值为 "
        .. "nil。",
    ["you can use regex to allow specific origins when no credentials,for example use "
        .. "[.*\\.test.com$] to allow a.test.com and b.test.com"] =
        "无凭据时，可用正则表达式允许特定来源，例如使用 [.*\\.test.com$] 允许 a.test.com 和 b.test.com。",
    ["you can use regex to allow specific origins which can view timing information,for "
        .. "example use [.*\\.test.com] to allow a.test.com and b.test.com"] =
        "可用正则表达式允许特定来源查看计时信息，例如使用 [.*\\.test.com] 允许 a.test.com 和 b.test.com。",
}
