--
-- Licensed to the Apache Software Foundation (ASF) under one or more
-- contributor license agreements.  See the NOTICE file distributed with
-- this work for additional information regarding copyright ownership.
-- The ASF licenses this file to You under the Apache License, Version 2.0
-- (the "License"); you may not use this file except in compliance with
-- the License.  You may obtain a copy of the License at
--
--     http://www.apache.org/licenses/LICENSE-2.0
--
-- Unless required by applicable law or agreed to in writing, software
-- distributed under the License is distributed on an "AS IS" BASIS,
-- WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
-- See the License for the specific language governing permissions and
-- limitations under the License.
--

package = "apisix"
version = "master-0"
supported_platforms = {"linux"}

source = {
    url = "git://github.com/apache/apisix",
    branch = "master",
}

description = {
    summary = "Apache APISIX is a cloud-native microservices API gateway, delivering the ultimate performance, security, open source and scalable platform for all your APIs and microservices.",
    homepage = "https://github.com/apache/apisix",
    license = "Apache License 2.0",
}

dependencies = {
    "lua-resty-ctxdump = 0.1-0",
    "api7-lua-resty-websocket = 0.2.0-0",
    "api7-lua-resty-redis-connector = 0.13.0",
    "lyaml = 6.2.8-1",
    "api7-lua-resty-dns-client = 7.1.2-0",
    "lua-resty-template = 2.0-1",
    "lua-resty-etcd = 1.10.6-0",
    "api7-lua-resty-http = 0.2.4-0",
    "lua-resty-balancer = 0.05-0",
    "lua-resty-ngxvar = 0.5.2-0",
    "lua-resty-jit-uuid = 0.0.7-2",
    "lua-resty-ksuid = 1.0.1-0",
    "lua-resty-healthcheck-api7 = 3.3.0-0",
    "api7-lua-resty-jwt = 0.2.6-0",
    "lua-resty-hmac-ffi = 0.06-1",
    "lua-resty-cookie = 0.4.1-1",
    "lua-resty-openssl = 1.10.1-1",
    "lua-resty-session = 4.2.0-1",
    "lua-resty-openapi-validator = 1.0.6-1",
    "opentracing-openresty = 0.1-0",
    "lua-resty-radixtree = 2.9.3-0",
    "lua-protobuf = 0.5.3-1",
    "lua-resty-openidc = 1.9.3-1",
    "lua-resty-saml = 0.2.7",
    "luafilesystem = 1.8.0-1",
    "nginx-lua-prometheus-api7 = 1.1.1-1",
    "jsonschema = 0.9.13-0",
    "lua-resty-ipmatcher = 0.6.1-0",
    "lua-resty-kafka = 0.23-0",
    "lua-resty-logger-socket = 2.0.3-0",
    "skywalking-nginx-lua = 1.0.1-0",
    "base64 = 1.5-3",
    "binaryheap = 0.4-1",
    "api7-dkjson = 0.1.1-0",
    "lua-resty-redis-cluster = 1.3.5-0",
    "lua-resty-expr = 1.3.2",
    "graphql = 0.0.2-1",
    "argparse = 0.7.1-1",
    "luasocket = 3.1.0-1",
    "luasec = 1.3.2-1",
    "lua-resty-consul = 0.4-0",
    "penlight = 1.14.0-3",
    "ext-plugin-proto = 0.6.1-0",
    "casbin = 1.46.0-1",
    "inspect == 3.1.3-0",
    "lua-resty-rocketmq = 0.4.2-0",
    "opentelemetry-lua = 0.2-6",
    "net-url = 1.2-1",
    "xml2lua = 1.6-2",
    "lua-resty-mediador = 0.1.2-1",
    "lua-resty-ldap = 0.3.1-0",
    "lua-resty-t1k = 1.2.1-0",
    "lua-resty-brotli = 0.1.0-1",
    "lua-ffi-zlib = 0.6-0",
    "jsonpath = 1.0-1",
    "api7-lua-resty-aws == 2.0.2-1",
    "multipart = 0.5.11-1",
    "luautf8 = 0.2.0-1",
    "api7-lua-rapidjson = 0.7.2-0",
}

-- lua-resty-coraza-waf ships Linux builds only. luarocks merges a platform
-- table into the list by index, so the entry goes past the end of it.
dependencies.platforms = {
    linux = {
        [#dependencies + 1] = "lua-resty-coraza-waf = 0.1.0-1",
    },
}

build = {
    type = "make",
    build_variables = {
        CFLAGS="$(CFLAGS)",
        LIBFLAG="$(LIBFLAG)",
        LUA_LIBDIR="$(LUA_LIBDIR)",
        LUA_BINDIR="$(LUA_BINDIR)",
        LUA_INCDIR="$(LUA_INCDIR)",
        LUA="$(LUA)",
        OPENSSL_INCDIR="$(OPENSSL_INCDIR)",
        OPENSSL_LIBDIR="$(OPENSSL_LIBDIR)",
    },
    install_variables = {
        ENV_INST_PREFIX="$(PREFIX)",
        ENV_INST_BINDIR="$(BINDIR)",
        ENV_INST_LIBDIR="$(LIBDIR)",
        ENV_INST_LUADIR="$(LUADIR)",
        ENV_INST_CONFDIR="$(CONFDIR)",
    },
}
