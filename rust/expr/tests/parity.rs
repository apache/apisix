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

//! Parity with APISIX 3.21.0. The fixtures in tests/parity/ hold the results
//! of lua-resty-expr 1.3.2, lua-resty-ipmatcher 0.6.1 and ngx.re.find() on
//! apisix-runtime 1.4.3, written by tests/parity/generate.lua.

use std::collections::HashMap;

use apisix_expr::{CompileError, EvalError, Expr, Value};
use serde_json::{json, Value as Json};

const EXPR: &str = include_str!("parity/expr.json");
const REGEX: &str = include_str!("parity/regex.json");
const IP: &str = include_str!("parity/ip.json");

/// Patterns that PCRE accepts and apisix-expr refuses with
/// `UnsupportedRegex`, because they need backtracking or a feature that the
/// linear-time engine does not have.
const UNSUPPORTED: &[&str] = &[
    "(a)\\1",
    "\\1(a)",
    "(a)(a)(a)(a)(a)(a)(a)(a)(a)(a)\\10",
    "\\K",
    "a\\Kb",
    "\\R",
    "\\X",
    "\\pL",
    "\\p{L}",
    "\\PL",
    "(a)\\g{1}",
    "(a)\\g1",
    "(a)\\g-1",
    "(?<n>a)\\g{n}",
    "(?<n>a)\\g<n>",
    "(a)\\g'1'",
    "(?<n>a)\\k<n>",
    "(?<n>a)\\k'n'",
    "(?<n>a)\\k{n}",
    "[\\pL]",
    "[\\p{L}]",
    "a*+",
    "a++",
    "a?+",
    "a{2}+",
    "(?<n>a)(?P=n)",
    "(?m)^$",
    "(?m)(?:^)",
    "(?=a)",
    "(?!a)",
    "a(?=b)",
    "(?<=a)b",
    "(?<!a)b",
    "(?>a)",
    "(?|a)",
    "(?|(a)|(b))",
    "(a)(?1)",
    "(?+1)(a)",
    "(?&n)(?<n>a)",
    "(?C)",
    "(?C1)a",
    "(*FAIL)",
    "(*F)",
    "(*ACCEPT)",
    "(*COMMIT)",
    "(*:a)",
    "(*MARK:a)",
    "(*UTF8)a",
    "(*UCP)a",
    "(*CR)a",
    "^(\\n$){2}",
    "a$\n",
    "a\\Z\n",
    "a$b",
    "$a",
    "a$$",
    "(a$|b)c",
    "a$\\z",
];

/// The `ipmatch` networks that 3.21.0 accepts and apisix-ip refuses with
/// `InvalidIpMask`, because their prefix length is not an integer from 0 to
/// 32, or to 128 for IPv6, without leading zeros. 3.21.0 reads it with Lua's
/// `tonumber()`, and raises a Lua error for `nan`.
const INVALID_MASKS: &[&str] = &[
    "10.0.0.0/33",
    "1.2.3.4/-0",
    "1.2.3.4/24.5",
    "1.2.3.4/24.4999",
    "1.2.3.4/23.5",
    "1.2.3.4/0.4",
    "1.2.3.4/0.5",
    "1.2.3.4/0x18",
    "1.2.3.4/ 24",
    "1.2.3.4/24 ",
    "1.2.3.4/abc",
    "1.2.3.4/",
    "1.2.3.4/inf",
    "1.2.3.4/-inf",
    "1.2.3.4/64",
    "1.2.3.4/-8",
    "1.2.3.4/1e1",
    "1.2.3.4/24/8",
    "1.2.3.4/nan",
    "1.2.3.4/32.0",
    "1.2.3.4/033",
    "2001:db8::/96.5",
    "2001:db8::/64.5",
    "2001:db8::/129",
    "2001:db8::/200",
    "2001:db8::/-1",
    "2001:db8::/inf",
    "2001:db8::/-inf",
    "2001:db8::/0.5",
    "::1/nan",
];

fn load(text: &str) -> Json {
    serde_json::from_str(text).expect("a fixture")
}

fn hex(text: &str) -> Vec<u8> {
    (0..text.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&text[i..i + 2], 16).expect("hex"))
        .collect()
}

/// The operator of the first condition of a rule, and whether it has "!".
fn operator(rule: &Json) -> (String, bool) {
    let condition = rule[0].as_array().expect("a condition");
    let negate = condition.len() == 4;
    let op = &condition[if negate { 2 } else { 1 }];
    (op.as_str().unwrap_or_default().to_ascii_lowercase(), negate)
}

fn check_rule(case: &Json, contexts: &[Json]) {
    let rule = &case["rule"];
    let compiled = Expr::compile(rule);
    if case.get("throw").is_some() {
        assert!(
            matches!(compiled, Err(CompileError::UnexpectedType { .. })),
            "{rule}: {compiled:?}"
        );
        return;
    }
    if let Some(error) = case.get("error") {
        let err = compiled.expect_err(&rule.to_string());
        assert_eq!(err.to_string(), error.as_str().unwrap(), "{rule}");
        return;
    }
    let expr = compiled.unwrap_or_else(|err| panic!("{rule}: {err}"));
    let results = case["results"].as_str().unwrap();
    assert_eq!(results.len(), contexts.len(), "{rule}");
    for (ctx, expected) in contexts.iter().zip(results.chars()) {
        let got = expr.eval(ctx);
        match expected {
            '0' | '1' => assert_eq!(got, Ok(expected == '1'), "{rule} on {ctx}"),
            'E' => assert!(got.is_err(), "{rule} on {ctx}: {got:?}"),
            // The differences of apisix-expr: see the documentation of the library.
            'S' => match operator(rule) {
                (op, negate) if op == "~~" || op == "~*" => {
                    assert_eq!(got, Ok(negate), "{rule} on {ctx}")
                }
                (op, _) if op == "ipmatch" => assert!(
                    matches!(got, Err(EvalError::IpMatchValue { .. })),
                    "{rule} on {ctx}: {got:?}"
                ),
                _ => panic!("unexpected S for {rule}"),
            },
            _ => panic!("bad result {expected} for {rule}"),
        }
    }
}

#[test]
fn operators_and_operands() {
    let fixture = load(EXPR);
    let contexts = fixture["contexts"].as_array().unwrap();
    for case in fixture["operators"].as_array().unwrap() {
        check_rule(case, contexts);
    }
}

#[test]
fn rules() {
    let fixture = load(EXPR);
    for case in fixture["rules"].as_array().unwrap() {
        check_rule(case, case["contexts"].as_array().unwrap());
    }
}

/// `[["x", "~~", pattern]]`, or `~*` when caseless.
fn regex_rule(pattern: &str, caseless: bool) -> Result<Expr, CompileError> {
    Expr::compile(&json!([["x", if caseless { "~*" } else { "~~" }, pattern]]))
}

fn matches(expr: &Expr, subject: &[u8]) -> bool {
    let ctx = HashMap::from([("x", Value::from(subject))]);
    expr.eval(&ctx).unwrap()
}

/// A pattern that PCRE rejects must be refused, with the same reason when
/// apisix-expr finds it invalid too.
fn check_invalid(pattern: &str, reason: Option<&str>) {
    match regex_rule(pattern, false) {
        Err(CompileError::InvalidRegex { reason: got, .. }) => {
            if let Some(reason) = reason {
                assert_eq!(got, reason, "{pattern:?}");
            }
        }
        Err(CompileError::UnsupportedRegex { .. }) => {}
        other => panic!("{pattern:?} is invalid in PCRE: {other:?}"),
    }
}

/// Compiles a pattern that PCRE accepts, or checks that it is unsupported.
fn compile_valid(pattern: &str, caseless: bool) -> Option<Expr> {
    let compiled = regex_rule(pattern, caseless);
    if let Err(CompileError::UnsupportedRegex { reason, .. }) = &compiled {
        // The regex library refuses deep nesting that PCRE accepts.
        if reason.contains("nests too deeply") && pattern.matches('(').count() > 80 {
            return None;
        }
    }
    if UNSUPPORTED.contains(&pattern) {
        assert!(
            matches!(compiled, Err(CompileError::UnsupportedRegex { .. })),
            "{pattern:?}: {compiled:?}"
        );
        return None;
    }
    Some(compiled.unwrap_or_else(|err| panic!("{pattern:?}: {err}")))
}

#[test]
fn regex_bytes() {
    let fixture = load(REGEX);
    for case in fixture["bytes"].as_array().unwrap() {
        let pattern = case["pattern"].as_str().unwrap();
        if let Some(error) = case.get("error") {
            check_invalid(pattern, error.as_str());
            continue;
        }
        for (caseless, key) in [(false, "jo"), (true, "joi")] {
            let Some(expr) = compile_valid(pattern, caseless) else {
                continue;
            };
            let bitmap = hex(case[key].as_str().unwrap());
            for b in 0..=255u8 {
                let expected = bitmap[usize::from(b / 8)] & (1 << (b % 8)) != 0;
                assert_eq!(
                    matches(&expr, &[b]),
                    expected,
                    "{pattern:?} {key} on {b:#04x}"
                );
            }
        }
    }
}

#[test]
fn regex_patterns() {
    let fixture = load(REGEX);
    let subjects: Vec<Vec<u8>> = fixture["subjects"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| hex(s.as_str().unwrap()))
        .collect();
    for case in fixture["patterns"].as_array().unwrap() {
        let pattern = case["pattern"].as_str().unwrap();
        if let Some(error) = case.get("error") {
            check_invalid(pattern, error.as_str());
            continue;
        }
        for (caseless, key) in [(false, "jo"), (true, "joi")] {
            let Some(expr) = compile_valid(pattern, caseless) else {
                continue;
            };
            let results = case[key].as_str().unwrap();
            for (subject, expected) in subjects.iter().zip(results.chars()) {
                assert_eq!(
                    matches(&expr, subject),
                    expected == '1',
                    "{pattern:?} {key} on {:?}",
                    String::from_utf8_lossy(subject)
                );
            }
        }
    }
}

#[test]
fn regex_random_patterns() {
    let fixture = load(REGEX);
    let subjects: Vec<Vec<u8>> = fixture["random_subjects"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| hex(s.as_str().unwrap()))
        .collect();
    for case in fixture["random"].as_array().unwrap() {
        let pattern = case[0].as_str().unwrap();
        let caseless = case[1].as_bool().unwrap();
        let compiled = regex_rule(pattern, caseless);
        let Some(results) = case[2].as_str() else {
            assert!(compiled.is_err(), "{pattern:?} is invalid in PCRE");
            continue;
        };
        let expr = match compiled {
            Ok(expr) => expr,
            // The tokens can make a back reference, such as \1 after (a),
            // or a possessive quantifier, such as *+.
            Err(CompileError::UnsupportedRegex { reason, .. })
                if reason == "back references" || reason == "possessive quantifiers" =>
            {
                continue
            }
            Err(err) => panic!("{pattern:?}: {err}"),
        };
        for (subject, expected) in subjects.iter().zip(results.chars()) {
            assert_eq!(
                matches(&expr, subject),
                expected == '1',
                "{pattern:?} (caseless: {caseless}) on {:?}",
                String::from_utf8_lossy(subject)
            );
        }
    }
}

#[test]
fn ipmatch() {
    let fixture = load(IP);
    let subjects = fixture["subjects"].as_array().unwrap();
    for case in fixture["cases"].as_array().unwrap() {
        let operand = &case["operand"];
        let rule = json!([["ip", "ipmatch", operand]]);
        let compiled = Expr::compile(&rule);
        // The differences of apisix-ip: see the documentation of the library.
        if operand
            .as_str()
            .is_some_and(|entry| INVALID_MASKS.contains(&entry))
        {
            assert!(
                matches!(compiled, Err(CompileError::InvalidIpMask(_))),
                "{rule}: {compiled:?}"
            );
            continue;
        }
        if case.get("throw").is_some() {
            assert!(
                matches!(compiled, Err(CompileError::UnexpectedType { .. })),
                "{rule}: {compiled:?}"
            );
            continue;
        }
        if let Some(error) = case.get("error") {
            let err = compiled.expect_err(&rule.to_string());
            assert_eq!(err.to_string(), error.as_str().unwrap(), "{rule}");
            continue;
        }
        // 3.21.0 reads an address up to a NUL byte; apisix-ip refuses it.
        if operand.as_str().is_some_and(|entry| entry.contains('\0')) {
            assert!(
                matches!(compiled, Err(CompileError::InvalidIpAddress(Some(_)))),
                "{rule}: {compiled:?}"
            );
            continue;
        }
        let expr = compiled.unwrap_or_else(|err| panic!("{rule}: {err}"));
        let results = case["results"].as_str().unwrap();
        for (subject, expected) in subjects.iter().zip(results.chars()) {
            let got = expr.eval(&json!({ "ip": subject }));
            let expected = expected == '1' && !subject.as_str().unwrap().contains('\0');
            assert_eq!(got, Ok(expected), "{rule} on {subject}");
        }
    }
}
