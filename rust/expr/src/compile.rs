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

//! Compiling rules, as `new()` of lua-resty-expr 1.3.2 does.

use apisix_ip::IpMatcher;
use apisix_lua as lua;
use regex::bytes::Regex;
use serde_json::Value as Json;

use super::error::CompileError;
use super::pcre;
use super::value::json_number;

/// The deepest nesting of arrays in a rule: the default limit of the JSON
/// decoder of APISIX 3.x (lua-cjson).
pub const MAX_DEPTH: usize = 1000;

#[derive(Clone, Debug)]
pub(super) enum Node {
    Logic { op: LogicOp, children: Vec<Node> },
    Condition(Box<Condition>),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum LogicOp {
    And,
    Or,
    NotAnd,
    NotOr,
}

#[derive(Clone, Debug)]
pub(super) struct Condition {
    pub(super) var: Box<str>,
    /// Whether the condition has `"!"` before its operator.
    pub(super) negate: bool,
    pub(super) cmp: Cmp,
}

/// An operator and its compiled operand. `None` stands for Lua's `nil`: no
/// operand, or JSON `null`, which lua-resty-expr turns into `nil`.
#[derive(Clone, Debug)]
pub(super) enum Cmp {
    Eq(Option<Const>),
    Ne(Option<Const>),
    Gt(Option<f64>),
    Ge(Option<f64>),
    Lt(Option<f64>),
    Le(Option<f64>),
    Regex(Regex),
    /// `~~` or `~*` with a pattern that is not a string: the JSON type.
    BadPattern(&'static str),
    In(Vec<Const>),
    Has(Option<Const>),
    IpMatch(IpMatcher),
}

/// A JSON value of a rule, as Lua compares it.
#[derive(Clone, Debug, PartialEq)]
pub(super) enum Const {
    Null,
    Bool(bool),
    Number(f64),
    String(Box<[u8]>),
    /// An array or an object: a Lua table, equal to no other value.
    Table,
}

fn json_type(value: &Json) -> &'static str {
    match value {
        Json::Null => "null",
        Json::Bool(_) => "boolean",
        Json::Number(_) => "number",
        Json::String(_) => "string",
        Json::Array(_) => "array",
        Json::Object(_) => "object",
    }
}

fn unexpected(what: &'static str, expected: &'static str, found: &Json) -> CompileError {
    CompileError::UnexpectedType {
        what,
        expected,
        found: json_type(found),
    }
}

fn logic_op(name: &str) -> Option<LogicOp> {
    match name.to_ascii_uppercase().as_str() {
        "AND" => Some(LogicOp::And),
        "OR" => Some(LogicOp::Or),
        "!AND" => Some(LogicOp::NotAnd),
        "!OR" => Some(LogicOp::NotOr),
        _ => None,
    }
}

fn is_operator(op: &str) -> bool {
    matches!(
        op,
        "==" | "~=" | ">" | ">=" | "<" | "<=" | "~~" | "~*" | "in" | "has" | "ipmatch"
    )
}

/// `string.upper()` or `string.lower()` of a value that Lua turns into a
/// string: a string, or a number as `tostring()` writes it.
fn lua_string(value: &Json, what: &'static str) -> Result<String, CompileError> {
    match value {
        Json::String(s) => Ok(s.clone()),
        Json::Number(n) => Ok(lua::number_to_string(json_number(n))),
        other => Err(unexpected(what, "string", other)),
    }
}

/// Compiles a whole rule. `None` is the empty rule, which always matches.
pub(super) fn compile(rule: &Json) -> Result<Option<Node>, CompileError> {
    match rule {
        Json::Bool(false) => Err(CompileError::MissingRule),
        Json::String(s) if s.is_empty() => Ok(None),
        Json::Object(_) => Ok(None),
        Json::Array(rules) if rules.is_empty() => Ok(None),
        Json::Array(rules) => {
            if !matches!(rules[0], Json::Array(_) | Json::Object(_)) {
                let first = lua_string(&rules[0], "first element of a rule")?;
                if logic_op(&first).is_none() {
                    return Err(CompileError::NotWrapped);
                }
            }
            compile_rules(rule, 1).map(Some)
        }
        // Lua cannot take the length of these, or the first element of a
        // non-empty string.
        other => Err(unexpected("rule", "array", other)),
    }
}

/// `compile()` of lua-resty-expr: a list of rules, a logical operator with
/// its rules, or a condition.
fn compile_rules(rule: &Json, depth: usize) -> Result<Node, CompileError> {
    if depth > MAX_DEPTH {
        return Err(CompileError::TooDeep);
    }
    let rules = match rule {
        Json::Array(rules) if !rules.is_empty() => rules,
        Json::Array(_) | Json::Object(_) => return Err(CompileError::RuleTooShort),
        Json::String(s) if s.is_empty() => return Err(CompileError::RuleTooShort),
        other => return Err(unexpected("rule", "array", other)),
    };
    let (op, children) = if matches!(rules[0], Json::Array(_) | Json::Object(_)) {
        (LogicOp::And, &rules[..])
    } else {
        let first = lua_string(&rules[0], "first element of a rule")?;
        let Some(op) = logic_op(&first) else {
            return compile_condition(rules);
        };
        if rules.len() <= 2 {
            return Err(CompileError::RuleTooShort);
        }
        (op, &rules[1..])
    };
    // A plain loop keeps the recursion to one frame for each level.
    let mut nodes = Vec::with_capacity(children.len());
    for child in children {
        nodes.push(compile_rules(child, depth + 1)?);
    }
    Ok(Node::Logic {
        op,
        children: nodes,
    })
}

/// `compile_expr()` of lua-resty-expr: `[var, op, value]` or
/// `[var, "!", op, value]`.
fn compile_condition(expr: &[Json]) -> Result<Node, CompileError> {
    let (var, op, value, negate) = if expr.len() == 4 {
        if !matches!(&expr[1], Json::String(s) if s == "!") {
            return Err(CompileError::BadNot);
        }
        (&expr[0], expr.get(2), expr.get(3), true)
    } else {
        (&expr[0], expr.get(1), expr.get(2), false)
    };
    let op = match op {
        Some(op) => Some(lua_string(op, "operator")?.to_ascii_lowercase()),
        None => None,
    };
    // `[var, value]` means `[var, "==", value]`, with the value lowercased.
    let shorthand;
    let (op, value) = match (op, value) {
        (op, None) if !op.as_deref().is_some_and(is_operator) => {
            let Some(op) = op else {
                return Err(CompileError::InvalidExpression);
            };
            shorthand = Json::String(op);
            (String::from("=="), Some(&shorthand))
        }
        (Some(op), value) => (op, value),
        (None, _) => return Err(CompileError::InvalidExpression),
    };
    let operand = || value.filter(|v| !v.is_null()).map(constant);
    let number = || match value {
        Some(Json::Number(n)) => Some(json_number(n)),
        Some(Json::String(s)) => lua::tonumber(s.as_bytes()),
        _ => None,
    };
    let cmp = match op.as_str() {
        "==" => Cmp::Eq(operand()),
        "~=" => Cmp::Ne(operand()),
        ">" => Cmp::Gt(number()),
        ">=" => Cmp::Ge(number()),
        "<" => Cmp::Lt(number()),
        "<=" => Cmp::Le(number()),
        "~~" | "~*" => match value {
            Some(Json::String(pattern)) => Cmp::Regex(regex(pattern, op == "~*")?),
            Some(other) => Cmp::BadPattern(json_type(other)),
            None => Cmp::BadPattern("nil"),
        },
        "in" => Cmp::In(match value {
            Some(Json::Array(values)) => values.iter().map(constant).collect(),
            _ => Vec::new(),
        }),
        "has" => Cmp::Has(operand()),
        "ipmatch" => Cmp::IpMatch(ip_matcher(value)?),
        _ => return Err(CompileError::InvalidOperator(op)),
    };
    // lua-resty-expr would look up a number as a variable name too; APISIX
    // then raises an error for each request.
    let Json::String(var) = var else {
        return Err(unexpected("variable name", "string", var));
    };
    Ok(Node::Condition(Box::new(Condition {
        var: var.as_str().into(),
        negate,
        cmp,
    })))
}

fn constant(value: &Json) -> Const {
    match value {
        Json::Null => Const::Null,
        Json::Bool(b) => Const::Bool(*b),
        Json::Number(n) => Const::Number(json_number(n)),
        Json::String(s) => Const::String(s.as_bytes().into()),
        Json::Array(_) | Json::Object(_) => Const::Table,
    }
}

fn regex(pattern: &str, caseless: bool) -> Result<Regex, CompileError> {
    pcre::compile(pattern, caseless).map_err(|err| match err {
        pcre::Error::Invalid(reason) => CompileError::InvalidRegex {
            pattern: pattern.to_owned(),
            reason: reason.to_owned(),
        },
        pcre::Error::Unsupported(reason) => CompileError::UnsupportedRegex {
            pattern: pattern.to_owned(),
            reason,
        },
    })
}

/// The operand of `ipmatch`: an address or network, or a list of them.
fn ip_matcher(value: Option<&Json>) -> Result<IpMatcher, CompileError> {
    let entries: Vec<&Json> = match value {
        None | Some(Json::Bool(false)) => Vec::new(),
        Some(Json::String(s)) if s.is_empty() => Vec::new(),
        Some(Json::Array(values)) => values.iter().collect(),
        Some(Json::Object(_)) => Vec::new(),
        Some(other) => vec![other],
    };
    if entries.is_empty() {
        return Err(CompileError::InvalidIpAddress(None));
    }
    // lua-resty-ipmatcher reads the entries in order, and raises a Lua error
    // at the first one that is not a string, unless an entry before it is
    // invalid.
    let strings: Vec<&str> = entries.iter().map_while(|entry| entry.as_str()).collect();
    let matcher = IpMatcher::new(&strings).map_err(|err| match err {
        apisix_ip::Error::InvalidAddress(ip) => {
            CompileError::InvalidIpAddress(Some(String::from_utf8_lossy(&ip).into_owned()))
        }
        apisix_ip::Error::InvalidPrefix(entry) => {
            CompileError::InvalidIpMask(String::from_utf8_lossy(&entry).into_owned())
        }
    })?;
    if let Some(entry) = entries.get(strings.len()) {
        return Err(unexpected("ip address", "string", entry));
    }
    Ok(matcher)
}
