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

## Description

Secrets refer to any sensitive information required during the running process of APISIX, which may be part of the core configuration (such as the etcd's password), cryptographic material or some sensitive information in the plugin. Common types of Secrets in APISIX include:

- username, the password for some components (etcd, Redis, Kafka, etc.)
- the public certificate, private key and ca certificates
- API key
- Sensitive plugin configuration fields, typically used for authentication, hashing, signing, or encryption

APISIX Secret allows APISIX to retrieve values from external secret managers such as HashiCorp Vault instead of storing those values directly in resource configuration. Connection credentials can still be configured as literal values. Where supported, use environment-variable references; for GCP, use `auth_file` when the service-account key should not be embedded in resource configuration.

Its working principle is shown in the figure:
![secret](../../../assets/images/secret.png)

APISIX currently supports storing secrets in the following ways:

- [Environment Variables](#use-environment-variables-to-manage-secrets)
- [HashiCorp Vault](#use-hashicorp-vault-to-manage-secrets)
- [AWS Secrets Manager](#use-aws-secrets-manager-to-manage-secrets)
- [GCP Secrets Manager](#use-gcp-secrets-manager-to-manage-secrets)
- [Files](#use-files-to-manage-secrets)

You can use APISIX Secret functions by specifying format variables in the consumer configuration or the plugin configuration of any plugin, as well as in SSL certificate configurations.

### Supported scope

Secret references (`$secret://...`, `$env://...`, `$ENV://...`) can be used in the following contexts:

- **Plugin configurations**: Any string field in any plugin configuration. Secret references are automatically resolved at runtime in `plugin.filter()` before the plugin executes.
- **SSL certificates**: The `cert`, `key`, `certs`, and `keys` fields in SSL resources. Secret references are resolved during TLS handshake, including stream (L4) TLS mode. The certificates and keys of an SSL resource are fetched, cached and refreshed together, so a handshake never pairs a certificate with a key from another version of the secret. Keep a certificate and its key in the same secret (the same Vault path, or the same AWS or GCP secret) so that both are read in one request when the secret is rotated. If any of them cannot be resolved when a handshake fetches them, the TLS handshake fails, and the failure is cached for `apisix.lru.secret.neg_ttl` (60 seconds by default). Once fetched, they are refreshed in the background when their cache TTL expires, and handshakes keep using the previous certificates and keys while a background refresh fails. A change to a `/secrets` resource they reference (in standalone mode, to any `/secrets` resource), or the eviction of the cached entry, makes the next handshake fetch them again, so that handshake fails if they cannot be resolved at that moment.
- **Consumer auth configurations**: Any string field in a Consumer or Credential authentication plugin configuration. APISIX skips an entry if a reference in its authentication configuration cannot be resolved. When that happens while APISIX builds the lookup table of the credentials of a plugin, APISIX builds the table again in the background without a configuration change: the first time after 1 second, then after twice as long each time an entry still cannot be resolved, up to 60 seconds. Requests keep using the current table meanwhile.

Two kinds of resolution read each secret they reference once (the same Vault path, GCP secret, or AWS secret referenced as `$secret_id:$key`): the certificates and keys of an SSL resource, and the credentials of all consumers when APISIX builds their lookup table. Other references, such as those in plugin configurations, are resolved one at a time through the `apisix.lru.secret` cache, so two references to one secret that are not cached yet read it twice. When a consumer lookup table is built, a read that fails is tried once more by the next reference to the same secret, and a second failure is kept until the build ends. Concurrent reads of the same secret in a worker wait for one request to it. No read result is kept once the read finishes, so a value changed in the secret manager is picked up by the next read.

For `key-auth` (`key`), `basic-auth` (`username`), `hmac-auth` (`key_id`), and `jwt-auth` (`key`), APISIX indexes literal lookup keys. For example, when all `basic-auth` usernames are literal, APISIX looks up the username first and resolves the matching password through the Secret cache. An unknown username does not trigger a password lookup. If any lookup key for a plugin is a Secret reference, APISIX resolves references when building that plugin's full lookup table.

:::tip

When a configuration field uses a secret reference like `$secret://...` or `$env://...`, schema validation constraints (such as `enum`, `pattern`, `minLength`, `maxLength`) on that field are automatically bypassed during configuration loading. The resolved value is used directly at runtime without re-validation against the schema — ensure your secret values are valid for the target field.

This applies to configuration only. Runtime data checked by plugins, such as the request body and headers checked by `request-validation`, must meet every schema constraint, including values that start with `$secret://` or `$env://`.

:::

:::note

If a key-value pair `key: "$ENV://ABC"` is configured in APISIX and the value of `$ENV://ABC` is unassigned in the environment variable, `$ENV://ABC` will be interpreted as a string literal, instead of `nil`.

When a reference cannot be resolved, the resolver keeps the literal reference string and logs an error such as `failed to resolve secret reference: $secret://vault/1/foo/bar, field: password`. Consumer authentication skips entries that still contain references. Check the error log if a plugin behaves as if its credential were wrong.

:::

### Caching

Resolved references are cached in each worker (see `apisix.lru.secret` in `config.yaml`). When the configuration is stored in etcd, a cached `$secret://` reference depends on the secret resource it points to (`<manager>/<id>`) and its `modifiedIndex`: updating or deleting a secret resource re-resolves only the references to that resource, and adding a secret resource does not touch the cached references. An update is treated as a change even if the content is the same. In standalone mode, where a secret resource can be removed and added again with the same explicit `modifiedIndex`, the cached references depend on the whole set of secret resources, so any change to them, including every reload of `apisix.yaml`, resolves all references again.

## Use environment variables to manage secrets

Using environment variables to manage secrets means that you can save key information in environment variables, and refer to environment variables through variables in a specific format when configuring plugins. APISIX supports referencing system environment variables and environment variables configured through the Nginx `env` directive.

### Usage

```
$ENV://$env_name/$sub_key
```

- env_name: environment variable name
- sub_key: get the value of a property when the value of the environment variable is a JSON string

 If the value of the environment variable is of type string, such as:

```
export JACK_AUTH_KEY=abc
```

It can be referenced as follows:

```
$ENV://JACK_AUTH_KEY
```

If the value of the environment variable is a JSON string like:

```
export JACK={"auth-key":"abc","openid-key": "def"}
```

It can be referenced as follows:

```
# Get the auth-key of the environment variable JACK
$ENV://JACK/auth-key

# Get the openid-key of the environment variable JACK
$ENV://JACK/openid-key
```

### Example: use in key-auth plugin

Step 1: Create environment variables before the APISIX instance starts

```
export JACK_AUTH_KEY=abc
```

Step 2: Reference the environment variable in the `key-auth` plugin

:::note
You can fetch the `admin_key` from `config.yaml` and save to an environment variable with the following command:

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

Through the above steps, the `key` configuration in the `key-auth` plugin can be saved in the environment variable instead of being displayed in plain text when configuring the plugin.

## Use HashiCorp Vault to manage secrets

Using HashiCorp Vault to manage secrets means that you can store secrets information in the Vault service and refer to it through variables in a specific format when configuring plugins. APISIX currently supports [Vault KV engine version V1](https://developer.hashicorp.com/vault/docs/secrets/kv/kv-v1).

### Usage

```
$secret://$manager/$id/$secret_name/$key
```

- manager: secrets management service, could be the HashiCorp Vault, AWS, etc.
- id: APISIX Secrets resource ID, which needs to be consistent with the one specified when adding the APISIX Secrets resource
- secret_name: the secret name in the secrets management service
- key: the key corresponding to the secret in the secrets management service

### Example: use in key-auth plugin

Step 1: Create the corresponding key in the Vault, you can use the following command:

```shell
vault kv put apisix/jack auth-key=value
```

Step 2: Add APISIX Secrets resources through the Admin API, configure the Vault address and other connection information:

```shell
curl http://127.0.0.1:9180/apisix/admin/secrets/vault/1 \
-H "X-API-KEY: $admin_key" -X PUT -d '
{
    "uri": "https://127.0.0.1:8200"，
    "prefix": "apisix",
    "token": "root"
}'
```

If you use APISIX Standalone mode, you can add the following configuration in `apisix.yaml` configuration file:

```yaml
secrets:
  - id: vault/1
    prefix: apisix
    token: root
    uri: 127.0.0.1:8200
```

:::tip

It now supports the use of the [`namespace` field](../admin-api.md#request-body-parameters-11) to set the multi-tenant namespace concepts supported by [HashiCorp Vault Enterprise](https://developer.hashicorp.com/vault/docs/enterprise/namespaces#vault-api-and-namespaces) and HCP Vault.

:::

Step 3: Reference the APISIX Secrets resource in the `key-auth` plugin and fill in the key information:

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

Through the above two steps, when the user request hits the `key-auth` plugin, the real value of the key in the Vault will be obtained through the APISIX Secret component.

## Use AWS Secrets Manager to manage secrets

Managing secrets with AWS Secrets Manager is a secure and convenient way to store and manage sensitive information. This method allows you to save secret information in AWS Secrets Manager and reference these secrets in a specific format when configuring APISIX plugins.

APISIX currently supports two authentication methods: using [long-term credentials](https://docs.aws.amazon.com/sdkref/latest/guide/access-iam-users.html) and [short-term credentials](https://docs.aws.amazon.com/sdkref/latest/guide/access-temp-idc.html).

### Usage

```
$secret://$manager/$id/$secret_name/$key
```

- manager: secrets management service, could be the HashiCorp Vault, AWS, etc.
- id: APISIX Secrets resource ID, which needs to be consistent with the one specified when adding the APISIX Secrets resource
- secret_name: the secret name in the secrets management service
- key: get the value of a property when the value of the secret is a JSON string

Note that the secret name in AWS Secrets Manager may itself contain slashes (e.g. `john/secret`), which makes the boundary between `secret_name` and `key` ambiguous. APISIX resolves the reference by trying the longest possible secret name first: it treats the whole remaining path as the secret name, and on `ResourceNotFoundException` it moves path segments from the right into the `key` position until the lookup succeeds. For example, `$secret://aws/1/john/secret/john-key-auth` tries the secret named `john/secret/john-key-auth` first, then the secret `john/secret` with key `john-key-auth`, and finally the secret `john` with key `secret/john-key-auth`. When multiple interpretations exist, the longest matching secret name takes precedence.

For a secret whose value is a JSON object, the recommended form separates the key with a colon, as in Amazon ECS `valueFrom` and CloudFormation dynamic references:

```
$secret://aws/$id/$secret_id:$key
```

A secret name cannot contain a colon, so the reference is not ambiguous: APISIX reads the secret `$secret_id` and returns its `$key`, without trying other secret names. In the resolutions that read each secret once, the keys of one secret therefore cost one read. For example, `$secret://aws/1/john/secret:john-key-auth` reads the secret `john/secret`. `$secret_id` can also be the ARN of the secret, for example `$secret://aws/1/arn:aws:secretsmanager:us-east-1:123456789012:secret:john/secret-AbCdEf:john-key-auth`. In `$key`, a colon is written as `%3A` and a percent sign as `%25`; other `%XX` sequences are decoded too, and `+` is kept as it is. A reference that starts with `arn:` is read as an ARN, so a secret named `arn` is referenced in the `$secret_name/$key` form instead, for example `arn/user`. Any colon in the part after the Secrets resource ID selects this form, so a JSON key whose name contains a colon cannot be referenced in the `$secret_name/$key` form either.

Before upgrading, check the AWS references that contain a colon after the Secrets resource ID. Such a reference used to fall back to a JSON key containing the colon when no secret had the full name. For example, `$secret://aws/1/creds/user:alice` could read the key `user:alice` of the secret `creds`; it now reads the key `alice` of the secret `creds/user`. To keep the old meaning, write the key in this form with the colon escaped: `$secret://aws/1/creds:user%3Aalice`. A key that contains a literal `%`, such as `50%`, is written as `50%25`.

### Required Parameters

| Name | Required | Default Value | Description |
| --- | --- | --- | --- |
| access_key_id | True |  | AWS Access Key ID |
| secret_access_key | True |  | AWS Secret Access Key |
| session_token | False |  | Temporary access credential information |
| region | False | us-east-1 | AWS Region |
| endpoint_url | False | https://secretsmanager.{region}.amazonaws.com | AWS Secret Manager URL |

### Example: use in key-auth plugin

Here, we use the key-auth plugin as an example to demonstrate how to manage secrets through AWS Secrets Manager.

Step 1: Create the corresponding key in the AWS secrets manager. Here, [localstack](https://www.localstack.cloud/) is used for as the example environment, and you can use the following command:

```shell
docker exec -i localstack sh -c "awslocal secretsmanager create-secret --name jack --description 'APISIX Secret' --secret-string '{\"auth-key\":\"value\"}'"
```

Step 2: Add APISIX Secrets resources through the Admin API, configure the connection information such as the address of AWS Secrets Manager.

You can store the critical key information in environment variables to ensure the configuration information is secure, and reference it where it is used:

```shell
export AWS_ACCESS_KEY_ID=<access_key_id>
export AWS_SECRET_ACCESS_KEY=<secrets_access_key>
export AWS_SESSION_TOKEN=<token>
export AWS_REGION=<aws-region>
```

Alternatively, you can also specify all the information directly in the configuration:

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

If you use APISIX Standalone mode, you can add the following configuration in `apisix.yaml` configuration file:

```yaml
secrets:
  - id: aws/1
    endpoint_url: http://127.0.0.1:4566
    region: us-east-1
    access_key_id: access
    secret_access_key: secret
    session_token: token
```

Step 3: Reference the APISIX Secrets resource in the `key-auth` plugin and fill in the key information:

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

Through the above two steps, when the user request hits the `key-auth` plugin, the real value of the key in the Vault will be obtained through the APISIX Secret component.

### Verification

You can verify this with the following command:

```shell
#Replace the following your_route with the actual route path.
curl -i http://127.0.0.1:9080/your_route -H 'apikey: value'
```

This will verify whether the `key-auth` plugin is correctly using the key from AWS Secrets Manager.

## Use GCP Secrets Manager to manage secrets

Using the GCP Secrets Manager to manage secrets means you can store the secret information in the GCP service, and reference it using a specific format of variables when configuring plugins. APISIX currently supports integration with the GCP Secrets Manager, and the supported authentication method is [OAuth 2.0](https://developers.google.com/identity/protocols/oauth2).

### Reference Format

```
$secret://$manager/$id/$secret_name/$key
```

The reference format is the same as before:

- manager: secrets management service, could be the HashiCorp Vault, AWS, GCP etc.
- id: APISIX Secrets resource ID, which needs to be consistent with the one specified when adding the APISIX Secrets resource
- secret_name: the secret name in the secrets management service
- key: get the value of a property when the value of the secret is a JSON string

### Required Parameters

| Name                    | Required | Default                                                                                                                                                                                              | Description                                                                                                                                                        |
|-------------------------|----------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| auth_config             | True     |                                                                                                                                                                                                      | Either `auth_config` or `auth_file` must be provided.                                                                                                              |
| auth_config.client_email | True     |                                                                                                                                                                                                    | Email address of the Google Cloud service account.                                                                                                                   |
| auth_config.private_key | True     |                                                                                                                                                                                                      | Private key of the Google Cloud service account.                                                                                                                   |
| auth_config.project_id  | True     |                                                                                                                                                                                                      | Project ID in the Google Cloud service account.                                                                                                                    |
| auth_config.token_uri   | False    | https://oauth2.googleapis.com/token                                                                                                                                                                    | Token URI of the Google Cloud service account.                                                                                                                     |
| auth_config.entries_uri | False    | https://secretmanager.googleapis.com/v1                                                                                                                                                      | 	The API access endpoint for the Google Secrets Manager.                                                                                                                                |
| auth_config.scope      | False    | https://www.googleapis.com/auth/cloud-platform | Access scopes of the Google Cloud service account. See [OAuth 2.0 Scopes for Google APIs](https://developers.google.com/identity/protocols/oauth2/scopes) |
| auth_file               | True     |                                                                                                                                                                                                      | Path to the Google Cloud service account authentication JSON file. Either `auth_config` or `auth_file` must be provided.                                           |
| ssl_verify              | False    | true                                                                                                                                                                                                 | When set to `true`, enables SSL verification as mentioned in [OpenResty docs](https://github.com/openresty/lua-nginx-module#tcpsocksslhandshake).                  |

You need to configure the corresponding authentication parameters, or specify the authentication file through auth_file, where the content of auth_file is in JSON format.

### Example

Here is a correct configuration example:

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

## Use files to manage secrets

Using files to manage secrets means APISIX reads the secret from a file on the local file system. This fits secrets that are mounted into the APISIX container as files, such as a Kubernetes Secret mounted as a volume, without exposing them as environment variables.

### Reference Format

```
$secret://file/$id/$key
```

- id: APISIX Secrets resource ID, which needs to be consistent with the one specified when adding the APISIX Secrets resource
- key: path of the secret file, relative to `base_path`. It can contain `/` for files in subdirectories, but must not start with `/` or contain `..` segments.

The value is the whole content of the file. A single trailing newline (`
` or `
`) is removed, since most tools add one when writing a file.

### Required Parameters

| Name      | Required | Default | Description                                                     |
|-----------|----------|---------|-----------------------------------------------------------------|
| base_path | True     |         | Absolute path of the directory that holds the secret files.     |

The files must be readable by the APISIX worker processes.

### Example: use in key-auth plugin

Mount the Kubernetes Secret `jack` into the APISIX pod, so that its key `auth-key` is available as the file `/etc/apisix/secrets/jack/auth-key`:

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

Add the APISIX Secrets resource:

```shell
curl http://127.0.0.1:9180/apisix/admin/secrets/file/1 -H "X-API-KEY: $admin_key" -X PUT -d '
{
    "base_path": "/etc/apisix/secrets"
}'
```

Reference the file in the consumer:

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

Resolved values are cached like the values from other secret managers, see `apisix.lru.secret` in `config.yaml`. When the mounted Secret is updated, APISIX picks up the new value once the cached one expires, without a restart.
