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
    $ENV{AWS_REGION} = "us-east-1";
}

use t::APISIX 'no_plan';

repeat_each(1);
no_long_string();
no_root_location();
log_level("info");

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }

    # the region comes from the environment, not from instance metadata
    my $main_config = $block->main_config // <<_EOC_;
    env AWS_REGION=us-east-1;
_EOC_

    $block->set_value("main_config", $main_config);

    # Mock Vault, AWS Secrets Manager and GCP Secret Manager backends that
    # count their reads. A read waits for "delay:<id>" seconds, or for
    # "delay_once:<id>" seconds the first time, and fails with "status:<id>".
    my $http_config = $block->http_config // <<_EOC_;
    lua_shared_dict mock_secrets 1m;

    server {
        listen 18300;

        location /v1/ {
            content_by_lua_block {
                local status = mock_read(ngx.var.uri)
                if status then
                    ngx.status = status
                    return ngx.say('{"errors":["mock error"]}')
                end
                ngx.say(require("toolkit.json").encode({data = {
                    k1 = "v1", k2 = "v2", k3 = "v3", k4 = "v4", k5 = "v5",
                }}))
            }
        }

        location = / {
            content_by_lua_block {
                local json = require("toolkit.json")
                ngx.req.read_body()
                local id = json.decode(ngx.req.get_body_data()).SecretId
                local status = mock_read(id)

                ngx.header["Content-Type"] = "application/x-amz-json-1.1"
                if status then
                    ngx.status = status
                    return ngx.say(json.encode({
                        __type = "AccessDeniedException",
                        message = "mock error",
                    }))
                end

                local fields = {}
                for i = 1, 200 do
                    fields["user" .. i] = "key" .. i
                end
                local secrets = {
                    creds = json.encode(fields),
                    a = json.encode({b = "field b of a"}),
                    ["a/b"] = "secret a/b",
                    ["x/y"] = "secret x/y",
                    p = json.encode({other = "other"}),
                    ["p/q"] = "secret p/q",
                    t = "plain text",
                    ["t/u"] = "secret t/u",
                }
                local value = secrets[id]
                if not value then
                    ngx.status = 400
                    return ngx.say(json.encode({
                        __type = "ResourceNotFoundException",
                        message = "Secrets Manager can't find the specified secret.",
                    }))
                end
                ngx.say(json.encode({Name = id, SecretString = value}))
            }
        }

        location /token {
            content_by_lua_block {
                ngx.say('{"access_token":"token","token_type":"Bearer","expires_in":3600}')
            }
        }

        location /gcp/ {
            content_by_lua_block {
                local status = mock_read(ngx.var.uri)
                if status then
                    ngx.status = status
                    return ngx.say('{"error":"mock error"}')
                end
                ngx.say(require("toolkit.json").encode({payload = {
                    data = ngx.encode_base64('{"k1":"v1","k2":"v2","k3":"v3"}'),
                }}))
            }
        }
    }
_EOC_

    $block->set_value("http_config", $http_config);

    my $extra_init_by_lua = <<_EOC_;
    function _G.mock_read(id)
        local dict = ngx.shared.mock_secrets
        dict:incr("reads:" .. id, 1, 0)
        local delay = dict:get("delay_once:" .. id)
        if delay then
            dict:delete("delay_once:" .. id)
        else
            delay = dict:get("delay:" .. id)
        end
        if delay then
            ngx.sleep(delay)
        end
        return dict:get("status:" .. id)
    end

    function _G.vault_conf(timeout)
        return {
            uri = "http://127.0.0.1:18300",
            prefix = "kv/apisix",
            token = "root",
            timeout = timeout,
        }
    end

    function _G.aws_conf()
        return {
            endpoint_url = "http://127.0.0.1:18300",
            region = "us-east-1",
            access_key_id = "access",
            secret_access_key = "secret",
        }
    end

    function _G.gcp_conf()
        local t = require("lib.test_admin")
        local auth = require("toolkit.json").decode(t.read_file("t/secret/conf/success.json"))
        auth.token_uri = "http://127.0.0.1:18300/token"
        auth.entries_uri = "http://127.0.0.1:18300/gcp"
        return {auth_config = auth, ssl_verify = false}
    end

    function _G.reads(id)
        return ngx.shared.mock_secrets:get("reads:" .. id) or 0
    end

    -- runs f(arg) for every arg at once
    function _G.concurrently(f, args)
        local threads = {}
        for i, arg in ipairs(args) do
            threads[i] = ngx.thread.spawn(f, arg)
        end
        local res = {}
        for i, th in ipairs(threads) do
            local _, val, err = ngx.thread.wait(th)
            res[i] = tostring(val) .. (err and ", err: " .. err or "")
        end
        return res
    end
_EOC_

    $block->set_value("extra_init_by_lua", $extra_init_by_lua);
});

run_tests;

__DATA__

=== TEST 1: vault: concurrent reads of the fields of one path make one request
--- config
    location /t {
        content_by_lua_block {
            local vault = require("apisix.secret.vault")
            local conf = vault_conf()
            ngx.shared.mock_secrets:set("delay:/v1/kv/apisix/pair", 0.3)

            local res = concurrently(function(field)
                return vault.get(conf, "pair/" .. field)
            end, {"k1", "k2", "k3", "k4", "k5"})
            ngx.say(table.concat(res, " "))
            ngx.say("reads: ", reads("/v1/kv/apisix/pair"))

            ngx.say(vault.get(conf, "pair/k1"), " ", vault.get(conf, "pair/k5"))
            ngx.say("reads: ", reads("/v1/kv/apisix/pair"))
        }
    }
--- response_body
v1 v2 v3 v4 v5
reads: 1
v1 v5
reads: 1



=== TEST 2: vault: waiters get the error of the read they wait for, and errors are not cached
--- config
    location /t {
        content_by_lua_block {
            local vault = require("apisix.secret.vault")
            local conf = vault_conf()
            local dict = ngx.shared.mock_secrets
            local path = "/v1/kv/apisix/pair"
            dict:set("delay:" .. path, 0.3)
            dict:set("status:" .. path, 500)

            local res = concurrently(function(field)
                return vault.get(conf, "pair/" .. field)
            end, {"k1", "k2", "k3"})
            ngx.say(table.concat(res, "\n"))
            ngx.say("reads: ", reads(path))

            dict:delete("delay:" .. path)
            dict:set("status:" .. path, 403)
            ngx.say(select(2, vault.get(conf, "pair/k1")))
            ngx.say("reads: ", reads(path))

            dict:delete("status:" .. path)
            ngx.say(vault.get(conf, "pair/k1"), " ", vault.get(conf, "pair/k2"))
            ngx.say("reads: ", reads(path))
        }
    }
--- response_body
nil, err: failed to decode result, path: pair
nil, err: failed to decode result, path: pair
nil, err: failed to decode result, path: pair
reads: 1
failed to decode result, path: pair
reads: 2
v1 v2
reads: 3



=== TEST 3: vault: another secret config, or a changed one, reads afresh
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local secret = require("apisix.secret")
            local path = "/v1/kv/apisix/pair"

            local function put()
                local code, body = t('/apisix/admin/secrets/vault/mock',
                    ngx.HTTP_PUT,
                    [[{
                        "uri": "http://127.0.0.1:18300",
                        "prefix": "kv/apisix",
                        "token": "root"
                    }]]
                )
                if code >= 300 then
                    ngx.say(body)
                end
                -- wait for the secret config to sync
                ngx.sleep(0.5)
            end

            put()
            ngx.say(secret.fetch_by_uri("$secret://vault/mock/pair/k1"))
            ngx.say(secret.fetch_by_uri("$secret://vault/mock/pair/k2"))
            ngx.say("reads: ", reads(path))

            -- the same content in a config of its own
            local vault = require("apisix.secret.vault")
            ngx.say(vault.get(vault_conf(), "pair/k3"))
            ngx.say("reads: ", reads(path))

            -- the same content put again
            put()
            ngx.say(secret.fetch_by_uri("$secret://vault/mock/pair/k1"))
            ngx.say("reads: ", reads(path))
        }
    }
--- response_body
v1
v2
reads: 1
v3
reads: 2
v1
reads: 3



=== TEST 4: vault: a read in a phase that cannot yield does not wait, and uses a cached read
--- config
    location /t {
        content_by_lua_block {
            local vault = require("apisix.secret.vault")
            ngx.ctx.conf = vault_conf()
            ngx.shared.mock_secrets:set("delay:/v1/kv/apisix/pair", 1)

            ngx.thread.spawn(function()
                ngx.ctx.owner_value = vault.get(ngx.ctx.conf, "pair/k1")
            end)
            ngx.sleep(0.1)
            -- the header filter runs while the read is in flight
            ngx.say("done")
        }
        header_filter_by_lua_block {
            local vault = require("apisix.secret.vault")
            local start = ngx.now()
            local ok, err = pcall(vault.get, ngx.ctx.conf, "pair/k2")
            ngx.update_time()
            ngx.log(ngx.WARN, "header filter read returned after ", ngx.now() - start < 0.5,
                    ", ok: ", ok, ", err: ", err)
        }
        log_by_lua_block {
            local vault = require("apisix.secret.vault")
            local ok, val = pcall(vault.get, ngx.ctx.conf, "pair/k3")
            ngx.log(ngx.WARN, "owner got ", ngx.ctx.owner_value, ", log phase got ", val,
                    ", reads: ", reads("/v1/kv/apisix/pair"))
        }
    }
--- response_body
done
--- error_log
header filter read returned after true, ok: false, err:
owner got v1, log phase got v3, reads: 1



=== TEST 5: vault: waiters give up on a read whose owner was aborted
--- config
    location /t {
        content_by_lua_block {
            local vault = require("apisix.secret.vault")
            local conf = vault_conf(1)
            local path = "/v1/kv/apisix/pair"
            ngx.shared.mock_secrets:set("delay_once:" .. path, 3)

            local owner = ngx.thread.spawn(vault.get, conf, "pair/k1")
            ngx.sleep(0.1)
            ngx.thread.kill(owner)

            local start = ngx.now()
            local res = concurrently(function(field)
                return vault.get(conf, "pair/" .. field)
            end, {"k1", "k2"})
            ngx.update_time()
            local elapsed = ngx.now() - start
            ngx.say(table.concat(res, " "), ", waited for the timeout: ", elapsed > 0.5 and elapsed < 1.5)

            ngx.say(vault.get(conf, "pair/k3"))
            ngx.say("reads: ", reads(path))
        }
    }
--- response_body
v1 v2, waited for the timeout: true
v3
reads: 3



=== TEST 6: aws: the fields of one secret are read once
--- config
    location /t {
        content_by_lua_block {
            local aws = require("apisix.secret.aws")
            local conf = aws_conf()
            ngx.shared.mock_secrets:set("delay:creds", 0.3)

            local res = concurrently(function(i)
                return aws.get(conf, "creds/user" .. i)
            end, {1, 2, 3})
            ngx.say(table.concat(res, " "))

            local wrong = 0
            for i = 1, 200 do
                if aws.get(conf, "creds/user" .. i) ~= "key" .. i then
                    wrong = wrong + 1
                end
            end
            ngx.say("wrong: ", wrong, ", reads: ", reads("creds"),
                    ", probes: ", reads("creds/user1"))
        }
    }
--- response_body
key1 key2 key3
wrong: 0, reads: 1, probes: 0



=== TEST 7: aws: a field of a secret takes precedence over a secret named by the whole key
--- config
    location /t {
        content_by_lua_block {
            local aws = require("apisix.secret.aws")
            ngx.say(aws.get(aws_conf(), "a/b"))
            ngx.say("reads: ", reads("a"), " ", reads("a/b"))
        }
    }
--- response_body
field b of a
reads: 1 0



=== TEST 8: aws: the whole key is read as a secret name when no shorter secret holds the field
--- config
    location /t {
        content_by_lua_block {
            local aws = require("apisix.secret.aws")
            local conf = aws_conf()
            -- no secret x
            ngx.say(aws.get(conf, "x/y"))
            -- a secret p without the field q
            ngx.say(aws.get(conf, "p/q"))
            -- a secret t that is not JSON
            ngx.say(aws.get(conf, "t/u"))
            ngx.say(aws.get(conf, "x/y"))
            -- neither x nor x/z exists
            ngx.say(aws.get(conf, "x/z"))

            for _, id in ipairs({"x", "x/y", "p", "p/q", "t", "t/u", "x/z"}) do
                ngx.say(id, ": ", reads(id))
            end
        }
    }
--- response_body_like
secret x/y
secret p/q
secret t/u
secret x/y
nilfailed to retrieve data from aws secret manager: invalid status code 400, .*ResourceNotFoundException.*
x: 1
x/y: 1
p: 1
p/q: 1
t: 1
t/u: 1
x/z: 1



=== TEST 9: aws: a secret that does not exist is cached, other errors are not
--- config
    location /t {
        content_by_lua_block {
            local aws = require("apisix.secret.aws")
            local conf = aws_conf()
            ngx.say(select(2, aws.get(conf, "missing")) ~= nil)
            ngx.say(select(2, aws.get(conf, "missing")) ~= nil)
            ngx.say("missing: ", reads("missing"))

            ngx.shared.mock_secrets:set("status:a", 400)
            ngx.say(select(2, aws.get(conf, "a/b")))
            ngx.say("a: ", reads("a"), ", a/b: ", reads("a/b"))
            ngx.shared.mock_secrets:set("status:a", 500)
            ngx.say(select(2, aws.get(conf, "a/b")))
            ngx.shared.mock_secrets:delete("status:a")
            ngx.say(aws.get(conf, "a/b"))
            ngx.say(aws.get(conf, "a/b"))
            ngx.say("a: ", reads("a"), ", a/b: ", reads("a/b"))
        }
    }
--- response_body_like
true
true
missing: 1
failed to retrieve data from aws secret manager: invalid status code 400, .*AccessDeniedException.*
a: 1, a/b: 0
failed to retrieve data from aws secret manager: invalid status code 500, .*AccessDeniedException.*
field b of a
field b of a
a: 3, a/b: 0



=== TEST 10: gcp: concurrent reads of the fields of one secret make one request, errors are not cached
--- config
    location /t {
        content_by_lua_block {
            local gcp = require("apisix.secret.gcp")
            local conf = gcp_conf()
            local dict = ngx.shared.mock_secrets
            local path = "/gcp/projects/apisix/secrets/pair/versions/latest:access"
            dict:set("delay:" .. path, 0.3)
            dict:set("status:" .. path, 503)

            local res = concurrently(function(field)
                return gcp.get(conf, "pair/" .. field)
            end, {"k1", "k2"})
            ngx.say(table.concat(res, "\n"))
            ngx.say("reads: ", reads(path))

            dict:delete("status:" .. path)
            res = concurrently(function(field)
                return gcp.get(conf, "pair/" .. field)
            end, {"k1", "k2", "k3"})
            ngx.say(table.concat(res, " "))
            ngx.say(gcp.get(conf, "pair/k1"))
            ngx.say("reads: ", reads(path))
        }
    }
--- response_body
nil, err: failed to retrtive data from gcp secret manager: {"error":"mock error"}

nil, err: failed to retrtive data from gcp secret manager: {"error":"mock error"}

reads: 1
v1 v2 v3
v1
reads: 2
