---
title: gRPC Transcoding (grpc-transcode)
keywords:
  - Apache APISIX
  - API Gateway
  - Plugin
  - gRPC Transcode
  - grpc-transcode
description: The grpc-transcode Plugin transforms between HTTP requests and gRPC requests, as well as their corresponding responses.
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
  <link rel="canonical" href="https://docs.api7.ai/hub/grpc-transcode" />
</head>

## Description

The `grpc-transcode` Plugin transforms between HTTP requests and gRPC requests, as well as their corresponding responses.

With this Plugin enabled, APISIX accepts an HTTP request from the client, transcodes and forwards it to an upstream gRPC service. When APISIX receives the gRPC response, it will transform the response back to an HTTP response and send it to the client.

By default, the Plugin keeps its original JSON mapping: field names as written in the `.proto` file and values as decoded by [lua-protobuf](https://github.com/starwing/lua-protobuf). Set `protojson` to `true` to map requests and responses with the [ProtoJSON](https://protobuf.dev/programming-guides/json/) rules that other gRPC transcoders use. See [ProtoJSON mapping](#protojson-mapping).

## Attributes

| Name                 | Type                                                   | Required | Default                                                                     | Description                                                                                                                                                                                                               |
|----------------------|--------------------------------------------------------|----------|-----------------------------------------------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| proto_id             | string/integer                                         | True     |                                                                             | ID of the proto resource, which contains the protocol buffer definitions.                                                                                                                                                 |
| service              | string                                                 | True     |                                                                             | Name of the gRPC service.                                                                                                                                                                                                 |
| method               | string                                                 | True     |                                                                             | Method name of the gRPC service.                                                                                                                                                                                          |
| deadline             | number                                                 | False    | 0                                                                           | Deadline for the gRPC service in ms. This is the time APISIX will wait for a gRPC call to complete.                                                                                                                       |
| pb_option            | array[string([pb_option_def](#options-for-pb_option))] | False    | `["enum_as_name","int64_as_number","auto_default_values","disable_hooks"]`  | Encoder and decoder [options](https://github.com/starwing/lua-protobuf?tab=readme-ov-file#options).                                                                                                                       |
| show_status_in_body  | boolean                                                | False    | false                                                                       | If `true`, display the parsed `grpc-status-details-bin` in the response body.                                                                                                                                             |
| status_detail_type   | string                                                 | False    |                                                                             | The message type corresponding to the [details](https://github.com/googleapis/googleapis/blob/master/google/rpc/status.proto#L46) part of `grpc-status-details-bin`. If not specified, the error message will not be decoded. |
| protojson | boolean | False | false | If `true`, map requests and responses with the ProtoJSON rules. See [ProtoJSON mapping](#protojson-mapping). |
| any_empty_format | string | False | `spec` | Output for a `google.protobuf.Any` that holds `google.protobuf.Empty` when `protojson` is `true`: `spec` omits `value`, `go` writes `"value": {}` as Go `protojson` does. Requests accept both forms. |
| error_response_format | string | False | `legacy` | Shape of the error body when `show_status_in_body` is `true`: `legacy` is `{"error": {"code": ..., "message": ...}}`, `flat` is `{"code": ..., "message": ...}`. |
| max_req_body_size | integer | False | 67108864 | Maximum request body size in bytes read for transcoding (including JSON and POST form bodies). Larger bodies are rejected with `413`; the default is 64 MiB. |
| max_resp_body_size | integer | False | 67108864 | Maximum response body size in bytes buffered into memory for transcoding. Larger responses are rejected with `502` when the upstream sends `Content-Length`, otherwise the response is aborted. |

### Options for pb_option

| Type            | Valid values                                                                              |
|-----------------|-------------------------------------------------------------------------------------------|
| enum as result  | `enum_as_name`, `enum_as_value`                                                           |
| int64 as result | `int64_as_number`, `int64_as_string`, `int64_as_hexstring`                                |
| default values  | `auto_default_values`, `no_default_values`, `use_default_values`, `use_default_metatable` |
| hooks           | `enable_hooks`, `disable_hooks`                                                           |

## ProtoJSON mapping

When `protojson` is `true`, the Plugin follows the [ProtoJSON](https://protobuf.dev/programming-guides/json/) mapping in both directions:

* Responses use the `json_name` of each field (lowerCamelCase unless the `.proto` file sets another name). Requests accept both the `json_name` and the original field name, and ignore unknown fields. A field set under both names is rejected.
* 64-bit integers are strings in responses. Requests accept strings, and numbers up to 2^53.
* 32-bit integers are numbers. Requests also accept numbers written as strings.
* Enums are names in responses. Requests accept names and numbers.
* `bytes` are base64 strings.
* `float` and `double` special values are `"NaN"`, `"Infinity"` and `"-Infinity"`. Requests also accept numbers written as strings.
* Request values must match the field type. A fraction or an out-of-range value for a 32-bit integer, enum or `float` field, a value of another JSON type, and more than one member of a `oneof` are rejected with `400`.
* Well-known types use their JSON forms: `Timestamp` as an RFC 3339 string, `Duration` as `"1.5s"`, `FieldMask` as `"fieldA,fieldB.subField"`, wrappers as the wrapped value, `Struct`, `Value` and `ListValue` as plain JSON, and `Any` as the embedded message with an `@type` field (a well-known type goes into a `value` field).
* Proto3 fields without presence tracking are omitted when they hold their default value, as are empty repeated and map fields. Fields with presence (`optional`, `oneof` members, message fields and proto2 fields) are kept even when they hold a default value.
* The 64-bit integer, enum and default value options of `pb_option` do not apply.

Requests with `Content-Type: application/json` are read from the JSON body for every method except `GET` and `HEAD`, and invalid JSON is rejected with `400`. Other requests are read from form arguments (`POST` with `application/x-www-form-urlencoded`) or from the query string, where `bool` fields and enum numbers also accept their string forms.

The following table compares the two modes:

| Value | `protojson: false` | `protojson: true` |
|-------|--------------------|-------------------|
| Field `user_id` | `"user_id"` | `"userId"`, requests accept both |
| `int64` value `9007199254740993` | a number that loses precision, or `"#9007199254740993"` with `int64_as_string` | `"9007199254740993"` |
| `bytes` | raw string | base64 string |
| `google.protobuf.Timestamp` | `{"seconds": 1700000000, "nanos": 0}` | `"2023-11-14T22:13:20Z"` |
| `google.protobuf.Int32Value` | `{"value": 5}` | `5` |
| `int32` value `1.5` or `3000000000` | truncated or wrapped around | rejected with `400` |
| Empty repeated field | `[]` | omitted |
| Proto3 field with its default value | included, with the default `auto_default_values` | omitted |
| Invalid JSON request body | read from form arguments or the query string instead | rejected with `400` |

## Error responses

When the upstream returns a gRPC status other than `OK` in the response headers, the Plugin maps it to an HTTP status code. If `show_status_in_body` is `true`, the response body describes the error:

* With `protojson` set to `false`, the body contains the decoded `grpc-status-details-bin`. If it cannot be decoded, the body contains the error message and the error is logged.
* With `protojson` set to `true`, the body is always JSON. Status details of `status_detail_type` follow the ProtoJSON mapping, other details keep their `@type` and a base64 `value`. If the status details are missing or cannot be decoded, the body contains the `grpc-status` code and the decoded `grpc-message`.

Set `error_response_format` to `flat` to return `{"code": ..., "message": ...}` instead of wrapping it in `error`.

## Limitations

* The upstream response must consist of exactly one uncompressed gRPC message. Streaming RPCs are transcoded when they produce a single response message. A response with more messages, or with a compressed message, is aborted instead of being returned as broken JSON.
* Response headers are sent before the response body is transcoded, so a gRPC status that the upstream sends only in the trailers cannot change the HTTP status. If such a response carries no message, it is aborted.
* For gRPC-Web clients, use the [grpc-web](./grpc-web.md) Plugin.

## Examples

The examples below demonstrate how you can configure the `grpc-transcode` Plugin for different scenarios.

:::note

You can fetch the `admin_key` from `config.yaml` and save to an environment variable with the following command:

```bash
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
```

:::

The examples assume APISIX is running in the `apisix-quickstart-net` Docker network created by the quickstart script. Start the [example gRPC server](https://github.com/api7/grpc_server_example) in that network. The image digest pins the tested contents of tag `1.0.2`:

```shell
docker rm -f quickstart-grpc-example 2>/dev/null || true

docker run -d --rm \
  --name quickstart-grpc-example \
  --network apisix-quickstart-net \
  -p 50051:50051 \
  api7/grpc-server-example:1.0.2@sha256:9d822f5957724d2b9f668e81d5cd221e030a7155ac5558b56f1a07cb9e8cbbce
```

### Transform Between HTTP and gRPC Requests

This example stores a Protocol Buffer definition in APISIX and uses it to transform HTTP requests and gRPC responses with the `grpc-transcode` Plugin.

Create a proto resource to store the protobuf:

```shell
curl "http://127.0.0.1:9180/apisix/admin/protos/echo-proto" -H "X-API-KEY: $admin_key" -X PUT -d '
{
  "content": "syntax = \"proto3\";
  package echo;
  service EchoService {
    rpc Echo (EchoMsg) returns (EchoMsg);
  }
  message EchoMsg {
    string msg = 1;
  }"
}'
```

Create a Route with the `grpc-transcode` Plugin:

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes/grpc-transcode-route" -H "X-API-KEY: $admin_key" -X PUT -d '
{
  "methods": ["GET"],
  "uri": "/echo",
  "plugins": {
    "grpc-transcode": {
      "proto_id": "echo-proto",
      "service": "echo.EchoService",
      "method": "Echo"
    }
  },
  "upstream": {
    "scheme": "grpc",
    "type": "roundrobin",
    "nodes": {
      "quickstart-grpc-example:50051": 1
    }
  }
}'
```

To verify, send an HTTP request to the Route with parameters defined in `EchoMsg`:

```shell
curl "http://127.0.0.1:9080/echo?msg=Hello"
```

You should receive the following response:

```text
{"msg":"Hello"}
```

### Configure Protobuf with .pb File

The following example demonstrates how to configure protobuf with a `.pb` file and transform between HTTP and gRPC requests using the `grpc-transcode` Plugin.

If your proto file contains imports, or if you want to combine multiple proto files, you can generate a `.pb` file using the [protoc](https://google.github.io/proto-lens/installing-protoc.html) utility and use it in APISIX.

Save the protocol buffer definition to a file called `echo.proto`:

```proto title="echo.proto"
syntax = "proto3";

package echo;

service EchoService {
  rpc Echo (EchoMsg) returns (EchoMsg);
}

message EchoMsg {
  string msg = 1;
}
```

Generate the `.pb` file with the [protoc](https://google.github.io/proto-lens/installing-protoc.html) utility:

```shell
protoc --include_imports --descriptor_set_out=echo_proto.pb echo.proto
```

Convert the `.pb` file from binary to base64 and configure it in APISIX:

```shell
curl "http://127.0.0.1:9180/apisix/admin/protos/echo-proto" -H "X-API-KEY: $admin_key" -X PUT -d '
{
  "content" : "'"$(base64 < /path/to/echo_proto.pb | tr -d '\r\n')"'"
}'
```

Create a Route with the `grpc-transcode` Plugin:

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes/grpc-transcode-route" -H "X-API-KEY: $admin_key" -X PUT -d '
{
  "methods": ["GET"],
  "uri": "/echo",
  "plugins": {
    "grpc-transcode": {
      "proto_id": "echo-proto",
      "service": "echo.EchoService",
      "method": "Echo"
    }
  },
  "upstream": {
    "scheme": "grpc",
    "type": "roundrobin",
    "nodes": {
      "quickstart-grpc-example:50051": 1
    }
  }
}'
```

To verify, send an HTTP request to the Route:

```shell
curl "http://127.0.0.1:9080/echo?msg=Hello"
```

You should receive the following response:

```text
{"msg":"Hello"}
```

### Display Error Details in Response Body

The following example demonstrates how to configure the `grpc-transcode` Plugin to include the `grpc-status-details-bin` field in the response header for error reporting, when made available by the gRPC server; and decode the message to be displayed in the response body.

Create a proto resource to store the protobuf:

```shell
curl "http://127.0.0.1:9180/apisix/admin/protos/hello-proto" -H "X-API-KEY: $admin_key" -X PUT -d '
{
  "content": "syntax = \"proto3\";
  package helloworld;
  service Greeter {
    rpc GetErrResp (HelloRequest) returns (HelloReply) {}
  }
  message HelloRequest {
    string name = 1;
    repeated string items = 2;
  }
  message HelloReply {
    string message = 1;
    repeated string items = 2;
  }"
}'
```

Create a Route with the `grpc-transcode` Plugin and set `show_status_in_body` to `true`:

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes/grpc-transcode-route" -H "X-API-KEY: $admin_key" -X PUT -d '
{
  "uri": "/hello",
  "plugins": {
    "grpc-transcode": {
      "proto_id": "hello-proto",
      "service": "helloworld.Greeter",
      "method": "GetErrResp",
      "show_status_in_body": true
    }
  },
  "upstream": {
    "scheme": "grpc",
    "type": "roundrobin",
    "nodes": {
      "quickstart-grpc-example:50051": 1
    }
  }
}'
```

Send a request to the Route:

```shell
curl -i "http://127.0.0.1:9080/hello?name=world"
```

You should see an error response similar to the following:

```shell
HTTP/1.1 503 Service Temporarily Unavailable
Date: Wed, 21 Feb 2024 03:08:30 GMT
Content-Type: application/json
Transfer-Encoding: chunked
Connection: keep-alive
grpc-status: 14
grpc-message: Out of service
grpc-status-details-bin: CA4SDk91dCBvZiBzZXJ2aWNlGlcKKnR5cGUuZ29vZ2xlYXBpcy5jb20vaGVsbG93b3JsZC5FcnJvckRldGFpbBIpCAESHFRoZSBzZXJ2ZXIgaXMgb3V0IG9mIHNlcnZpY2UaB3NlcnZpY2U
Server: APISIX/3.8.0

{"error":{"message":"Out of service","code":14,"details":[{"value":"\b\u0001\u0012\u001cThe server is out of service\u001a\u0007service","type_url":"type.googleapis.com/helloworld.ErrorDetail"}]}}
```

Note that certain information is not fully decoded in the error response message.

To decode the message, update the protobuf definition to add the `ErrorDetail` message type:

```shell
curl "http://127.0.0.1:9180/apisix/admin/protos/hello-proto" -H "X-API-KEY: $admin_key" -X PUT -d '
{
  "content": "syntax = \"proto3\";
  package helloworld;
  service Greeter {
    rpc GetErrResp (HelloRequest) returns (HelloReply) {}
  }
  message HelloRequest {
    string name = 1;
    repeated string items = 2;
  }
  message HelloReply {
    string message = 1;
    repeated string items = 2;
  }
  message ErrorDetail {
    int64 code = 1;
    string message = 2;
    string type = 3;
  }"
}'
```

Update the Route to configure `status_detail_type`:

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes/grpc-transcode-route" -H "X-API-KEY: $admin_key" -X PUT -d '
{
  "uri": "/hello",
  "plugins": {
    "grpc-transcode": {
      "proto_id": "hello-proto",
      "service": "helloworld.Greeter",
      "method": "GetErrResp",
      "show_status_in_body": true,
      "status_detail_type": "helloworld.ErrorDetail"
    }
  },
  "upstream": {
    "scheme": "grpc",
    "type": "roundrobin",
    "nodes": {
      "quickstart-grpc-example:50051": 1
    }
  }
}'
```

Send another request to the Route:

```shell
curl -i "http://127.0.0.1:9080/hello?name=world"
```

You should see a response with error message fully decoded:

```shell
HTTP/1.1 503 Service Temporarily Unavailable
Date: Wed, 21 Feb 2024 03:11:43 GMT
Content-Type: application/json
Transfer-Encoding: chunked
Connection: keep-alive
grpc-status: 14
grpc-message: Out of service
grpc-status-details-bin: CA4SDk91dCBvZiBzZXJ2aWNlGlcKKnR5cGUuZ29vZ2xlYXBpcy5jb20vaGVsbG93b3JsZC5FcnJvckRldGFpbBIpCAESHFRoZSBzZXJ2ZXIgaXMgb3V0IG9mIHNlcnZpY2UaB3NlcnZpY2U
Server: APISIX/3.8.0

{"error":{"message":"Out of service","code":14,"details":[{"message":"The server is out of service","code":1,"type":"service"}]}}
```

### Configure Encoder/Decoder Options

The following example demonstrates how to configure encoder and decoder [options](https://github.com/starwing/lua-protobuf?tab=readme-ov-file#options) for the `grpc-transcode` Plugin. Specifically, you will apply the `int64_as_string` option to a method that performs an addition operation to observe its effect.

Create a proto resource to store the protobuf:

```shell
curl "http://127.0.0.1:9180/apisix/admin/protos/plus-proto" -H "X-API-KEY: $admin_key" -X PUT -d '
{
  "content": "syntax = \"proto3\";
  package helloworld;
  service Greeter {
    rpc Plus (PlusRequest) returns (PlusReply) {}
  }
  message PlusRequest {
    int64 a = 1;
    int64 b = 2;
  }
  message PlusReply {
    int64 result = 1;
  }"
}'
```

Create a Route with the `grpc-transcode` Plugin:

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes/grpc-transcode-route" -H "X-API-KEY: $admin_key" -X PUT -d '
{
  "uri": "/plus",
  "plugins": {
    "grpc-transcode": {
      "proto_id": "plus-proto",
      "service": "helloworld.Greeter",
      "method": "Plus"
    }
  },
  "upstream": {
    "scheme": "grpc",
    "type": "roundrobin",
    "nodes": {
      "quickstart-grpc-example:50051": 1
    }
  }
}'
```

Send a request to the Route:

```shell
curl "http://127.0.0.1:9080/plus?a=1237528374197491&b=1237528374197491"
```

You should see a response showing a sum of the two numbers:

```text
{"result":2.475056748395e+15}
```

Note that the result loses precision when returned as a number. Update the Route to use the `int64_as_string` option:

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes/grpc-transcode-route" -H "X-API-KEY: $admin_key" -X PUT -d '
{
  "uri": "/plus",
  "plugins": {
    "grpc-transcode": {
      "proto_id": "plus-proto",
      "service": "helloworld.Greeter",
      "method": "Plus",
      "pb_option":["int64_as_string"]
    }
  },
  "upstream": {
    "scheme": "grpc",
    "type": "roundrobin",
    "nodes": {
      "quickstart-grpc-example:50051": 1
    }
  }
}'
```

Send another request to the Route:

```shell
curl "http://127.0.0.1:9080/plus?a=1237528374197491&b=1237528374197491"
```

You should see a response showing a sum of the two numbers with full precision:

```text
{"result":"#2475056748394982"}
```

### Use ProtoJSON Mapping

The following example demonstrates how ProtoJSON mapping changes the response of the method from the previous example.

Update the Route to set `protojson` to `true`:

```shell
curl "http://127.0.0.1:9180/apisix/admin/routes/grpc-transcode-route" -H "X-API-KEY: $admin_key" -X PUT -d '
{
  "uri": "/plus",
  "plugins": {
    "grpc-transcode": {
      "proto_id": "plus-proto",
      "service": "helloworld.Greeter",
      "method": "Plus",
      "protojson": true
    }
  },
  "upstream": {
    "scheme": "grpc",
    "type": "roundrobin",
    "nodes": {
      "127.0.0.1:50051": 1
    }
  }
}'
```

Send a request with a JSON body:

```shell
curl "http://127.0.0.1:9080/plus" -H "Content-Type: application/json" -d '
{
  "a": "1237528374197491",
  "b": 1237528374197491
}'
```

You should see the sum as a decimal string with full precision:

```text
{"result":"2475056748394982"}
```
