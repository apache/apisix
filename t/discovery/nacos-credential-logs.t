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
use t::APISIX 'no_plan';

repeat_each(1);
log_level('info');
no_root_location();

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }

    my $http_config = $block->http_config // <<_EOC_;
    server {
        listen 20997;

        location /nacos/v1/auth/login {
            content_by_lua_block {
                ngx.say('{"accessToken":"secret-token","tokenTtl":18000}')
            }
        }

        location /nacos/v1/ns/instance/list {
            return 502;
        }
    }
_EOC_

    $block->set_value("http_config", $http_config);
});

run_tests();

__DATA__

=== TEST 1: credentials stay out of the logs when the nacos host cannot be parsed
--- config
    location /t {
        content_by_lua_block {
            local client = require("apisix.discovery.nacos.client")

            local _, err = client.request("127.0.0.1:20997/nacos/v1/",
                "auth/login?username=nacos&password=secret-password", nil, "POST")
            ngx.say(err)

            local _, _, fetch_err = client.fetch_from_host("127.0.0.1:20997/nacos/v1/",
                "nacos", "secret-password",
                {{service_name = "svc", namespace_id = "public", group_name = "DEFAULT_GROUP"}})
            ngx.say(fetch_err)
        }
    }
--- response_body
bad uri: 127.0.0.1:20997/nacos/v1/auth/login
invalid nacos host: bad uri: 127.0.0.1:20997/nacos/v1/
--- no_error_log
secret-password



=== TEST 2: credentials stay out of the logs when a service fetch fails
--- config
    location /t {
        content_by_lua_block {
            local client = require("apisix.discovery.nacos.client")
            local _, _, err = client.fetch_from_host("http://127.0.0.1:20997/nacos/v1/",
                "nacos", "secret-password",
                {{service_name = "svc", namespace_id = "public", group_name = "DEFAULT_GROUP"}})
            ngx.say(err)
        }
    }
--- response_body
all nacos services fetch failed
--- error_log
request url:http://127.0.0.1:20997/nacos/v1/auth/login
request url:http://127.0.0.1:20997/nacos/v1/ns/instance/list
failed to fetch nacos service svc, namespace: public, group: DEFAULT_GROUP err:status = 502
--- no_error_log
secret-password
secret-token
