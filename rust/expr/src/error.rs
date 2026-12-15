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

//! Errors of compiling and evaluating expressions.

use std::fmt;

/// Why a rule cannot be compiled.
///
/// The messages of the variants that lua-resty-expr 1.3.2 also returns are
/// the same as in APISIX 3.x. The other variants cover rules that make
/// lua-resty-expr raise a Lua error, and rules that APISIX 3.x accepts but
/// this library refuses; see the documentation of the library.
#[derive(Clone, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum CompileError {
    /// The rule is `false`.
    MissingRule,
    /// The rule starts with neither an array nor a logical operator.
    NotWrapped,
    /// A list or a logical operator has too few elements.
    RuleTooShort,
    /// A condition has no variable or no operator.
    InvalidExpression,
    /// A condition with four elements does not have `"!"` as its second.
    BadNot,
    /// The operator of a condition is unknown.
    InvalidOperator(String),
    /// An `ipmatch` condition has no address, or has one that is not an IPv4
    /// or IPv6 address (`Some(address)`).
    InvalidIpAddress(Option<String>),
    /// An `ipmatch` network has a prefix length that is not an integer from
    /// 0 to 32, or to 128 for IPv6, without leading zeros.
    InvalidIpMask(String),
    /// A part of the rule has a JSON type that APISIX 3.x cannot use.
    UnexpectedType {
        /// The part of the rule.
        what: &'static str,
        /// The JSON type that it must have.
        expected: &'static str,
        /// The JSON type that it has.
        found: &'static str,
    },
    /// A regular expression that PCRE rejects. APISIX 3.x accepts the rule,
    /// and the condition never matches.
    InvalidRegex {
        /// The pattern.
        pattern: String,
        /// Why PCRE rejects it.
        reason: String,
    },
    /// A regular expression that PCRE accepts, but that uses a feature that
    /// cannot run in linear time or that this library does not translate.
    UnsupportedRegex {
        /// The pattern.
        pattern: String,
        /// The feature.
        reason: String,
    },
    /// The rule nests deeper than [`MAX_DEPTH`](super::MAX_DEPTH).
    TooDeep,
}

impl fmt::Display for CompileError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::MissingRule => f.write_str("missing argument rule"),
            Self::NotWrapped => f.write_str("rule should be wrapped inside brackets"),
            Self::RuleTooShort => f.write_str("rule too short"),
            Self::InvalidExpression => f.write_str("invalid expression"),
            Self::BadNot => f.write_str("bad 'not' expression"),
            Self::InvalidOperator(op) => write!(f, "invalid operator '{op}'"),
            Self::InvalidIpAddress(None) => f.write_str("invalid ip address"),
            Self::InvalidIpAddress(Some(ip)) => write!(f, "invalid ip address: {ip}"),
            Self::InvalidIpMask(ip) => write!(f, "invalid ip mask: {ip}"),
            Self::UnexpectedType {
                what,
                expected,
                found,
            } => write!(f, "bad {what}: {expected} expected, got {found}"),
            Self::InvalidRegex { pattern, reason } => {
                write!(f, "invalid regex '{pattern}': {reason}")
            }
            Self::UnsupportedRegex { pattern, reason } => {
                write!(f, "unsupported regex '{pattern}': {reason}")
            }
            Self::TooDeep => f.write_str("rule nested too deeply"),
        }
    }
}

impl std::error::Error for CompileError {}

/// Why a compiled expression cannot be evaluated against a context.
///
/// APISIX 3.x raises a Lua error in these cases.
#[derive(Clone, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum EvalError {
    /// The variable of an `ipmatch` condition is set, but is not a string.
    IpMatchValue {
        /// The variable.
        variable: String,
        /// Its type.
        found: &'static str,
    },
    /// The variable of a `~~` or `~*` condition is set, and the pattern of
    /// the condition is not a string.
    RegexPattern {
        /// The variable.
        variable: String,
        /// The JSON type of the pattern, or `nil` if there is none.
        found: &'static str,
    },
}

impl fmt::Display for EvalError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::IpMatchValue { variable, found } => write!(
                f,
                "ipmatch on variable '{variable}': value of type {found} is not a string"
            ),
            Self::RegexPattern { variable, found } => write!(
                f,
                "regex match on variable '{variable}': pattern of type {found} is not a string"
            ),
        }
    }
}

impl std::error::Error for EvalError {}
