---
title: 自定义 Nginx 配置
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

APISIX 使用的 Nginx 配置是通过模板文件 `apisix/cli/ngx_tpl.lua` 以及 `apisix/cli/config.lua` 和`conf/config.yaml` 中的参数生成的。

在执行完 `./bin/apisix start`，你可以在 `conf/nginx.conf` 看到生成的 Nginx 配置文件。

如果你需要自定义 Nginx 配置，请阅读 `conf/config.default.example` 中的 `nginx_config`。你可以在 `conf/config.yaml` 中覆盖默认值。例如，你可以在 `conf/nginx.conf` 中通过配置 `xxx_snippet` 条目注入一些代码片段：

```yaml
...
# config.yaml 里面的内容
nginx_config:
    main_configuration_snippet: |
        daemon on;
    http_configuration_snippet: |
        server
        {
            listen 45651;
            server_name _;
            access_log off;

            location /ysec_status {
                req_status_show;
                allow 127.0.0.1;
                deny all;
            }
        }

        chunked_transfer_encoding on;

    http_server_configuration_snippet: |
        set $my "var";
    http_admin_configuration_snippet: |
        log_format admin "$request_time $pipe";
    http_end_configuration_snippet: |
        server_names_hash_bucket_size 128;
    stream_configuration_snippet: |
        tcp_nodelay off;
...
```

注意`nginx_config`及其子项的格式缩进，在执行`./bin/apisix start`时，错误的缩进将导致更新`conf/nginx.conf`文件失败。

## 允许使用 NGINX 默认忽略的请求头名称

默认情况下，NGINX 会[忽略名称不符合其规则的请求头](https://nginx.org/en/docs/http/ngx_http_core_module.html#ignore_invalid_headers)。这条规则不允许名称中出现点号，因此 `X.Client.Version` 这类请求头可能还没到达 APISIX 插件或上游服务就已被丢弃。`underscores_in_headers` 只决定是否允许使用下划线，对点号无效。

如果可以修改客户端，优先使用只含字母、数字和连字符的请求头名称，以避免代理、安全设备、APISIX 和上游应用对同一请求头的解析不一致。

如果现有客户端必须发送名称带点号的请求头，请先在非生产环境验证这一配置。在 HTTP 配置块中加入以下指令：

```yaml
nginx_config:
    http_configuration_snippet: |
        ignore_invalid_headers off;
```

检查配置，检查通过后再重新加载 APISIX：

```shell
./bin/apisix test && ./bin/apisix reload
```

确认 `conf/nginx.conf` 中有 `ignore_invalid_headers off;`。让客户端发出实际请求，经由完整的入口链路转发到已配置的、能够回显请求头的上游服务。查看上游响应或访问日志，确认收到的请求头名称和值与客户端发出的一致。带点号的名称无法直接表示为常规的 `$http_<name>` 变量。即使能读取到某个 NGINX `$http_*` 变量，也无法据此确认请求头已转发到上游。

启用此指令后，当前 APISIX 实例上的所有 HTTP 路由都会接受更多形式的请求头名称。上线前，请检查 APISIX 前面的负载均衡器或代理能否保留这些请求头，并验证下游组件如何解析它们。上线后，留意被拒绝或因解析方式不一致而产生歧义的请求。若需回滚，请删除该指令，检查配置并重新加载 APISIX，再次验证上游收到的请求头。
