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
no_root_location();
no_shuffle();

add_block_preprocessor(sub {
    my ($block) = @_;

    my $yaml_config = $block->yaml_config // <<_EOC_;
apisix:
    node_listen: 1984
deployment:
    role: data_plane
    role_data_plane:
        config_provider: yaml
_EOC_

    $block->set_value("yaml_config", $yaml_config);
});

run_tests();

__DATA__

=== TEST 1: the consumer index follows a reload of the configuration file
--- timeout: 15
--- apisix_yaml
routes:
  - uri: /uri
    plugins:
      key-auth: {}
    upstream:
      nodes:
        "127.0.0.1:1980": 1
      type: roundrobin
consumers:
  - username: jack
    plugins:
      key-auth:
        key: jack-1
  - username: rose
    plugins:
      key-auth:
        key: rose
  - id: jack/credentials/c1
    plugins:
      key-auth:
        key: cred-1
#END
--- config
    location /t {
        content_by_lua_block {
            local ci = require("lib.consumer_index")
            ngx.say("before: jack-1=", ci.who("jack-1"), " rose=", ci.who("rose"),
                    " cred-1=", ci.who("cred-1"), " diff=", ci.diff_full_build() or "none")

            -- the file mtime has a one second resolution
            ngx.sleep(1.1)
            local f = assert(io.open(ngx.config.prefix() .. "conf/apisix.yaml", "w"))
            f:write([[
routes:
  - uri: /uri
    plugins:
      key-auth: {}
    upstream:
      nodes:
        "127.0.0.1:1980": 1
      type: roundrobin
consumers:
  - username: jack
    plugins:
      key-auth:
        key: jack-2
  - username: tom
    plugins:
      key-auth:
        key: tom
  - id: jack/credentials/c1
    plugins:
      key-auth:
        key: cred-1
#END
]])
            f:close()
            ngx.sleep(2.5)

            ngx.say("after: jack-1=", ci.who("jack-1"), " jack-2=", ci.who("jack-2"),
                    " rose=", ci.who("rose"), " tom=", ci.who("tom"),
                    " cred-1=", ci.who("cred-1"), " diff=", ci.diff_full_build() or "none")
        }
    }
--- request
GET /t
--- response_body
before: jack-1=jack/ rose=rose/ cred-1=jack/c1 diff=none
after: jack-1=401 jack-2=jack/ rose=401 tom=tom/ cred-1=jack/c1 diff=none



=== TEST 2: consumers added to a file whose consumer list was empty
--- timeout: 15
--- apisix_yaml
routes:
  - uri: /uri
    plugins:
      key-auth: {}
    upstream:
      nodes:
        "127.0.0.1:1980": 1
      type: roundrobin
consumers: []
#END
--- config
    location /t {
        content_by_lua_block {
            local ci = require("lib.consumer_index")
            ngx.say("before: jack=", ci.who("jack"))
            local values = require("apisix.core").config.fetch_created_obj("/consumers").values

            -- the file mtime has a one second resolution
            ngx.sleep(1.1)
            local f = assert(io.open(ngx.config.prefix() .. "conf/apisix.yaml", "w"))
            f:write([[
routes:
  - uri: /uri
    plugins:
      key-auth: {}
    upstream:
      nodes:
        "127.0.0.1:1980": 1
      type: roundrobin
consumers:
  - username: jack
    plugins:
      key-auth:
        key: jack
  - id: jack/credentials/c1
    plugins:
      key-auth:
        key: cred-1
#END
]])
            f:close()
            ngx.sleep(2.5)

            -- the empty values table is kept and appended to
            ngx.say("same values table: ",
                    require("apisix.core").config.fetch_created_obj("/consumers").values == values)
            ngx.say("after: jack=", ci.who("jack"), " cred-1=", ci.who("cred-1"),
                    " diff=", ci.diff_full_build() or "none")
        }
    }
--- request
GET /t
--- response_body
before: jack=401
same values table: true
after: jack=jack/ cred-1=jack/c1 diff=none
