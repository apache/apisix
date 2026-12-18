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
    # The Vault data holds "k6" once it is set, as it was when the read began.
    # The AWS secret "rotating" holds the number of its reads so far.
    my $http_config = $block->http_config // <<_EOC_;
    lua_shared_dict mock_secrets 1m;

    server {
        listen 18300;

        location /v1/ {
            content_by_lua_block {
                local data = {
                    k1 = "v1", k2 = "v2", k3 = "v3", k4 = "v4", k5 = "v5",
                    k6 = ngx.shared.mock_secrets:get("k6"),
                }
                local status = mock_read(ngx.var.uri)
                if status then
                    ngx.status = status
                    return ngx.say('{"errors":["mock error"]}')
                end
                ngx.say(require("toolkit.json").encode({data = data}))
            }
        }

        location = / {
            content_by_lua_block {
                local json = require("toolkit.json")
                ngx.req.read_body()
                local id = json.decode(ngx.req.get_body_data()).SecretId
                local version = reads(id) + 1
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
                local arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:"
                local secrets = {
                    creds = json.encode(fields),
                    ["team/app"] = json.encode({user = "app-user", password = "app-pass"}),
                    [arn .. "team/app-AbCdEf"] = json.encode({password = "arn-pass"}),
                    a = json.encode({b = "field b of a"}),
                    ["a/b"] = "secret a/b",
                    plain = "plain text",
                    falsy = "false",
                    arn = json.encode({user = "field user of arn"}),
                    rotating = json.encode({version = version}),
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
        dict:incr("reads", 1, 0)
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

    -- the reads of id, or of every id when it is ""
    function _G.reads(id)
        local dict = ngx.shared.mock_secrets
        if id == "" then
            return dict:get("reads") or 0
        end
        return dict:get("reads:" .. id) or 0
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



=== TEST 6: aws: the keys of one secret referenced as secret-id:json-key are read once
--- config
    location /t {
        content_by_lua_block {
            local aws = require("apisix.secret.aws")
            local conf = aws_conf()
            ngx.shared.mock_secrets:set("delay:creds", 0.3)

            local res = concurrently(function(i)
                return aws.get(conf, "creds:user" .. i)
            end, {1, 2, 3})
            ngx.say(table.concat(res, " "))

            local wrong = 0
            for i = 1, 200 do
                if aws.get(conf, "creds:user" .. i) ~= "key" .. i then
                    wrong = wrong + 1
                end
            end
            ngx.say("wrong: ", wrong, ", reads: ", reads("creds"), ", all reads: ", reads(""))
        }
    }
--- response_body
key1 key2 key3
wrong: 0, reads: 1, all reads: 1



=== TEST 7: aws: secret-id:json-key reads only the named secret, whose name may contain slashes
--- config
    location /t {
        content_by_lua_block {
            local aws = require("apisix.secret.aws")
            local conf = aws_conf()
            ngx.say(aws.get(conf, "team/app:password"))
            ngx.say(aws.get(conf, "team/app:user"))
            -- a secret a/b exists, but a:b is the field b of a
            ngx.say(aws.get(conf, "a:b"))
            ngx.say(aws.get(conf, "team/app:missing"))
            ngx.say(aws.get(conf, "plain:field"))
            ngx.say(aws.get(conf, "falsy:field"))
            ngx.say(aws.get(conf, "team/missing:password"))

            for _, id in ipairs({"team/app", "a", "a/b", "plain", "falsy", "team/missing",
                                 "team/missing:password", "team"}) do
                ngx.say(id, ": ", reads(id))
            end
        }
    }
--- response_body_like
app-pass
app-user
field b of a
nil
nilfailed to decode result, secret: plain, field: field, err: .*
nilfailed to decode result, secret: falsy, field: field, err: not a JSON object
nilfailed to retrieve data from aws secret manager: invalid status code 400, .*ResourceNotFoundException.*
team/app: 1
a: 1
a/b: 0
plain: 1
falsy: 1
team/missing: 1
team/missing:password: 0
team: 0



=== TEST 8: aws: an ARN secret id, with and without a json key, and a secret named arn
--- config
    location /t {
        content_by_lua_block {
            local aws = require("apisix.secret.aws")
            local conf = aws_conf()
            local arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:team/app-AbCdEf"
            ngx.say(aws.get(conf, arn .. ":password"))
            ngx.say(aws.get(conf, arn))
            ngx.say(aws.get(conf, arn .. "/password"))
            ngx.say("reads: ", reads(arn), ", all reads: ", reads(""))

            -- a secret named arn is referenced with a slash, as arn: starts an ARN
            ngx.say(aws.get(conf, "arn/user"))
            ngx.say(select(2, aws.get(conf, "arn:user")))
        }
    }
--- response_body_like
arn-pass
\{"password":"arn-pass"\}
arn-pass
reads: 1, all reads: 2
field user of arn
failed to retrieve data from aws secret manager: invalid status code 400, .*ResourceNotFoundException.*



=== TEST 9: aws: a json key with more colon-separated segments is invalid
--- config
    location /t {
        content_by_lua_block {
            local aws = require("apisix.secret.aws")
            local conf = aws_conf()
            local arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:team/app-AbCdEf"
            for _, key in ipairs({"creds:user1:AWSCURRENT", "creds:", ":user1",
                                  arn .. ":password:AWSCURRENT"}) do
                ngx.say(select(2, aws.get(conf, key)))
            end
            ngx.say("all reads: ", reads(""))
        }
    }
--- response_body
invalid key, expected: <secret-id>:<json-key>, key: creds:user1:AWSCURRENT
invalid key, expected: <secret-id>:<json-key>, key: creds:
invalid key, expected: <secret-id>:<json-key>, key: :user1
invalid key, expected: <secret-id>:<json-key>, key: arn:aws:secretsmanager:us-east-1:123456789012:secret:team/app-AbCdEf:password:AWSCURRENT
all reads: 0



=== TEST 10: aws: secret-id/json-key tries the longest secret name first, and caches what does not exist
--- config
    location /t {
        content_by_lua_block {
            local aws = require("apisix.secret.aws")
            local conf = aws_conf()
            -- both exist: the longest secret name wins
            ngx.say(aws.get(conf, "a/b"))
            -- with a secret team that cannot be read, the whole key still resolves
            ngx.shared.mock_secrets:set("status:team", 400)
            ngx.say(aws.get(conf, "team/app"))

            ngx.say(aws.get(conf, "creds/user1"), " ", aws.get(conf, "creds/user2"))
            ngx.say(aws.get(conf, "creds/user1"))
            ngx.say("creds/user1: ", reads("creds/user1"), ", creds/user2: ",
                    reads("creds/user2"), ", creds: ", reads("creds"))

            -- other errors are not cached
            ngx.say(select(2, aws.get(conf, "team/x")))
            ngx.say(select(2, aws.get(conf, "team/x")))
            ngx.say("team/x: ", reads("team/x"), ", team: ", reads("team"))
        }
    }
--- response_body_like
secret a/b
(?:\{"password":"app-pass","user":"app-user"\}|\{"user":"app-user","password":"app-pass"\})
key1 key2
key1
creds/user1: 1, creds/user2: 1, creds: 1
failed to retrieve data from aws secret manager: invalid status code 400, .*AccessDeniedException.*
failed to retrieve data from aws secret manager: invalid status code 400, .*AccessDeniedException.*
team/x: 1, team: 2



=== TEST 11: vault: the flight of an aborted read does not outlive its request
--- config
    location /t {
        content_by_lua_block {
            local vault = require("apisix.secret.vault")
            local conf = vault_conf(3)
            local path = "/v1/kv/apisix/pair"
            ngx.shared.mock_secrets:set("delay_once:" .. path, 3)

            local owner = ngx.thread.spawn(vault.get, conf, "pair/k1")
            ngx.sleep(0.1)
            ngx.thread.kill(owner)
            owner = nil
            collectgarbage()
            collectgarbage()

            local start = ngx.now()
            ngx.say(vault.get(conf, "pair/k2"))
            ngx.update_time()
            ngx.say("waited: ", ngx.now() - start > 0.5, ", reads: ", reads(path))
        }
    }
--- response_body
v2
waited: false, reads: 2



=== TEST 12: gcp: concurrent reads of the fields of one secret make one request, errors are not cached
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



=== TEST 13: aws: a read that finishes late does not replace the result of a later read
--- config
    location /t {
        content_by_lua_block {
            local aws = require("apisix.secret.aws")
            local conf = aws_conf()
            -- the first read outlasts the 5 second wait of the second one
            ngx.shared.mock_secrets:set("delay_once:rotating", 7)

            local first = ngx.thread.spawn(aws.get, conf, "rotating:version")
            ngx.sleep(0.1)
            ngx.say("second: ", aws.get(conf, "rotating:version"))
            local _, version = ngx.thread.wait(first)
            ngx.say("first: ", version)
            ngx.say("third: ", aws.get(conf, "rotating:version"), ", reads: ", reads("rotating"))
        }
    }
--- response_body
second: 2
first: 1
third: 2, reads: 2
--- timeout: 15



=== TEST 14: vault: a resolution without the cache reads afresh, without joining a read in flight
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local secret = require("apisix.secret")
            local dict = ngx.shared.mock_secrets
            local path = "/v1/kv/apisix/pair"

            local code, body = t('/apisix/admin/secrets/vault/mock',
                ngx.HTTP_PUT,
                [[{
                    "uri": "http://127.0.0.1:18300",
                    "prefix": "kv/apisix",
                    "token": "root"
                }]]
            )
            if code >= 300 then
                return ngx.say(body)
            end
            ngx.sleep(0.5)

            -- a read in flight that began before k6 was added
            dict:set("delay_once:" .. path, 1)
            local cached = ngx.thread.spawn(secret.fetch_by_uri, "$secret://vault/mock/pair/k1")
            ngx.sleep(0.1)
            dict:set("k6", "v6")

            local start = ngx.now()
            local refs = secret.fetch_secrets({k6 = "$secret://vault/mock/pair/k6",
                                               k1 = "$secret://vault/mock/pair/k1"}, false)
            ngx.update_time()
            ngx.say(refs.k6, " ", refs.k1, ", waited: ", ngx.now() - start > 0.5,
                    ", reads: ", reads(path))

            ngx.say(select(2, ngx.thread.wait(cached)))
            -- the read in flight finished last, but the fresh read stays cached
            ngx.say(secret.fetch_by_uri("$secret://vault/mock/pair/k6"), ", reads: ", reads(path))
        }
    }
--- response_body
v6 v1, waited: false, reads: 2
v1
v6, reads: 2



=== TEST 15: vault: a consumer added within the cache TTL, with a new field of a cached secret, is found
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local dict = ngx.shared.mock_secrets
            local path = "/v1/kv/apisix/pair"

            local function put(uri, conf)
                local code, body = t(uri, ngx.HTTP_PUT, conf)
                if code >= 300 then
                    ngx.say(uri, ": ", body)
                end
            end
            put("/apisix/admin/secrets/vault/mock", [[{
                "uri": "http://127.0.0.1:18300",
                "prefix": "kv/apisix",
                "token": "root"
            }]])
            for name, field in pairs({jack = "k1", rose = "k2"}) do
                put("/apisix/admin/consumers", [[{
                    "username": "]] .. name .. [[",
                    "plugins": {"key-auth": {"key": "$secret://vault/mock/pair/]] .. field .. [["}}
                }]])
            end
            put("/apisix/admin/routes/1", [[{
                "uri": "/hello",
                "plugins": {"key-auth": {}},
                "upstream": {"type": "roundrobin", "nodes": {"127.0.0.1:1980": 1}}
            }]])
            ngx.sleep(0.5)

            local http = require("resty.http")
            local function request(key)
                local res = http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                                   .. "/hello", {headers = {apikey = key}})
                return res.status
            end

            -- one read for both consumers
            ngx.say("jack: ", request("v1"), ", rose: ", request("v2"), ", reads: ", reads(path))

            dict:set("k6", "v6")
            put("/apisix/admin/consumers", [[{
                "username": "tom",
                "plugins": {"key-auth": {"key": "$secret://vault/mock/pair/k6"}}
            }]])
            ngx.sleep(0.5)
            ngx.say("tom: ", request("v6"), ", jack: ", request("v1"), ", reads: ", reads(path))
        }
    }
--- response_body
jack: 200, rose: 200, reads: 1
tom: 200, jack: 200, reads: 2



=== TEST 16: vault: a failed read is not shared by the consumers of one rebuild
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local dict = ngx.shared.mock_secrets
            local path = "/v1/kv/apisix/pair"

            local function put(uri, conf)
                local code, body = t(uri, ngx.HTTP_PUT, conf)
                if code >= 300 then
                    ngx.say(uri, ": ", body)
                end
            end
            put("/apisix/admin/secrets/vault/mock", [[{
                "uri": "http://127.0.0.1:18300",
                "prefix": "kv/apisix",
                "token": "root"
            }]])
            for name, field in pairs({jack = "k1", rose = "k2"}) do
                put("/apisix/admin/consumers", [[{
                    "username": "]] .. name .. [[",
                    "plugins": {"key-auth": {"key": "$secret://vault/mock/pair/]] .. field .. [["}}
                }]])
            end
            put("/apisix/admin/routes/1", [[{
                "uri": "/hello",
                "plugins": {"key-auth": {}},
                "upstream": {"type": "roundrobin", "nodes": {"127.0.0.1:1980": 1}}
            }]])
            ngx.sleep(0.5)

            -- the first read fails, the next one succeeds
            dict:set("status:" .. path, 500)
            local mock_read = _G.mock_read
            _G.mock_read = function(id)
                local status = mock_read(id)
                dict:delete("status:" .. path)
                return status
            end

            local http = require("resty.http")
            local function request(key)
                local res = http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                                   .. "/hello", {headers = {apikey = key}})
                return res.status
            end
            -- the consumer resolved first is skipped until the consumers change,
            -- the other one reads again
            local found = 0
            for _, key in ipairs({"v1", "v2"}) do
                if request(key) == 200 then
                    found = found + 1
                end
            end
            ngx.say("found: ", found, ", reads: ", reads(path))
        }
    }
--- response_body
found: 1, reads: 2
--- error_log
failed to resolve secret reference in consumer auth credential, skipping consumer
