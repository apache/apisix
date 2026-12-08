//
// Licensed to the Apache Software Foundation (ASF) under one or more
// contributor license agreements.  See the NOTICE file distributed with
// this work for additional information regarding copyright ownership.
// The ASF licenses this file to You under the Apache License, Version 2.0
// (the "License"); you may not use this file except in compliance with
// the License.  You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//

//! ngx_http_apisix_rs_module: the nginx dynamic module that carries the Rust
//! data plane of Apache APISIX v4.
//!
//! It is built against apisix-runtime-dev (see ci/runtime.lock). The runtime
//! appends the ABI fingerprint of its headers to the module signature, so
//! nginx refuses to load this module into a runtime it was not built for.
//!
//! For now the module only registers itself and tells Lua which version and
//! ABI it was built for: `require("apisix.rs")` returns `{ version, abi }`.
//! It also carries the shared expression library, apisix-expr, which nothing
//! calls yet.

use std::ffi::{c_char, c_void};
use std::ptr;

use ngx::ffi::{
    ngx_conf_t, ngx_http_module_t, ngx_int_t, ngx_module_t, ngx_uint_t, NGX_APISIX_ABI,
    NGX_HTTP_MODULE,
};

extern "C" {
    // src/shim.c
    fn apisix_rs_register_lua(cf: *mut ngx_conf_t) -> ngx_int_t;
}

static MODULE_CTX: ngx_http_module_t = ngx_http_module_t {
    preconfiguration: None,
    postconfiguration: Some(postconfiguration),
    create_main_conf: None,
    init_main_conf: None,
    create_srv_conf: None,
    merge_srv_conf: None,
    create_loc_conf: None,
    merge_loc_conf: None,
};

#[no_mangle]
#[allow(non_upper_case_globals)]
pub static mut ngx_http_apisix_rs_module: ngx_module_t = ngx_module_t {
    ctx: ptr::addr_of!(MODULE_CTX) as *mut c_void,
    type_: NGX_HTTP_MODULE as ngx_uint_t,
    ..ngx_module_t::default()
};

ngx::ngx_modules!(ngx_http_apisix_rs_module);

unsafe extern "C" fn postconfiguration(cf: *mut ngx_conf_t) -> ngx_int_t {
    // Keep apisix-expr linked into the module until its callers move here:
    // only the addresses of its entry points are taken, so none of its code
    // runs.
    std::hint::black_box((
        apisix_expr::Expr::compile as fn(&_) -> _,
        apisix_expr::Expr::eval as fn(&_, &_) -> _,
    ));
    apisix_rs_register_lua(cf)
}

/// Version of this module, for callers that use LuaJIT FFI.
#[no_mangle]
pub extern "C" fn apisix_rs_version() -> *const c_char {
    concat!(env!("CARGO_PKG_VERSION"), "\0").as_ptr().cast()
}

/// ABI fingerprint of the apisix-runtime-dev this module was built against.
#[no_mangle]
pub extern "C" fn apisix_rs_abi() -> *const c_char {
    NGX_APISIX_ABI.as_ptr().cast()
}
