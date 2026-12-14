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

//! Evaluating compiled rules, as `eval()` of lua-resty-expr 1.3.2 does.

use std::borrow::Cow;

use apisix_lua as lua;

use super::compile::{Cmp, Condition, Const, LogicOp, Node};
use super::error::EvalError;
use super::value::{Context, Value};

pub(super) fn eval(node: &Node, ctx: &dyn Context) -> Result<bool, EvalError> {
    match node {
        Node::Logic { op, children } => {
            // AND stops at the first false rule, OR at the first true one.
            let all = matches!(op, LogicOp::And | LogicOp::NotAnd);
            let mut result = all;
            for child in children {
                if eval(child, ctx)? != all {
                    result = !all;
                    break;
                }
            }
            Ok(match op {
                LogicOp::And | LogicOp::Or => result,
                LogicOp::NotAnd | LogicOp::NotOr => !result,
            })
        }
        Node::Condition(condition) => Ok(condition.eval(ctx)? != condition.negate),
    }
}

/// Lua's `tonumber()` of a value.
fn to_number(value: &Value<'_>) -> Option<f64> {
    match value {
        Value::Number(n) => Some(*n),
        Value::String(s) => lua::tonumber(s),
        _ => None,
    }
}

/// Lua's `==`, where tables are equal to nothing.
fn raw_equal(value: &Value<'_>, constant: &Const) -> bool {
    match (value, constant) {
        (Value::Null, Const::Null) => true,
        (Value::Bool(a), Const::Bool(b)) => a == b,
        (Value::Number(a), Const::Number(b)) => a == b,
        (Value::String(a), Const::String(b)) => a[..] == b[..],
        _ => false,
    }
}

/// The subject of a regex match: `tostring()` of the value, as
/// `ngx.re.find()` takes it.
fn subject<'v>(value: &'v Value<'_>) -> Option<Cow<'v, [u8]>> {
    Some(match value {
        Value::String(s) => Cow::Borrowed(&s[..]),
        Value::Number(n) => Cow::Owned(lua::number_to_string(*n).into_bytes()),
        Value::Bool(b) => Cow::Borrowed(if *b { &b"true"[..] } else { &b"false"[..] }),
        Value::Null => Cow::Borrowed(&b"userdata: NULL"[..]),
        // Lua writes the address of a table, which no rule can expect.
        Value::Array(_) | Value::Object => return None,
    })
}

impl Condition {
    fn eval(&self, ctx: &dyn Context) -> Result<bool, EvalError> {
        let value = ctx.get(&self.var);
        let value = value.as_ref();
        Ok(match &self.cmp {
            Cmp::Eq(None) => value.is_none(),
            Cmp::Eq(Some(Const::Number(n))) => value.and_then(to_number) == Some(*n),
            Cmp::Eq(Some(c)) => value.is_some_and(|v| raw_equal(v, c)),
            Cmp::Ne(None) => value.is_some(),
            Cmp::Ne(Some(Const::Number(n))) => match value.and_then(to_number) {
                Some(v) => v != *n,
                None => true,
            },
            Cmp::Ne(Some(c)) => !value.is_some_and(|v| raw_equal(v, c)),
            Cmp::Gt(n) => compare(value, *n, |a, b| a > b),
            Cmp::Ge(n) => compare(value, *n, |a, b| a >= b),
            Cmp::Lt(n) => compare(value, *n, |a, b| a < b),
            Cmp::Le(n) => compare(value, *n, |a, b| a <= b),
            Cmp::Regex(regex) => match value {
                None | Some(Value::Bool(false)) => false,
                Some(v) => subject(v).is_some_and(|s| regex.is_match(&s)),
            },
            Cmp::BadPattern(found) => match value {
                None | Some(Value::Bool(false)) => false,
                Some(_) => {
                    return Err(EvalError::RegexPattern {
                        variable: self.var.to_string(),
                        found,
                    })
                }
            },
            Cmp::In(values) => value.is_some_and(|v| values.iter().any(|c| raw_equal(v, c))),
            Cmp::Has(None) => false,
            Cmp::Has(Some(c)) => match value {
                Some(Value::Array(values)) => values.iter().any(|v| raw_equal(v, c)),
                _ => false,
            },
            Cmp::IpMatch(matcher) => match value {
                None | Some(Value::Bool(false)) => false,
                // A string that is not an address matches nothing.
                Some(Value::String(ip)) => matcher.matches(ip) == Some(true),
                Some(other) => {
                    return Err(EvalError::IpMatchValue {
                        variable: self.var.to_string(),
                        found: other.type_name(),
                    })
                }
            },
        })
    }
}

fn compare(value: Option<&Value<'_>>, operand: Option<f64>, op: fn(f64, f64) -> bool) -> bool {
    match (value.and_then(to_number), operand) {
        (Some(a), Some(b)) => op(a, b),
        _ => false,
    }
}
