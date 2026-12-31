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
BEGIN {
    if ($ENV{TEST_NGINX_CHECK_LEAK}) {
        $SkipReason = "unavailable for the hup tests";

    } else {
        $ENV{TEST_NGINX_USE_HUP} = 1;
        undef $ENV{TEST_NGINX_USE_STAP};
    }
}

use t::APISIX 'no_plan';

# Keep the histogram buckets unchanged across the HUP between observation and scrape.
our $custom_buckets_yaml = <<'EOF';
plugin_attr:
    prometheus:
        refresh_interval: 0.1
        default_buckets: [15, 55, 105, 205, 505]
EOF

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!defined $block->request) {
        $block->set_value("request", "GET /t");
    }

    if (!defined $block->yaml_config) {
        $block->set_value("yaml_config", <<'EOF');
plugin_attr:
    prometheus:
        refresh_interval: 0.1
EOF
    }
});

run_tests;

__DATA__

=== TEST 1: pre-create public API route
--- config
    location /t {
        content_by_lua_block {

            local t = require("lib.test_admin").test
            local code = t('/apisix/admin/routes/metrics',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "public-api": {}
                    },
                    "uri": "/apisix/prometheus/metrics"
                }]]
                )
            if code >= 300 then
                ngx.status = code
                return
            end
        }
    }



=== TEST 2: set route
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/10',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "prometheus": {}
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 3: client request
--- yaml_config
plugin_attr:
    prometheus:
        refresh_interval: 0.1
        metrics:
            bandwidth:
                extra_labels:
                    - upstream_addr: $upstream_addr
                    - upstream_status: $upstream_status
--- request
GET /hello



=== TEST 4: fetch the prometheus metric data
--- request
GET /apisix/prometheus/metrics
--- response_body eval
qr/apisix_bandwidth\{type="egress",route="10",service="",consumer="",node="127.0.0.1",request_type="traditional_http",request_llm_model="",llm_model="",upstream_addr="127.0.0.1:1980",upstream_status="200"\} \d+/



=== TEST 5: client request, label with nonexist ngx variable
--- yaml_config
plugin_attr:
    prometheus:
        refresh_interval: 0.1
        metrics:
            http_status:
                extra_labels:
                    - dummy: $dummy
--- request
GET /hello



=== TEST 6: fetch the prometheus metric data, with nonexist ngx variable
--- request
GET /apisix/prometheus/metrics
--- response_body eval
qr/apisix_http_status\{code="200",route="10",matched_uri="\/hello",matched_host="",service="",consumer="",node="127.0.0.1",request_type="traditional_http",request_llm_model="",llm_model="",response_source="[^"]*",dummy=""\} \d+/



=== TEST 7: set route
--- yaml_config eval: $::custom_buckets_yaml
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "plugins": {
                        "prometheus": {}
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello1"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- pipelined_requests eval
["GET /t", "GET /hello1"]
--- response_body eval
["passed\n", "hello1 world\n"]



=== TEST 8: fetch the custom latency buckets after reload
--- yaml_config eval: $::custom_buckets_yaml
--- request
GET /apisix/prometheus/metrics
--- response_body eval
my $labels = 'type="upstream",route="1",service="",consumer="",node="127.0.0.1",request_type="traditional_http",request_llm_model="",llm_model=""';
qr/^apisix_http_latency_bucket\{\Q$labels\E,le="15"\} [01]
apisix_http_latency_bucket\{\Q$labels\E,le="55"\} [01]
apisix_http_latency_bucket\{\Q$labels\E,le="105"\} [01]
apisix_http_latency_bucket\{\Q$labels\E,le="205"\} [01]
apisix_http_latency_bucket\{\Q$labels\E,le="505"\} [01]
apisix_http_latency_bucket\{\Q$labels\E,le="\+Inf"\} 1
apisix_http_latency_count\{\Q$labels\E\} 1$/m



=== TEST 9: restoring the default buckets resets only the histogram
--- request
GET /apisix/prometheus/metrics
--- response_body eval
qr/\A
   (?!.*^apisix_http_latency_(?:bucket|count|sum)\{type="[^"]+",route="1",)
   (?=.*^apisix_http_status\{code="200",route="1",matched_uri="\/hello1",[^\n]*\}[ ]1$)/msx



=== TEST 10: set sys plugins
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/9',
                 ngx.HTTP_PUT,
                 [[{
                        "methods": ["GET"],
                        "plugins": {
                            "prometheus": {},
                            "syslog": {
                                "host": "127.0.0.1",
                                "include_req_body": false,
                                "max_retry_times": 1,
                                "tls": false,
                                "retry_interval": 1,
                                "batch_max_size": 1000,
                                "buffer_duration": 60,
                                "port": 1000,
                                "name": "sys-logger",
                                "flush_limit": 4096,
                                "sock_type": "tcp",
                                "timeout": 3,
                                "drop_limit": 1048576,
                                "pool_size": 5
                            }
                        },
                        "upstream": {
                            "nodes": {
                                "127.0.0.1:1980": 1
                            },
                            "type": "roundrobin"
                        },
                        "uri": "/batch-process-metrics"
                }]]
                )
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed
--- no_error_log
[error]



=== TEST 11: remove prometheus -> reload -> send batch request -> add prometheus for next tests
--- yaml_config
deployment:
  role: traditional
  role_traditional:
    config_provider: etcd
  admin:
    admin_key: null
apisix:
  node_listen: 1984
plugins:
  - example-plugin
plugin_attr:
  prometheus:
    refresh_interval: 0.1
  example-plugin:
    val: 1
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, _, org_body = t('/v1/plugins/reload', ngx.HTTP_PUT)
            local code, body = t('/batch-process-metrics', ngx.HTTP_GET)

            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_code: 404
--- response_body_like eval
qr/404 Not Found/



=== TEST 12: fetch prometheus metrics -> batch_process_entries metrics should not be present
--- yaml_config
deployment:
  role: traditional
  role_traditional:
    config_provider: etcd
  admin:
    admin_key: null
apisix:
  node_listen: 1984
plugins:
  - prometheus
  - public-api
--- request
GET /apisix/prometheus/metrics
--- error_code: 200
--- response_body_unlike eval
qr/apisix_batch_process_entries\{name="sys-logger",route_id="9",server_addr="127.0.0.1"\} \d+/



=== TEST 13: hit batch-process-metrics with prometheus enabled from TEST 12
--- request
GET /batch-process-metrics
--- error_code: 404



=== TEST 14: batch_process_entries metrics should be present now
The previous worker may already have flushed its single entry on reload.
--- request
GET /apisix/prometheus/metrics
--- error_code: 200
--- response_body_like eval
qr/^apisix_batch_process_entries\{name="sys-logger",route_id="9",server_addr="127\.0\.0\.1"\} [01]$/m



=== TEST 15: node_info metric contains the current apisix version
--- request
GET /apisix/prometheus/metrics
--- error_code: 200
--- response_body_like eval
qr/apisix_node_info\{hostname="[^"]+",version="\d+\.\d+\.\d+"\} \d+/



=== TEST 16: verify no errors when prometheus is enabled in both http and stream subsystems
--- yaml_config
deployment:
  admin:
    admin_key: null
apisix:
  node_listen: 1984
  proxy_mode: http&stream
  stream_proxy:
    tcp:
      - addr: 9100
    udp:
      - 9200
plugins:
  - prometheus
  - public-api
stream_plugins:
  - prometheus
plugin_attr:
  prometheus:
    refresh_interval: 0.1
--- request
GET /apisix/prometheus/metrics
--- error_code: 200
