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
no_root_location();
log_level("info");

run_tests;

__DATA__

=== TEST 1: add serverless-pre-function with etcd delete
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local etcd_cli = require(\"apisix.core.etcd\").new() etcd_cli:delete(\"/test-key\") end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t



=== TEST 2: should block serverless-pre-function trying to write to etcd with cli delete
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local test_etcd = require("lib.test_etcd")
            local etcd = require("apisix.core.etcd")
            local cli = assert(test_etcd.new())
            assert(cli:set("/test-key", "keep"))

            local t = require("lib.test_admin").test
            local code, body = t('/hello')
            local got = assert(etcd.new():get("/test-key"))
            assert(got.body.kvs and got.body.kvs[1].value == "keep")
            assert(cli:delete("/test-key"))

            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 3: add serverless-pre-function with etcd cli grant
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local etcd_cli = require(\"apisix.core.etcd\").new() assert(etcd_cli:grant(10) == nil) end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t



=== TEST 4: should block serverless-pre-function trying to write to etcd with cli grant
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/hello')
            assert(code == 200)
            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 5: add serverless-pre-function with etcd cli setnx
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local etcd_cli = require(\"apisix.core.etcd\").new() etcd_cli:setnx(\"/test-key\", {value = \"hello from serverless\"}) end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t



=== TEST 6: should block serverless-pre-function trying to write to etcd with cli setnx
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local etcd = require("apisix.core.etcd")
            local t = require("lib.test_admin").test
            local code, body = t('/hello')
            local got = assert(etcd.new():get("/test-key"))
            assert(got.body.kvs == nil)
            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 7: add serverless-pre-function with etcd cli set
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local etcd_cli = require(\"apisix.core.etcd\").new() etcd_cli:set(\"/test-key\", {value = \"hello from serverless\"}) end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t



=== TEST 8: should block serverless-pre-function trying to write to etcd with cli set
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local etcd = require("apisix.core.etcd")
            local t = require("lib.test_admin").test
            local code, body = t('/hello')
            local got = assert(etcd.new():get("/test-key"))
            assert(got.body.kvs == nil)
            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 9: add serverless-pre-function with etcd cli setx
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local etcd_cli = require(\"apisix.core.etcd\").new() etcd_cli:setx(\"/test-key\", {value = \"hello from serverless\"}) end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t



=== TEST 10: should block serverless-pre-function trying to write to etcd with cli setx
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local test_etcd = require("lib.test_etcd")
            local etcd = require("apisix.core.etcd")
            local cli = assert(test_etcd.new())
            assert(cli:set("/test-key", "keep"))

            local t = require("lib.test_admin").test
            local code, body = t('/hello')
            local got = assert(etcd.new():get("/test-key"))
            assert(got.body.kvs and got.body.kvs[1].value == "keep")
            assert(cli:delete("/test-key"))
            if cli.close then
                cli:close()
            end
            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 11: add serverless-pre-function with etcd cli rmdir
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local etcd_cli = require(\"apisix.core.etcd\").new() etcd_cli:rmdir(\"/test-key\") end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t



=== TEST 12: should block serverless-pre-function trying to write to etcd with cli rmdir
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local test_etcd = require("lib.test_etcd")
            local etcd = require("apisix.core.etcd")
            local cli = assert(test_etcd.new())
            assert(cli:set("/test-key/a", "keep"))

            local t = require("lib.test_admin").test
            local code, body = t('/hello')
            local got = assert(etcd.new():get("/test-key/a"))
            assert(got.body.kvs and got.body.kvs[1].value == "keep")
            assert(cli:delete("/test-key/a"))

            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 13: add serverless-pre-function with etcd cli revoke
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local etcd_cli = require(\"apisix.core.etcd\").new() assert(etcd_cli:revoke(tonumber(ngx.var.arg_lease) or 123) == nil) end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t



=== TEST 14: should block serverless-pre-function trying to write to etcd with cli revoke
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local raw_cli = assert(require("lib.test_etcd").new())
            local lease = assert(raw_cli:grant(60))
            local id = lease.body.ID

            local t = require("lib.test_admin").test
            local code, body = t('/hello?lease=' .. id)
            assert(code == 200)

            local ttl = assert(raw_cli:timetolive(id))
            assert(tonumber(ttl.body.TTL) > 0)
            raw_cli:revoke(id)
            if raw_cli.close then
                raw_cli:close()
            end

            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 15: add serverless-pre-function with etcd cli keepalive
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local etcd_cli = require(\"apisix.core.etcd\").new() assert(etcd_cli:keepalive(123) == nil) end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t



=== TEST 16: should block serverless-pre-function trying to write to etcd with cli keepalive
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/hello')
            assert(code == 200)
            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 17: add serverless-pre-function with etcd cli get
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local etcd_cli = require(\"apisix.core.etcd\").new() etcd_cli:get(\"/my-test-key\") end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 18: should allow serverless-pre-function reading from etcd with cli get
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t("/hello")
            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- no_error_log
etcd write is only allowed in control plane admin context



=== TEST 19: add serverless-pre-function with etcd function set
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local core = require(\"apisix.core\") core.etcd.set(\"/my-test-key\", {value = \"hello from serverless\"}) end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 20: should block serverless-pre-function trying to write to etcd with function set
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/hello')
            local got = assert(core.etcd.get("/my-test-key"))
            assert(got.status == 404)
            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 21: add serverless-pre-function with etcd function atomic_set
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local core = require(\"apisix.core\") core.etcd.atomic_set(\"/my-test-key\", {value = \"hello from serverless\"}, nil, 0) end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 22: should block serverless-pre-function trying to write to etcd with function atomic_set
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/hello')
            local got = assert(core.etcd.get("/my-test-key"))
            assert(got.status == 404)
            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 23: add serverless-pre-function with etcd function push
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local core = require(\"apisix.core\") core.etcd.push(\"/my-test-key\", {value = \"hello from serverless\"}) end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 24: should block serverless-pre-function trying to write to etcd with function push
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local t = require("lib.test_admin").test
            local code, body = t('/hello')
            local got = assert(core.etcd.get("/my-test-key", true))
            assert(got.status == 404)
            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 25: add serverless-pre-function with etcd function delete
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local core = require(\"apisix.core\") core.etcd.delete(\"/my-test-key\") end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 26: should block serverless-pre-function trying to write to etcd with function delete
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local test_etcd = require("lib.test_etcd")
            assert(test_etcd.set("/my-test-key", "keep"))

            local t = require("lib.test_admin").test
            local code, body = t('/hello')
            local got = assert(core.etcd.get("/my-test-key"))
            assert(got.status == 200 and got.body.node.value == "keep")
            assert(test_etcd.delete("/my-test-key"))

            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 27: add serverless-pre-function with etcd function rmdir
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local core = require(\"apisix.core\") core.etcd.rmdir(\"/my-test-key\") end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 28: should block serverless-pre-function trying to write to etcd with function rmdir
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local test_etcd = require("lib.test_etcd")
            assert(test_etcd.set("/my-test-key/a", "keep"))

            local t = require("lib.test_admin").test
            local code, body = t('/hello')
            local got = assert(core.etcd.get("/my-test-key/a"))
            assert(got.status == 200 and got.body.node.value == "keep")
            assert(test_etcd.delete("/my-test-key/a"))

            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 29: add serverless-pre-function with etcd function keepalive
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local core = require(\"apisix.core\") assert(core.etcd.keepalive(123) == nil) end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 30: should block serverless-pre-function trying to write to etcd with function keepalive
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/hello')
            assert(code == 200)
            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 31: add serverless-pre-function with etcd function get
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t('/apisix/admin/routes/1',
                 ngx.HTTP_PUT,
                 [[{
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions" : [
                                "return function() local core = require(\"apisix.core\") core.etcd.get(\"/my-test-key\") end"
                            ]
                        }
                    },
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]]
                )

            if code >= 300 then
                ngx.status = code
            end
            ngx.say(body)
        }
    }
--- request
GET /t
--- response_body
passed



=== TEST 32: should allow serverless-pre-function reading from etcd with function get
--- yaml_config
deployment:
  role: data_plane
  role_data_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t("/hello")
            ngx.status = code
            ngx.say(body)
        }
    }
--- request
GET /t
--- no_error_log
etcd write is only allowed in control plane admin context



=== TEST 33: control_plane allows Admin API writes and blocks non-admin writes
--- yaml_config
deployment:
  role: control_plane
  role_control_plane:
    config_provider: etcd
  admin:
    admin_key: null
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local etcd = require("apisix.core.etcd")

            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]])
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local res, err = etcd.set("/non-admin-cp", "bar")
            ngx.say("non-admin set: ", res and "ok" or err)
            local got = assert(etcd.get("/non-admin-cp"))
            ngx.say("non-admin get: ", got.status)

            code, body = t('/apisix/admin/routes/1', ngx.HTTP_DELETE)
            ngx.say("admin delete: ", code)
        }
    }
--- request
GET /t
--- response_body
non-admin set: etcd write is only allowed in control plane admin context
non-admin get: 404
admin delete: 200
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 34: an unreadable local config blocks the write (fail-closed)
--- yaml_config
deployment:
  role: control_plane
  role_control_plane:
    config_provider: etcd
  admin:
    admin_key: null
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local config_local = require("apisix.core.config_local")
            local t = require("lib.test_admin").test
            local origin_local_conf = config_local.local_conf
            local fail = false
            config_local.local_conf = function(...)
                if fail and debug.getinfo(2, "S").short_src:find("core/etcd.lua", 1, true) then
                    return nil, "mocked local conf failure"
                end
                return origin_local_conf(...)
            end

            -- reload so that the module picks up the patched local_conf
            package.loaded["apisix.core.etcd"] = nil
            local etcd = require("apisix.core.etcd")

            -- the first Admin API write succeeds and caches the etcd client
            local code, body = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]])
            if code >= 300 then
                ngx.say("first put failed: ", code, " ", body)
                return
            end

            fail = true
            code = t('/apisix/admin/routes/1',
                ngx.HTTP_PUT,
                [[{
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/changed"
                }]])
            ngx.say("second put blocked: ", code >= 500)

            fail = false
            local stored = assert(etcd.get("/routes/1"))
            ngx.say("stored uri: ", stored.body.node.value.uri)

            t('/apisix/admin/routes/1', ngx.HTTP_DELETE)
            config_local.local_conf = origin_local_conf
            package.loaded["apisix.core.etcd"] = nil
        }
    }
--- request
GET /t
--- response_body
second put blocked: true
stored uri: /hello
--- error_log
failed to fetch local conf when checking etcd write permission: mocked local conf failure



=== TEST 35: a client missing a required read method reports the reason
--- yaml_config
deployment:
  role: control_plane
  role_control_plane:
    config_provider: etcd
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
    tls:
      verify: false
--- config
    location /t {
        content_by_lua_block {
            local origin_etcd = package.loaded["resty.etcd"]
            package.loaded["resty.etcd"] = {
                new = function()
                    -- a writable client without the required read method
                    return {set = function() end}
                end,
            }

            package.loaded["apisix.core.etcd"] = nil
            local etcd = require("apisix.core.etcd")

            local res, _, err = etcd.new()
            ngx.say("res: ", res and "ok" or "nil", ", err: ", err or "nil")

            package.loaded["resty.etcd"] = origin_etcd
            package.loaded["apisix.core.etcd"] = nil
        }
    }
--- request
GET /t
--- response_body
res: nil, err: method get not found in etcd client
--- error_log
method get not found in etcd client



=== TEST 36: traditional mode blocks plugin request-phase and timer etcd writes
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local etcd = require("apisix.core.etcd")

            local dict = ngx.shared.test
            dict:delete("trad-timer-result")
            dict:delete("trad-rewrite-result")
            local code, body = t('/apisix/admin/routes/1', ngx.HTTP_PUT, {
                plugins = {
                    ["serverless-pre-function"] = {
                        phase = "rewrite",
                        functions = {[[return function()
                            local etcd = require("apisix.core.etcd")
                            local function record(key, res, err)
                                assert(ngx.shared.test:set(key, res == nil and err
                                                                or "unexpected etcd result"))
                            end
                            record("trad-rewrite-result", etcd.set("/trad-rewrite", "1"))
                            assert(ngx.timer.at(0, function()
                                record("trad-timer-result", etcd.set("/trad-timer", "1"))
                            end))
                        end]]},
                    },
                },
                upstream = {nodes = {["127.0.0.1:1980"] = 1}, type = "roundrobin"},
                uri = "/hello",
            })
            if code >= 300 then
                ngx.status = code
                ngx.say(body)
                return
            end

            local deadline = ngx.now() + 5
            -- A successful Admin PUT can precede the worker's route update.
            while ngx.now() < deadline do
                code = t('/hello')
                if dict:get("trad-rewrite-result") then
                    break
                end
                ngx.sleep(0.05)
            end
            assert(dict:get("trad-rewrite-result"), "worker did not apply the route")
            local timer_result = dict:get("trad-timer-result")
            while not timer_result and ngx.now() < deadline do
                ngx.sleep(0.01)
                timer_result = dict:get("trad-timer-result")
            end
            assert(timer_result, "timer callback did not finish")
            ngx.say("rewrite result: ", dict:get("trad-rewrite-result"))
            ngx.say("timer result: ", timer_result)

            local r1 = assert(etcd.get("/trad-rewrite"))
            local r2 = assert(etcd.get("/trad-timer"))
            ngx.say("proxy: ", code, ", rewrite key: ", r1.status, ", timer key: ", r2.status)

            t('/apisix/admin/routes/1', ngx.HTTP_DELETE)
        }
    }
--- request
GET /t
--- timeout: 8
--- response_body
rewrite result: etcd write is only allowed in control plane admin context
timer result: etcd write is only allowed in control plane admin context
proxy: 200, rewrite key: 404, timer key: 404
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 37: traditional mode with enable_admin=false blocks even http_admin writes
--- config
    location /t {
        content_by_lua_block {
            local config_local = require("apisix.core.config_local")
            local clone_tab = require("table.clone")
            local t = require("lib.test_admin").test
            local etcd = require("apisix.core.etcd")

            local origin_local_conf = config_local.local_conf
            config_local.local_conf = function(...)
                local conf, err = origin_local_conf(...)
                if not conf then
                    return nil, err
                end
                local copy = clone_tab(conf)
                copy.apisix = clone_tab(conf.apisix)
                copy.apisix.enable_admin = false
                return copy
            end

            package.loaded["apisix.core.etcd"] = nil

            local code = t('/apisix/admin/routes/disabled-admin',
                ngx.HTTP_PUT,
                [[{
                    "upstream": {
                        "nodes": {
                            "127.0.0.1:1980": 1
                        },
                        "type": "roundrobin"
                    },
                    "uri": "/hello"
                }]])

            config_local.local_conf = origin_local_conf
            package.loaded["apisix.core.etcd"] = nil

            local got = assert(etcd.get("/routes/disabled-admin"))
            ngx.say("blocked: ", code >= 500, ", key: ", got.status)
        }
    }
--- request
GET /t
--- response_body
blocked: true, key: 404
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 38: etcd_cli:txn blocks write transactions and allows read-only transactions
--- config
    location /t {
        content_by_lua_block {
            local etcd = require("apisix.core.etcd")
            local test_etcd = require("lib.test_etcd")
            local cli, prefix = assert(etcd.new())

            local r1, e1 = cli:txn(nil, {{requestPut = {key = "/txn-put", value = "v"}}})
            local r2, e2 = cli:txn(nil, nil, {{requestDeleteRange = {key = "/txn-del"}}})
            local r3, e3 = cli:txn(nil, {{
                requestTxn = {
                    success = {{request_put = {key = "/txn-nested", value = "v"}}}
                }
            }})
            local sparse = {[1] = {requestRange = {key = "/txn-ro"}}, [3] = {requestPut = {key = "/txn-sparse", value = "v"}}}
            local r4, e4 = cli:txn(nil, sparse)

            local key = "/txn-read"
            assert(test_etcd.set(key, 42))
            local encoded_key = ngx.encode_base64(prefix .. key)
            local range = {{requestRange = {key = encoded_key}}}
            local compare = {{key = prefix .. key, target = "VALUE", result = "EQUAL", value = 42}}
            local success = assert(cli:txn(compare, range)).body
            local nested = assert(cli:txn(compare, {{requestTxn = {success = range}}})).body
            compare[1].value = 0
            local failure = assert(cli:txn(compare, nil, range)).body
            assert(test_etcd.delete(key))

            local function range_value(txn)
                local kv = txn.responses[1].response_range.kvs[1]
                assert(kv.key == encoded_key)
                return ngx.decode_base64(kv.value)
            end

            ngx.say("put: ", r1 == nil and e1 == "etcd write is only allowed in control plane admin context")
            ngx.say("del: ", r2 == nil and e2 == "etcd write is only allowed in control plane admin context")
            ngx.say("nested: ", r3 == nil and e3 == "etcd write is only allowed in control plane admin context")
            ngx.say("sparse: ", r4 == nil and e4 == "etcd write is only allowed in control plane admin context")
            assert(success.succeeded and not failure.succeeded)
            ngx.say("success range: ", range_value(success))
            ngx.say("failure range: ", range_value(failure))
            ngx.say("nested range: ", range_value(nested.responses[1].response_txn))
        }
    }
--- request
GET /t
--- response_body
put: true
del: true
nested: true
sparse: true
success range: 42
failure range: 42
nested range: 42
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 39: http_admin early exit (401) does not leak admin context
--- yaml_config
deployment:
  role: traditional
  role_traditional:
    config_provider: etcd
  admin:
    admin_key_required: true
    admin_key:
      - name: admin
        key: edd1c9f034335f136f87ad84b625c8f1
        role: admin
      - name: viewer
        key: 4054f7cf07e344346cd3f287985e76a2
        role: viewer
  etcd:
    host:
      - "http://127.0.0.1:2379"
    prefix: "/apisix"
--- config
    location /check {
        content_by_lua_block {
            local etcd = require("apisix.core.etcd")
            local wres, werr = etcd.set("/no-leak", "1")
            local got = assert(etcd.get("/no-leak"))
            ngx.say("post-401 set blocked: ",
                    wres == nil
                    and werr == "etcd write is only allowed in control plane admin context"
                    and got.status == 404)
        }
    }
--- pipelined_requests eval
["PUT /apisix/admin/routes/1?api_key=wrong-key", "PUT /apisix/admin/routes/1?api_key=4054f7cf07e344346cd3f287985e76a2", "GET /check"]
--- error_code eval
[401, 401, 200]
--- response_body eval
[qr/wrong apikey/, qr/invalid method for role viewer/, "post-401 set blocked: true\n"]
--- no_error_log
[alert]



=== TEST 40: workers and the schema-only validation endpoint have read-only access to etcd
--- extra_init_by_lua
    -- The Admin dispatcher has already taken both operations.
    local writer, publish = require("apisix.core.etcd")._take_admin_ops()
    assert(writer == nil and publish == nil)
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local etcd = require("apisix.core.etcd")
            local cli = assert(etcd.new())

            -- 1. Wrapped client locks __metatable and blocks field stripping / raw handles / credentials
            local mt_locked = (getmetatable(cli) == false)
            local strip_blocked = not pcall(function() cli.set = nil end)
            local grpc_hidden = (cli.grpc_call == nil and cli.conn == nil
                and cli.grpc == nil and cli.call_opts == nil
                and cli.password == nil and cli.jwt_token == nil
                and cli.grpc_token == nil and cli.extra_headers == nil
                and cli.ssl_key == nil)

            -- 2. Neither the cached module nor a fresh worker load can issue the operations.
            local function read_only(mod)
                local writer, publish = mod._take_admin_ops()
                return writer == nil and publish == nil
            end
            local worker_readonly = read_only(etcd)
            package.loaded["apisix.core.etcd"] = nil
            local reload_readonly = read_only(require("apisix.core.etcd"))
            package.loaded["apisix.core.etcd"] = etcd

            -- 3. The schema-only endpoint validates the supplied route.
            local val_code = t('/apisix/admin/schema/validate/routes',
                ngx.HTTP_POST,
                [[{
                    "uri": "/ctx-probe",
                    "upstream": {
                        "type": "roundrobin",
                        "nodes": {"127.0.0.1:1980": 1}
                    },
                    "plugins": {
                        "serverless-pre-function": {
                            "phase": "rewrite",
                            "functions": [
                                "for k in pairs(ngx.ctx) do assert(type(k) == 'string') end assert(require('apisix.core.etcd').set('/validate-no-write', '1') == nil) return function() end"
                            ]
                        }
                    }
                }]])
            local val_got = assert(etcd.get("/validate-no-write"))

            -- 4. The caller still has read-only access when the Admin API exits early.
            local core = require("apisix.core")
            ngx.req.set_header("X-API-KEY", "edd1c9f034335f136f87ad84b625c8f1")
            ngx.req.set_uri("/apisix/admin/routes/nonexistent-abort-probe")
            ngx.req.set_method(ngx.HTTP_DELETE)
            core.response.exit_insert_callback(function()
                error("abort_admin_request")
            end)
            local ok, err = pcall(require("apisix").http_admin)
            ngx.ctx.apisix_exit_callback_funcs = nil
            assert(not ok and tostring(err):find("abort_admin_request", 1, true), err)
            ngx.status = 200
            local wres = etcd.set("/after-http-admin-call", "1")
            local got = assert(etcd.get("/after-http-admin-call"))

            ngx.say("mt_locked: ", mt_locked,
                    ", strip_blocked: ", strip_blocked,
                    ", grpc_hidden: ", grpc_hidden,
                    ", worker_readonly: ", worker_readonly,
                    ", reload_readonly: ", reload_readonly,
                    ", ctx_clean: ", val_code == 200 and val_got.status == 404,
                    ", post_admin_blocked: ", wres == nil and got.status == 404)
        }
    }
--- request
GET /t
--- response_body
mt_locked: true, strip_blocked: true, grpc_hidden: true, worker_readonly: true, reload_readonly: true, ctx_clean: true, post_admin_blocked: true
--- error_log
etcd write is only allowed in control plane admin context



=== TEST 41: a route PUT saves the route while its plugin validator sees read-only etcd
--- yaml_config
deployment:
  role: control_plane
  role_control_plane:
    config_provider: etcd
  admin:
    admin_key_required: true
    admin_key:
      - name: admin
        key: test-admin-key-for-plugin-validation
        role: admin
--- extra_init_worker_by_lua
    local key_auth = require("apisix.plugins.key-auth")
    local check_schema = key_auth.check_schema
    key_auth.check_schema = function(conf, ...)
        local ok, err = check_schema(conf, ...)
        if ok and ngx.get_phase() == "content" and conf.header == "X-Schema-Test" then
            local res, write_err = require("apisix.core.etcd").set()
            ngx.header["X-Test-Validator-Result"] = res == nil and write_err or "unexpected result"
        end
        return ok, err
    end
--- config
    location /t {
        content_by_lua_block {
            local admin = require("lib.test_admin").test
            local etcd = require("apisix.core.etcd")
            local headers = {["X-API-KEY"] = "test-admin-key-for-plugin-validation"}
            local key = "/routes/plugin-validator-test"
            local uri = "/apisix/admin" .. key
            local status, _, _, response_headers = admin(uri, ngx.HTTP_PUT, {
                uri = "/plugin-validator-test",
                plugins = {["key-auth"] = {header = "X-Schema-Test"}},
                upstream = {type = "roundrobin", nodes = {["127.0.0.1:1980"] = 1}},
            }, nil, headers)
            local saved = assert(etcd.get(key))
            local deleted = admin(uri, ngx.HTTP_DELETE, nil, nil, headers)
            local removed = assert(etcd.get(key))
            ngx.say("PUT: ", status, ", validator: ", response_headers["X-Test-Validator-Result"])
            ngx.say("stored plugin header: ", saved.body.node.value.plugins["key-auth"].header)
            ngx.say("DELETE: ", deleted, ", etcd after delete: ", removed.status)
        }
    }
--- request
GET /t
--- response_body
PUT: 201, validator: etcd write is only allowed in control plane admin context
stored plugin header: X-Schema-Test
DELETE: 200, etcd after delete: 404
--- error_log
etcd write is only allowed in control plane admin context
