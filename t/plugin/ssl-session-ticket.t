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
use t::lib::SslSessionTicket;

repeat_each(1);
no_long_string();
no_root_location();

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }

    t::lib::SslSessionTicket::node_yaml_config($block);

    if (!defined $block->extra_yaml_config) {
        $block->set_value("extra_yaml_config", <<_EOC_);
plugin_attr:
  ssl-session-ticket:
    enabled: true
    key_source: external
_EOC_
    }

    t::lib::SslSessionTicket::block_defaults($block);
});

run_tests;

__DATA__

=== TEST 1: generated keys are not writable through the Admin API
--- extra_yaml_config
plugin_attr:
  ssl-session-ticket:
    enabled: false
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local code, body = h.put_keys(1)
            ngx.say(code, " ", body)
            code, body = h.req(h.uri, ngx.HTTP_DELETE)
            ngx.say(code, " ", body)
            ngx.say(select(2, h.record()))
        }
    }
--- response_body
409 {"error_msg":"the keys of ssl-session-ticket are maintained by the built-in generator because plugin_attr.ssl-session-ticket.key_source is generated; set it to external to manage the keys through the Admin API"}
409 {"error_msg":"the keys of ssl-session-ticket are maintained by the built-in generator because plugin_attr.ssl-session-ticket.key_source is generated; set it to external to manage the keys through the Admin API"}
404



=== TEST 2: PUT the complete set of keys, stored encrypted with an origin
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local core = require("apisix.core")
            local code, body = h.put_keys(1, 2)
            ngx.say(code, " leak: ", h.leaks(body, 1, 2))
            local res = core.json.decode(body)
            ngx.say(res.key, " ", core.json.encode(res.value.keys))

            local value = h.record()
            ngx.say("stored in clear: ", h.leaks(value, 1, 2))
            local plain = {}
            local marked = true
            for i, k in ipairs(value.keys) do
                marked = marked and core.data_encryption.has_marker(k)
                plain[i] = core.data_encryption.decrypt_marked(k)
            end
            ngx.say("marked: ", marked)
            ngx.say("decrypted: ", plain[1] == h.b64(1) and plain[2] == h.b64(2))
            local n = 0
            for _ in pairs(value.origin) do
                n = n + 1
            end
            ngx.say("origin: ", value.origin.source, " ", value.origin.disabled, " ", n)
            -- the response does not leak the stored ciphertext either
            ngx.say("ciphertext in response: ",
                    core.string.find(body, value.keys[1]) ~= nil)
        }
    }
--- response_body_like
201 leak: false
/apisix/plugin_metadata/ssl-session-ticket \["<redacted>","<redacted>"\]
stored in clear: false
marked: true
decrypted: true
origin: external false 2
ciphertext in response: false



=== TEST 3: GET and the list are redacted, the other metadata are not
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local json = require("toolkit.json")
            local code, body = h.req("/apisix/admin/plugin_metadata/example-plugin",
                                     ngx.HTTP_PUT, {skey = "val", ikey = 1})
            ngx.say(code)

            code, body = h.req(h.uri, ngx.HTTP_GET)
            ngx.say(code, " leak: ", h.leaks(body, 1, 2))
            body = json.decode(body)
            ngx.say(json.encode(body.value.keys))

            code, body = h.req("/apisix/admin/plugin_metadata", ngx.HTTP_GET)
            ngx.say(code, " leak: ", h.leaks(body, 1, 2))
            body = json.decode(body)
            for _, item in ipairs(body.list) do
                if item.value.id == "ssl-session-ticket" then
                    ngx.say(json.encode(item.value.keys))
                else
                    ngx.say(item.value.id, " ", item.value.skey)
                end
            end
        }
    }
--- response_body
201
200 leak: false
["<redacted>","<redacted>"]
200 leak: false
example-plugin val
["<redacted>","<redacted>"]



=== TEST 4: invalid requests are rejected as a whole and never partially written
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local core = require("apisix.core")
            local before, rev_before = h.record()

            local same_name = ngx.encode_base64(string.sub(h.key(1), 1, 16)
                                                .. string.rep("z", 64))
            local too_many = {}
            for i = 1, 257 do
                too_many[i] = h.b64(i)
            end

            local cases = {
                {keys = h.b64s(3), enabled = true},
                {keys = h.b64s(3), key_source = "external"},
                {keys = h.b64s(3), rotation_interval = 60},
                {keys = h.b64s(3), max_keys = 3},
                {keys = h.b64s(3), origin = {source = "external", disabled = false}},
                {keys = h.b64s(3), id = "ssl-session-ticket"},
                {keys = h.b64s(3), not_after = 1793072518},
                {keys = {{key = h.b64(3), expire = 1793072518}}},
                {keys = {"ref:" .. h.b64(3)}},
                {keys = h.b64(3)},
                {keys = {h.b64(3), "not base64!"}},
                {keys = {h.b64(3), ngx.encode_base64(string.rep("x", 79))}},
                {keys = h.b64s(3, 4, 3)},
                {keys = {h.b64(1), same_name}},
                {keys = too_many},
            }
            for _, case in ipairs(cases) do
                local code, body = h.req(h.uri, ngx.HTTP_PUT, case)
                ngx.say(code, " ", body)
                if h.leaks(body, 1, 2, 3, 4) then
                    ngx.say("leaked")
                end
            end

            local code, body = h.req(h.uri, ngx.HTTP_PUT, "{}")
            ngx.say(code, " ", body)

            local after, rev_after = h.record()
            ngx.say("unchanged: ", rev_before == rev_after
                    and core.json.encode(before) == core.json.encode(after))
        }
    }
--- response_body
400 {"error_msg":"invalid configuration: additional properties forbidden, found enabled"}
400 {"error_msg":"invalid configuration: additional properties forbidden, found key_source"}
400 {"error_msg":"invalid configuration: additional properties forbidden, found rotation_interval"}
400 {"error_msg":"invalid configuration: additional properties forbidden, found max_keys"}
400 {"error_msg":"invalid configuration: additional properties forbidden, found origin"}
400 {"error_msg":"invalid configuration: additional properties forbidden, found id"}
400 {"error_msg":"invalid configuration: additional properties forbidden, found not_after"}
400 {"error_msg":"invalid configuration: property \"keys\" validation failed: failed to validate item 1: wrong type: expected string, got table"}
400 {"error_msg":"invalid configuration: keys[1] is not valid base64"}
400 {"error_msg":"invalid configuration: property \"keys\" validation failed: wrong type: expected array, got string"}
400 {"error_msg":"invalid configuration: keys[2] is not valid base64"}
400 {"error_msg":"invalid configuration: keys[2] must be the base64 of 80 bytes"}
400 {"error_msg":"invalid configuration: keys[3] duplicates keys[1]"}
400 {"error_msg":"invalid configuration: keys[2] has the same key name (first 16 bytes) as keys[1]"}
400 {"error_msg":"invalid configuration: property \"keys\" validation failed: expect array to have at most 256 items"}
400 {"error_msg":"invalid configuration: property \"keys\" is required"}
unchanged: true



=== TEST 5: a body that is not JSON is neither echoed nor logged
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local code, body = h.req(h.uri, ngx.HTTP_PUT,
                                     '{"keys": ["' .. h.b64(5) .. '"')
            ngx.say(code, " leak: ", h.leaks(body, 5))
            ngx.say(body)
        }
    }
--- response_body
400 leak: false
{"error_msg":"invalid request body: Expected comma or array end but found T_END at character 121"}
--- error_log
invalid request body of plugin_metadata/ssl-session-ticket, err: Expected comma or array end
--- no_error_log
dGlja2V0LW5hbWUtMDAwNUZGRkZGRkZGRkZGRkZGRkZGRkZGRkZGRkZGRkZGRkZGRkZGRkZGRkZGRkZGRkZGRkZGRkZGRkZGRkZGRkZGRkY=



=== TEST 6: no TTL on the keys
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local code, body = h.req(h.uri .. "?ttl=60", ngx.HTTP_PUT, {keys = h.b64s(6)})
            ngx.say(code, " ", body)
        }
    }
--- response_body
400 {"error_msg":"ttl is not supported for ssl-session-ticket"}



=== TEST 7: the record is disabled with the local policy, and stays disabled when the keys are put again
--- control_plane: true
--- extra_yaml_config
plugin_attr:
  ssl-session-ticket:
    enabled: false
    key_source: external
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            -- the policy executor of this node disables the record
            local value = h.wait_record(function(v) return v and v.origin.disabled end)
            ngx.say("disabled: ", value.origin.disabled, " keys kept: ", #value.keys)
            h.wait_generator()
            local code = h.put_keys(2, 1)
            local value2 = h.record()
            ngx.say(code, " disabled: ", value2.origin.disabled)
        }
    }
--- response_body
disabled: true keys kept: 2
200 disabled: true
--- timeout: 15



=== TEST 8: the record is enabled again with the local policy
--- control_plane: true
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local value = h.wait_record(function(v)
                return v and not v.origin.disabled
            end)
            ngx.say("disabled: ", value.origin.disabled, " keys kept: ", #value.keys)
            h.wait_generator()
            local code = h.put_keys(2, 1)
            local value2 = h.record()
            ngx.say(code, " disabled: ", value2.origin.disabled)
        }
    }
--- response_body
disabled: false keys kept: 2
200 disabled: false
--- timeout: 15



=== TEST 9: DELETE removes the record
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local code, body = h.req(h.uri, ngx.HTTP_DELETE)
            body = require("toolkit.json").decode(body)
            ngx.say(code, " ", body.deleted, " ", body.key)
            ngx.say(select(2, h.record()))
            code = h.req(h.uri, ngx.HTTP_DELETE)
            ngx.say(code)
            code = h.req(h.uri, ngx.HTTP_GET)
            ngx.say(code)
        }
    }
--- response_body
200 1 /apisix/plugin_metadata/ssl-session-ticket
404
404
404



=== TEST 10: an empty array is a valid set
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local code = h.req(h.uri, ngx.HTTP_PUT, '{"keys": []}')
            local value = h.record()
            ngx.say(code, " ", require("toolkit.json").encode(value.keys))
        }
    }
--- response_body
201 []



=== TEST 11: a private keyring is not reported, the keys are stored marked and used
--- extra_yaml_config
apisix:
  id: ssl-session-ticket-test
  data_encryption:
    enable_encrypt_fields: true
    keyring:
      - 0123456789abcdef
plugin_attr:
  ssl-session-ticket:
    enabled: true
    key_source: external
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local json = require("toolkit.json")
            local core = require("apisix.core")
            ngx.say("written: ", h.put_keys(8, 9) < 300)
            local value = h.record()
            ngx.say("marked: ", core.data_encryption.has_marker(value.keys[1])
                                and core.data_encryption.has_marker(value.keys[2]))
            ngx.say("stored in clear: ", h.leaks(value, 8, 9))
            local snap = h.wait_state(function(s) return s.state == "ready" end)
            ngx.say(snap.state, " ", #snap.keys)
            local _, body = h.req("/v1/ssl_session_ticket", ngx.HTTP_GET)
            ngx.say(json.encode(json.decode(body).warnings))
            -- leave a clean state for the next tests
            ngx.say((h.req(h.uri, ngx.HTTP_DELETE)))
        }
    }
--- response_body
written: true
marked: true
stored in clear: false
ready 2
[]
200
--- timeout: 15



=== TEST 12: a complete record is validated without leaking keys, as a standalone configuration
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local cases = {
                {id = "ssl-session-ticket", keys = h.b64s(9)},
                {id = "ssl-session-ticket", keys = h.b64s(9),
                 origin = {source = "external", disabled = true}},
                {id = "ssl-session-ticket", keys = h.b64s(9), enabled = true},
                {id = "ssl-session-ticket", keys = h.b64s(9),
                 origin = {source = "generated", disabled = false}},
                {id = "ssl-session-ticket", keys = h.b64s(9, 9)},
            }
            for _, case in ipairs(cases) do
                local code, body = h.req("/apisix/admin/configs/validate", ngx.HTTP_POST,
                                         {plugin_metadata = {case}})
                ngx.say(code, " leak: ", h.leaks(body, 9))
            end
        }
    }
--- response_body
200 leak: false
200 leak: false
400 leak: false
400 leak: false
400 leak: false



=== TEST 13: reloading the plugin lists keeps the keys while a subsystem runs the plugin, revokes them after
--- yaml_config
apisix:
  id: ssl-session-ticket-test
  node_listen: 1984
  proxy_mode: http&stream
  stream_proxy:
    tcp:
      - 9100
  enable_resolv_search_opt: false
  # the plugin lists are then watched in /plugins
  enable_admin: false
deployment:
  role: traditional
  role_traditional:
    config_provider: etcd
--- stream_conf_enable
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local core = require("apisix.core")

            h.put_record(1)
            h.show("loaded", 1)
            h.load_plugins(true, false)
            h.put_record(2)
            h.show("HTTP only", 2)
            h.load_plugins(false, true)
            h.put_record(3)
            h.show("Stream only", 3)
            -- the HTTP subsystem does not run it: the Stream one revokes
            h.load_plugins(false, false)
            h.show("none after Stream only")
            h.load_plugins(true, true)
            h.put_record(4)
            h.show("both", 4)
            h.load_plugins(false, false)
            h.show("none")

            -- a record written meanwhile is not used, it is once loaded again
            h.put_record(5)
            ngx.sleep(1.5)
            h.show("still none")
            h.load_plugins(true, true)
            h.show("loaded again", 5)
            h.delete_record()
            core.etcd.delete("/plugins")
        }
    }
--- response_body
loaded: ready true
HTTP only: ready true
Stream only: ready true
none after Stream only: empty
both: ready true
none: empty
still none: empty
loaded again: ready true
--- error_log
the ssl-session-ticket plugin is unloaded, the TLS session ticket keys are revoked
--- timeout: 40



=== TEST 14: a key encrypted with an older key of the keyring is used, also when a newer one gives a valid padding
--- extra_yaml_config
apisix:
  id: ssl-session-ticket-test
  data_encryption:
    enable_encrypt_fields: true
    keyring:
      - 0123456789abcdef
      - fedcba9876543210
plugin_attr:
  ssl-session-ticket:
    enabled: true
    key_source: external
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local core = require("apisix.core")
            local de = require("apisix.core.data_encryption")
            local new = de.init_iv_tbl({"0123456789abcdef"})
            local old = de.init_iv_tbl({"fedcba9876543210"})
            -- a key that, encrypted with the old key, decrypts with the new one
            -- too, into something else
            local n
            for i = 1, 9999 do
                if de.aes_cbc_decrypt(new, de.aes_cbc_encrypt(old, h.b64(i))) then
                    n = i
                    break
                end
            end
            core.etcd.set(h.etcd_key, {
                id = "ssl-session-ticket",
                keys = {de.MARKER .. de.aes_cbc_encrypt(old, h.b64(n))},
                origin = {source = "external", disabled = false},
            })
            local snap = h.wait_state(function(s)
                return s.state == "ready" or s.state == "unavailable"
            end)
            ngx.say(snap.state, " ", snap.keys[1] == h.key(n), " ", snap.error)
            h.delete_record()
        }
    }
--- response_body
ready true nil



=== TEST 15: the worker exits without an error
--- config
    location /t {
        return 200;
    }
--- no_shutdown_error_log
exit_worker_by_lua error



=== TEST 16: without the Stream subsystem, the Stream plugin list alone does not keep the keys
--- yaml_config
apisix:
  id: ssl-session-ticket-test
  node_listen: 1984
  enable_resolv_search_opt: false
  # the plugin lists are then watched in /plugins
  enable_admin: false
deployment:
  role: traditional
  role_traditional:
    config_provider: etcd
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local core = require("apisix.core")

            h.put_record(1)
            h.show("loaded", 1)
            h.load_plugins(false, true)
            h.show("Stream only")
            h.load_plugins(true, false)
            h.put_record(2)
            h.show("HTTP only", 2)
            h.delete_record()
            core.etcd.delete("/plugins")
        }
    }
--- response_body
loaded: ready true
Stream only: empty
HTTP only: ready true
--- error_log
the ssl-session-ticket plugin is unloaded, the TLS session ticket keys are revoked
--- timeout: 30



=== TEST 17: loading the plugin again uses the unchanged record again
The Stream plugin list loads the plugin through a wrapper, so unloading it
leaves the plugin module loaded.
--- yaml_config
apisix:
  id: ssl-session-ticket-test
  node_listen: 1984
  proxy_mode: http&stream
  stream_proxy:
    tcp:
      - 9100
  enable_resolv_search_opt: false
  # the plugin lists are then watched in /plugins
  enable_admin: false
deployment:
  role: traditional
  role_traditional:
    config_provider: etcd
--- stream_conf_enable
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local core = require("apisix.core")

            h.put_record(1)
            h.show("loaded", 1)
            h.load_plugins(false, true)
            h.put_record(2)
            h.show("Stream only", 2)
            -- every process has read it
            ngx.sleep(1.5)
            h.load_plugins(false, false)
            h.show("none")
            h.load_plugins(false, true)
            h.show("Stream only again", 2)
            h.delete_record()
            core.etcd.delete("/plugins")
        }
    }
--- response_body
loaded: ready true
Stream only: ready true
none: empty
Stream only again: ready true
--- timeout: 30



=== TEST 18: unloading the plugin revokes the keys once the lock of a dead process expires
--- yaml_config
apisix:
  id: ssl-session-ticket-test
  node_listen: 1984
  enable_resolv_search_opt: false
  # the plugin lists are then watched in /plugins
  enable_admin: false
deployment:
  role: traditional
  role_traditional:
    config_provider: etcd
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local core = require("apisix.core")
            local state = require("apisix.session_ticket.state")
            local dict = ngx.shared[state.DICT_NAME]

            h.put_record(1)
            h.show("loaded", 1)
            -- longer than a process waits for the lock
            dict:delete("lock")
            assert(dict:safe_add("lock", "dead", 3))
            h.load_plugins(false, false)
            h.show("none", nil, 10)
            h.delete_record()
            core.etcd.delete("/plugins")
        }
    }
--- response_body
loaded: ready true
none: empty
--- error_log
failed to revoke the TLS session ticket keys: failed to lock shared dict
the ssl-session-ticket plugin is unloaded, the TLS session ticket keys are revoked
--- timeout: 30



=== TEST 19: a record received before the plugin is loaded is decrypted by the plugin
The config watcher decrypts it in place with the first key of the keyring that
gives a valid padding.
--- yaml_config
apisix:
  id: ssl-session-ticket-test
  node_listen: 1984
  enable_resolv_search_opt: false
  # the plugin lists are then watched in /plugins
  enable_admin: false
  data_encryption:
    enable_encrypt_fields: true
    keyring:
      - 0123456789abcdef
      - fedcba9876543210
deployment:
  role: traditional
  role_traditional:
    config_provider: etcd
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local core = require("apisix.core")
            local de = require("apisix.core.data_encryption")
            local new = de.init_iv_tbl({"0123456789abcdef"})
            local old = de.init_iv_tbl({"fedcba9876543210"})
            -- a key that, encrypted with the old key, decrypts with the new one
            -- too, into something else
            local n
            for i = 1, 9999 do
                if de.aes_cbc_decrypt(new, de.aes_cbc_encrypt(old, h.b64(i))) then
                    n = i
                    break
                end
            end

            -- the node runs
            h.show("started")
            h.load_plugins(false, false)
            local res = assert(core.etcd.set(h.etcd_key, {
                id = "ssl-session-ticket",
                keys = {de.MARKER .. de.aes_cbc_encrypt(old, h.b64(n))},
                origin = {source = "external", disabled = false},
            }))
            -- the config watcher of this process has received it
            local revision = tonumber(res.headers["X-Etcd-Index"])
            local plugin = require("apisix.plugin")
            local item
            local deadline = ngx.now() + 5
            repeat
                ngx.sleep(0.1)
                ngx.update_time()
                item = plugin.plugin_metadata("ssl-session-ticket")
            until item and item.modifiedIndex == revision or ngx.now() > deadline
            ngx.say("decrypted in place: ", not de.has_marker(item.value.keys[1]))
            -- so have the other processes
            ngx.sleep(0.5)
            h.load_plugins(true, false)
            local snap = h.wait_state(function(s)
                return s.state == "ready" or s.state == "unavailable"
            end)
            ngx.say(snap.state, " ", snap.keys[1] == h.key(n), " ", snap.error)
            h.delete_record()
            core.etcd.delete("/plugins")
        }
    }
--- response_body
started: empty
decrypted in place: true
ready true nil
--- timeout: 30



=== TEST 20: without data encryption the keys are stored in clear text
--- extra_yaml_config
apisix:
  id: ssl-session-ticket-test
  data_encryption:
    enable_encrypt_fields: false
plugin_attr:
  ssl-session-ticket:
    enabled: true
    key_source: external
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local core = require("apisix.core")
            ngx.say((h.put_keys(1)))
            local value = h.record()
            ngx.say("marked: ", core.data_encryption.has_marker(value.keys[1]),
                    ", stored in clear: ", h.leaks(value, 1))
            local snap = h.wait_state(function(s) return s.state == "ready" end)
            ngx.say(snap.state, " ", #snap.keys)
            h.delete_record()
        }
    }
--- response_body
201
marked: false, stored in clear: true
ready 1
--- timeout: 15



=== TEST 21: a key that is not found returns none of the keys a range read found
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local core = require("apisix.core")
            assert(h.put_record(1))
            -- a prefix of the key of the record
            local res = assert(core.etcd.get("/plugin_metadata/ssl-session"))
            local body = core.json.encode(res.body)
            ngx.say(res.status, " ", body:find("ENC", 1, true) == nil
                                     and body:find("ssl-session-ticket", 1, true) == nil)
            h.delete_record()
        }
    }
--- response_body
404 true



=== TEST 22: without its shared dict, the plugin starts no timer
For example with a plain OpenResty, whose template defines no dict for the keys.
--- config
    location /t {
        content_by_lua_block {
            local timers = require("apisix.timers")
            local state = require("apisix.session_ticket.state")
            local plugin = require("apisix.plugins.ssl-session-ticket")
            local registered = {}
            local register = timers.register_timer
            timers.register_timer = function(name, ...)
                table.insert(registered, name)
                return register(name, ...)
            end
            local dict_name = state.DICT_NAME
            state.DICT_NAME = "ssl-session-ticket-missing"
            plugin.init()
            state.DICT_NAME = dict_name
            ngx.say("without the dict: ", #registered)
            plugin.init()
            timers.register_timer = register
            ngx.say("with the dict: ", #registered > 0)
        }
    }
--- response_body
without the dict: 0
with the dict: true



=== TEST 23: unloading the plugin revokes the keys without creating any timer
For example when the pending timers are exhausted.
--- extra_init_by_lua
    local at = ngx.timer.at
    ngx.timer.at = function(delay, f, ...)
        local info = debug.getinfo(2, "S")
        if info and info.source:find("ssl-session-ticket.lua", 1, true) then
            return nil, "too many pending timers"
        end
        return at(delay, f, ...)
    end
--- stream_extra_init_by_lua
    local at = ngx.timer.at
    ngx.timer.at = function(delay, f, ...)
        local info = debug.getinfo(2, "S")
        if info and info.source:find("ssl-session-ticket.lua", 1, true) then
            return nil, "too many pending timers"
        end
        return at(delay, f, ...)
    end
--- yaml_config
apisix:
  id: ssl-session-ticket-test
  node_listen: 1984
  enable_resolv_search_opt: false
  # the plugin lists are then watched in /plugins
  enable_admin: false
deployment:
  role: traditional
  role_traditional:
    config_provider: etcd
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local core = require("apisix.core")
            h.put_record(1)
            h.show("loaded", 1)
            h.load_plugins(false, false)
            h.show("none", nil, 10)
            h.delete_record()
            core.etcd.delete("/plugins")
        }
    }
--- response_body
loaded: ready true
none: empty
--- error_log
the ssl-session-ticket plugin is unloaded, the TLS session ticket keys are revoked
--- timeout: 30



=== TEST 24: the debug log of a full reload of the plugin metadata has no key material
The watcher reads a directory again after a failure, e.g. a compacted revision.
--- log_level: debug
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local config_etcd = require("apisix.core.config_etcd")
            local etcd_cli = {}
            function etcd_cli.readdir()
                return {
                    status = 200,
                    headers = {},
                    body = {
                        header = {revision = 1},
                        kvs = {{
                            key = "/apisix/plugin_metadata/ssl-session-ticket",
                            value = {id = "ssl-session-ticket", keys = {h.b64(1)}},
                        }},
                    },
                }
            end
            -- only the log matters here, not what the fake watcher loads
            pcall(config_etcd.test_sync_data, {
                etcd_cli = etcd_cli,
                key = "/apisix/plugin_metadata",
                need_reload = true,
                upgrade_version = function() end,
                conf_version = 1,
            })
            local f = assert(io.open(ngx.config.prefix() .. "logs/error.log"))
            local log = f:read("*a")
            f:close()
            ngx.say("reloaded: ", log:find("readdir key: /apisix/plugin_metadata ", 1, true) ~= nil)
            ngx.say("leak: ", h.leaks(log, 1))
        }
    }
--- response_body
reloaded: true
leak: false



=== TEST 25: a traditional node applies its own enabled to the external keys
Nothing rewrites the record for a traditional node: the Admin API does not
mark the keys disabled, and the node does not use them while it is disabled.
--- extra_yaml_config
plugin_attr:
  ssl-session-ticket:
    enabled: false
    key_source: external
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            h.delete_record()
            local code = h.put_keys(1, 2)
            local value, rev = h.record()
            ngx.say(code, " stored disabled: ", value.origin.disabled)
            local snap = h.wait_state(function(s)
                return s.origin and s.origin.revision == rev
            end)
            ngx.say(snap.state, " ", snap.origin.source, " ", snap.origin.disabled)
            h.delete_record()
        }
    }
--- response_body
201 stored disabled: false
empty external true



=== TEST 26: a traditional node does not use the keys a generator left
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local core = require("apisix.core")
            local record = require("apisix.plugins.ssl-session-ticket.record")
            core.etcd.set(h.etcd_key, record.build(h.raws(1), {
                source = "generated", disabled = false, generated_at = ngx.time(),
            }))
            local _, rev = h.record()
            local snap = h.wait_state(function(s)
                return s.origin and s.origin.revision == rev
            end)
            ngx.say(snap.state, " ", snap.origin.source, " ", snap.origin.disabled)

            h.put_keys(2)
            _, rev = h.record()
            snap = h.wait_state(function(s)
                return s.origin and s.origin.revision == rev
            end)
            ngx.say(snap.state, " ", snap.origin.source, " ", #snap.keys)
            h.delete_record()
        }
    }
--- response_body
empty generated true
ready external 1



=== TEST 27: a traditional node ignores the disabled flag a control_plane node left
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local core = require("apisix.core")
            local record = require("apisix.plugins.ssl-session-ticket.record")
            core.etcd.set(h.etcd_key, record.build(h.raws(1, 2), {
                source = "external", disabled = true,
            }))
            local _, rev = h.record()
            local snap = h.wait_state(function(s)
                return s.origin and s.origin.revision == rev
            end)
            ngx.say(snap.state, " ", snap.origin.source, " ", #snap.keys)
            h.delete_record()
        }
    }
--- response_body
ready external 2
