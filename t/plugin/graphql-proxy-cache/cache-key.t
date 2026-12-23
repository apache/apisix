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
use MIME::Base64 qw(encode_base64);

repeat_each(1);
no_long_string();
no_shuffle();
no_root_location();

add_block_preprocessor(sub {
    my ($block) = @_;

    $block->set_value("http_config", <<_EOC_);
    # for proxy cache, Test::Nginx removes the *_cache directories of the last run
    lua_shared_dict memory_cache 50m;
    proxy_cache_path disk_cache levels=1:2 keys_zone=disk_cache_one:50m inactive=1d max_size=1G;
_EOC_

    # The response names the user and tells how many times the upstream has got the same
    # request, so a cached response can be told from a new one.
    $block->set_value("upstream_server_config", <<_EOC_);
        location /graphql {
            content_by_lua_block {
                ngx.req.read_body()
                local request = ngx.var.request_method .. " " .. ngx.var.request_uri
                local count = ngx.shared.test:incr(request .. (ngx.req.get_body_data() or ""),
                                                   1, 0)
                local user = ngx.var.http_authorization or ngx.var.http_cookie or "nobody"
                ngx.say(request, ", ", user, ", ", count)
            }
        }

        location = /introspect {
            content_by_lua_block {
                ngx.req.read_body()
                ngx.say('{"active":true,"sub":"', ngx.req.get_post_args().token, '"}')
            }
        }
_EOC_

    $block->set_value("extra_yaml_config", <<_EOC_);
plugins:
    - serverless-pre-function
    - openid-connect
    - jwt-auth
    - hmac-auth
    - key-auth
    - proxy-rewrite
    - graphql-proxy-cache
_EOC_

    $block->set_value("apisix_yaml", <<_EOC_);
consumers:
  - id: jack
    username: jack
    plugins:
      jwt-auth:
        key: jack-key
        secret: jack-secret-with-at-least-32-bytes
      hmac-auth:
        key_id: jack-key-id
        secret_key: jack-secret-key
      key-auth:
        key: jack-api-key
  - id: jack/credentials/one
    plugins:
      key-auth:
        key: jack-api-key-one
  - id: jack/credentials/two
    plugins:
      key-auth:
        key: jack-api-key-two
  - username: rose
    plugins:
      hmac-auth:
        key_id: rose-key-id
        secret_key: rose-secret-key
      key-auth:
        key: rose-api-key
        # an extra field, only the key_id of hmac-auth has a meaning
        key_id: unused
upstreams:
  - id: 1
    nodes:
      "127.0.0.1:1980": 1
    type: roundrobin
routes:
  - id: 1
    uris:
      - /graphql
      - /graphql/*
    plugins:
      graphql-proxy-cache:
        cache_strategy: memory
        cache_zone: memory_cache
    upstream_id: 1
  - id: 2
    uri: /graphql/disk
    plugins:
      graphql-proxy-cache: {}
    upstream_id: 1
  - id: 3
    uri: /graphql/shared
    plugins:
      graphql-proxy-cache:
        cache_strategy: memory
        cache_zone: memory_cache
        consumer_isolation: false
    upstream_id: 1
  - id: 4
    uri: /graphql/jwt
    plugins:
      jwt-auth: {}
      graphql-proxy-cache:
        cache_strategy: memory
        cache_zone: memory_cache
    upstream_id: 1
  - id: 5
    uri: /graphql/hmac
    plugins:
      hmac-auth:
        clock_skew: 3153600000
      graphql-proxy-cache:
        cache_strategy: memory
        cache_zone: memory_cache
    upstream_id: 1
  - id: 6
    uri: /graphql/shared-by-consumers
    plugins:
      key-auth:
        hide_credentials: true
      graphql-proxy-cache:
        cache_strategy: memory
        cache_zone: memory_cache
        consumer_isolation: false
    upstream_id: 1
  - id: 7
    uri: /graphql/external-user
    plugins:
      serverless-pre-function:
        phase: rewrite
        functions:
          - "return function(_, ctx) ctx.external_user = {name = ctx.var.http_x_name} end"
      graphql-proxy-cache:
        cache_strategy: memory
        cache_zone: memory_cache
    upstream_id: 1
  - id: 8
    uri: /graphql/rewrite
    plugins:
      proxy-rewrite:
        uri: "/graphql/\$http_x_tenant"
      graphql-proxy-cache:
        cache_strategy: memory
        cache_zone: memory_cache
    upstream_id: 1
  - id: 9
    uri: /graphql/key-auth
    plugins:
      key-auth: {}
      graphql-proxy-cache:
        cache_strategy: memory
        cache_zone: memory_cache
    upstream_id: 1
  - id: 10
    uri: /graphql/hmac-rewrite
    plugins:
      hmac-auth:
        clock_skew: 3153600000
      proxy-rewrite:
        headers:
          set:
            Authorization: "Bearer \$http_x_name"
      graphql-proxy-cache:
        cache_strategy: memory
        cache_zone: memory_cache
    upstream_id: 1
  - id: 11
    uri: /graphql/openid-connect
    plugins:
      openid-connect:
        client_id: apisix
        client_secret: secret
        discovery: http://127.0.0.1:1980/.well-known/openid-configuration
        introspection_endpoint: http://127.0.0.1:1980/introspect
        bearer_only: true
        set_access_token_header: false
      proxy-rewrite:
        headers:
          set:
            Authorization: Bearer gateway
      graphql-proxy-cache:
        cache_strategy: memory
        cache_zone: memory_cache
    upstream_id: 1
#END
_EOC_
});

our $query = '{"query":"{me}"}';
our $json = "Content-Type: application/json";
our $graphql = "Content-Type: application/graphql";
our @headers = qw(Proxy-Authorization X-Rbac-Token X-Access-Token X-Raw-ID-Token X-Refresh-Token
                  X-ID-Token X-Userinfo);

sub claims {
    return encode_base64($_[0], "");
}

run_tests;

__DATA__

=== TEST 1: the cache is partitioned by the Authorization header
--- request eval
[("POST /graphql/authorization\n$::query") x 4]
--- more_headers eval
[
    "$::json\nAuthorization: Bearer alice",
    "$::json\nAuthorization: Bearer alice",
    "$::json\nAuthorization: Bearer bob",
    $::json,
]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: MISS",
]
--- response_body eval
[
    "POST /graphql/authorization, Bearer alice, 1\n",
    "POST /graphql/authorization, Bearer alice, 1\n",
    "POST /graphql/authorization, Bearer bob, 2\n",
    "POST /graphql/authorization, nobody, 3\n",
]



=== TEST 2: the user name of Basic authentication does not stand for the user
--- request eval
[("POST /graphql/basic\n$::query") x 2]
--- more_headers eval
[
    "$::json\nAuthorization: Basic YWxpY2U6cmlnaHQ=",
    "$::json\nAuthorization: Basic YWxpY2U6d3Jvbmc=",
]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: MISS",
]
--- response_body eval
[
    "POST /graphql/basic, Basic YWxpY2U6cmlnaHQ=, 1\n",
    "POST /graphql/basic, Basic YWxpY2U6d3Jvbmc=, 2\n",
]



=== TEST 3: the cache is partitioned by all lines of the Cookie header
--- request eval
[("POST /graphql/cookie\n$::query") x 3]
--- more_headers eval
[
    "$::json\nCookie: theme=dark\nCookie: session=alice",
    "$::json\nCookie: theme=dark\nCookie: session=alice",
    "$::json\nCookie: theme=dark\nCookie: session=bob",
]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
    "Apisix-Cache-Status: MISS",
]
--- response_body eval
[
    "POST /graphql/cookie, theme=dark; session=alice, 1\n",
    "POST /graphql/cookie, theme=dark; session=alice, 1\n",
    "POST /graphql/cookie, theme=dark; session=bob, 2\n",
]



=== TEST 4: the cache is partitioned by the other headers that identify the user
--- request eval
[map { ("POST /graphql/$_\n$::query") x 3 } @::headers]
--- more_headers eval
[map { ("$::json\n$_: alice", "$::json\n$_: bob", "$::json\n$_: alice") } @::headers]
--- response_headers eval
[
    ("Apisix-Cache-Status: MISS", "Apisix-Cache-Status: MISS", "Apisix-Cache-Status: HIT") x 7,
]
--- response_body eval
[
    map {
        (
            "POST /graphql/$_, nobody, 1\n",
            "POST /graphql/$_, nobody, 2\n",
            "POST /graphql/$_, nobody, 1\n",
        )
    } @::headers
]



=== TEST 5: the content of one header is not taken for the content of another
--- request eval
[("POST /graphql/boundary\n$::query") x 3]
--- more_headers eval
[
    "$::json\nAuthorization: ab\nCookie: c",
    "$::json\nAuthorization: a\nCookie: bc",
    "$::json\nAuthorization: abc",
]
--- response_headers eval
[("Apisix-Cache-Status: MISS") x 3]
--- response_body eval
[
    "POST /graphql/boundary, ab, 1\n",
    "POST /graphql/boundary, a, 2\n",
    "POST /graphql/boundary, abc, 3\n",
]



=== TEST 6: all users share the cache when consumer_isolation is false
--- request eval
[("POST /graphql/shared\n$::query") x 3]
--- more_headers eval
[
    "$::json\nAuthorization: Bearer alice",
    "$::json\nAuthorization: Bearer bob",
    "$::json\nCookie: session=bob",
]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
    "Apisix-Cache-Status: HIT",
]
--- response_body eval
[("POST /graphql/shared, Bearer alice, 1\n") x 3]



=== TEST 7: the cache is partitioned by the user of a plugin that attaches no Consumer
--- request eval
[("POST /graphql/external-user\n$::query") x 3]
--- more_headers eval
[
    "$::json\nX-Name: alice",
    "$::json\nX-Name: bob",
    "$::json\nX-Name: alice",
]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
]
--- response_body eval
[
    "POST /graphql/external-user, nobody, 1\n",
    "POST /graphql/external-user, nobody, 2\n",
    "POST /graphql/external-user, nobody, 1\n",
]



=== TEST 8: two users of the same Consumer do not share the cache
--- request eval
[("POST /graphql/jwt\n$::query") x 3]
--- more_headers eval
[
    "$::json\nAuthorization: eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJrZXkiOiJqYWNrLWtleSIsInN1YiI6ImFsaWNlIiwiZXhwIjo1NTU1NTU1NTU1fQ.A-cHtBliAN7y-2jGHPqcW3bbTRTdEwaG7ppBgg8ZKG0",
    "$::json\nAuthorization: eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJrZXkiOiJqYWNrLWtleSIsInN1YiI6ImJvYiIsImV4cCI6NTU1NTU1NTU1NX0.GdtD3EOKX5YL429uEj4WyFS-QJ5cEf5sT8SxhOcPn50",
    "$::json\nAuthorization: eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJrZXkiOiJqYWNrLWtleSIsInN1YiI6ImFsaWNlIiwiZXhwIjo1NTU1NTU1NTU1fQ.A-cHtBliAN7y-2jGHPqcW3bbTRTdEwaG7ppBgg8ZKG0",
]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
]
--- response_body_like eval
[
    qr/, 1$/,
    qr/, 2$/,
    qr/, 1$/,
]



=== TEST 9: requests signed by the same Consumer at different times share the cache
--- request eval
[("POST /graphql/hmac\n$::query") x 4]
--- more_headers eval
[
    "$::json\nDate: Wed, 23 Dec 2026 00:00:00 GMT\nAuthorization: Signature keyId=\"jack-key-id\",algorithm=\"hmac-sha256\",headers=\"\@request-target date\",signature=\"eD/dgIx9Okei/i9MCs4yscLCI7/hPbhSoFfhY6euVj4=\"",
    "$::json\nDate: Wed, 23 Dec 2026 00:00:01 GMT\nAuthorization: Signature keyId=\"jack-key-id\",algorithm=\"hmac-sha256\",headers=\"\@request-target date\",signature=\"dVh7NbtPKZLouLYbIDP1mb7oyAm8rDICXsAGUmxr18A=\"",
    "$::json\nDate: Wed, 23 Dec 2026 00:00:00 GMT\nAuthorization: Signature keyId=\"rose-key-id\",algorithm=\"hmac-sha256\",headers=\"\@request-target date\",signature=\"tF2XHs/FimGeu95AlJmBH+qKxYfo87zjyYX49wHePSw=\"",
    "$::json\nDate: Wed, 23 Dec 2026 00:00:01 GMT\nAuthorization: Signature keyId=\"rose-key-id\",algorithm=\"hmac-sha256\",headers=\"\@request-target date\",signature=\"H5SXr5INA/rEvqzu2sUvhWSNPCeQBCjAnBAwUMp8Dss=\"",
]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
]
--- response_body_like eval
[
    qr/, 1$/,
    qr/, 1$/,
    qr/, 2$/,
    qr/, 2$/,
]



=== TEST 10: a credential removed from the query string does not split the shared cache
--- request eval
[
    "POST /graphql/shared-by-consumers?apikey=jack-api-key\n$::query",
    "POST /graphql/shared-by-consumers?apikey=rose-api-key\n$::query",
    "GET /graphql/shared-by-consumers?query=%7Bme%7D&apikey=jack-api-key",
    "GET /graphql/shared-by-consumers?query=%7Bme%7D&apikey=rose-api-key",
]
--- more_headers eval
[$::json, $::json, "", ""]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
]
--- response_body_like eval
[(qr/, 1$/) x 4]



=== TEST 11: requests to different paths do not share the cache
--- request eval
[
    "POST /graphql/a/b\n$::query",
    "POST /graphql/a/c\n$::query",
    "POST /graphql/a%2Fb\n$::query",
    "POST /graphql/a/b\n$::query",
]
--- more_headers eval
[($::json) x 4]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
]
--- response_body eval
[
    "POST /graphql/a/b, nobody, 1\n",
    "POST /graphql/a/c, nobody, 1\n",
    "POST /graphql/a%2Fb, nobody, 1\n",
    "POST /graphql/a/b, nobody, 1\n",
]



=== TEST 12: requests with different variables in the query string do not share the cache
--- request eval
[
    "POST /graphql/variables?variables=%7B%22id%22%3A1%7D\nquery(\$id:ID!){user(id:\$id)}",
    "POST /graphql/variables?variables=%7B%22id%22%3A2%7D\nquery(\$id:ID!){user(id:\$id)}",
    "POST /graphql/variables?variables=%7B%22id%22%3A1%7D\nquery(\$id:ID!){user(id:\$id)}",
]
--- more_headers eval
[($::graphql) x 3]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
]
--- response_body eval
[
    "POST /graphql/variables?variables=%7B%22id%22%3A1%7D, nobody, 1\n",
    "POST /graphql/variables?variables=%7B%22id%22%3A2%7D, nobody, 1\n",
    "POST /graphql/variables?variables=%7B%22id%22%3A1%7D, nobody, 1\n",
]



=== TEST 13: requests rewritten to different paths do not share the cache
--- request eval
[("POST /graphql/rewrite\n$::query") x 3]
--- more_headers eval
[
    "$::json\nX-Tenant: tenant-a",
    "$::json\nX-Tenant: tenant-b",
    "$::json\nX-Tenant: tenant-a",
]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
]
--- response_body eval
[
    "POST /graphql/tenant-a, nobody, 1\n",
    "POST /graphql/tenant-b, nobody, 1\n",
    "POST /graphql/tenant-a, nobody, 1\n",
]



=== TEST 14: a POST request with a query argument in the URL is not cached
--- request eval
[
    "POST /graphql/url-query?query=mutation%7Badd%7D\n$::query",
    "POST /graphql/url-query?query=mutation%7Badd%7D\n$::query",
    "POST /graphql/url-query?%71uery=mutation%7Badd%7D\n$::query",
    "POST /graphql/url-query\n$::query",
]
--- more_headers eval
[($::json) x 4]
--- response_headers eval
[
    "Apisix-Cache-Status: BYPASS",
    "Apisix-Cache-Status: BYPASS",
    "Apisix-Cache-Status: BYPASS",
    "Apisix-Cache-Status: MISS",
]
--- response_body eval
[
    "POST /graphql/url-query?query=mutation%7Badd%7D, nobody, 1\n",
    "POST /graphql/url-query?query=mutation%7Badd%7D, nobody, 2\n",
    "POST /graphql/url-query?%71uery=mutation%7Badd%7D, nobody, 1\n",
    "POST /graphql/url-query, nobody, 1\n",
]



=== TEST 15: a GET request with a body or with more than one query argument is not cached
--- request eval
[
    ("GET /graphql/get?query=%7Bme%7D\n" . '{"variables":{"id":1}}') x 2,
    ("GET /graphql/get?query=%7Bme%7D&query=mutation%7Badd%7D") x 2,
    ("GET /graphql/get?query=%7Bme%7D") x 2,
]
--- more_headers eval
[($::json) x 2, ("") x 4]
--- response_headers eval
[
    ("Apisix-Cache-Status: BYPASS") x 4,
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
]
--- response_body eval
[
    "GET /graphql/get?query=%7Bme%7D, nobody, 1\n",
    "GET /graphql/get?query=%7Bme%7D, nobody, 2\n",
    "GET /graphql/get?query=%7Bme%7D&query=mutation%7Badd%7D, nobody, 1\n",
    "GET /graphql/get?query=%7Bme%7D&query=mutation%7Badd%7D, nobody, 2\n",
    ("GET /graphql/get?query=%7Bme%7D, nobody, 1\n") x 2,
]



=== TEST 16: disk strategy
--- request eval
[
    ("POST /graphql/disk\n$::query") x 3,
    "POST /graphql/disk?variables=%7B%22id%22%3A1%7D\n$::query",
    "POST /graphql/disk?variables=%7B%22id%22%3A2%7D\n$::query",
    ("POST /graphql/disk?query=mutation%7Badd%7D\n$::query") x 2,
]
--- more_headers eval
[
    "$::json\nAuthorization: Bearer alice",
    "$::json\nAuthorization: Bearer alice",
    "$::json\nAuthorization: Bearer bob",
    ($::json) x 4,
]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: BYPASS",
    "Apisix-Cache-Status: BYPASS",
]
--- response_body eval
[
    "POST /graphql/disk, Bearer alice, 1\n",
    "POST /graphql/disk, Bearer alice, 1\n",
    "POST /graphql/disk, Bearer bob, 2\n",
    "POST /graphql/disk?variables=%7B%22id%22%3A1%7D, nobody, 1\n",
    "POST /graphql/disk?variables=%7B%22id%22%3A2%7D, nobody, 1\n",
    "POST /graphql/disk?query=mutation%7Badd%7D, nobody, 1\n",
    "POST /graphql/disk?query=mutation%7Badd%7D, nobody, 2\n",
]



=== TEST 17: users authenticated by openid-connect do not share the cache
--- request eval
[("POST /graphql/openid-connect\n$::query") x 3]
--- more_headers eval
[
    "$::json\nAuthorization: Bearer alice",
    "$::json\nAuthorization: Bearer bob",
    "$::json\nAuthorization: Bearer alice",
]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
]
--- response_body eval
[
    "POST /graphql/openid-connect, Bearer gateway, 1\n",
    "POST /graphql/openid-connect, Bearer gateway, 2\n",
    "POST /graphql/openid-connect, Bearer gateway, 1\n",
]



=== TEST 18: the order of the claims does not split the cache
--- request eval
[
    ("POST /graphql/X-ID-Token\n$::query") x 3,
    ("POST /graphql/X-Userinfo\n$::query") x 3,
]
--- more_headers eval
[
    map {
        (
            "$::json\n$_: " . ::claims('{"sub":"alice","name":"Alice"}'),
            "$::json\n$_: " . ::claims('{"name":"Alice","sub":"alice"}'),
            "$::json\n$_: " . ::claims('{"sub":"bob","name":"Bob"}'),
        )
    } qw(X-ID-Token X-Userinfo)
]
--- response_headers eval
[
    ("Apisix-Cache-Status: MISS", "Apisix-Cache-Status: HIT", "Apisix-Cache-Status: MISS") x 2,
]



=== TEST 19: claims that cannot be encoded in a fixed order are used as they are
--- request eval
[("POST /graphql/nested-claims\n$::query") x 2]
--- more_headers eval
[("$::json\nX-Userinfo: " . ::claims("[" x 200 . "]" x 200)) x 2]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
]



=== TEST 20: the Authorization header set after hmac-auth is not ignored
--- request eval
[("POST /graphql/hmac-rewrite\n$::query") x 3]
--- more_headers eval
[
    map {
        "$::json\nX-Name: $_\nDate: Wed, 23 Dec 2026 00:00:00 GMT\nAuthorization: Signature keyId=\"jack-key-id\",algorithm=\"hmac-sha256\",headers=\"\@request-target date\",signature=\"QpJKeYx66pQNTyrzQEBHo6TeeJDugx4kCOmt8Y4PBi4=\""
    } qw(alice bob alice)
]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
]
--- response_body eval
[
    "POST /graphql/hmac-rewrite, Bearer alice, 1\n",
    "POST /graphql/hmac-rewrite, Bearer bob, 2\n",
    "POST /graphql/hmac-rewrite, Bearer alice, 1\n",
]



=== TEST 21: the cache is partitioned by the Credential of the Consumer
--- request eval
[("POST /graphql/key-auth\n$::query") x 4]
--- more_headers eval
[
    "$::json\napikey: jack-api-key",
    "$::json\napikey: jack-api-key-one",
    "$::json\napikey: jack-api-key-two",
    "$::json\napikey: jack-api-key-one",
]
--- response_headers eval
[
    ("Apisix-Cache-Status: MISS") x 3,
    "Apisix-Cache-Status: HIT",
]



=== TEST 22: only the signature of hmac-auth is replaced by the key ID
--- request eval
[("POST /graphql/key-auth?consumer=rose\n$::query") x 3]
--- more_headers eval
[
    "$::json\napikey: rose-api-key\nAuthorization: Bearer alice",
    "$::json\napikey: rose-api-key\nAuthorization: Bearer bob",
    "$::json\napikey: rose-api-key\nAuthorization: Bearer alice",
]
--- response_headers eval
[
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
]
