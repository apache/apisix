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

run_tests();

__DATA__

=== TEST 1: nginx is 1.31.11 or newer
--- config
    location /t {
        content_by_lua_block {
            if ngx.config.nginx_version >= 1031011 then
                ngx.say("OK")
            else
                ngx.say("BAD: nginx ", ngx.config.nginx_version)
            end
        }
    }
--- request
GET /t
--- response_body
OK



=== TEST 2: OpenSSL is 3.5.9 or newer
--- config
    location /t {
        content_by_lua_block {
            local version = require("resty.openssl.version")
            if version.version_num >= 0x30500090 then
                ngx.say("OK")
            else
                ngx.say("BAD: ", version.version_text)
            end
        }
    }
--- request
GET /t
--- response_body
OK



=== TEST 3: the runtime takes over the session ticket keys of the business HTTPS listener
--- config
    location /t {
        content_by_lua_block {
            local ticket = require("resty.apisix.ssl_session_ticket")
            local contexts, err = ticket.contexts()
            if not contexts then
                ngx.say("BAD: ", err)
                return
            end
            ngx.say(#contexts > 0 and contexts[1].registered and "OK" or "BAD: not registered")
        }
    }
--- request
GET /t
--- response_body
OK
