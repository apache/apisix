---
title: Secret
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

## 描述

密钥是指 APISIX 运行过程中所需的任何敏感信息，它可能是核心配置的一部分（如 etcd 的密码）、加密材料，也可能是插件中的一些敏感信息。APISIX 中常见的密钥类型包括：

- 一些组件（etcd、Redis、Kafka 等）的用户名、密码
- 公钥证书、私钥和 CA 证书
- API 密钥
- 敏感的插件配置字段，通常用于身份验证、hash、签名或加密

APISIX Secret 允许用户在 APISIX 中通过一些密钥管理服务（Vault 等）来存储密钥，在使用的时候根据 key 进行读取，确保密钥在整个平台中不以明文的形式存在。

其工作原理如图所示：
![secret](../../../assets/images/secret.png)

APISIX 目前支持通过以下方式存储密钥：

- [环境变量](#使用环境变量管理密钥)
- [HashiCorp Vault](#使用-vault-管理密钥)
- [AWS Secrets Manager](#使用-aws-secrets-manager-管理密钥)
- [GCP Secrets Manager](#使用-gcp-secrets-manager-管理密钥)
- [File Secrets Manager](#使用文件管理密钥)

你可以在消费者配置或任何插件的配置中通过指定格式的变量来使用 APISIX Secret 功能，SSL 证书配置中同样支持。

### 支持范围

密钥引用（`$secret://...`、`$env://...`、`$ENV://...`）可以在以下场景中使用：

- **插件配置**：任何插件配置中的任意字符串字段。密钥引用在 `plugin.filter()` 中自动解析，在插件执行前完成替换。
- **SSL 证书**：SSL 资源的 `cert`、`key`、`certs` 和 `keys` 字段。密钥引用在 TLS 握手时解析。同一个 SSL 资源的证书和私钥会一起获取、缓存和刷新，因此握手时不会把证书与另一个版本的私钥配在一起。请把证书和对应的私钥放在同一个 secret 中（同一个 Vault 路径，或同一个 AWS、GCP secret），这样轮换时两者由同一次请求读取。握手时获取证书和私钥，其中任意一个无法解析，TLS 握手失败，该失败会缓存 `apisix.lru.secret.neg_ttl`（默认 60 秒）。获取成功后，缓存 TTL 到期时在后台刷新，后台刷新失败期间握手继续使用之前的证书和私钥。它们引用的 `/secrets` 资源（在独立模式下为任何 `/secrets` 资源）发生变更，或缓存条目被淘汰后，下一次握手会重新获取，此时无法解析则该次握手失败。
- **消费者认证配置**：消费者或凭据的认证插件配置中的任意字符串字段。若认证配置中的密钥引用无法解析，APISIX 会跳过该条记录。如果这发生在 APISIX 构建某个插件的凭据查找表时，APISIX 会在配置未变更的情况下在后台重新构建该表：第一次在 1 秒后，之后每次仍有记录无法解析时间隔加倍，最长 60 秒。在此期间，请求继续使用当前的查找表。

有两类解析对其引用的每个 secret（同一个 Vault 路径、GCP secret，或以 `$secret_id:$key` 引用的 AWS secret）只读取一次：SSL 资源的证书和私钥，以及 APISIX 构建消费者凭据查找表时所有消费者的凭据。其他引用（例如插件配置中的引用）通过 `apisix.lru.secret` 缓存逐个解析，因此指向同一个 secret 且尚未缓存的两个引用会读取该 secret 两次。构建消费者凭据查找表时，读取失败后，下一个引用同一个 secret 的引用会再读取一次，第二次失败则保留到该次构建结束。同一个 worker 内对同一个 secret 的并发读取会等待同一个请求。读取完成后不保留读取结果，因此密钥管理服务中的变更会在下一次读取时生效。

对于 `key-auth`（`key`）、`basic-auth`（`username`）、`hmac-auth`（`key_id`）和 `jwt-auth`（`key`），APISIX 会为直接配置的查找键建立索引。例如，当所有 `basic-auth` 用户名都直接配置时，APISIX 先查找用户名，再通过密钥缓存解析匹配的密码。用户名不存在时不会查询密码。如果某个插件的任一查找键使用密钥引用，APISIX 会在构建该插件的完整查找表时解析引用。

:::tip

当配置字段使用了 `$secret://...` 或 `$env://...` 格式的密钥引用时，该字段上的 schema 校验约束（如 `enum`、`pattern`、`minLength`、`maxLength`）会在配置加载时自动跳过。解析后的值在运行时直接使用，不会再次进行 schema 校验——请确保密钥的实际值对目标字段有效。

该行为仅适用于配置。插件在运行时校验的数据（例如 `request-validation` 校验的请求体和请求头）必须满足所有 schema 约束，以 `$secret://` 或 `$env://` 开头的值也不例外。

:::

:::note

如果某个配置项为：`key: "$ENV://ABC"`，当 APISIX Secret 中没有检索到 $ENV://ABC 对应的真实值，那么 key 的值将是 "$ENV://ABC" 而不是 `nil`。

当引用无法解析时，解析器会保留引用字符串，并记录类似 `failed to resolve secret reference: $secret://vault/1/foo/bar, field: password` 的错误。消费者认证会跳过认证配置中仍包含密钥引用的记录。如果插件表现得像凭证不正确，请先检查错误日志。

:::

### 缓存

解析后的引用缓存在每个 worker 中（参见 `config.yaml` 中的 `apisix.lru.secret`）。当配置存储在 etcd 中时，缓存的 `$secret://` 引用取决于它指向的 secret 资源（`<manager>/<id>`）及其 `modifiedIndex`：更新或删除一个 secret 资源只会重新解析指向该资源的引用，新增 secret 资源不会影响已缓存的引用。即使内容相同，更新也视为变更。在独立模式下，secret 资源可能被删除后以相同的显式 `modifiedIndex` 重新添加，因此缓存的引用取决于全部 secret 资源，其中任何变更（包括每次重新加载 `apisix.yaml`）都会重新解析所有引用。

## 使用环境变量管理密钥

使用环境变量来管理密钥意味着你可以将密钥信息保存在环境变量中，在配置插件时通过特定格式的变量来引用环境变量。APISIX 支持引用系统环境变量和通过 Nginx `env` 指令配置的环境变量。

### 引用方式

```
$ENV://$env_name/$sub_key
```

- env_name: 环境变量名称
- sub_key: 当环境变量的值是 JSON 字符串时，获取某个属性的值

如果环境变量的值是字符串类型，如：

```
export JACK_AUTH_KEY=abc
```

则可以通过如下方式引用：

```
$ENV://JACK_AUTH_KEY
```

如果环境变量的值是一个 JSON 字符串，例如：

```
export JACK={"auth-key":"abc","openid-key": "def"}
```

则可以通过如下方式引用：

```
# 获取环境变量 JACK 的 auth-key
$ENV://JACK/auth-key

# 获取环境变量 JACK 的 openid-key
$ENV://JACK/openid-key
```

### 示例：在 key-auth 插件中使用

第一步：APISIX 实例启动前创建环境变量

```
export JACK_AUTH_KEY=abc
```

第二步：在 `key-auth` 插件中引用环境变量

:::note

您可以这样从 `config.yaml` 中获取 `admin_key` 并存入环境变量：

```bash
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
```

:::

```shell
curl http://127.0.0.1:9180/apisix/admin/consumers \
-H "X-API-KEY: $admin_key" -X PUT -d '
{
    "username": "jack",
    "plugins": {
        "key-auth": {
            "key": "$ENV://JACK_AUTH_KEY"
        }
    }
}'
```

通过以上步骤，可以将 `key-auth` 插件中的 key 配置保存在环境变量中，而不是在配置插件时明文显示。

## 使用 Vault 管理密钥

使用 Vault 来管理密钥意味着你可以将密钥信息保存在 Vault 服务中，在配置插件时通过特定格式的变量来引用。APISIX 目前支持对接 [Vault KV 引擎的 V1 版本](https://developer.hashicorp.com/vault/docs/secrets/kv/kv-v1)。

### 引用方式

```
$secret://$manager/$id/$secret_name/$key
```

- manager: 密钥管理服务，可以是 Vault、AWS、GCP 等
- APISIX Secret 资源 ID，需要与添加 APISIX Secret 资源时指定的 ID 保持一致
- secret_name: 密钥管理服务中的密钥名称
- key：密钥管理服务中密钥对应的 key

### 示例：在 key-auth 插件中使用

第一步：在 Vault 中创建对应的密钥，可以使用如下命令：

```shell
vault kv put apisix/jack auth-key=value
```

第二步：通过 Admin API 添加 Secret 资源，配置 Vault 的地址等连接信息：

```shell
curl http://127.0.0.1:9180/apisix/admin/secrets/vault/1 \
-H "X-API-KEY: $admin_key" -X PUT -d '
{
    "uri": "https://127.0.0.1:8200"，
    "prefix": "apisix",
    "token": "root"
}'
```

如果使用 APISIX Standalone 版本，则可以在 `apisix.yaml`  文件中添加如下配置：

```yaml
secrets:
  - id: vault/1
    prefix: apisix
    token: root
    uri: 127.0.0.1:8200
```

:::tip

它现在支持使用 [`namespace` 字段](../admin-api.md#secret-config-body-requset-parameters) 设置 [HashiCorp Vault Enterprise](https://developer.hashicorp.com/vault/docs/enterprise/namespaces#vault-api-and-namespaces) 和 HCP Vault 所支持的多租户命名空间概念。

:::

第三步：在 `key-auth` 插件中引用 APISIX Secret 资源，填充秘钥信息：

```shell
curl http://127.0.0.1:9180/apisix/admin/consumers \
-H "X-API-KEY: $admin_key" -X PUT -d '
{
    "username": "jack",
    "plugins": {
        "key-auth": {
            "key": "$secret://vault/1/jack/auth-key"
        }
    }
}'
```

通过上面两步操作，当用户请求命中 `key-auth` 插件时，会通过 APISIX Secret 组件获取到 key 在 Vault 中的真实值。

## 使用 AWS Secrets Manager 管理密钥

使用 AWS Secrets Manager 管理密钥是一种安全且便捷的方式来存储和管理敏感信息。通过这种方式，你可以将密钥信息保存在 AWS Secret Manager 中，并在配置 APISIX 插件时通过特定的格式引用这些密钥。

APISIX 目前支持两种访问方式： [长期凭证的访问方式](https://docs.aws.amazon.com/zh_cn/sdkref/latest/guide/access-iam-users.html) 和 [短期凭证的访问方式](https://docs.aws.amazon.com/zh_cn/sdkref/latest/guide/access-temp-idc.html)。

### 引用方式

在 APISIX 中引用密钥时，可以使用以下格式：

```
$secret://$manager/$id/$secret_name/$key
```

- manager: 密钥管理服务，可以是 Vault、AWS 等
- APISIX Secret 资源 ID，需要与添加 APISIX Secret 资源时指定的 ID 保持一致
- secret_name: 密钥管理服务中的密钥名称
- key：当密钥的值是 JSON 字符串时，获取某个属性的值

注意：AWS Secrets Manager 中的密钥名称本身可以包含斜杠（例如 `john/secret`），因此 `secret_name` 与 `key` 之间的边界存在歧义。APISIX 会优先尝试最长的密钥名称：先将剩余路径整体作为密钥名称查询，如果返回 `ResourceNotFoundException`，则从右侧逐段将路径移入 `key` 位置，直到查询成功。例如 `$secret://aws/1/john/secret/john-key-auth` 会先尝试名为 `john/secret/john-key-auth` 的密钥，再尝试名为 `john/secret` 的密钥并取其中的 `john-key-auth` 字段，最后尝试名为 `john` 的密钥并取其中的 `secret/john-key-auth` 字段。当存在多种可能的解释时，最长匹配的密钥名称优先。

对于值为 JSON 对象的密钥，推荐使用冒号分隔字段的格式，与 Amazon ECS 的 `valueFrom` 和 CloudFormation 动态引用一致：

```
$secret://aws/$id/$secret_id:$key
```

密钥名称不能包含冒号，因此该格式没有歧义：APISIX 读取名为 `$secret_id` 的密钥并返回其中的 `$key` 字段，不会尝试其他密钥名称。因此在对每个 secret 只读取一次的解析中，同一个密钥的多个字段只需一次读取。例如 `$secret://aws/1/john/secret:john-key-auth` 读取名为 `john/secret` 的密钥。`$secret_id` 也可以是密钥的 ARN，例如 `$secret://aws/1/arn:aws:secretsmanager:us-east-1:123456789012:secret:john/secret-AbCdEf:john-key-auth`。`$key` 中的冒号写作 `%3A`，百分号写作 `%25`；其他 `%XX` 序列同样会被解码，`+` 保持不变。以 `arn:` 开头的引用会被当作 ARN 解析，因此名为 `arn` 的密钥需要改用 `$secret_name/$key` 格式引用，例如 `arn/user`。Secret 资源 ID 之后的部分只要包含冒号就会按该格式解析，因此名称中包含冒号的 JSON 字段也无法通过 `$secret_name/$key` 格式引用。

升级前，请检查 Secret 资源 ID 之后包含冒号的 AWS 引用。在没有密钥使用完整名称时，这类引用以前会回退为读取名称中包含冒号的 JSON 字段。例如 `$secret://aws/1/creds/user:alice` 以前可能读取密钥 `creds` 中的 `user:alice` 字段，现在读取密钥 `creds/user` 中的 `alice` 字段。如需保留原来的含义，请改用本格式并转义冒号：`$secret://aws/1/creds:user%3Aalice`。字段名中的 `%` 本身写作 `%25`，例如 `50%` 写作 `50%25`。

### 相关参数

| 名称 | 必选项 | 默认值 | 描述 |
| --- | --- | --- | --- |
| access_key_id | 是 |  | AWS 访问密钥 ID |
| secret_access_key | 是 |  | AWS 访问密钥 |
| session_token | 否 |  | 临时访问凭证信息 |
| region | 否 | us-east-1 | AWS 区域 |
| endpoint_url | 否 | https://secretsmanager.{region}.amazonaws.com | AWS Secret Manager 地址 |

### 示例：在 key-auth 插件中使用

这里以 key-auth 插件的使用为例，展示如何通过 AWS Secret Manager 管理密钥：

第一步：在 AWS Secret Manager 中创建对应的密钥，这里使用 [localstack](https://www.localstack.cloud/) 模拟，可以使用如下命令：

```shell
docker exec -i localstack sh -c "awslocal secretsmanager create-secret --name jack --description 'APISIX Secret' --secret-string '{\"auth-key\":\"value\"}'"
```

第二步：通过 Admin API 添加 Secret 资源，配置 AWS Secret Manager 的地址等连接信息：

你可以在环境变量中存储关键密钥信息，保证配置信息是安全的，在使用到地方进行引用：

```shell
export AWS_ACCESS_KEY_ID=<access_key_id>
export AWS_SECRET_ACCESS_KEY=<secrets_access_key>
export AWS_SESSION_TOKEN=<token>
```

当然，你也可以通过直接在配置中指定所有信息内容：

```shell
curl http://127.0.0.1:9180/apisix/admin/secrets/aws/1 \
-H "X-API-KEY: $admin_key" -X PUT -d '
{
    "endpoint_url": "http://127.0.0.1:4566",
    "region": "us-east-1",
    "access_key_id": "access",
    "secret_access_key": "secret",
    "session_token": "token"
}'
```

如果使用 APISIX Standalone 版本，则可以在 `apisix.yaml`  文件中添加如下配置：

```yaml
secrets:
  - id: aws/1
    endpoint_url: http://127.0.0.1:4566
    region: us-east-1
    access_key_id: access
    secret_access_key: secret
    session_token: token
```

第三步：在 `key-auth` 插件中引用 APISIX Secret 资源，填充秘钥信息：

```shell
curl http://127.0.0.1:9180/apisix/admin/consumers \
-H "X-API-KEY: $admin_key" -X PUT -d '
{
    "username": "jack",
    "plugins": {
        "key-auth": {
            "key": "$secret://aws/1/jack/auth-key"
        }
    }
}'
```

通过上面两步操作，当用户请求命中 `key-auth` 插件时，会通过 APISIX Secret 组件获取到 key 在 AWS Secret Manager 中的真实值。

### 验证

你可以通过如下指令进行验证：

```shell
# 示例：将下面的 your_route 替换为实际的路由路径
curl -i http://127.0.0.1:9080/your_route -H 'apikey: value'
```

这将验证 key-auth 插件是否正确地使用 AWS Secret Manager 中的密钥。

## 使用 GCP Secrets Manager 管理密钥

使用 GCP Secret Manager 来管理密钥意味着你可以将密钥信息保存在 GCP 服务中，在配置插件时通过特定格式的变量来引用。APISIX 目前支持对接 GCP Secret Manager, 所支持的验证方式是[OAuth 2.0](https://developers.google.com/identity/protocols/oauth2?hl=zh-cn)。

### 引用方式

```
$secret://$manager/$id/$secret_name/$key
```

引用方式和之前保持一致：

- manager: 密钥管理服务，可以是 Vault、AWS\GCP 等
- APISIX Secret 资源 ID，需要与添加 APISIX Secret 资源时指定的 ID 保持一致
- secret_name: 密钥管理服务中的密钥名称
- key：当密钥的值是 JSON 字符串时，获取某个属性的值

### 必要参数

| 名称                     | 必选项   | 默认值                                           | 描述                                                                                                                             |
| ----------------------- | -------- | ------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------  |
| auth_config             | 是       |                                                  | `auth_config` 和 `auth_file` 必须配置一个。                                                                                     |
| auth_config.client_email | 是       |                                                  | 谷歌服务帐号的 email 参数。                                                                                                           |
| auth_config.private_key | 是       |                                                  | 谷歌服务帐号的私钥参数。                                                                                                           |
| auth_config.project_id  | 是       |                                                  | 谷歌服务帐号的项目 ID。                                                                                                            |
| auth_config.token_uri   | 否       | https://oauth2.googleapis.com/token              | 请求谷歌服务帐户的令牌的 URI。                                                                                                        |
| auth_config.entries_uri | 否       |   https://secretmanager.googleapis.com/v1     | 谷歌密钥服务访问端点 API。                                                                                                   |
| auth_config.scope      | 否       |   https://www.googleapis.com/auth/cloud-platform                                               | 谷歌服务账号的访问范围，可参考 [OAuth 2.0 Scopes for Google APIs](https://developers.google.com/identity/protocols/oauth2/scopes)|
| auth_file               | 是       |                                                  | `auth_config` 和 `auth_file` 必须配置一个。          |
| ssl_verify              | 否       | true                                             | 当设置为 `true` 时，启用 `SSL` 验证。                 |

你需要配置相应的认证参数，或者通过 auth_file 来指定认证文件，其中 auth_file 的内容为认证参数的 json 格式。

### 示例

以下一种正确的配置实例：

```
curl http://127.0.0.1:9180/apisix/admin/secrets/gcp/1 \
-H "X-API-KEY: $admin_key" -X PUT -d '
{
    "auth_config" : {
        "client_email": "email@apisix.iam.gserviceaccount.com",
        "private_key": "private_key",
        "project_id": "apisix-project",
        "token_uri": "https://oauth2.googleapis.com/token",
        "entries_uri": "https://secretmanager.googleapis.com/v1",
        "scope": ["https://www.googleapis.com/auth/cloud-platform"]
    }
}'

```

## 使用文件管理密钥

使用文件管理密钥意味着 APISIX 从本地文件系统中的文件读取密钥。这适用于以文件形式挂载到 APISIX 容器中的密钥，例如以卷的方式挂载的 Kubernetes Secret，而无需将其暴露为环境变量。

### 引用方式

```
$secret://file/$id/$key
```

- id：APISIX Secrets 资源 ID，需要与添加 APISIX Secrets 资源时指定的 ID 保持一致
- key：密钥文件相对于 `base_path` 的路径。可以包含 `/` 以引用子目录中的文件，但不能以 `/` 开头，也不能包含 `..` 路径段。

取到的值是文件的全部内容。由于大多数工具在写入文件时会添加换行符，末尾的一个换行符（`
` 或 `
`）会被去掉。

### 必需参数

| 名称      | 必选项 | 默认值 | 描述                               |
|-----------|--------|--------|------------------------------------|
| base_path | 是     |        | 存放密钥文件的目录的绝对路径。     |

APISIX 的 worker 进程需要有读取这些文件的权限。

### 示例：在 key-auth 插件中使用

将 Kubernetes Secret `jack` 挂载到 APISIX Pod 中，使其 `auth-key` 以文件 `/etc/apisix/secrets/jack/auth-key` 的形式存在：

```yaml
volumes:
  - name: jack
    secret:
      secretName: jack
containers:
  - name: apisix
    volumeMounts:
      - name: jack
        mountPath: /etc/apisix/secrets/jack
        readOnly: true
```

添加 APISIX Secrets 资源：

```shell
curl http://127.0.0.1:9180/apisix/admin/secrets/file/1 -H "X-API-KEY: $admin_key" -X PUT -d '
{
    "base_path": "/etc/apisix/secrets"
}'
```

在消费者中引用该文件：

```shell
curl http://127.0.0.1:9180/apisix/admin/consumers -H "X-API-KEY: $admin_key" -X PUT -d '
{
    "username": "jack",
    "plugins": {
        "key-auth": {
            "key": "$secret://file/1/jack/auth-key"
        }
    }
}'
```

与其他密钥管理服务一样，解析出的值会被缓存，参见 `config.yaml` 中的 `apisix.lru.secret`。挂载的 Secret 更新后，缓存过期时 APISIX 会读取到新的值，无需重启。
