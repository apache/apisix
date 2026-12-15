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

//! The conditional expressions of Apache APISIX: the `vars` of routes, the
//! `_meta.filter` of plugins, and the conditions of plugins such as
//! `traffic-split` and `response-rewrite`.
//!
//! A rule is compiled once, when the configuration takes effect, and then
//! evaluated against the variables of a request. Evaluation reads only the
//! variables of the conditions it evaluates, in order, and stops as soon as
//! the result is known.
//!
//! ```
//! use apisix_expr::Expr;
//! use serde_json::json;
//!
//! let expr = Expr::compile(&json!([
//!     ["arg_name", "==", "json"],
//!     ["arg_weight", ">", 10],
//!     ["OR", ["http_x_env", "~~", "^(dev|test)$"], ["remote_addr", "ipmatch", "10.0.0.0/8"]],
//! ]))
//! .unwrap();
//! let request = json!({
//!     "arg_name": "json",
//!     "arg_weight": "12",
//!     "remote_addr": "10.1.2.3",
//! });
//! assert!(expr.eval(&request).unwrap());
//! ```
//!
//! # Compatibility
//!
//! Rules have the syntax, and give the results, of lua-resty-expr 1.3.2 in
//! APISIX 3.21.0, which depend on Lua's comparisons and conversions:
//!
//! - A rule is an array of rules, or a logical operator (`AND`, `OR`,
//!   `!AND`, `!OR`, in any case) followed by at least two rules, or a
//!   condition `[var, op, value]`. `[var, "!", op, value]` negates a
//!   condition, and `[var, value]` means `[var, "==", value]` with the value
//!   lowercased. The top level must be an array that starts with an array or
//!   a logical operator. An empty rule (`[]`, `{}` or `""`) is always true.
//! - The operators are `==`, `~=`, `>`, `>=`, `<`, `<=`, `~~` (PCRE match),
//!   `~*` (caseless PCRE match), `in`, `has` and `ipmatch`, in any case.
//! - `==` and `~=` compare strictly, except that a number operand converts
//!   the variable with Lua's `tonumber()`. The order operators convert both
//!   sides, and are false if either is not a number. A `null` operand stands
//!   for an unset variable, as `ngx.null` becomes `nil` in lua-resty-expr.
//! - `~~` and `~*` match the variable as Lua's `tostring()` writes it, in
//!   PCRE's byte mode with the C locale. An unset or `false` variable
//!   does not match.
//! - `in` looks for the variable in an array; `has` looks for the value in
//!   an array variable.
//! - `ipmatch` takes an address or a network, or an array of them, and
//!   matches them with apisix-ip, as lua-resty-ipmatcher 0.6.1 does for
//!   standard addresses and networks.
//!
//! Errors that lua-resty-expr returns have the same messages here. Rules
//! that make it raise a Lua error are a [`CompileError`] too, and conditions
//! that raise an error when evaluated are an [`EvalError`].
//!
//! This library differs from APISIX 3.21.0 where 3.21.0 depends on
//! backtracking, on memory addresses or on errors at run time, and where it
//! reads IP addresses and networks that are not standard:
//!
//! - A regular expression is compiled with the rule. One that PCRE rejects
//!   is a [`CompileError::InvalidRegex`], where 3.21.0 accepts the rule and
//!   the condition never matches. Regular expressions run in linear time,
//!   so one that needs backtracking (back references, lookaround, atomic
//!   groups, possessive quantifiers, recursion, conditionals, backtracking
//!   verbs), that uses `\R`, `\X`, `\K`, Unicode properties or a few
//!   placements of `$` and of the multiline `^`, or that nests groups deeper
//!   than the linear-time engine allows, is a
//!   [`CompileError::UnsupportedRegex`]. A pattern too large for PCRE's
//!   compiled form, such as `(?:ab){10000}`, compiles here, and a subject
//!   for which PCRE gives up on its resource limits can match here.
//! - An array or object variable never matches `~~` or `~*`; 3.21.0 matches
//!   the text `table: 0x...`, with the address of the Lua table.
//! - A pattern that is not a string is an [`EvalError`] whenever the
//!   variable is set. 3.21.0 raises a Lua error too, but accepts a number
//!   when `ngx.re` has cached the same pattern given as a string.
//! - A variable name must be a string; 3.21.0 also accepts a number.
//! - The prefix length of an `ipmatch` network must be an integer from 0 to
//!   32, or to 128 for IPv6, without leading zeros; any other is a
//!   [`CompileError::InvalidIpMask`]. 3.21.0 reads it with Lua's
//!   `tonumber()`, and takes `/33` or `/24.5` as a shift of the address.
//! - An `ipmatch` address, or the value of its variable, that has a NUL byte
//!   is not an address. 3.21.0 reads it up to the NUL byte.
//! - Rules may not nest deeper than [`MAX_DEPTH`] arrays.

#![forbid(unsafe_code)]
#![warn(missing_docs)]

mod compile;
mod error;
mod eval;
mod lua;
mod pcre;
mod value;

pub use compile::MAX_DEPTH;
pub use error::{CompileError, EvalError};
pub use value::{Context, Value};

/// A compiled rule.
#[derive(Clone, Debug)]
pub struct Expr {
    /// `None` is the empty rule.
    root: Option<compile::Node>,
}

impl Expr {
    /// Compiles a rule, as `expr.new()` of lua-resty-expr does.
    pub fn compile(rule: &serde_json::Value) -> Result<Self, CompileError> {
        compile::compile(rule).map(|root| Self { root })
    }

    /// Evaluates the rule against the variables of `ctx`, as `expr:eval()`
    /// of lua-resty-expr does.
    pub fn eval(&self, ctx: &dyn Context) -> Result<bool, EvalError> {
        match &self.root {
            Some(node) => eval::eval(node, ctx),
            None => Ok(true),
        }
    }

    /// The names of the variables that the rule can read, each once, in the
    /// order in which they first appear in the rule.
    ///
    /// An evaluation reads only some of them, depending on the values. A
    /// caller that provides the variables itself can use the list to number
    /// them, for example to pass their values by index.
    pub fn variables(&self) -> Vec<&str> {
        fn collect<'a>(node: &'a compile::Node, names: &mut Vec<&'a str>) {
            match node {
                compile::Node::Logic { children, .. } => {
                    for child in children {
                        collect(child, names);
                    }
                }
                compile::Node::Condition(condition) => {
                    let name = &*condition.var;
                    if !names.contains(&name) {
                        names.push(name);
                    }
                }
            }
        }

        let mut names = Vec::new();
        if let Some(root) = &self.root {
            collect(root, &mut names);
        }
        names
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn expr_is_send_and_sync() {
        fn check<T: Send + Sync + Clone + std::fmt::Debug>() {}
        check::<Expr>();
        check::<CompileError>();
        check::<EvalError>();
    }
}
