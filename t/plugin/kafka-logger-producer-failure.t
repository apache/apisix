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
no_long_string();
no_root_location();

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }
});

run_tests;

__DATA__

=== TEST 1: log returns an error instead of indexing a nil producer
--- extra_init_by_lua
    local producer = require("resty.kafka.producer")
    producer.new = function(self, broker_list, broker_config, cluster_name)
        return nil, "mock connect failure"
    end
--- config
    location /t {
        content_by_lua_block {
            local plugin = require("apisix.plugins.kafka-logger")
            local conf = {
                kafka_topic = "test",
                broker_list = {["127.0.0.1"] = 9092},
                cluster_name = 1,
                timeout = 3,
                producer_type = "async",
                required_acks = 1,
                producer_batch_num = 200,
                producer_batch_size = 1048576,
                producer_max_buffering = 50000,
                producer_time_linger = 1,
                meta_refresh_interval = 30,
                api_version = 1,
                batch_max_size = 1,
                log_format = {foo = "bar"},
            }
            local ctx = {
                conf_type = "route",
                conf_id = "1",
                conf_version = 1,
                var = {
                    route_id = "1",
                    server_addr = "127.0.0.1",
                },
            }

            local ok, res, err = pcall(plugin.log, conf, ctx)
            ngx.say("pcall_ok=", tostring(ok))
            ngx.say("result=", tostring(res))
            ngx.say("err=", tostring(err))
        }
    }
--- response_body
pcall_ok=true
result=nil
err=failed to identify the broker specified: mock connect failure
--- no_error_log
[error]
