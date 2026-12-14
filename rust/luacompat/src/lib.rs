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

//! The behaviors of LuaJIT and of `ngx.re` that APISIX 3.x depends on, for
//! the Rust libraries that keep its results: apisix-expr, which evaluates
//! the expressions of lua-resty-expr, and apisix-jsonschema, which validates
//! JSON Schema as jsonschema does.
//!
//! - [`lua`]: LuaJIT's `tonumber()` of strings, `tostring()` of numbers, and
//!   `bit.tobit()`.
//! - [`pcre`]: the PCRE patterns of `ngx.re.find()`, translated into
//!   patterns of the `regex` library, which match in linear time.

#![forbid(unsafe_code)]
#![warn(missing_docs)]

pub mod lua;
pub mod pcre;
