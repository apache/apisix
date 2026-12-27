---
title: Customize Nginx configuration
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

The Nginx configuration used by APISIX is generated via the template file `apisix/cli/ngx_tpl.lua` and the parameters in `apisix/cli/config.lua` and `conf/config.yaml`.

You can take a look at the generated Nginx configuration in `conf/nginx.conf` after running `./bin/apisix start`.

If you want to customize the Nginx configuration, please read through the `nginx_config` in `conf/config.default.example`. You can override the default value in the `conf/config.yaml`. For instance, you can inject some snippets in the `conf/nginx.conf` via configuring the `xxx_snippet` entries:

```yaml
...
# put this in config.yaml:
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

Pay attention to the indent of `nginx_config` and sub indent of the sub entries, the incorrect indent may cause `./bin/apisix start` to fail to generate Nginx configuration in `conf/nginx.conf`.

## Accept request-header names that NGINX considers invalid

NGINX [ignores request headers with names it considers invalid](https://nginx.org/en/docs/http/ngx_http_core_module.html#ignore_invalid_headers) by default. A dot is invalid under this rule, so a header such as `X.Client.Version` can be discarded before APISIX Plugins or the Upstream receive it. `underscores_in_headers` affects underscores only and does not allow dots.

Prefer changing the client integration to use a conventional header name with letters, digits, and hyphens. This avoids parsing differences among proxies, security devices, APISIX, and Upstream applications.

If a fixed integration requires dotted header names, test the compatibility change in a non-production environment. Add the directive to the HTTP context:

```yaml
nginx_config:
    http_configuration_snippet: |
        ignore_invalid_headers off;
```

Validate the configuration and reload APISIX only if validation succeeds:

```shell
./bin/apisix test && ./bin/apisix reload
```

Confirm that `conf/nginx.conf` contains `ignore_invalid_headers off;`. Send the integration's real client request through the complete ingress path to a configured request-echo Upstream. Verify in the Upstream response or access log that the exact dotted header name and value were received. Reading an NGINX `$http_*` variable is not an equivalent test. A dotted name cannot be represented directly as a normal `$http_<name>` variable, and variable availability does not prove that the header was forwarded.

This directive affects every HTTP Route on the APISIX instance and broadens the accepted header syntax. Verify any load balancer or proxy before APISIX, review downstream parsing behavior, and monitor rejected or ambiguous requests after rollout. To roll back, remove the directive, test and reload APISIX, and repeat the Upstream verification.
