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
    $ENV{CONSUMER_INDEX_KEY_A} = "env-key-a";
    $ENV{CONSUMER_INDEX_KEY_B} = "env-key-b";
}

use t::APISIX 'no_plan';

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

run_tests;

__DATA__

=== TEST 1: route with key-auth that echoes the identified consumer
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, [[{
                "plugins": {"key-auth": {}},
                "upstream": {"nodes": {"127.0.0.1:1980": 1}, "type": "roundrobin"},
                "uri": "/uri"
            }]])
            ngx.say(code >= 300 and body or "passed")
        }
    }
--- response_body
passed



=== TEST 2: add, update and delete a consumer and a credential, and change their keys
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local ci = require("lib.consumer_index")
            local function step(name, uri, method, body)
                local code, res = t(uri, method, body)
                if code >= 300 then
                    ngx.say(name, ": ", res)
                    return
                end
                ngx.sleep(0.3)
                ngx.say(name, ": diff=", ci.diff_full_build() or "none")
            end

            step("add jack", "/apisix/admin/consumers", ngx.HTTP_PUT,
                 [[{"username": "jack", "plugins": {"key-auth": {"key": "jack-1"}}}]])
            ngx.say("jack-1: ", ci.who("jack-1"))

            step("change jack key", "/apisix/admin/consumers", ngx.HTTP_PUT,
                 [[{"username": "jack", "plugins": {"key-auth": {"key": "jack-2"}}}]])
            ngx.say("jack-1: ", ci.who("jack-1"), ", jack-2: ", ci.who("jack-2"))

            step("add credential", "/apisix/admin/consumers/jack/credentials/c1",
                 ngx.HTTP_PUT, [[{"plugins": {"key-auth": {"key": "cred-1"}}}]])
            ngx.say("cred-1: ", ci.who("cred-1"), ", jack-2: ", ci.who("jack-2"))

            step("change credential key", "/apisix/admin/consumers/jack/credentials/c1",
                 ngx.HTTP_PUT, [[{"plugins": {"key-auth": {"key": "cred-2"}}}]])
            ngx.say("cred-1: ", ci.who("cred-1"), ", cred-2: ", ci.who("cred-2"))

            -- a consumer change without a key change re-derives its credentials
            step("relabel jack", "/apisix/admin/consumers", ngx.HTTP_PUT,
                 [[{"username": "jack", "labels": {"custom_id": "j"},
                    "plugins": {"key-auth": {"key": "jack-2"}}}]])
            local conf = require("apisix.consumer").plugin("key-auth")
            local kv = require("apisix.consumer").consumers_kv("key-auth", conf, "key")
            ngx.say("custom_id via credential: ", kv["cred-2"].custom_id)

            step("delete credential", "/apisix/admin/consumers/jack/credentials/c1",
                 ngx.HTTP_DELETE)
            ngx.say("cred-2: ", ci.who("cred-2"), ", jack-2: ", ci.who("jack-2"))

            step("delete jack", "/apisix/admin/consumers/jack", ngx.HTTP_DELETE)
            ngx.say("jack-2: ", ci.who("jack-2"))
            ngx.say("plugin conf: ", tostring(require("apisix.consumer").plugin("key-auth")))
        }
    }
--- response_body
add jack: diff=none
jack-1: jack/
change jack key: diff=none
jack-1: 401, jack-2: jack/
add credential: diff=none
cred-1: jack/c1, jack-2: jack/
change credential key: diff=none
cred-1: 401, cred-2: jack/c1
relabel jack: diff=none
custom_id via credential: j
delete credential: diff=none
cred-2: 401, jack-2: jack/
delete jack: diff=none
jack-2: 401
plugin conf: nil
--- timeout: 10



=== TEST 3: a duplicated key goes to the greatest etcd key, and other edits never move it
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local ci = require("lib.consumer_index")
            -- through etcd: the Admin API may refuse a duplicated key
            local function step(name, key, value)
                if value then
                    assert(core.etcd.set(key, value))
                else
                    assert(core.etcd.delete(key))
                end
                ngx.sleep(0.3)
                ngx.say(name, ": dup=", ci.who("dup"), " diff=", ci.diff_full_build() or "none")
            end
            local function consumer(name, key, desc)
                return {username = name, desc = desc,
                        plugins = key and {["key-auth"] = {key = key}}}
            end
            local cred = "/consumers/jack/credentials/c1"

            -- etcd keys: /consumers/amy < /consumers/jack/credentials/c1 < /consumers/rose
            step("jack", "/consumers/jack", consumer("jack"))
            step("jack credential", cred, {id = "c1", plugins = {["key-auth"] = {key = "dup"}}})
            step("rose", "/consumers/rose", consumer("rose", "dup"))
            step("amy", "/consumers/amy", consumer("amy", "dup"))
            -- each of these makes its entry the newest owner of the key
            step("edit amy", "/consumers/amy", consumer("amy", "dup", "v2"))
            step("edit jack credential", cred,
                 {id = "c1", desc = "v2", plugins = {["key-auth"] = {key = "dup"}}})
            step("edit jack", "/consumers/jack", consumer("jack", nil, "v2"))
            step("rose moves away", "/consumers/rose", consumer("rose", "rose"))
            step("rose comes back", "/consumers/rose", consumer("rose", "dup"))
            step("delete rose", "/consumers/rose")
            step("delete jack", "/consumers/jack")
            step("delete amy", "/consumers/amy")
            assert(core.etcd.delete(cred))
        }
    }
--- response_body
jack: dup=401 diff=none
jack credential: dup=jack/c1 diff=none
rose: dup=rose/ diff=none
amy: dup=rose/ diff=none
edit amy: dup=rose/ diff=none
edit jack credential: dup=rose/ diff=none
edit jack: dup=rose/ diff=none
rose moves away: dup=jack/c1 diff=none
rose comes back: dup=rose/ diff=none
delete rose: dup=jack/c1 diff=none
delete jack: dup=amy/ diff=none
delete amy: dup=401 diff=none
--- timeout: 10



=== TEST 4: a credential before its consumer, and a consumer deleted under its credential
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local ci = require("lib.consumer_index")
            local function check(name)
                ngx.sleep(0.3)
                ngx.say(name, ": tom-key=", ci.who("tom-key"),
                        " diff=", ci.diff_full_build() or "none")
            end

            -- the Admin API refuses a credential without its consumer, etcd does not
            assert(core.etcd.set("/consumers/tom/credentials/c1",
                                 {id = "c1", plugins = {["key-auth"] = {key = "tom-key"}}}))
            check("credential only")

            t("/apisix/admin/consumers", ngx.HTTP_PUT, [[{"username": "tom"}]])
            check("consumer arrives")

            -- only the consumer, the credential stays in etcd
            assert(core.etcd.delete("/consumers/tom"))
            check("consumer deleted")

            t("/apisix/admin/consumers", ngx.HTTP_PUT, [[{"username": "tom"}]])
            check("consumer back")

            assert(core.etcd.delete("/consumers/tom/credentials/c1"))
            assert(core.etcd.delete("/consumers/tom"))
            check("cleaned up")
        }
    }
--- response_body
credential only: tom-key=401 diff=none
consumer arrives: tom-key=tom/c1 diff=none
consumer deleted: tom-key=401 diff=none
consumer back: tom-key=tom/c1 diff=none
cleaned up: tom-key=401 diff=none
--- error_log
credential without its consumer



=== TEST 5: a full reload (etcd compaction) drops what vanished and re-derives what changed
--- timeout: 20
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local ci = require("lib.consumer_index")
            local obj = core.config.fetch_created_obj("/consumers")

            t("/apisix/admin/consumers", ngx.HTTP_PUT,
              [[{"username": "a", "plugins": {"key-auth": {"key": "key-a"}}}]])
            t("/apisix/admin/consumers", ngx.HTTP_PUT,
              [[{"username": "b", "plugins": {"key-auth": {"key": "key-b"}}}]])
            ngx.sleep(0.3)

            -- the state a missed delete and a missed update leave behind: a
            -- consumer etcd no longer has, and b at a revision etcd no longer has
            local function watched(item)
                local idx = obj.values_hash[item.value.id]
                if idx then
                    obj.values[idx] = item
                else
                    table.insert(obj.values, item)
                    obj.values_hash[item.value.id] = #obj.values
                end
                obj.filter(item)
                obj.conf_version = obj.conf_version + 1
            end
            local b = obj.values[obj.values_hash["b"]]
            watched({key = obj.key .. "/ghost", modifiedIndex = b.modifiedIndex + 100,
                     value = {id = "ghost", username = "ghost",
                              plugins = {["key-auth"] = {key = "key-ghost"}}}})
            watched({key = b.key, modifiedIndex = b.modifiedIndex + 101,
                     value = {id = "b", username = "b",
                              plugins = {["key-auth"] = {key = "key-b-stale"}}}})
            ngx.say("before: ghost=", ci.who("key-ghost"), " b-stale=", ci.who("key-b-stale"),
                    " b=", ci.who("key-b"))

            local values = obj.values
            obj.need_reload = true
            -- wakes up the sync loop parked on the watch
            t("/apisix/admin/consumers", ngx.HTTP_PUT,
              [[{"username": "c", "plugins": {"key-auth": {"key": "key-c"}}}]])
            ngx.sleep(2)

            ngx.say("reloaded: ", obj.values ~= values)
            ngx.say("after: ghost=", ci.who("key-ghost"), " b-stale=", ci.who("key-b-stale"),
                    " b=", ci.who("key-b"), " a=", ci.who("key-a"), " c=", ci.who("key-c"))
            ngx.say("diff=", ci.diff_full_build() or "none")

            for _, name in ipairs({"a", "b", "c"}) do
                t("/apisix/admin/consumers/" .. name, ngx.HTTP_DELETE)
            end
        }
    }
--- response_body
before: ghost=ghost/ b-stale=b/ b=401
reloaded: true
after: ghost=401 b-stale=401 b=b/ a=a/ c=c/
diff=none



=== TEST 6: a secret ref is resolved again when its entry changes, and fails closed
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local ci = require("lib.consumer_index")
            local function step(name, key)
                t("/apisix/admin/consumers", ngx.HTTP_PUT, [[{"username": "jack",
                    "plugins": {"key-auth": {"key": "]] .. key .. [["}}}]])
                ngx.sleep(0.3)
                ngx.say(name, ": a=", ci.who("env-key-a"), " b=", ci.who("env-key-b"),
                        " ref=", ci.who(key))
            end

            t("/apisix/admin/consumers", ngx.HTTP_PUT,
              [[{"username": "rose", "plugins": {"key-auth": {"key": "rose"}}}]])
            step("ref a", "$ENV://CONSUMER_INDEX_KEY_A")
            step("ref b", "$ENV://CONSUMER_INDEX_KEY_B")
            step("unresolved", "$ENV://CONSUMER_INDEX_KEY_MISSING")
            ngx.say("rose: ", ci.who("rose"))

            t("/apisix/admin/consumers/jack", ngx.HTTP_DELETE)
            t("/apisix/admin/consumers/rose", ngx.HTTP_DELETE)
        }
    }
--- response_body
ref a: a=jack/ b=401 ref=401
ref b: a=401 b=jack/ ref=401
unresolved: a=401 b=401 ref=401
rose: rose/
--- error_log
failed to resolve secret reference in consumer auth credential, skipping consumer: jack



=== TEST 7: secret-ref consumers behind a secret backend, a literal one and a basic-auth one
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            -- the duplicate key check of a write may look the consumers up
            require("apisix.secret.vault").get = function(_, key)
                return "v-" .. key
            end
            local code, body = t("/apisix/admin/secrets/vault/slow", ngx.HTTP_PUT, [[{
                "uri": "http://127.0.0.1:8200", "prefix": "kv/apisix", "token": "root"
            }]])
            if code >= 300 then
                ngx.say(body)
                return
            end
            for i = 1, 3 do
                t("/apisix/admin/consumers", ngx.HTTP_PUT, [[{"username": "s]] .. i .. [[",
                    "plugins": {"key-auth": {"key": "$secret://vault/slow/s]] .. i .. [["}}}]])
            end
            t("/apisix/admin/consumers", ngx.HTTP_PUT,
              [[{"username": "lit", "plugins": {"key-auth": {"key": "lit"}}}]])
            t("/apisix/admin/consumers", ngx.HTTP_PUT, [[{"username": "b1",
                "plugins": {"basic-auth": {"username": "b1",
                                           "password": "$secret://vault/slow/b1"}}}]])
            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 8: a hit never waits for secrets, a miss resolves the plugin's pending ones
--- config
    location /t {
        content_by_lua_block {
            local ci = require("lib.consumer_index")
            local fetched = {}
            require("apisix.secret.vault").get = function(_, key)
                -- the consumer's plugins resolve the same refs once per request
                if debug.traceback():find("resolve_pending", 1, true) then
                    table.insert(fetched, key)
                    ngx.sleep(0.2)
                end
                return "v-" .. key
            end
            local function timed(key)
                ngx.update_time()
                local start = ngx.now()
                local res = ci.who(key)
                ngx.update_time()
                return res .. (ngx.now() - start < 0.15 and " at once" or " after a wait")
            end

            ngx.say("lit: ", timed("lit"), ", fetched: ", #fetched)

            local th = ngx.thread.spawn(timed, "v-s2")
            ngx.sleep(0.05)
            ngx.say("lit while resolving: ", timed("lit"))
            local _, res = ngx.thread.wait(th)
            table.sort(fetched)
            ngx.say("v-s2: ", res, ", fetched: ", table.concat(fetched, " "))

            ngx.say("v-s1: ", timed("v-s1"), ", v-s3: ", timed("v-s3"),
                    ", fetched: ", #fetched)
            ngx.say("unknown: ", timed("unknown"), ", fetched: ", #fetched)
            ngx.say("diff=", require("lib.consumer_index").diff_full_build() or "none")
        }
    }
--- response_body
lit: lit/ at once, fetched: 0
lit while resolving: lit/ at once
v-s2: s2/ after a wait, fetched: s1 s2 s3
v-s1: s1/ at once, v-s3: s3/ at once, fetched: 3
unknown: 401 at once, fetched: 3
diff=none



=== TEST 9: a resolution whose entry or consumer changed while it was fetched is dropped
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local ci = require("lib.consumer_index")
            local fetches = 0
            require("apisix.secret.vault").get = function(_, key)
                if debug.traceback():find("resolve_pending", 1, true) then
                    fetches = fetches + 1
                    ngx.sleep(0.5)
                end
                return "v-" .. key
            end
            for i = 1, 3 do
                t("/apisix/admin/consumers/s" .. i, ngx.HTTP_DELETE)
            end
            t("/apisix/admin/consumers", ngx.HTTP_PUT, [[{"username": "s1",
                "plugins": {"key-auth": {"key": "$secret://vault/slow/old"}}}]])
            t("/apisix/admin/consumers", ngx.HTTP_PUT, [[{"username": "jack"}]])
            t("/apisix/admin/consumers/jack/credentials/c1", ngx.HTTP_PUT,
              [[{"plugins": {"key-auth": {"key": "$secret://vault/slow/c1"}}}]])
            ngx.sleep(0.3)
            ngx.say("lit: ", ci.who("lit"))

            -- the lookup fetches both refs while s1 and jack change, and a
            -- lookup in between applies the changes
            local th = ngx.thread.spawn(ci.who, "v-old")
            ngx.sleep(0.1)
            t("/apisix/admin/consumers", ngx.HTTP_PUT, [[{"username": "s1",
                "plugins": {"key-auth": {"key": "$secret://vault/slow/new"}}}]])
            t("/apisix/admin/consumers", ngx.HTTP_PUT,
              [[{"username": "jack", "labels": {"custom_id": "j2"}}]])
            ngx.sleep(0.2)
            ngx.say("lit: ", ci.who("lit"))
            local _, res = ngx.thread.wait(th)
            ngx.say("v-old: ", res, ", fetches: ", fetches)

            -- both were queued again by their change
            ngx.say("v-new: ", ci.who("v-new"), ", v-c1: ", ci.who("v-c1"),
                    ", v-old: ", ci.who("v-old"), ", fetches: ", fetches)
            local consumer = require("apisix.consumer")
            local kv = consumer.consumers_kv("key-auth", consumer.plugin("key-auth"), "key")
            ngx.say("custom_id via credential: ", kv["v-c1"].custom_id)
        }
    }
--- response_body
lit: lit/
lit: lit/
v-old: 401, fetches: 2
v-new: s1/, v-c1: jack/c1, v-old: 401, fetches: 4
custom_id via credential: j2
--- timeout: 10



=== TEST 10: a change to the secrets config takes effect without a consumer change
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local ci = require("lib.consumer_index")
            require("apisix.secret.vault").get = function(conf, key)
                return conf.prefix .. "-" .. key
            end
            ngx.say("before: ", ci.who("kv/apisix-new"))

            local code, body = t("/apisix/admin/secrets/vault/slow", ngx.HTTP_PUT, [[{
                "uri": "http://127.0.0.1:8200", "prefix": "kv/other", "token": "root"
            }]])
            if code >= 300 then
                ngx.say(body)
                return
            end
            ngx.sleep(0.3)
            ngx.say("after: old=", ci.who("kv/apisix-new"), " new=", ci.who("kv/other-new"),
                    " lit=", ci.who("lit"))
        }
    }
--- response_body
before: s1/
after: old=401 new=s1/ lit=lit/



=== TEST 11: a failed resolution fails closed and a miss does not retry it
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local ci = require("lib.consumer_index")
            local fetches = 0
            local backend_up = false
            require("apisix.secret.vault").get = function(_, key)
                if debug.traceback():find("resolve_pending", 1, true) then
                    fetches = fetches + 1
                end
                if not backend_up then
                    return nil, "backend down"
                end
                return "v-" .. key
            end

            ngx.say("v-new: ", ci.who("v-new"), ", fetches: ", fetches)
            backend_up = true
            ngx.say("v-new: ", ci.who("v-new"), ", unknown: ", ci.who("unknown"),
                    ", fetches: ", fetches)

            t("/apisix/admin/consumers", ngx.HTTP_PUT, [[{"username": "s1", "desc": "v2",
                "plugins": {"key-auth": {"key": "$secret://vault/slow/new"}}}]])
            ngx.sleep(0.3)
            ngx.say("after the change: v-new: ", ci.who("v-new"), ", fetches: ", fetches)
        }
    }
--- response_body
v-new: 401, fetches: 2
v-new: 401, unknown: 401, fetches: 2
after the change: v-new: s1/, fetches: 3
--- error_log
failed to resolve secret reference in consumer auth credential, skipping consumer: s1



=== TEST 12: a dirty set past its cap falls back to a reconcile
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local ci = require("lib.consumer_index")
            local obj = core.config.fetch_created_obj("/consumers")
            require("apisix.secret.vault").get = function(_, key)
                return "v-" .. key
            end
            ngx.say("lit: ", ci.who("lit"))

            for _, name in ipairs({"s1", "jack", "b1"}) do
                t("/apisix/admin/consumers/" .. name, ngx.HTTP_DELETE)
            end
            t("/apisix/admin/consumers", ngx.HTTP_PUT,
              [[{"username": "lit", "plugins": {"key-auth": {"key": "lit-2"}}}]])
            ngx.sleep(0.3)

            -- deletes of keys this worker never had, as a process that serves
            -- no lookups sees them pile up
            for i = 1, 5000 do
                obj.filter({key = obj.key .. "/gone-" .. i})
            end
            local pending, overflow = ci.dirty_state()
            ngx.say("dirty bounded: ", pending <= 4096, ", overflow: ", overflow)

            ngx.say("lit: ", ci.who("lit"), ", lit-2: ", ci.who("lit-2"))
            ngx.say("diff=", ci.diff_full_build() or "none")
            t("/apisix/admin/consumers/lit", ngx.HTTP_DELETE)
            t("/apisix/admin/secrets/vault/slow", ngx.HTTP_DELETE)
        }
    }
--- response_body
lit: lit/
dirty bounded: true, overflow: true
lit: 401, lit-2: lit/
diff=none



=== TEST 13: a consumer of an auth plugin enabled by a plugin reload authenticates unchanged
--- yaml_config
apisix:
  node_listen: 1984
  enable_admin: false
--- config
    location /t {
        content_by_lua_block {
            local etcd = require("apisix.core.etcd")
            local ci = require("lib.consumer_index")
            local consumer = require("apisix.consumer")
            local names = require("apisix.core.config_local").local_conf().plugins
            local function reload(without)
                local list = {}
                for _, name in ipairs(names) do
                    if name ~= without then
                        list[#list + 1] = {name = name}
                    end
                end
                assert(etcd.set("/plugins", list))
                ngx.sleep(0.5)
            end

            -- lets the first sync of the plugin list land
            ngx.sleep(1)
            reload("key-auth")
            -- a data plane that syncs its plugin list from etcd, as written by a control plane
            assert(etcd.set("/consumers/reload_jack", {username = "reload_jack",
                            plugins = {["key-auth"] = {key = "reload-key"}}}))
            ngx.sleep(0.3)
            ngx.say("key-auth loaded: ", require("apisix.plugin").get("key-auth") ~= nil,
                    ", consumers: ", consumer.plugin("key-auth") and "some" or "none")

            reload()
            ngx.say("key-auth reloaded: ", ci.who("reload-key"))

            assert(etcd.delete("/consumers/reload_jack"))
            assert(etcd.delete("/plugins"))
        }
    }
--- response_body
key-auth loaded: false, consumers: none
key-auth reloaded: reload_jack/
--- timeout: 10
