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
use t::APISIX;
use t::lib::SslSessionTicket;

my $nginx_binary = $ENV{'TEST_NGINX_BINARY'} || 'nginx';
my $version = eval { `$nginx_binary -V 2>&1` };

if ($version !~ m/\/apisix-nginx-module/) {
    plan(skip_all => "apisix-nginx-module not installed");
} else {
    plan('no_plan');
}

repeat_each(1);
no_long_string();
no_root_location();
workers(2);

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }

    t::lib::SslSessionTicket::node_yaml_config($block);

    if (!defined $block->extra_yaml_config) {
        # only the tests drive the state
        $block->set_value("extra_yaml_config", <<_EOC_);
plugins:
  - example-plugin
stream_plugins:
  - ip-restriction
_EOC_
    }

    t::lib::SslSessionTicket::block_defaults($block);
});

run_tests;

__DATA__

=== TEST 1: the main-level dict is shared: HTTP publishes, Stream reads, and the reverse
--- stream_conf_enable
--- stream_server_config
    # a tiny protocol to act on the state from the Stream subsystem
    content_by_lua_block {
        local h = require("lib.ssl_session_ticket")
        local state = require("apisix.session_ticket.state")
        local sock = ngx.req.socket()
        local line = sock:receive()
        local cmd, rev, n = line:match("^(%w+) ?(%d*) ?(%d*)$")
        if cmd == "publish" then
            local res, err = h.publish({state = "ready", record = true,
                                        source = "external", disabled = false,
                                        revision = tonumber(rev),
                                        keys = h.raws(tonumber(n))})
            ngx.say(res or err)
            return
        end
        local snap, err = state.read()
        if not snap then
            ngx.say(err)
            return
        end
        local keys = {}
        for i, k in ipairs(snap.keys) do
            keys[i] = ngx.encode_base64(k)
        end
        ngx.say(snap.version, " ", snap.state, " ", table.concat(keys, ","))
    }
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local state = require("apisix.session_ticket.state")

            local function stream(cmd)
                local sock = ngx.socket.tcp()
                assert(sock:connect("127.0.0.1", 1985))
                assert(sock:send(cmd .. "\n"))
                local data = sock:receive("*a")
                sock:close()
                return (data:gsub("\n$", ""))
            end

            ngx.say((h.publish({state = "ready", record = true, source = "external",
                                revision = 10, keys = h.raws(1, 2)})))
            local snap = state.read()
            local http_view = snap.version .. " " .. snap.state .. " "
                              .. table.concat(h.b64s(1, 2), ",")
            ngx.say("stream reads it: ", stream("read") == http_view)

            ngx.say(stream("publish 11 3"))
            snap = state.read()
            ngx.say(snap.state, " ", snap.origin.revision, " ",
                    #snap.keys == 1 and snap.keys[1] == h.key(3))
            ngx.say("same version: ", stream("read"):match("^%S+") == snap.version)

            -- the same candidate from the other VM is a duplicate
            ngx.say(stream("publish 11 3"))
        }
    }
--- response_body
published
stream reads it: true
published
ready 11 true
same version: true
duplicate



=== TEST 2: repeated notifications publish once and never refresh updated_at
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local state = require("apisix.session_ticket.state")
            local cand = {state = "ready", record = true, source = "external",
                          revision = 20, keys = h.raws(1)}
            ngx.say((h.publish(cand)))
            local snap = state.read()
            ngx.sleep(1.1)
            ngx.say((h.publish(cand)))
            ngx.say((h.publish(cand)))
            local again = state.read()
            ngx.say(again.version == snap.version, " ", again.updated_at == snap.updated_at)
        }
    }
--- response_body
published
duplicate
duplicate
true true



=== TEST 3: versions order the snapshots, not the clock
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local state = require("apisix.session_ticket.state")
            local now = ngx.now
            -- a new configuration generation may have taken a version already
            local base = state.read_control().seq
            local function publish(at, revision, n)
                ngx.now = function() return at end
                local res, err = h.publish({state = "ready", record = true,
                                            source = "external", revision = revision,
                                            keys = h.raws(n)})
                ngx.now = now
                local snap = state.read()
                local key = "?"
                for i = 1, 3 do
                    if snap.keys[1] == h.key(i) then
                        key = i
                    end
                end
                ngx.say(res or err, " seq=", snap.seq - base, " at=", snap.updated_at,
                        " key=", key)
            end

            publish(1000, 10, 1)
            -- the same second
            publish(1000, 11, 2)
            -- the clock went back
            publish(900, 12, 3)
            -- an older event after a newer one
            publish(1100, 11, 2)
        }
    }
--- response_body
published seq=1 at=1000 key=1
published seq=2 at=1000 key=2
published seq=3 at=900 key=3
stale seq=3 at=900 key=3



=== TEST 4: out of order and after a deletion, an older event never comes back
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local state = require("apisix.session_ticket.state")
            local base = state.read_control().seq
            local function show(res, err)
                local snap = state.read()
                ngx.say(res or err, " ", snap.seq - base, " ", snap.state, " ", #snap.keys, " ",
                        snap.origin and snap.origin.revision or "no record")
            end

            show(h.publish({state = "ready", record = true, source = "external",
                            revision = 20, keys = h.raws(1)}))
            -- deleted at revision 30
            show(h.publish({state = "empty", record = false, revision = 30}))
            -- late events of the deleted record
            show(h.publish({state = "ready", record = true, source = "external",
                            revision = 20, keys = h.raws(1)}))
            show(h.publish({state = "ready", record = true, source = "external",
                            revision = 25, keys = h.raws(2)}))
            -- still no record, later: only the watermark moves
            show(h.publish({state = "empty", record = false, revision = 35}))
            show(h.publish({state = "ready", record = true, source = "external",
                            revision = 33, keys = h.raws(2)}))
            -- created again
            show(h.publish({state = "ready", record = true, source = "external",
                            revision = 40, keys = h.raws(3)}))
        }
    }
--- response_body
published 1 ready 1 20
published 2 empty 0 no record
stale 2 empty 0 no record
stale 2 empty 0 no record
watermark 2 empty 0 no record
stale 2 empty 0 no record
published 3 ready 1 40



=== TEST 5: when the snapshot cannot be stored, nothing of the old one is used and it shows
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local state = require("apisix.session_ticket.state")
            local json = require("toolkit.json")
            local dict = ngx.shared["ssl-session-ticket"]
            h.wait_workers()

            ngx.say((h.publish({state = "ready", record = true, source = "external",
                                revision = 50, keys = h.raws(1)})))

            -- no memory left
            local n = 0
            while dict:safe_set("junk" .. n, string.rep("x", 4000)) do
                n = n + 1
            end

            local many = {}
            for i = 1, 200 do
                many[i] = i
            end
            local res, err = h.publish({state = "ready", record = true,
                                        source = "external", revision = 51,
                                        keys = h.raws(unpack(many))})
            ngx.say(res, " ", err)

            local snap = state.read()
            ngx.say(snap.gate, " ", snap.state, " ", #snap.keys, " ", snap.error)
            local _, body = h.req("/v1/ssl_session_ticket", ngx.HTTP_GET)
            body = json.decode(body)
            ngx.say(body.status, " ", body.reason, " ", body.key_count, " ",
                    body.last_apply_error)

            -- memory is back: the same revision is retried as a new version
            for i = 0, n - 1 do
                dict:delete("junk" .. i)
            end
            local failed_seq = snap.seq
            ngx.say((h.publish({state = "ready", record = true, source = "external",
                                revision = 51, keys = h.raws(unpack(many))})))
            snap = state.read()
            ngx.say(snap.gate, " ", snap.state, " ", #snap.keys, " ",
                    snap.seq == failed_seq + 1)
        }
    }
--- response_body
published
nil failed to store the snapshot: no memory
unavailable unavailable 0 failed to store the snapshot
degraded invalid_state 0 failed to store the snapshot
published
ready ready 200 true
--- timeout: 15



=== TEST 6: when the control records cannot be created, nothing is usable and it shows
--- extra_init_worker_by_lua
    -- the consumers of the other worker would create the control records again
    require("apisix.timers").unregister_timer("ssl#session_ticket")
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local state = require("apisix.session_ticket.state")
            local json = require("toolkit.json")
            local dict = ngx.shared["ssl-session-ticket"]
            h.wait_workers()

            ngx.say((h.publish({state = "ready", record = true, source = "external",
                                revision = 60, keys = h.raws(1)})))

            -- as if the dictionary was full at startup
            dict:flush_all()
            dict:flush_expired()
            local n = 0
            for _, size in ipairs({4000, 1000, 200, 50, 10, 1}) do
                while dict:safe_set("junk" .. n, string.rep("x", size)) do
                    n = n + 1
                end
            end

            ngx.say(state.init())
            ngx.say(state.read())
            ngx.say(h.publish({state = "ready", record = true, source = "external",
                               revision = 61, keys = h.raws(1)}))
            local _, body = h.req("/v1/ssl_session_ticket", ngx.HTTP_GET)
            body = json.decode(body)
            ngx.say(body.status, " ", body.reason, " ", body.key_count, " ",
                    body.last_apply_error)

            dict:flush_all()
            dict:flush_expired()
            ngx.say(state.init())
            local snap = state.read()
            ngx.say(snap.gate, " ", snap.state, " ", #snap.keys)
        }
    }
--- response_body
published
nilfailed to pre-create the control records of shared dict 'ssl-session-ticket'
nilcontrol record unavailable
nilfailed to pre-create the control records of shared dict 'ssl-session-ticket'
degraded invalid_state 0 control record unavailable
true
none pending 0
--- timeout: 15



=== TEST 7: the worker records are bounded, a record that does not fit shows and evicts nothing
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local state = require("apisix.session_ticket.state")
            local json = require("toolkit.json")
            local dict = ngx.shared["ssl-session-ticket"]
            h.wait_workers()

            ngx.say((h.publish({state = "ready", record = true, source = "external",
                                revision = 70, keys = h.raws(1, 2)})))
            local snap = state.read()
            local rec = {target_version = snap.version, applied_version = snap.version,
                         contexts = {{id = 1, ok = true}}}

            -- far from the slots and the lane of the real workers, which may
            -- write their own records meanwhile
            local function mine()
                local n = 0
                for _, r in ipairs(state.worker_records()) do
                    if r.pid >= 1001 and r.pid <= 1003 then
                        n = n + 1
                    end
                end
                return n
            end

            ngx.say((state.put_worker_record({subsystem = "http", slot = 500, pid = 1001,
                                              generation = 2}, rec)))
            -- a third generation lands on the lane of a live one
            ngx.say(state.put_worker_record({subsystem = "http", slot = 500, pid = 1002,
                                             generation = 4}, rec))
            ngx.say((state.worker_record_failure()))

            local too_many = {contexts = {}}
            for i = 1, state.MAX_CONTEXTS + 1 do
                too_many.contexts[i] = {id = i, ok = true}
            end
            ngx.say(state.put_worker_record({subsystem = "stream", slot = 500, pid = 1001,
                                             generation = 2}, too_many))

            -- no memory left for another record
            local n = 0
            while dict:safe_set("junk" .. n, string.rep("x", 1000)) do
                n = n + 1
            end
            ngx.say(state.put_worker_record({subsystem = "http", slot = 501, pid = 1003,
                                             generation = 2}, rec))
            ngx.say((state.worker_record_failure()))

            -- the snapshot is still complete
            local again = state.read()
            ngx.say(again.version == snap.version, " ", again.state, " ", #again.keys)

            local _, body = h.req("/v1/ssl_session_ticket", ngx.HTTP_GET)
            body = json.decode(body)
            ngx.say(body.status, " ", body.reason, " ", body.last_apply_error)

            -- only the owner removes its record
            ngx.say((state.delete_worker_record({subsystem = "http", slot = 500, pid = 1002,
                                                 generation = 2})))
            ngx.say(mine())
            ngx.say((state.delete_worker_record({subsystem = "http", slot = 500, pid = 1001,
                                                 generation = 2})))
            ngx.say(mine())
        }
    }
--- response_body
published
true
nilworker record slot is in use
no free worker record slot
niltoo many contexts
nilfailed to store the worker record: no memory
no memory for the worker record
true ready 2
degraded invalid_state no memory for the worker record
false
1
true
0
--- timeout: 15



=== TEST 8: a read never assembles a state from mismatching records
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local state = require("apisix.session_ticket.state")
            local json = require("toolkit.json")
            local dict = ngx.shared["ssl-session-ticket"]
            h.wait_workers()

            ngx.say((h.publish({state = "ready", record = true, source = "external",
                                revision = 80, keys = h.raws(1)})))

            -- the control record moved on but the snapshot did not follow
            local ctl = dict:get("ctl")
            local seq = tonumber(ctl:sub(4, 19))
            dict:safe_set("ctl", ctl:sub(1, 3) .. string.format("%016d", seq + 1)
                                 .. ctl:sub(20))
            ngx.say(state.read())

            local _, body = h.req("/v1/ssl_session_ticket", ngx.HTTP_GET)
            body = json.decode(body)
            ngx.say(body.status, " ", body.reason, " ", body.key_count, " ",
                    body.version, " ", body.last_apply_error)

            dict:safe_set("ctl", ctl)
            ngx.say(state.read().state)
        }
    }
--- response_body
published
nilinconsistent
degraded worker_lag 0 nil the state kept changing while being read
ready
--- timeout: 15



=== TEST 9: concurrent publishers in all the workers never yield a mixed state
--- extra_init_worker_by_lua
    local h = require("lib.ssl_session_ticket")
    local state = require("apisix.session_ticket.state")
    -- odd revisions carry the keys 1 and 2, even ones the key 3
    ngx.timer.at(0, function()
        local deadline = ngx.now() + 3
        local rev = 100 + (ngx.worker.id() or 2)
        while ngx.now() < deadline do
            rev = rev + 1
            local keys = rev % 2 == 1 and h.raws(1, 2) or h.raws(3)
            h.publish({state = "ready", record = true, source = "external",
                       revision = rev, keys = keys})
            ngx.sleep(0)
            ngx.update_time()
        end
    end)
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local state = require("apisix.session_ticket.state")
            local status = require("apisix.session_ticket.status")
            local reads, bad, seqs = 0, 0, {}
            local deadline = ngx.now() + 2.5
            while ngx.now() < deadline do
                local snap = state.read()
                if snap and snap.state == "ready" then
                    reads = reads + 1
                    local rev = snap.origin.revision
                    local ok
                    if rev % 2 == 1 then
                        ok = #snap.keys == 2 and snap.keys[1] == h.key(1)
                             and snap.keys[2] == h.key(2)
                    else
                        ok = #snap.keys == 1 and snap.keys[1] == h.key(3)
                    end
                    if not ok then
                        bad = bad + 1
                    end
                    seqs[snap.seq] = rev
                end
                -- the target always has keys: never off, and ok only once
                -- every worker uses them
                local _, body = status.get()
                if body.status == "off" or body.status == "ok"
                   and body.effective_key_count ~= body.key_count
                then
                    bad = bad + 1
                end
                ngx.sleep(0)
                ngx.update_time()
            end
            -- one revision per version
            local revs = {}
            for _, rev in pairs(seqs) do
                if revs[rev] then
                    bad = bad + 1
                end
                revs[rev] = true
            end
            ngx.say("reads: ", reads > 100, " bad: ", bad)
        }
    }
--- response_body
reads: true bad: 0
--- timeout: 10



=== TEST 10: neither the plugin nor the neutral modules depend on the SSL layer
--- config
    location /t {
        content_by_lua_block {
            local function requires(path)
                local f = assert(io.open(path))
                local src = f:read("*a")
                f:close()
                local mods = {}
                for mod in src:gmatch("require%s*%(?%s*[\"']([%w%._%-]+)[\"']") do
                    mods[mod] = true
                end
                for mod in src:gmatch("pcall%(%s*require%s*,%s*[\"']([%w%._%-]+)[\"']") do
                    mods[mod] = true
                end
                return mods
            end

            local function forbidden(mods, patterns)
                local found = {}
                for mod in pairs(mods) do
                    for _, p in ipairs(patterns) do
                        if mod:find(p) then
                            table.insert(found, mod)
                        end
                    end
                end
                table.sort(found)
                return table.concat(found, ",")
            end

            local ssl = {"^apisix%.ssl", "^ngx%.ssl", "^resty%.apisix%.ssl", "^ffi$",
                         "session_ticket%.consumer"}
            local plugins = {"^apisix%.plugin$", "^apisix%.plugins", "^apisix%.stream%.plugins"}

            for _, path in ipairs({"apisix/plugins/ssl-session-ticket.lua",
                                   "apisix/plugins/ssl-session-ticket/record.lua",
                                   "apisix/stream/plugins/ssl-session-ticket.lua"}) do
                ngx.say(path, ": [", forbidden(requires(path), ssl), "]")
            end

            for _, path in ipairs({"apisix/session_ticket/state.lua",
                                   "apisix/session_ticket/status.lua"}) do
                local mods = requires(path)
                ngx.say(path, ": [", forbidden(mods, ssl), "] [",
                        forbidden(mods, plugins), "]")
            end
        }
    }
--- response_body
apisix/plugins/ssl-session-ticket.lua: []
apisix/plugins/ssl-session-ticket/record.lua: []
apisix/stream/plugins/ssl-session-ticket.lua: []
apisix/session_ticket/state.lua: [] []
apisix/session_ticket/status.lua: [] []



=== TEST 11: the adapters publish the record of the Admin API, and a deletion
--- extra_yaml_config
plugin_attr:
  ssl-session-ticket:
    enabled: true
    key_source: external
--- stream_conf_enable
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local state = require("apisix.session_ticket.state")
            local code = h.put_keys(1, 2)
            local _, rev = h.record()
            local snap = h.wait_state(function(s) return s.origin and s.origin.revision == rev end)
            ngx.say(code, " ", snap.state, " ", #snap.keys, " ", snap.origin.source,
                    " ", snap.keys[1] == h.key(1) and snap.keys[2] == h.key(2))

            -- every adapter has had the time to see it: still one version
            ngx.sleep(2.2)
            local again = state.read()
            ngx.say("once: ", again.version == snap.version
                              and again.updated_at == snap.updated_at)

            code = h.req(h.uri, ngx.HTTP_DELETE)
            snap = h.wait_state(function(s) return s.origin == nil end)
            ngx.say(code, " ", snap.state, " ", #snap.keys)

            -- a late event of the deleted record
            ngx.say((h.publish({state = "ready", record = true, source = "external",
                                revision = rev, keys = h.raws(1, 2)})))
        }
    }
--- response_body
201 ready 2 external true
once: true
200 empty 0
stale
--- timeout: 15



=== TEST 12: only the Stream subsystem runs the adapter
--- extra_yaml_config
plugins:
  - example-plugin
plugin_attr:
  ssl-session-ticket:
    enabled: true
    key_source: external
--- stream_conf_enable
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local code = h.put_keys(3)
            local _, rev = h.record()
            local snap = h.wait_state(function(s) return s.origin and s.origin.revision == rev end)
            ngx.say(code, " ", snap.state, " ", #snap.keys, " ", snap.keys[1] == h.key(3))
        }
    }
--- response_body
201 ready 1 true
--- timeout: 15



=== TEST 13: a record the data plane cannot load is unavailable, never half used
--- extra_yaml_config
plugin_attr:
  ssl-session-ticket:
    enabled: true
    key_source: external
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local core = require("apisix.core")
            local json = require("toolkit.json")
            -- written straight into etcd, without the origin only APISIX adds
            core.etcd.set(h.etcd_key, {id = "ssl-session-ticket", keys = h.b64s(4)})
            local _, rev = h.record()
            local snap = h.wait_state(function(s) return s.origin and s.origin.revision == rev end)
            ngx.say(snap.state, " ", #snap.keys, " ", snap.error)
            local _, body = h.req("/v1/ssl_session_ticket", ngx.HTTP_GET)
            body = json.decode(body)
            ngx.say(body.status, " ", body.reason, " ", body.source_version == tostring(rev),
                    " ", body.last_apply_error)
            h.req(h.uri, ngx.HTTP_DELETE)
        }
    }
--- response_body
unavailable 0 missing origin
degraded invalid_state true missing origin
--- error_log
is unavailable: missing origin
--- timeout: 15



=== TEST 14: a disabled record publishes no key
--- extra_yaml_config
plugin_attr:
  ssl-session-ticket:
    enabled: false
    key_source: external
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local code = h.put_keys(5)
            local _, rev = h.record()
            local snap = h.wait_state(function(s) return s.origin and s.origin.revision == rev end)
            ngx.say(code, " ", snap.state, " ", #snap.keys, " ", snap.origin.disabled)
        }
    }
--- response_body
201 empty 0 true
--- timeout: 15



=== TEST 15: a process that shuts down gives its slot to a newer configuration generation
--- config
    location /t {
        content_by_lua_block {
            local state = require("apisix.session_ticket.state")
            local rec = {contexts = {{id = 1, ok = true}}}
            -- far from the slots of the real workers, on the same lane
            local old = {subsystem = "http", slot = 600, pid = 2001, generation = 2}
            local new = {subsystem = "http", slot = 600, pid = 2002, generation = 4}
            local function show(ok, err)
                ngx.say(ok, " ", err)
            end
            show(state.put_worker_record(old, rec))
            -- still serving: the third generation waits
            show(state.put_worker_record(new, rec))
            -- shutting down, with its contexts off for good
            show(state.put_worker_record(old, {contexts = rec.contexts, exiting = true}))
            show(state.put_worker_record(new, rec))
            -- an older process never takes the slot back, nor removes the record
            show(state.put_worker_record(old, {contexts = rec.contexts, exiting = true}))
            show(state.delete_worker_record(old))
            show(state.delete_worker_record(new))
        }
    }
--- response_body
true nil
nil worker record slot is in use
true nil
true nil
nil worker record slot is in use
false nil
true nil



=== TEST 16: the lock of a process that died while holding it expires
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local state = require("apisix.session_ticket.state")
            local dict = ngx.shared[state.DICT_NAME]

            -- what a process killed inside the critical section leaves
            -- behind; the real expiry is longer, shorten it for the test
            local base = (state.read_control() or {}).revision or 0
            dict:delete("lock")
            assert(dict:safe_add("lock", "dead", 0.3))

            local start = ngx.now()
            local res, err = h.publish({state = "ready", record = true,
                                        source = "external", revision = base + 100,
                                        keys = h.raws(1)})
            ngx.update_time()
            ngx.say(res or err, " after the expiry: ",
                    ngx.now() - start >= 0.25)
            ngx.say("released: ", dict:get("lock") == nil)
        }
    }
--- response_body
published after the expiry: true
released: true



=== TEST 17: a new configuration generation starts its revisions again
For example a standalone configuration, whose version starts again with the
processes of a reload.
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local state = require("apisix.session_ticket.state")

            local gen = state.read_control().generation
            ngx.say((h.publish({state = "ready", record = true, source = "external",
                               revision = 900000, keys = h.raws(1), generation = gen})))
            ngx.say((state.enter_generation(gen + 1)))
            ngx.say((h.publish({state = "ready", record = true, source = "external",
                               revision = 20, keys = h.raws(2), generation = gen + 1})))
            local snap = state.read()
            ngx.say(snap.state, " ", ngx.encode_base64(snap.keys[1]) == h.b64(2))
            -- the previous generation can no longer write
            ngx.say((h.publish({state = "ready", record = true, source = "external",
                               revision = 900001, keys = h.raws(3), generation = gen})))
        }
    }
--- response_body
published
true
published
ready true
stale



=== TEST 18: the versions of a file are numbered in the order the node holds them
A process that has not loaded the current version yet gets no number, so the
version it still has can not take the place of a newer one.
--- config
    location /t {
        content_by_lua_block {
            local state = require("apisix.session_ticket.state")
            local current
            local function is_current(v)
                return v == current
            end
            local function order(v)
                local n, err = state.load_order(v, is_current)
                return n == false and "false" or n or err
            end

            current = 1000
            local first = order(1000)
            ngx.say("loaded again: ", order(1000) == first)
            current = 2000
            local second = order(2000)
            ngx.say("newer: ", second > first)
            ngx.say("lagging: ", order(1000))
            -- restored from a backup, with its older modification time
            current = 1000
            ngx.say("restored: ", order(1000) > second)
            ngx.say("lagging after the restore: ", order(2000))
        }
    }
--- response_body
loaded again: true
newer: true
lagging: false
restored: true
lagging after the restore: false



=== TEST 19: a revocation turns off the keys published while it waited for the lock
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local state = require("apisix.session_ticket.state")
            local dict = ngx.shared[state.DICT_NAME]

            local base = (state.read_control() or {}).revision or 0
            ngx.say((h.publish({state = "ready", record = true, source = "external",
                               revision = base + 100, keys = h.raws(1)})))

            dict:delete("lock")
            assert(dict:safe_add("lock", "held", 5))
            -- runs until it waits for the lock
            local th = ngx.thread.spawn(state.revoke, state.process_generation())
            dict:delete("lock")
            -- takes the lock first, without yielding
            ngx.say((h.publish({state = "ready", record = true, source = "external",
                               revision = base + 200, keys = h.raws(2)})))
            local _, res, err = ngx.thread.wait(th)
            ngx.say(res or err)
            local snap = state.read()
            ngx.say(snap.state, " ", #snap.keys)
        }
    }
--- response_body
published
published
published
empty 0



=== TEST 20: a round that waited for the lock while its plugin was unloaded writes nothing back
--- config
    location /t {
        content_by_lua_block {
            local h = require("lib.ssl_session_ticket")
            local state = require("apisix.session_ticket.state")
            local dict = ngx.shared[state.DICT_NAME]
            local gen = state.process_generation()

            local base = (state.read_control() or {}).revision or 0
            local cand = {state = "ready", record = true, source = "external",
                          revision = base + 100, keys = h.raws(1), generation = gen}
            ngx.say((state.publish(cand)))

            local retired = false
            dict:delete("lock")
            assert(dict:safe_add("lock", "held", 5))
            -- the round of the plugin waits for the lock
            local th = ngx.thread.spawn(state.publish, cand, function()
                return not retired
            end)
            -- the plugin is unloaded, its revocation takes the lock first
            retired = true
            dict:delete("lock")
            ngx.say((state.revoke(gen)))
            local _, res, err = ngx.thread.wait(th)
            ngx.say(res or err)
            local snap = state.read()
            ngx.say(snap.state, " ", #snap.keys)
        }
    }
--- response_body
published
published
stale
empty 0
