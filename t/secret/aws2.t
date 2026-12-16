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
    $ENV{AWS_ACCESS_KEY_ID} = "access";
    $ENV{AWS_SECRET_ACCESS_KEY} = "secret";
    $ENV{AWS_SESSION_TOKEN} = "token";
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

    # A mock AWS Secrets Manager holding one secret, "site/pair", whose name
    # contains a slash. Every read returns the next version of its cert and key.
    # Any other id is not found, and the probe of "site/pair/key" is slow.
    my $http_config = $block->http_config // <<_EOC_;
    lua_shared_dict mock_aws 1m;

    server {
        listen 18201;

        location / {
            content_by_lua_block {
                local json = require("toolkit.json")
                local dict = ngx.shared.mock_aws
                ngx.req.read_body()
                local id = json.decode(ngx.req.get_body_data()).SecretId
                dict:incr("requests:" .. id, 1, 0)

                ngx.header["Content-Type"] = "application/x-amz-json-1.1"
                if id == "site/pair" then
                    local version = dict:incr("reads", 1, 0)
                    ngx.say(json.encode({Name = id, SecretString = json.encode({
                        cert = "cert-" .. version,
                        key = "key-" .. version,
                    })}))
                    return
                end

                if id == "site/pair/key" then
                    ngx.sleep(1.2)
                end
                ngx.status = 400
                ngx.say(json.encode({
                    __type = "ResourceNotFoundException",
                    message = "Secrets Manager can't find the specified secret.",
                }))
            }
        }
    }
_EOC_

    $block->set_value("http_config", $http_config);
});

run_tests;

__DATA__

=== TEST 1: a secret config pointing at the mock
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/secrets/aws/mock',
                ngx.HTTP_PUT,
                [[{
                    "endpoint_url": "http://127.0.0.1:18201",
                    "region": "us-east-1",
                    "access_key_id": "access",
                    "secret_access_key": "secret"
                }]]
            )
            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- response_body
passed



=== TEST 2: a cert and key resolved together come from the same read however slow the probes
--- config
    location /t {
        content_by_lua_block {
            -- wait for the secret config to sync
            ngx.sleep(0.5)

            -- the probe of site/pair/key takes longer than a second
            local conf, err = require("apisix.secret").fetch_ssl_secrets({
                cert = "$secret://aws/mock/site/pair/cert",
                key = "$secret://aws/mock/site/pair/key",
            })
            if not conf then
                return ngx.say("failed to fetch: ", err)
            end
            ngx.say(conf.cert, " ", conf.key)
            ngx.say("reads: ", ngx.shared.mock_aws:get("requests:site/pair"))
        }
    }
--- response_body
cert-1 key-1
reads: 1



=== TEST 3: concurrent not-found probes of a full key share one request
--- config
    location /t {
        content_by_lua_block {
            local aws = require("apisix.secret.aws")
            local conf = {
                endpoint_url = "http://127.0.0.1:18201",
                region = "us-east-1",
                access_key_id = "access",
                secret_access_key = "secret",
            }
            local dict = ngx.shared.mock_aws

            local threads = {}
            for i = 1, 3 do
                threads[i] = ngx.thread.spawn(aws.get, conf, "site/pair/cert")
            end
            for i = 1, 3 do
                local _, val = ngx.thread.wait(threads[i])
                ngx.say(val)
            end
            ngx.say("probes: ", dict:get("requests:site/pair/cert"),
                    ", reads: ", dict:get("requests:site/pair"))

            -- a completed probe is not reused
            ngx.say(aws.get(conf, "site/pair/cert"))
            ngx.say("probes: ", dict:get("requests:site/pair/cert"),
                    ", reads: ", dict:get("requests:site/pair"))
        }
    }
--- response_body
cert-1
cert-1
cert-1
probes: 1, reads: 1
cert-2
probes: 2, reads: 2
