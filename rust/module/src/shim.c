/*
 * Licensed to the Apache Software Foundation (ASF) under one or more
 * contributor license agreements.  See the NOTICE file distributed with
 * this work for additional information regarding copyright ownership.
 * The ASF licenses this file to You under the Apache License, Version 2.0
 * (the "License"); you may not use this file except in compliance with
 * the License.  You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

/*
 * C shim of ngx_http_apisix_rs_module. It is compiled into the module from
 * the headers of apisix-runtime-dev: nginx, the generated ABI fingerprint,
 * LuaJIT, and lua-nginx-module's public API.
 */

#include <ngx_config.h>
#include <ngx_core.h>
#include <ngx_http.h>
#include <ngx_http_lua_api.h>
#include <lauxlib.h>


static int
apisix_rs_lua_loader(lua_State *L)
{
    lua_createtable(L, 0, 2);

    lua_pushliteral(L, APISIX_RS_VERSION);
    lua_setfield(L, -2, "version");

    lua_pushliteral(L, NGX_APISIX_ABI);
    lua_setfield(L, -2, "abi");

    return 1;
}


/* Make require("apisix.rs") available to Lua. */
ngx_int_t
apisix_rs_register_lua(ngx_conf_t *cf)
{
    return ngx_http_lua_add_package_preload(cf, "apisix.rs",
                                            apisix_rs_lua_loader);
}
