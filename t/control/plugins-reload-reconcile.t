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

=== TEST 1: a control-API reload request bumps the shared plugins conf version
--- config
    location /t {
        content_by_lua_block {
            local dict = ngx.shared["internal-status"]
            local before = dict:get("plugins_conf_version") or 0
            local res = ngx.location.capture("/v1/plugins/reload",
                                             { method = ngx.HTTP_PUT })
            local after = dict:get("plugins_conf_version") or 0
            ngx.say(res.status, " bumped=", tostring(after > before))
        }
    }
--- response_body
200 bumped=true
--- no_error_log
failed to increase plugins conf version



=== TEST 2: a worker that missed the control reload broadcast converges via reconciliation
--- config
    location /t {
        content_by_lua_block {
            -- A reload whose broadcast never arrives (the resty.events broker has
            -- no delivery guarantee while a worker is reconnecting) leaves the
            -- shared version ahead of what this worker applied. Reproduce exactly
            -- that state without going through the events layer, and let the admin
            -- reconciliation timer (once a second) catch it up.
            local dict = ngx.shared["internal-status"]
            local newver, incr_err = dict:incr("plugins_conf_version", 1, 0)
            if not newver then
                ngx.say("failed to bump version: ", incr_err)
                return
            end
            ngx.sleep(2.5)
            ngx.say("done")
        }
    }
--- response_body
done
--- error_log
start to hot reload plugins



=== TEST 3: a control-API reload is applied once, not again by the reconciliation timer
--- config
    location /t {
        content_by_lua_block {
            -- let every process connect to the events broker first: one that
            -- is still connecting misses the broadcast and catches up through
            -- the reconciliation timer by design
            ngx.sleep(1)
            local t = require("lib.test_admin").test
            local code = t('/v1/plugins/reload', ngx.HTTP_PUT)
            -- long enough for the reconciliation timer to run twice
            ngx.sleep(2.5)

            -- A timer tick between the version bump and the broadcast reloads
            -- before the control handler does, which is a valid reconciliation.
            -- A timer reload after the control one in the same process is the
            -- duplicate.
            local seen, duplicate = {}, nil
            for line in io.lines(ngx.config.prefix() .. "logs/error.log") do
                local pid, file = line:match("^%S+ %S+ %[%a+%] (%d+)#%d+: .-%[lua%] "
                                             .. "(%w+)%.lua:%d+: .-start to hot reload plugins")
                if file == "router" then
                    seen[pid] = true
                elseif file and seen[pid] then
                    duplicate = line
                end
            end
            ngx.say(code, " ", next(seen) and "reloaded" or "not reloaded")
            ngx.say(duplicate or "no duplicate")
        }
    }
--- response_body
200 reloaded
no duplicate



=== TEST 4: a control-API reload that fails is retried by the reconciliation timer
--- yaml_config
apisix:
  node_listen: 1984
plugins:
  - example-plugin
plugin_attr:
  example-plugin:
    val: 1
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin")
            ngx.sleep(1)

            t.set_config_yaml("plugins: [")
            local code = t.test('/v1/plugins/reload', ngx.HTTP_PUT)
            ngx.sleep(1.5)

            t.set_config_yaml([[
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
  example-plugin:
    val: 2
]])
            ngx.sleep(2.5)
            ngx.say(code)
        }
    }
--- timeout: 10
--- response_body
200
--- error_log
event callback failed; source=control-api-plugin-reload
example-plugin get plugin attr val: 2
--- no_error_log
[alert]
