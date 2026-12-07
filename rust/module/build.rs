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

//! Compiles the C shim against the headers of apisix-runtime-dev.
//!
//! nginx-sys reads the include paths and defines from the -dev tree's
//! objs/Makefile and passes them on as DEP_NGINX_INCLUDE and DEP_NGINX_CFLAGS,
//! so the shim sees exactly the headers the Rust bindings come from. Only the
//! headers that apisix-runtime-dev exports are reachable.
use std::env;

fn main() {
    println!("cargo:rerun-if-changed=src/shim.c");

    let includes = env::var_os("DEP_NGINX_INCLUDE").expect("DEP_NGINX_INCLUDE from nginx-sys");
    let mut build = cc::Build::new();
    for dir in env::split_paths(&includes) {
        build.include(dir);
    }
    if let Ok(cflags) = env::var("DEP_NGINX_CFLAGS") {
        for flag in cflags.split_whitespace() {
            if let Some(define) = flag.strip_prefix("-D") {
                match define.split_once('=') {
                    Some((name, value)) => build.define(name, value),
                    None => build.define(define, None),
                };
            }
        }
    }
    let version = format!("\"{}\"", env::var("CARGO_PKG_VERSION").unwrap());
    build.define("APISIX_RS_VERSION", version.as_str());
    build.file("src/shim.c").compile("apisix_rs_shim");
}
