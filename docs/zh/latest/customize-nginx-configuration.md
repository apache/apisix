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

## 接受 NGINX 判定为无效的请求头名称

NGINX 默认会[忽略名称被判定为无效的请求头](https://nginx.org/en/docs/http/ngx_http_core_module.html#ignore_invalid_headers)。点号不符合该规则，因此 `X.Client.Version` 等请求头可能在 APISIX 插件或上游收到请求前被丢弃。`underscores_in_headers` 只控制下划线，不能允许点号。

优先修改客户端集成，使用仅包含字母、数字和连字符的常规请求头名称。这样可以避免代理、安全设备、APISIX 和上游应用对请求头名称的解析不一致。

如果固定集成必须使用带点号的请求头，请先在非生产环境验证兼容配置。在 HTTP 上下文中添加以下指令：

```yaml
nginx_config:
    http_configuration_snippet: |
        ignore_invalid_headers off;
```

先验证配置，验证成功后再重新加载 APISIX：

```shell
./bin/apisix test && ./bin/apisix reload
```

确认 `conf/nginx.conf` 包含 `ignore_invalid_headers off;`。让集成所使用的真实客户端请求经过完整入口链路，到达已配置的请求回显上游。通过上游响应或访问日志确认已收到准确的带点号请求头名称和值。读取 NGINX `$http_*` 变量不能替代该验证。带点号的名称不能直接表示为常规 `$http_<name>` 变量，而且变量可用也不能证明请求头已经转发。

该指令会影响 APISIX 实例上的所有 HTTP 路由，并扩大允许的请求头语法。发布前需要验证 APISIX 前置的负载均衡器或代理，并检查下游解析行为；发布后应监控被拒绝或有歧义的请求。回滚时，删除该指令，测试并重新加载 APISIX，然后再次验证上游行为。
