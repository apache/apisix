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

repeat_each(1);
no_long_string();
no_shuffle();
no_root_location();

add_block_preprocessor(sub {
    my ($block) = @_;

    $block->set_value("http_config", <<_EOC_);
    # for proxy cache
    lua_shared_dict memory_cache 50m;
    proxy_cache_path /tmp/disk_cache_one levels=1:2 keys_zone=disk_cache_one:50m inactive=1d max_size=1G;

    # for proxy cache
    map \$upstream_cache_zone \$upstream_cache_zone_info {
        disk_cache_one /tmp/disk_cache_one,1:2;
    }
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
_EOC_

    $block->set_value("extra_yaml_config", <<_EOC_);
plugins:
    - serverless-pre-function
    - jwt-auth
    - hmac-auth
    - key-auth
    - proxy-rewrite
    - graphql-proxy-cache
_EOC_

    $block->set_value("apisix_yaml", <<_EOC_);
consumers:
  - username: jack
    plugins:
      jwt-auth:
        key: jack-key
        secret: jack-secret-with-at-least-32-bytes
      hmac-auth:
        key_id: jack-key-id
        secret_key: jack-secret-key
      key-auth:
        key: jack-api-key
  - username: rose
    plugins:
      hmac-auth:
        key_id: rose-key-id
        secret_key: rose-secret-key
      key-auth:
        key: rose-api-key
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
#END
_EOC_
});

our $query = '{"query":"{me}"}';
our $json = "Content-Type: application/json";
our $graphql = "Content-Type: application/graphql";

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



=== TEST 4: the cache is partitioned by the other headers that carry a credential
--- request eval
[
    ("POST /graphql/proxy-authorization\n$::query") x 3,
    ("POST /graphql/x-access-token\n$::query") x 3,
    ("POST /graphql/x-rbac-token\n$::query") x 3,
]
--- more_headers eval
[
    "$::json\nProxy-Authorization: Basic YWxpY2U6cmlnaHQ=",
    "$::json\nProxy-Authorization: Basic Ym9iOnJpZ2h0",
    "$::json\nProxy-Authorization: Basic YWxpY2U6cmlnaHQ=",
    "$::json\nX-Access-Token: alice",
    "$::json\nX-Access-Token: bob",
    "$::json\nX-Access-Token: alice",
    "$::json\nX-Rbac-Token: alice",
    "$::json\nX-Rbac-Token: bob",
    "$::json\nX-Rbac-Token: alice",
]
--- response_headers eval
[
    ("Apisix-Cache-Status: MISS", "Apisix-Cache-Status: MISS", "Apisix-Cache-Status: HIT") x 3,
]
--- response_body eval
[
    "POST /graphql/proxy-authorization, nobody, 1\n",
    "POST /graphql/proxy-authorization, nobody, 2\n",
    "POST /graphql/proxy-authorization, nobody, 1\n",
    "POST /graphql/x-access-token, nobody, 1\n",
    "POST /graphql/x-access-token, nobody, 2\n",
    "POST /graphql/x-access-token, nobody, 1\n",
    "POST /graphql/x-rbac-token, nobody, 1\n",
    "POST /graphql/x-rbac-token, nobody, 2\n",
    "POST /graphql/x-rbac-token, nobody, 1\n",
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



=== TEST 15: a GET request with a body is not cached
--- request eval
[
    "GET /graphql/get?query=%7Bme%7D\n" . '{"variables":{"id":1}}',
    "GET /graphql/get?query=%7Bme%7D\n" . '{"variables":{"id":1}}',
    "GET /graphql/get?query=%7Bme%7D",
    "GET /graphql/get?query=%7Bme%7D",
]
--- more_headers eval
[$::json, $::json, "", ""]
--- response_headers eval
[
    "Apisix-Cache-Status: BYPASS",
    "Apisix-Cache-Status: BYPASS",
    "Apisix-Cache-Status: MISS",
    "Apisix-Cache-Status: HIT",
]
--- response_body eval
[
    "GET /graphql/get?query=%7Bme%7D, nobody, 1\n",
    "GET /graphql/get?query=%7Bme%7D, nobody, 2\n",
    "GET /graphql/get?query=%7Bme%7D, nobody, 1\n",
    "GET /graphql/get?query=%7Bme%7D, nobody, 1\n",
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
