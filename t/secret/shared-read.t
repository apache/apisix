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
    # "delay_once:<id>" seconds the first time, and fails with "status:<id>",
    # or with "status_once:<id>" the first time.
    # The Vault data holds "k6" once it is set, as it was when the read began.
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
                -- "name" is the last segment of the path
                data.name = string.gsub(ngx.var.uri, ".*/", "")
                -- under the prefixes old and new, k2 names its prefix and path
                local prefix, path = string.match(ngx.var.uri, "^/v1/(%a+)/(%a+)")
                if prefix == "old" or prefix == "new" then
                    data.k2 = prefix .. "-" .. path
                end
                local status = mock_read(ngx.var.uri)
                if status then
                    ngx.status = status
                    return ngx.say('{"errors":["mock error"]}')
                end
                if ngx.var.uri == "/v1/kv/apisix/nullable" then
                    return ngx.say('{"data":{"user":null}}')
                end
                ngx.say(require("toolkit.json").encode({data = data}))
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
                local arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:"
                local secrets = {
                    creds = json.encode(fields),
                    ["team/app"] = json.encode({user = "app-user", password = "app-pass"}),
                    [arn .. "team/app-AbCdEf"] = json.encode({password = "arn-pass"}),
                    a = json.encode({b = "field b of a"}),
                    ["a/b"] = "secret a/b",
                    plain = "plain text",
                    falsy = "false",
                    nullable = '{"user":null}',
                    escaped = json.encode({["user:alice"] = "colon", ["50%"] = "percent",
                                           ["a+b"] = "plus", user = "plain"}),
                    arn = json.encode({user = "field user of arn"}),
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
        local status = dict:get("status_once:" .. id)
        if status then
            dict:delete("status_once:" .. id)
            return status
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

            -- later reads are not served from an earlier one
            ngx.say(vault.get(conf, "pair/k1"), " ", vault.get(conf, "pair/k5"))
            ngx.say("reads: ", reads("/v1/kv/apisix/pair"))
        }
    }
--- response_body
v1 v2 v3 v4 v5
reads: 1
v1 v5
reads: 3



=== TEST 2: vault: waiters get the error of the read they wait for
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

            dict:delete("status:" .. path)
            ngx.say(vault.get(conf, "pair/k1"))
            ngx.say("reads: ", reads(path))
        }
    }
--- response_body
nil, err: failed to decode result, path: pair
nil, err: failed to decode result, path: pair
nil, err: failed to decode result, path: pair
reads: 1
v1
reads: 2



=== TEST 3: vault: concurrent reads with different secret configs do not share a read
--- config
    location /t {
        content_by_lua_block {
            local vault = require("apisix.secret.vault")
            -- the same content in two configs, as after a /secrets resource changes
            local confs = {vault_conf(), vault_conf()}
            ngx.shared.mock_secrets:set("delay:/v1/kv/apisix/pair", 0.3)

            local res = concurrently(function(i)
                return vault.get(confs[i], "pair/k" .. i)
            end, {1, 2})
            ngx.say(table.concat(res, " "))
            ngx.say("reads: ", reads("/v1/kv/apisix/pair"))
        }
    }
--- response_body
v1 v2
reads: 2



=== TEST 4: vault: a read in a phase that cannot yield while a read is in flight returns at once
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
            -- a guard against a hang here: the read fails at once, as it
            -- does without a read in flight
            local vault = require("apisix.secret.vault")
            local start = ngx.now()
            local ok, err = pcall(vault.get, ngx.ctx.conf, "pair/k2")
            ngx.update_time()
            ngx.log(ngx.WARN, "header filter read returned after ", ngx.now() - start < 0.5,
                    ", ok: ", ok, ", err: ", err)
        }
        log_by_lua_block {
            ngx.log(ngx.WARN, "owner got ", ngx.ctx.owner_value,
                    ", reads: ", reads("/v1/kv/apisix/pair"))

            -- no read is in flight now: this one fails at once, and the next
            -- read in a phase that can yield does not wait for it
            local vault = require("apisix.secret.vault")
            local conf = ngx.ctx.conf
            ngx.shared.mock_secrets:delete("delay:/v1/kv/apisix/pair")
            local ok = pcall(vault.get, conf, "pair/k3")
            ngx.timer.at(0, function()
                local start = ngx.now()
                local val = vault.get(conf, "pair/k4")
                ngx.update_time()
                ngx.log(ngx.WARN, "log phase read ok: ", ok, ", timer got ", val,
                        " after ", ngx.now() - start < 0.5)
            end)
        }
    }
--- response_body
done
--- wait: 1
--- error_log
header filter read returned after true, ok: false, err:
owner got v1, reads: 1
log phase read ok: false, timer got v4 after true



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
            ngx.say(table.concat(res, " "), ", waited for the timeout: ", elapsed > 1 and elapsed < 2)

            -- the waiters share one more read
            ngx.say(vault.get(conf, "pair/k3"))
            ngx.say("reads: ", reads(path))
        }
    }
--- response_body
v1 v2, waited for the timeout: true
v3
reads: 3



=== TEST 6: aws: the keys of one secret referenced as secret-id:json-key are read once in a resolution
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

            local reads_ctx = require("apisix.secret").new_read_context()
            local wrong = 0
            for i = 1, 200 do
                if aws.get(conf, "creds:user" .. i, reads_ctx) ~= "key" .. i then
                    wrong = wrong + 1
                end
            end
            ngx.say("wrong: ", wrong, ", reads: ", reads("creds"), ", all reads: ", reads(""))
        }
    }
--- response_body
key1 key2 key3
wrong: 0, reads: 2, all reads: 2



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
team/app: 3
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
reads: 3, all reads: 4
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



=== TEST 10: aws: secret-id/json-key tries the longest secret name first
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
            ngx.say("creds/user1: ", reads("creds/user1"), ", creds/user2: ",
                    reads("creds/user2"), ", creds: ", reads("creds"))

            -- only a secret that does not exist moves on to a shorter name
            ngx.say(select(2, aws.get(conf, "team/x")))
            ngx.say("team/x: ", reads("team/x"), ", team: ", reads("team"))
        }
    }
--- response_body_like
secret a/b
(?:\{"password":"app-pass","user":"app-user"\}|\{"user":"app-user","password":"app-pass"\})
key1 key2
creds/user1: 1, creds/user2: 1, creds: 2
failed to retrieve data from aws secret manager: invalid status code 400, .*AccessDeniedException.*
team/x: 1, team: 1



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



=== TEST 12: gcp: concurrent reads of the fields of one secret make one request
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
            ngx.say("reads: ", reads(path))
        }
    }
--- response_body
nil, err: failed to retrtive data from gcp secret manager: {"error":"mock error"}

nil, err: failed to retrtive data from gcp secret manager: {"error":"mock error"}

reads: 1
v1 v2 v3
reads: 2



=== TEST 13: vault: concurrent rebuilds of the consumer lookup table share one read
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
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

            ngx.shared.mock_secrets:set("delay:" .. path, 0.5)
            local http = require("resty.http")
            local res = concurrently(function(key)
                local res = http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                                   .. "/hello", {headers = {apikey = key}})
                return res.status
            end, {"v1", "v2", "v1", "v2"})
            -- one read for the four rebuilds, then one for the references in the
            -- plugin configurations of the consumers found
            ngx.say(table.concat(res, " "), ", reads: ", reads(path))
        }
    }
--- response_body
200 200 200 200, reads: 2



=== TEST 14: vault: a jwt-auth consumer with a literal key and a new field of a secret read before is found
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local secret = require("apisix.secret")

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
            put("/apisix/admin/routes/1", [[{
                "uri": "/hello",
                "plugins": {"jwt-auth": {}},
                "upstream": {"type": "roundrobin", "nodes": {"127.0.0.1:1980": 1}}
            }]])
            ngx.sleep(0.5)

            ngx.say(secret.fetch_by_uri("$secret://vault/mock/pair/k1"))

            ngx.shared.mock_secrets:set("k6", "v6")
            put("/apisix/admin/consumers", [[{
                "username": "jack",
                "plugins": {"jwt-auth": {"key": "jack-key",
                                         "secret": "$secret://vault/mock/pair/k6"}}
            }]])
            ngx.sleep(0.5)

            local json = require("cjson")
            local b64 = require("ngx.base64").encode_base64url
            local mac = require("resty.openssl.mac")
            local signed = b64(json.encode({typ = "JWT", alg = "HS256"})) .. "."
                           .. b64(json.encode({key = "jack-key", exp = ngx.time() + 60}))
            local token = signed .. "." .. b64(mac.new("v6", "HMAC", nil, "sha256"):final(signed))

            local res = require("resty.http").new():request_uri("http://127.0.0.1:"
                .. ngx.var.server_port .. "/hello",
                {headers = {Authorization = "Bearer " .. token}})
            ngx.say(res.status, ", reads: ", reads("/v1/kv/apisix/pair"))
        }
    }
--- response_body
v1
200, reads: 2



=== TEST 15: vault: a consumer added with a new field of a secret read before is found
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

            -- the rebuild reads the path once for both consumers, then the plugin
            -- configuration of each consumer found resolves its own reference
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
jack: 200, rose: 200, reads: 3
tom: 200, jack: 200, reads: 5



=== TEST 16: vault: a failed read is read again in the same rebuild, and no consumer is skipped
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
            for _, consumer in ipairs({{"jack", "k1"}, {"rose", "k2"}, {"tom", "k3"}}) do
                put("/apisix/admin/consumers", [[{
                    "username": "]] .. consumer[1] .. [[",
                    "plugins": {"key-auth": {"key": "$secret://vault/mock/pair/]] .. consumer[2] .. [["}}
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

            dict:set("status_once:" .. path, 500)
            ngx.say("jack: ", request("v1"), ", rose: ", request("v2"), ", tom: ", request("v3"))
            -- the rebuild reads the path twice, then the plugin configuration of
            -- each consumer found resolves its own reference
            ngx.say("reads: ", reads(path))
        }
    }
--- response_body
jack: 200, rose: 200, tom: 200
reads: 5
--- error_log
failed to resolve secret reference: $secret://vault/mock/pair/k1



=== TEST 17: vault: after an outage, the consumers are found again within the retry backoff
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
            for _, consumer in ipairs({{"jack", "k1"}, {"rose", "k2"}, {"tom", "k3"}}) do
                put("/apisix/admin/consumers", [[{
                    "username": "]] .. consumer[1] .. [[",
                    "plugins": {"key-auth": {"key": "$secret://vault/mock/pair/]] .. consumer[2] .. [["}}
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

            dict:set("status:" .. path, 500)
            local allowed = 0
            local deadline = ngx.now() + 1.5
            while ngx.now() < deadline do
                if request("v1") ~= 401 then
                    allowed = allowed + 1
                end
                ngx.sleep(0.1)
            end
            -- two rebuilds, 1 second apart, each reading the path twice
            ngx.say("outage: allowed: ", allowed, ", reads: ", reads(path))

            dict:delete("status:" .. path)
            local start = ngx.now()
            local status = request("v1")
            while status ~= 200 and ngx.now() < start + 5 do
                ngx.sleep(0.1)
                status = request("v1")
            end
            ngx.update_time()
            local elapsed = ngx.now() - start
            -- the next rebuild waits 2 seconds after the second one
            ngx.say("recovered after the backoff: ", elapsed > 1 and elapsed < 2.5)
            ngx.say("jack: ", status, ", rose: ", request("v2"), ", tom: ", request("v3"))
        }
    }
--- response_body
outage: allowed: 0, reads: 4
recovered after the backoff: true
jack: 200, rose: 200, tom: 200
--- error_log
failed to resolve secret reference in consumer auth credential
--- timeout: 15



=== TEST 18: vault: a clean rebuild clears a pending retry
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
            for _, consumer in ipairs({{"jack", "k1"}, {"rose", "k2"}, {"tom", "k3"}}) do
                put("/apisix/admin/consumers", [[{
                    "username": "]] .. consumer[1] .. [[",
                    "plugins": {"key-auth": {"key": "$secret://vault/mock/pair/]] .. consumer[2] .. [["}}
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

            dict:set("status:" .. path, 500)
            ngx.say("outage: ", request("v1"))

            -- the reference is fixed before the retry deadline
            dict:delete("status:" .. path)
            put("/apisix/admin/consumers", [[{
                "username": "tom",
                "plugins": {"key-auth": {"key": "$secret://vault/mock/pair/k3"}}
            }]])
            ngx.sleep(0.5)
            ngx.say("fixed: ", request("v1"))

            -- no rebuild once the deadline of the failed one has passed
            local secret = require("apisix.secret")
            local new_read_context = secret.new_read_context
            local rebuilds = 0
            secret.new_read_context = function()
                rebuilds = rebuilds + 1
                return new_read_context()
            end
            ngx.sleep(1)
            local status = request("v1")
            secret.new_read_context = new_read_context
            ngx.say("after the deadline: ", status, ", rebuilds: ", rebuilds)
        }
    }
--- response_body
outage: 401
fixed: 200
after the deadline: 200, rebuilds: 0
--- error_log
failed to resolve secret reference in consumer auth credential



=== TEST 19: aws: a secret that does not exist is probed once in a read context
--- config
    location /t {
        content_by_lua_block {
            local aws = require("apisix.secret.aws")
            local conf = aws_conf()
            local reads_ctx = require("apisix.secret").new_read_context()
            ngx.say(aws.get(conf, "creds/user1", reads_ctx), " ",
                    aws.get(conf, "creds/user2", reads_ctx), " ",
                    aws.get(conf, "creds/user1", reads_ctx))
            ngx.say("creds/user1: ", reads("creds/user1"), ", creds: ", reads("creds"))
        }
    }
--- response_body
key1 key2 key1
creds/user1: 1, creds: 1



=== TEST 20: vault: waiters of a read that times out get its error, without a read of their own
--- config
    location /t {
        content_by_lua_block {
            local vault = require("apisix.secret.vault")
            local conf = vault_conf(0.25)
            local path = "/v1/kv/apisix/pair"
            ngx.shared.mock_secrets:set("delay:" .. path, 0.4)

            local start = ngx.now()
            local res = concurrently(function(field)
                local val, err = vault.get(conf, "pair/" .. field)
                return val, err and "timeout"
            end, {"k1", "k2", "k3", "k4", "k5"})
            ngx.update_time()
            ngx.say(table.concat(res, " "))
            ngx.say("within the request timeout: ", ngx.now() - start < 0.4,
                    ", reads: ", reads(path))
        }
    }
--- response_body
nil, err: timeout nil, err: timeout nil, err: timeout nil, err: timeout nil, err: timeout
within the request timeout: true, reads: 1
--- error_log
timeout



=== TEST 21: a read that raises an error does not make its waiters or the next reader wait
--- config
    location /t {
        content_by_lua_block {
            local shared_read = require("apisix.utils.secret-shared-read")
            local conf = {}
            local calls = 0
            local function read()
                calls = calls + 1
                if calls == 1 then
                    ngx.sleep(0.1)
                    error("broken response")
                end
                return "value"
            end

            local owner = ngx.thread.spawn(shared_read.read, nil, conf, "c", 1, read)
            ngx.sleep(0.05)
            local start = ngx.now()
            local waiter = ngx.thread.spawn(shared_read.read, nil, conf, "c", 1, read)
            ngx.say("owner: ", ngx.thread.wait(owner))
            local _, val, err = ngx.thread.wait(waiter)
            ngx.say("waiter: ", val, ", ", err)

            val = shared_read.read(nil, conf, "c", 1, read)
            ngx.update_time()
            ngx.say("next: ", val, ", without waiting: ", ngx.now() - start < 0.5,
                    ", calls: ", calls)
        }
    }
--- response_body_like
owner: false.*broken response
waiter: nil, failed to read: .*broken response
next: value, without waiting: true, calls: 2
--- error_log
broken response



=== TEST 22: vault: a failed consumer is retried in the background, and every lookup is served at once
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local dict = ngx.shared.mock_secrets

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
            for _, consumer in ipairs({{"jack", "pair/k1"}, {"rose", "bad/k1"},
                                       {"tom", "pair/k3"}}) do
                put("/apisix/admin/consumers", [[{
                    "username": "]] .. consumer[1] .. [[",
                    "plugins": {"key-auth": {"key": "$secret://vault/mock/]] .. consumer[2] .. [["}}
                }]])
            end
            put("/apisix/admin/routes/1", [[{
                "uri": "/hello",
                "plugins": {"key-auth": {}},
                "upstream": {"type": "roundrobin", "nodes": {"127.0.0.1:1980": 1}}
            }]])
            ngx.sleep(0.5)

            local bad = "/v1/kv/apisix/bad"
            dict:set("status:" .. bad, 500)
            dict:set("delay:" .. bad, 0.3)
            local http = require("resty.http")
            local function request(key)
                local res = http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                                   .. "/hello", {headers = {apikey = key}})
                return res.status
            end
            ngx.say("jack: ", request("v1"), ", bad reads: ", reads(bad))

            -- past the retry deadline, a timer rebuilds the lookup table
            ngx.sleep(1.1)
            local res = concurrently(function(key)
                local start = ngx.now()
                local status = request(key)
                ngx.update_time()
                return status .. (ngx.now() - start < 0.3 and " at once" or " waited")
            end, {"v1", "v1", "v3", "v3", "v1"})
            ngx.say(table.concat(res, ", "))
            ngx.sleep(1)
            ngx.say("bad reads: ", reads(bad))
        }
    }
--- response_body
jack: 200, bad reads: 2
200 at once, 200 at once, 200 at once, 200 at once, 200 at once
bad reads: 4
--- error_log
failed to resolve secret reference in consumer auth credential



=== TEST 23: vault: a /secrets update during a lookup table rebuild applies to the consumers resolved after it
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local consumer = require("apisix.consumer")

            local function put(uri, conf)
                local code, body = t(uri, ngx.HTTP_PUT, conf)
                if code >= 300 then
                    ngx.say(uri, ": ", body)
                end
            end
            local function wait_for(ready)
                for _ = 1, 150 do
                    if ready() then
                        return
                    end
                    ngx.sleep(0.01)
                end
                error("timed out")
            end
            local function set_prefix(prefix)
                put("/apisix/admin/secrets/vault/cut", [[{
                    "uri": "http://127.0.0.1:18300",
                    "prefix": "]] .. prefix .. [[",
                    "token": "root"
                }]])
                wait_for(function()
                    local obj = require("apisix.core").config.fetch_created_obj("/secrets")
                                                          :get("vault/cut")
                    return obj and obj.value.prefix == prefix
                end)
            end

            set_prefix("old")
            put("/apisix/admin/routes/1", [[{
                "uri": "/hello",
                "plugins": {"key-auth": {}},
                "upstream": {"type": "roundrobin", "nodes": {"127.0.0.1:1980": 1}}
            }]])
            for _, name in ipairs({"alice", "bob"}) do
                put("/apisix/admin/consumers", [[{
                    "username": "]] .. name .. [[",
                    "plugins": {"key-auth": {"key": "$secret://vault/cut/]] .. name .. [[/k2"}}
                }]])
            end
            -- alice and bob, in the order of the rebuild
            local names
            wait_for(function()
                local conf = consumer.plugin("key-auth")
                names = {}
                for _, node in ipairs(conf and conf.nodes or {}) do
                    local name = node.consumer_name
                    if name == "alice" or name == "bob" then
                        names[#names + 1] = name
                    end
                end
                return #names == 2
            end)
            local first, last = names[1], names[2]

            -- the rebuild is reading the path of the first consumer when the
            -- secret manager config changes
            ngx.shared.mock_secrets:set("delay_once:/v1/old/" .. first, 0.5)
            local rebuild = ngx.thread.spawn(consumer.find_consumer, "key-auth", "key", "any")
            wait_for(function() return reads("/v1/old/" .. first) == 1 end)
            set_prefix("new")
            ngx.thread.wait(rebuild)
            ngx.say("old reads: ", reads("/v1/old/" .. last),
                    ", new reads: ", reads("/v1/new/" .. last))

            local http = require("resty.http")
            local function request(key)
                local res = http.new():request_uri("http://127.0.0.1:" .. ngx.var.server_port
                                                   .. "/hello", {headers = {apikey = key}})
                return res.status
            end
            ngx.say("old key: ", request("old-" .. last), ", new key: ", request("new-" .. last))
        }
    }
--- response_body
old reads: 0, new reads: 1
old key: 401, new key: 200



=== TEST 24: a JSON null is a missing field
--- config
    location /t {
        content_by_lua_block {
            local vault = require("apisix.secret.vault")
            local aws = require("apisix.secret.aws")
            ngx.say(vault.get(vault_conf(), "nullable/user"))
            ngx.say(aws.get(aws_conf(), "nullable:user"))
            ngx.say(aws.get(aws_conf(), "nullable:user", require("apisix.secret").new_read_context()))
        }
    }
--- response_body
nil
nil
nil



=== TEST 25: vault: a rebuild that finishes after a newer one does not replace its map
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local consumer = require("apisix.consumer")
            local secret = require("apisix.secret")
            local dict = ngx.shared.mock_secrets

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
            put("/apisix/admin/consumers", [[{
                "username": "jack",
                "plugins": {"key-auth": {"key": "$secret://vault/mock/rotate/k6"}}
            }]])
            ngx.sleep(0.5)

            local function find(key)
                local c = consumer.find_consumer("key-auth", "key", key)
                return c and c.username or "-"
            end

            -- the first build reads the old key of jack, then stalls before it
            -- is done
            local fetch_secrets = secret.fetch_secrets
            local stalled
            secret.fetch_secrets = function(refs, use_cache, reads)
                local res = fetch_secrets(refs, use_cache, reads)
                if not use_cache and not stalled
                   and refs.key == "$secret://vault/mock/rotate/k6" then
                    stalled = true
                    ngx.sleep(0.5)
                end
                return res
            end

            dict:set("k6", "old-key")
            local first = ngx.thread.spawn(find, "old-key")
            ngx.sleep(0.1)
            dict:set("k6", "new-key")
            local second = ngx.thread.spawn(find, "any")
            ngx.thread.wait(second)
            -- the stalled build answers with the newer map too
            local _, found = ngx.thread.wait(first)
            secret.fetch_secrets = fetch_secrets
            ngx.say("stalled lookup of the old key: ", found)
            ngx.say("new: ", find("new-key"), ", old: ", find("old-key"))

            -- a rebuild after a consumer is added reuses the resolved copy of jack
            put("/apisix/admin/consumers", [[{
                "username": "tom",
                "plugins": {"key-auth": {"key": "$secret://vault/mock/pair/k3"}}
            }]])
            ngx.sleep(0.5)
            ngx.say("new: ", find("new-key"), ", old: ", find("old-key"), ", tom: ", find("v3"))
        }
    }
--- response_body
stalled lookup of the old key: -
new: jack, old: -
new: jack, old: -, tom: tom



=== TEST 26: vault: a background rebuild that raises an error is tried again later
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
            for _, consumer in ipairs({{"jack", "k4"}}) do
                put("/apisix/admin/consumers", [[{
                    "username": "]] .. consumer[1] .. [[",
                    "plugins": {"key-auth": {"key": "$secret://vault/mock/pair/]] .. consumer[2] .. [["}}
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

            local secret = require("apisix.secret")
            dict:set("status:" .. path, 500)
            ngx.say("outage: ", request("v4"))

            -- the first background rebuild raises an error
            local new_read_context = secret.new_read_context
            secret.new_read_context = function()
                error("broken rebuild")
            end
            ngx.sleep(1.1)
            ngx.say("after the deadline: ", request("v4"))
            ngx.sleep(0.2)
            secret.new_read_context = new_read_context
            dict:delete("status:" .. path)

            -- the next deadline is 2 seconds later
            local status = request("v4")
            local start = ngx.now()
            while status ~= 200 and ngx.now() < start + 4 do
                ngx.sleep(0.1)
                status = request("v4")
            end
            ngx.say("recovered: ", status)
        }
    }
--- response_body
outage: 401
after the deadline: 401
recovered: 200
--- error_log
failed to rebuild the consumer lookup map: 
--- timeout: 15



=== TEST 27: aws: a json key escapes ":" and "%" as %3A and %25
--- config
    location /t {
        content_by_lua_block {
            local aws = require("apisix.secret.aws")
            local conf = aws_conf()
            local arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:team/app-AbCdEf"
            for _, key in ipairs({"escaped:user%3Aalice", "escaped:user%3aalice",
                                  "escaped:50%25", "escaped:a+b", "escaped:%75ser",
                                  arn .. ":pass%77ord"}) do
                ngx.say(key, ": ", aws.get(conf, key))
            end
            ngx.say(select(2, aws.get(conf, "escaped:user:alice")))
        }
    }
--- response_body
escaped:user%3Aalice: colon
escaped:user%3aalice: colon
escaped:50%25: percent
escaped:a+b: plus
escaped:%75ser: plain
arn:aws:secretsmanager:us-east-1:123456789012:secret:team/app-AbCdEf:pass%77ord: arn-pass
invalid key, expected: <secret-id>:<json-key>, key: escaped:user:alice



=== TEST 28: vault: lookups during a slow first build stop building once a map is published
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local consumer = require("apisix.consumer")
            local dict = ngx.shared.mock_secrets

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
            -- two slow paths, one of them failing
            for _, c in ipairs({{"slow1", "slowa/k1"}, {"slow2", "slowb/k2"},
                                {"broken", "slowc/k3"}}) do
                put("/apisix/admin/consumers", [[{
                    "username": "]] .. c[1] .. [[",
                    "plugins": {"key-auth": {"key": "$secret://vault/mock/]] .. c[2] .. [["}}
                }]])
            end
            ngx.sleep(0.5)
            for _, path in ipairs({"slowa", "slowb", "slowc"}) do
                dict:set("delay:/v1/kv/apisix/" .. path, 0.2)
            end
            dict:set("status:/v1/kv/apisix/slowc", 500)

            -- a lookup every 50 ms, while one build takes longer than that
            local threads = {}
            for i = 1, 30 do
                threads[i] = ngx.thread.spawn(function()
                    local start = ngx.now()
                    consumer.find_consumer("key-auth", "key", "any")
                    ngx.update_time()
                    return ngx.now() - start < 0.1
                end)
                ngx.sleep(0.05)
            end
            local fast = 0
            for i = 21, 30 do
                local _, ok = ngx.thread.wait(threads[i])
                if ok then
                    fast = fast + 1
                end
            end
            for i = 1, 20 do
                ngx.thread.wait(threads[i])
            end
            ngx.say("the last 10 lookups at once: ", fast)
            ngx.say("slowc reads: ", reads("/v1/kv/apisix/slowc") <= 6)
        }
    }
--- response_body
the last 10 lookups at once: 10
slowc reads: true
--- error_log
failed to resolve secret reference in consumer auth credential



=== TEST 29: vault: concurrent first builds that fail do not back off past the base interval
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local consumer = require("apisix.consumer")
            local dict = ngx.shared.mock_secrets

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
            for _, c in ipairs({{"healthy", "slowg/k2"}, {"failing", "slowf/k5"}}) do
                put("/apisix/admin/consumers", [[{
                    "username": "]] .. c[1] .. [[",
                    "plugins": {"key-auth": {"key": "$secret://vault/mock/]] .. c[2] .. [["}}
                }]])
            end
            ngx.sleep(0.5)
            dict:set("delay:/v1/kv/apisix/slowg", 0.2)
            dict:set("delay:/v1/kv/apisix/slowf", 0.2)
            dict:set("status:/v1/kv/apisix/slowf", 500)

            local function find(key)
                local c = consumer.find_consumer("key-auth", "key", key)
                return c and c.username or "-"
            end

            -- 20 lookups while the first builds fail
            local threads = {}
            for i = 1, 20 do
                threads[i] = ngx.thread.spawn(find, "v5")
                ngx.sleep(0.05)
            end
            for i = 1, 20 do
                ngx.thread.wait(threads[i])
            end

            dict:delete("status:/v1/kv/apisix/slowf")
            local start = ngx.now()
            local found = find("v5")
            while found ~= "failing" and ngx.now() < start + 5 do
                ngx.sleep(0.1)
                found = find("v5")
            end
            ngx.update_time()
            ngx.say(found, " found within the base interval and one build: ",
                    ngx.now() - start < 2.5)
        }
    }
--- response_body
failing found within the base interval and one build: true
--- error_log
failed to resolve secret reference in consumer auth credential
--- timeout: 15



=== TEST 30: vault: a build that is not the latest does not cache its resolved copies
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local consumer = require("apisix.consumer")
            local secret = require("apisix.secret")
            local dict = ngx.shared.mock_secrets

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
            -- jack is resolved before tim, whose path is slow
            put("/apisix/admin/consumers", [[{
                "username": "jack",
                "plugins": {"key-auth": {"key": "$secret://vault/mock/rotate/k6"}}
            }]])
            put("/apisix/admin/consumers", [[{
                "username": "tim",
                "plugins": {"key-auth": {"key": "$secret://vault/mock/slowt/k3"}}
            }]])
            ngx.sleep(0.5)
            dict:set("delay:/v1/kv/apisix/slowt", 0.8)

            local function find(key)
                local c = consumer.find_consumer("key-auth", "key", key)
                return c and c.username or "-"
            end

            -- the first build resolves the old key of jack, then stalls while
            -- the second one resolves the new key and waits for tim
            local fetch_secrets = secret.fetch_secrets
            local stalled
            secret.fetch_secrets = function(refs, use_cache, reads)
                local res = fetch_secrets(refs, use_cache, reads)
                if not use_cache and not stalled
                   and refs.key == "$secret://vault/mock/rotate/k6" then
                    stalled = true
                    ngx.sleep(0.5)
                end
                return res
            end

            dict:set("k6", "old-key")
            local first = ngx.thread.spawn(find, "any")
            ngx.sleep(0.1)
            dict:set("k6", "new-key")
            local second = ngx.thread.spawn(find, "any")
            ngx.thread.wait(second)
            ngx.thread.wait(first)
            secret.fetch_secrets = fetch_secrets
            dict:delete("delay:/v1/kv/apisix/slowt")
            ngx.say("new: ", find("new-key"), ", old: ", find("old-key"))

            -- the next build reuses the resolved copy of jack
            put("/apisix/admin/consumers", [[{
                "username": "sam",
                "plugins": {"key-auth": {"key": "$secret://vault/mock/pair/k2"}}
            }]])
            ngx.sleep(0.5)
            ngx.say("new: ", find("new-key"), ", old: ", find("old-key"))
        }
    }
--- response_body
new: jack, old: -
new: jack, old: -



=== TEST 31: vault: a rebuild timer dropped uncalled is scheduled again
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local consumer = require("apisix.consumer")
            local dict = ngx.shared.mock_secrets

            local function put(uri, conf)
                local code, body = t(uri, ngx.HTTP_PUT, conf)
                if code >= 300 then
                    ngx.say(uri, ": ", body)
                end
            end
            local function find(key)
                local c = consumer.find_consumer("key-auth", "key", key)
                return c and c.username or "-"
            end
            put("/apisix/admin/secrets/vault/mock", [[{
                "uri": "http://127.0.0.1:18300",
                "prefix": "kv/apisix",
                "token": "root"
            }]])
            put("/apisix/admin/consumers", [[{
                "username": "dropped",
                "plugins": {"key-auth": {"key": "$secret://vault/mock/droph/name"}}
            }]])
            ngx.sleep(0.5)
            dict:set("status:/v1/kv/apisix/droph", 500)
            ngx.say("outage: ", find("droph"))

            -- the running timers are exhausted when the retry deadline expires,
            -- so the rebuild timer is dropped without being called
            ngx.sleep(1.1)
            for _ = 1, 300 do
                ngx.timer.at(0, function() ngx.sleep(1) end)
            end
            find("droph")
            dict:delete("status:/v1/kv/apisix/droph")

            local found = find("droph")
            local start = ngx.now()
            while found ~= "dropped" and ngx.now() < start + 4 do
                ngx.sleep(0.1)
                found = find("droph")
            end
            ngx.say("recovered: ", found)
        }
    }
--- response_body
outage: -
recovered: dropped
--- error_log
lua failed to run timer
--- timeout: 10



=== TEST 32: vault: a background rebuild of a replaced version does not publish
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local consumer = require("apisix.consumer")
            local dict = ngx.shared.mock_secrets

            local function put(uri, conf)
                local code, body = t(uri, ngx.HTTP_PUT, conf)
                if code >= 300 then
                    ngx.say(uri, ": ", body)
                end
            end
            local function find(key)
                local c = consumer.find_consumer("key-auth", "key", key)
                return c and c.username or "-"
            end
            put("/apisix/admin/secrets/vault/mock", [[{
                "uri": "http://127.0.0.1:18300",
                "prefix": "kv/apisix",
                "token": "root"
            }]])
            local secret = require("apisix.secret")
            for _, c in ipairs({{"failing2", "slowi/k1"}, {"slowpoke", "slowj/k2"}}) do
                put("/apisix/admin/consumers", [[{
                    "username": "]] .. c[1] .. [[",
                    "plugins": {"key-auth": {"key": "$secret://vault/mock/]] .. c[2] .. [["}}
                }]])
            end
            ngx.sleep(0.5)
            dict:set("status:/v1/kv/apisix/slowi", 500)
            local v1 = consumer.plugin("key-auth")
            find("any")
            ngx.sleep(1.1)

            -- the configuration changes, without slowpoke, whose path is slow
            t("/apisix/admin/consumers/slowpoke", ngx.HTTP_DELETE)
            ngx.sleep(0.5)
            dict:set("delay:/v1/kv/apisix/slowi", 0.2)
            dict:set("delay:/v1/kv/apisix/slowj", 0.6)

            -- the first build of the new version starts, then the expired
            -- previous version schedules its background rebuild
            local first = ngx.thread.spawn(find, "any")
            ngx.sleep(0.05)
            consumer.consumers_kv("key-auth", v1, "key")
            ngx.thread.wait(first)
            ngx.sleep(1)

            local new_read_context = secret.new_read_context
            local builds = 0
            secret.new_read_context = function()
                builds = builds + 1
                return new_read_context()
            end
            for _ = 1, 5 do
                find("any")
            end
            secret.new_read_context = new_read_context
            ngx.say("builds of the new version: ", builds)
        }
    }
--- response_body
builds of the new version: 0
--- error_log
failed to resolve secret reference in consumer auth credential
--- timeout: 10



=== TEST 33: vault: a failure to create the rebuild timer is logged once a minute
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local consumer = require("apisix.consumer")
            local dict = ngx.shared.mock_secrets

            local function put(uri, conf)
                local code, body = t(uri, ngx.HTTP_PUT, conf)
                if code >= 300 then
                    ngx.say(uri, ": ", body)
                end
            end
            local function find(key)
                local c = consumer.find_consumer("key-auth", "key", key)
                return c and c.username or "-"
            end
            put("/apisix/admin/secrets/vault/mock", [[{
                "uri": "http://127.0.0.1:18300",
                "prefix": "kv/apisix",
                "token": "root"
            }]])
            put("/apisix/admin/consumers", [[{
                "username": "notimer",
                "plugins": {"key-auth": {"key": "$secret://vault/mock/notimer/name"}}
            }]])
            ngx.sleep(0.5)
            dict:set("status:/v1/kv/apisix/notimer", 500)
            find("notimer")
            ngx.sleep(1.1)

            -- the pending timers are exhausted
            local function noop() end
            for _ = 1, 1100 do
                ngx.timer.at(10, noop)
            end
            local deadline = ngx.now() + 2.5
            while ngx.now() < deadline do
                find("notimer")
                ngx.sleep(0.1)
            end
            ngx.say("done")
        }
    }
--- response_body
done
--- grep_error_log eval
qr/failed to create the timer to rebuild the consumer lookup map[^:]*/
--- grep_error_log_out
failed to create the timer to rebuild the consumer lookup map 1 time(s) since the last report
--- timeout: 10
