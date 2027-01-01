---
title: proxy-rewrite
keywords:
  - Apache APISIX
  - API Gateway
  - Plugin
  - Proxy Rewrite
  - proxy-rewrite
description: The proxy-rewrite Plugin offers options to rewrite requests that APISIX forwards to Upstream services. With this plugin, you can modify the HTTP methods, request destination Upstream addresses, request headers, and more.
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
  <link rel="canonical" href="https://docs.api7.ai/hub/proxy-rewrite" />
</head>

## Description

The `proxy-rewrite` Plugin offers options to rewrite requests that APISIX forwards to Upstream services. With this plugin, you can modify the HTTP methods, request destination Upstream addresses, request headers, and more.

## Attributes

| Name                        | Type          | Required | Default | Valid values                                                                                                                           | Description                                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
|-----------------------------|---------------|----------|---------|----------------------------------------------------------------------------------------------------------------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| uri                         | string        | False    |         |                                                                                                                                        |  New Upstream URI path. Value supports [NGINX variables](https://nginx.org/en/docs/http/ngx_http_core_module.html). For example, `$arg_name`.                                                                                                                                                                                                                                                                                                                       |
| method                      | string        | False    |         | ["GET", "POST", "PUT", "HEAD", "DELETE", "OPTIONS", "MKCOL", "COPY", "MOVE", "PROPFIND", "LOCK", "UNLOCK", "PATCH", "TRACE"] | HTTP method to rewrite requests to use.                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| regex_uri                   | array[string] | False    |         |                                                                                                                                        | Regular expressions used to match the URI path from client requests and compose a new Upstream URI path. When both `uri` and `regex_uri` are configured, `uri` has a higher priority. Provide one or more pattern-replacement pairs in a flat array. The Plugin evaluates pairs in order and applies the first match. For example, with `["^/test/(.*)/(.*)", "/$1-$2", "^/other/(.*)", "/other"]`, a request to `/test/user/agent` is rewritten to `/user-agent`, and a request to `/other/hello` is rewritten to `/other`. If no pattern matches, the Plugin keeps the current URI and continues proxying; it does not return an error or select another Route. |
| host                        | string        | False    |         |                                                                                                                                        | Set [`Host`](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Host) request header.                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| headers                     | object        | False    |         |                                                                                                                                   |   Header actions to be executed. Can be set to objects of action verbs `add`, `remove`, and/or `set`; or an object consisting of headers to be `set`. When multiple action verbs are configured, actions are executed in the order of `add`, `set`, and `remove`. For the same header, `set` overwrites values from `add`, and `remove` deletes the header after both operations.                |
| headers.add     | object   | False     |        |                 | Headers to append to requests. If a header is already present, its configured value is appended. A value can be a constant, one or more [NGINX variables](https://nginx.org/en/docs/http/ngx_http_core_module.html), or a `regex_uri` capture such as `$1-$2-$3`. A value can also be an array. Each element is resolved independently and appended as a separate header line in array order. Array values are supported in APISIX 3.18.0 and later. |
| headers.set     | object  | False     |        |                 | Headers to set on requests. If a header is already present, its value is overwritten. A value can be a constant, one or more [NGINX variables](https://nginx.org/en/docs/http/ngx_http_core_module.html), or a `regex_uri` capture such as `$1-$2-$3`. A value can also be an array. Each element is resolved independently, and the array replaces any existing value with separate header lines in array order. Array values are supported in APISIX 3.18.0 and later. Do not use this field to set `Host`. |
| headers.remove  | array[string]   | False     |        |                 | Headers to remove from requests.
| args | object | False | | | Non-empty object containing at least one of `add`, `set`, or `remove`. Operations run in the fixed order `add`, `set`, then `remove`, on the completed upstream query. |
| args.add | object | False | | | Non-empty map of non-empty parameter names to literal strings, numbers, or non-empty arrays of strings/numbers. Preserve existing values and append configured values without deduplication; create absent parameters. |
| args.set | object | False | | | Same value types as `args.add`. Replace all values for each configured name, or create the parameter if absent. Unlisted names are preserved. An empty string produces `name=`; it does not remove the parameter. |
| args.remove | array[string] | False | | | Non-empty array of non-empty parameter names. Remove all values for each name; absent names are ignored. |
| use_real_request_uri_unsafe | boolean       | False    | false   |                                                                                                                                        | If true, bypass URI normalization and allow for the full original request URI. Enabling this option is considered unsafe.         |

## Rewrite Query Parameters

Configure the following fragment in the Route's `plugins` object:

```json
{
  "proxy-rewrite": {
    "args": {
      "add": {"tag": ["b", "c"]},
      "set": {"page": "1"},
      "remove": ["token"]
    }
  }
}
```

For `/demo?tag=a&page=2&page=3&token=tmp`, the upstream receives parameters equivalent to `/demo?tag=a&tag=b&tag=c&page=1`.

Parameter names are case-sensitive and matched after URL decoding. Existing values for the same name retain their order; appended values follow in configuration array order. Setting an array replaces the entire existing value list. Arrays are encoded as repeated query parameters, not as JSON or comma-separated values. Different parameter names may be reordered, and the original percent-encoding representation is not preserved.

Values are literal: variables and templates are not expanded. Empty strings are allowed, but empty arrays, booleans, nulls, objects, and nested arrays are not supported as configured values. Existing bare parameters such as `flag` are retained when appending to them. Removal operates by name, not by value or array index.

Operations run after the existing URI rewriting logic and before header rewriting. A `set` for the same name overwrites `add`; `remove` wins over both. Omitting `args` preserves the existing URI handling without decoding and re-encoding the query.

## Examples

The examples below demonstrate how you can configure `proxy-rewrite` on a Route in different scenarios.

:::note

You can fetch the `admin_key` from `config.yaml` and save to an environment variable with the following command:

```bash
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
```

:::

### Rewrite Host Header

The following example demonstrates how you can modify the `Host` header in a request. Note that you should not use `headers.set` to set the `Host` header.

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "proxy-rewrite-route",
    "methods": ["GET"],
    "uri": "/headers",
    "plugins": {
      "proxy-rewrite": {
        "host": "myapisix.demo"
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

Send a request to `/headers` to check all the request headers sent to upstream:

```shell
curl "http://127.0.0.1:9080/headers"
```

You should see a response similar to the following:

```text
{
  "headers": {
    "Accept": "*/*",
    "Host": "myapisix.demo",
    "User-Agent": "curl/8.2.1",
    "X-Amzn-Trace-Id": "Root=1-64fef198-29da0970383150175bd2d76d",
    "X-Forwarded-Host": "127.0.0.1"
  }
}
```

### Rewrite URI And Set Headers

The following example rewrites the Upstream URI and sets request headers. A scalar value sets one header line, while an array sets repeated header lines in array order. Here, `X-Api-Engine` remains a scalar and `X-Api-Version` replaces any client value with two values.

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "proxy-rewrite-route",
    "methods": ["GET"],
    "uri": "/",
    "plugins": {
      "proxy-rewrite": {
        "uri": "/anything",
        "headers": {
          "set": {
            "X-Api-Version": [
              "v1",
              "v2"
            ],
            "X-Api-Engine": "apisix"
          }
        }
      }
    },
    "upstream": {
      "type": "roundrobin",
      "nodes": {
        "httpbingo.org:80": 1
      }
    }
  }'
```

Send a request to verify:

```shell
curl "http://127.0.0.1:9080/" -H "X-Api-Version: client"
```

You should see a response similar to the following:

```json
{
  "headers": {
    "X-Api-Engine": [
      "apisix"
    ],
    "X-Api-Version": [
      "v1",
      "v2"
    ]
  }
}
```

The Plugin sends two `X-Api-Version` header lines in the configured order. The incoming `client` value is absent because `headers.set` replaces existing values. The scalar `X-Api-Engine` configuration continues to set one header line.

### Rewrite URI And Append Headers

The following example rewrites the request Upstream URI and appends additional header values. If the same header is present in the client request, the Plugin preserves the incoming value and appends each configured array element as a separate header line in array order.

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "proxy-rewrite-route",
    "methods": ["GET"],
    "uri": "/",
    "plugins": {
      "proxy-rewrite": {
        "uri": "/anything",
        "headers": {
          "add": {
            "X-Api-Version": [
              "v1",
              "v2"
            ],
            "X-Api-Engine": "apisix"
          }
        }
      }
    },
    "upstream": {
      "type": "roundrobin",
      "nodes": {
        "httpbingo.org:80": 1
      }
    }
  }'
```

Send a request to verify:

```shell
curl "http://127.0.0.1:9080/" -H "X-Api-Version: client"
```

You should see a response similar to the following:

```json
{
  "headers": {
    "X-Api-Engine": [
      "apisix"
    ],
    "X-Api-Version": [
      "client",
      "v1",
      "v2"
    ]
  }
}
```

The incoming `client` value is preserved, followed by the configured `v1` and `v2` values. The scalar `X-Api-Engine` configuration adds one header line.

### Remove Existing Header

The following example demonstrates how you can remove an existing header `User-Agent`.

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "proxy-rewrite-route",
    "methods": ["GET"],
    "uri": "/headers",
    "plugins": {
      "proxy-rewrite": {
        "headers": {
          "remove":[
            "User-Agent"
          ]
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

Send a request to verify if the specified header is removed:

```shell
curl "http://127.0.0.1:9080/headers"
```

You should see a response similar to the following, where the `User-Agent` header is not present:

```text
{
  "headers": {
    "Accept": "*/*",
    "Host": "httpbin.org",
    "X-Amzn-Trace-Id": "Root=1-64fef302-07f2b13e0eb006ba776ad91d",
    "X-Forwarded-Host": "127.0.0.1"
  }
}
```

### Rewrite URI Using RegEx

The following example demonstrates how you can parse text from the original Upstream URI path and use them to compose a new Upstream URI path. In this example, APISIX is configured to forward all requests from `/test/user/agent` to `/user-agent`.

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "proxy-rewrite-route",
    "uri": "/test/*",
    "plugins": {
      "proxy-rewrite": {
        "regex_uri": ["^/test/(.*)/(.*)", "/$1-$2"]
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

Send a request to `/test/user/agent` to check if it is redirected to `/user-agent`:

```shell
curl "http://127.0.0.1:9080/test/user/agent"
```

You should see a response similar to the following:

```text
{
  "user-agent": "curl/8.2.1"
}
```

### Add URL Parameters

The following example demonstrates how you can add URL parameters to the request.

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "proxy-rewrite-route",
    "methods": ["GET"],
    "uri": "/get",
    "plugins": {
      "proxy-rewrite": {
        "uri": "/get?arg1=apisix&arg2=plugin"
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

Send a request to verify if the URL parameters are also forwarded to upstream:

```shell
curl "http://127.0.0.1:9080/get"
```

You should see a response similar to the following:

```text
{
  "args": {
    "arg1": "apisix",
    "arg2": "plugin"
  },
  "headers": {
    "Accept": "*/*",
    "Host": "127.0.0.1",
    "User-Agent": "curl/8.2.1",
    "X-Amzn-Trace-Id": "Root=1-64fef6dc-2b0e09591db7353a275cdae4",
    "X-Forwarded-Host": "127.0.0.1"
  },
  "origin": "127.0.0.1, 103.248.35.148",
  "url": "http://127.0.0.1/get?arg1=apisix&arg2=plugin"
}
```

### Rewrite HTTP Method

The following example demonstrates how you can rewrite a GET request into a POST request.

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "proxy-rewrite-route",
    "methods": ["GET"],
    "uri": "/get",
    "plugins": {
      "proxy-rewrite": {
        "uri": "/anything",
        "method":"POST"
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

Send a GET request to `/get` to verify if it is transformed into a POST request to `/anything`:

```shell
curl "http://127.0.0.1:9080/get"
```

You should see a response similar to the following:

```text
{
  "args": {},
  "data": "",
  "files": {},
  "form": {},
  "headers": {
    "Accept": "*/*",
    "Host": "127.0.0.1",
    "User-Agent": "curl/8.2.1",
    "X-Amzn-Trace-Id": "Root=1-64fef7de-0c63387645353998196317f2",
    "X-Forwarded-Host": "127.0.0.1"
  },
  "json": null,
  "method": "POST",
  "origin": "::1, 103.248.35.179",
  "url": "http://localhost/anything"
}
```

### Forward Consumer Names to Upstream

The following example demonstrates how you can forward the name of consumers who authenticates successfully to Upstream services. As an example, you will be using `key-auth` as the authentication method.

Create a Consumer `JohnDoe`:

```shell
curl "http://127.0.0.1:9180/apisix/admin/consumers" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "username": "JohnDoe"
  }'
```

Create `key-auth` credential for the Consumer:

```shell
curl "http://127.0.0.1:9180/apisix/admin/consumers/JohnDoe/credentials" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "cred-john-key-auth",
    "plugins": {
      "key-auth": {
        "key": "john-key"
      }
    }
  }'
```

Next, create a Route with key authentication enabled, configure `proxy-rewrite` to add Consumer name to the header, and remove the authentication key so that it is not visible to the Upstream service:

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "consumer-restricted-route",
    "uri": "/get",
    "plugins": {
      "key-auth": {},
      "proxy-rewrite": {
        "headers": {
          "set": {
            "X-Apisix-Consumer": "$consumer_name"
          },
          "remove": [ "Apikey" ]
        }
      }
    },
    "upstream" : {
      "nodes": {
        "httpbin.org":1
      }
    }
  }'
```

Send a request to the Route as Consumer `JohnDoe`:

```shell
curl -i "http://127.0.0.1:9080/get" -H 'apikey: john-key'
```

You should receive an `HTTP/1.1 200 OK` response with the following body:

```text
{
  "args": {},
  "headers": {
    "Accept": "*/*",
    "Host": "127.0.0.1",
    "User-Agent": "curl/8.4.0",
    "X-Amzn-Trace-Id": "Root=1-664b01a6-2163c0156ed4bff51d87d877",
    "X-Apisix-Consumer": "JohnDoe",
    "X-Forwarded-Host": "127.0.0.1"
  },
  "origin": "172.19.0.1, 203.12.12.12",
  "url": "http://127.0.0.1/get"
}
```

Send another request to the Route without the valid credential:

```shell
curl -i "http://127.0.0.1:9080/get"
```

You should receive an `HTTP/1.1 403 Forbidden` response.

### Dynamically Forward Requests in `radixtree_uri_with_parameter` Router Mode

The following example demonstrates how to extract part of the URL path using the `uri_param_*` variable and forward the value to the Upstream service in a new header. This example assumes that APISIX is operating in the `radixtree_uri_with_parameter` [router mode](../router-radixtree.md).

Create a Route as such:

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes" -X PUT \
  -H "X-API-KEY: ${admin_key}" \
  -d '{
    "id": "httpbin",
    "uri": "/anything/user/:user_id/profile",
    "plugins": {
      "proxy-rewrite": {
        "headers": {
          "set": {
            "X-User-Id": "$uri_param_user_id"
          }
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

`/anything/user/:user_id/profile` matches requests where `user_id` is a Route parameter. The Plugin is configured to assign the `user_id` parameter value to a new header `X-User-Id`.

Send a request to the Route:

```shell
curl "http://127.0.0.1:9080/anything/user/123/profile"
```

You should see a response similar to the following:

```text
{
  "args": {},
  "data": "",
  "files": {},
  "form": {},
  "headers": {
    "Accept": "*/*",
    "Host": "127.0.0.1",
    "User-Agent": "curl/8.6.0",
    "X-Amzn-Trace-Id": "Root=1-68873cf5-7248f64d19d607ea50aa9735",
    "X-Forwarded-Host": "127.0.0.1",
    "X-User-Id": "123"
  },
  ...
}
```

The Route parameter also accepts URL-encoded strings. For instance, if you send a request as such:

```shell
curl -i "http://127.0.0.1:9080/anything/user/123%20456/profile"
```

The user ID would be extracted as `123 456`:

```text
{
  "args": {},
  "data": "",
  "files": {},
  "form": {},
  "headers": {
    "Accept": "*/*",
    "Host": "127.0.0.1",
    "User-Agent": "curl/8.6.0",
    "X-Amzn-Trace-Id": "Root=1-68873d37-7634825b20d05dee3a852cb9",
    "X-Forwarded-Host": "127.0.0.1",
    "X-User-Id": "123 456"
  },
  ...
}
```
