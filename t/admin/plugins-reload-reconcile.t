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

log_level('info');
repeat_each(1);
no_long_string();
no_root_location();
no_shuffle();

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!defined $block->request) {
        $block->set_value("request", "GET /t");
    }
});

run_tests();

__DATA__

=== TEST 1: a reload request bumps the shared plugins conf version
--- config
    location /t {
        content_by_lua_block {
            local dict = ngx.shared["internal-status"]
            local before = dict:get("plugins_conf_version") or 0

            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/plugins/reload', ngx.HTTP_PUT)

            local after = dict:get("plugins_conf_version") or 0
            ngx.say(code, " ", body, " bumped=", tostring(after > before))
        }
    }
--- response_body
200 passed bumped=true
--- no_error_log
failed to increase plugins conf version



=== TEST 2: a process that missed the broadcast reloads through reconciliation
--- config
    location /t {
        content_by_lua_block {
            -- Let the timer see the new version before the broadcast arrives.
            local plugin = require("apisix.plugin")
            local before = plugin.load_times
            local dict = ngx.shared["internal-status"]
            local newver, incr_err = dict:incr("plugins_conf_version", 1, 0)
            if not newver then
                ngx.say("failed to bump version: ", incr_err)
                return
            end

            -- the reconciliation timer runs once a second
            ngx.sleep(2.5)
            assert(plugin.load_times == before + 1)
            local etcd = require("apisix.core.etcd")
            local rev = assert(etcd.get("/plugins")).body.node.modifiedIndex

            local events = require("apisix.events")
            local source = "/apisix/admin/plugins/reload"
            local received = require("ngx.semaphore").new()
            events:register(function() received:post() end, source, "PUT")
            assert(events:post(source, "PUT", ngx.time()))
            assert(received:wait(2))
            assert(plugin.load_times == before + 1)
            local current = assert(etcd.get("/plugins"))
            assert(current.body.node.modifiedIndex == rev)
            ngx.say("done")
        }
    }
--- timeout: 8
--- response_body
done
--- error_log
start to hot reload plugins



=== TEST 3: an unchanged version never triggers a reload
--- config
    location /t {
        content_by_lua_block {
            ngx.sleep(3)
            ngx.say("done")
        }
    }
--- response_body
done
--- no_error_log
start to hot reload plugins
