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

//! The public API, and the cases where apisix-expr differs from APISIX
//! 3.21.0 on purpose (see the documentation of the library).

use std::borrow::Cow;
use std::cell::RefCell;
use std::collections::HashMap;

use apisix_expr::{CompileError, Context, EvalError, Expr, Value, MAX_DEPTH};
use serde_json::{json, Value as Json};

fn compile(rule: Json) -> Expr {
    Expr::compile(&rule).unwrap_or_else(|err| panic!("{rule}: {err}"))
}

/// A context that records the variables that are read.
struct Recorder<'a> {
    values: &'a Json,
    reads: RefCell<Vec<String>>,
}

impl Context for Recorder<'_> {
    fn get(&self, name: &str) -> Option<Value<'_>> {
        self.reads.borrow_mut().push(name.to_owned());
        Context::get(self.values, name)
    }
}

fn reads(rule: Json, values: Json) -> (bool, Vec<String>) {
    let ctx = Recorder {
        values: &values,
        reads: RefCell::new(Vec::new()),
    };
    let result = compile(rule).eval(&ctx).unwrap();
    (result, ctx.reads.into_inner())
}

#[test]
fn evaluation_reads_only_what_it_needs() {
    let rule = json!(["OR", ["a", "==", "1"], ["b", "==", "1"], ["c", "==", "1"]]);
    assert_eq!(
        reads(rule.clone(), json!({"a": "1"})),
        (true, vec!["a".into()])
    );
    assert_eq!(
        reads(rule, json!({"b": "1"})),
        (true, vec!["a".into(), "b".into()])
    );
    let rule = json!([["a", "==", "1"], ["b", "==", "1"]]);
    assert_eq!(
        reads(rule.clone(), json!({"a": "2"})),
        (false, vec!["a".into()])
    );
    let rule = json!(["!AND", ["a", "==", "1"], ["b", "!", "==", "1"]]);
    assert_eq!(reads(rule, json!({"a": "2"})), (true, vec!["a".into()]));
    assert_eq!(reads(json!([]), json!({})), (true, vec![]));
}

#[test]
fn ipmatch_needs_a_string() {
    let expr = compile(json!([["ip", "ipmatch", "127.0.0.1"]]));
    for value in [json!(null), json!(1), json!(true), json!([]), json!({})] {
        let err = expr.eval(&json!({ "ip": value })).unwrap_err();
        assert!(
            matches!(&err, EvalError::IpMatchValue { variable, .. } if variable == "ip"),
            "{value}: {err:?}"
        );
    }
    assert_eq!(
        expr.eval(&json!({"ip": null})).unwrap_err().to_string(),
        "ipmatch on variable 'ip': value of type null is not a string"
    );
    assert_eq!(expr.eval(&json!({"ip": false})), Ok(false));
    assert_eq!(expr.eval(&json!({})), Ok(false));
    let negated = compile(json!([["ip", "!", "ipmatch", "127.0.0.1"]]));
    assert!(negated.eval(&json!({"ip": null})).is_err());
}

#[test]
fn regex_patterns_must_be_strings() {
    for pattern in [json!(1), json!(null), json!(true), json!([]), json!({})] {
        let expr = compile(json!([["x", "~~", pattern]]));
        assert_eq!(expr.eval(&json!({})), Ok(false));
        assert_eq!(expr.eval(&json!({"x": false})), Ok(false));
        let err = expr.eval(&json!({"x": "1"})).unwrap_err();
        assert!(
            matches!(err, EvalError::RegexPattern { .. }),
            "{pattern}: {err:?}"
        );
    }
    let err = compile(json!([["x", "~*"]]))
        .eval(&json!({"x": "a"}))
        .unwrap_err();
    assert_eq!(
        err.to_string(),
        "regex match on variable 'x': pattern of type nil is not a string"
    );
}

#[test]
fn tables_never_match_a_regex() {
    // 3.21.0 matches "table: 0x..." with the address of the table.
    let expr = compile(json!([["x", "~~", "table|^"]]));
    let negated = compile(json!([["x", "!", "~*", ""]]));
    for value in [
        json!([]),
        json!(["table"]),
        json!({}),
        json!({"a": "table"}),
    ] {
        assert_eq!(expr.eval(&json!({ "x": value })), Ok(false), "{value}");
        assert_eq!(negated.eval(&json!({ "x": value })), Ok(true), "{value}");
    }
}

#[test]
fn regexes_are_checked_when_compiled() {
    let err = Expr::compile(&json!([["x", "~~", "[a-"]])).unwrap_err();
    assert_eq!(
        err,
        CompileError::InvalidRegex {
            pattern: "[a-".into(),
            reason: "missing terminating ] for character class".into(),
        }
    );
    assert_eq!(
        err.to_string(),
        "invalid regex '[a-': missing terminating ] for character class"
    );
    let err = Expr::compile(&json!([["x", "!", "~*", "(a)\\1"]])).unwrap_err();
    assert_eq!(
        err,
        CompileError::UnsupportedRegex {
            pattern: "(a)\\1".into(),
            reason: "back references".into(),
        }
    );
    // A nested invalid regex fails the whole rule.
    let rule = json!(["OR", ["x", "==", "1"], [["y", "~~", "a{2,1}"]]]);
    assert!(matches!(
        Expr::compile(&rule),
        Err(CompileError::InvalidRegex { .. })
    ));
}

#[test]
fn regexes_run_in_linear_time() {
    // Catastrophic backtracking for PCRE.
    let expr = compile(json!([["x", "~~", "^(a+)+$"]]));
    let subject = format!("{}b", "a".repeat(100_000));
    assert_eq!(expr.eval(&json!({ "x": subject })), Ok(false));
    let expr = compile(json!([["x", "~~", "(x+x+)+y"]]));
    assert_eq!(expr.eval(&json!({ "x": "x".repeat(100_000) })), Ok(false));
}

#[test]
fn variable_names_are_strings() {
    let err = Expr::compile(&json!([[5, "==", "a"]])).unwrap_err();
    assert_eq!(
        err,
        CompileError::UnexpectedType {
            what: "variable name",
            expected: "string",
            found: "number",
        }
    );
    assert_eq!(
        err.to_string(),
        "bad variable name: string expected, got number"
    );
    // Errors that 3.21.0 returns take precedence.
    assert_eq!(
        Expr::compile(&json!([[5, "foo", "a"]])).unwrap_err(),
        CompileError::InvalidOperator("foo".into())
    );
}

fn nested(depth: usize) -> Json {
    let mut rule = json!(["x", "==", "1"]);
    for _ in 1..depth {
        rule = json!([rule]);
    }
    rule
}

#[test]
fn nesting_is_limited() {
    // Run where the stack is as small as in a test thread.
    std::thread::Builder::new()
        .stack_size(2 << 20)
        .spawn(|| {
            let expr = compile(nested(MAX_DEPTH));
            assert_eq!(expr.eval(&json!({"x": "1"})), Ok(true));
            assert_eq!(expr.eval(&json!({"x": "2"})), Ok(false));
            drop(expr);
            assert_eq!(
                Expr::compile(&nested(MAX_DEPTH + 1)).unwrap_err(),
                CompileError::TooDeep
            );
            let mut logic = json!(["x", "==", "1"]);
            for _ in 1..MAX_DEPTH {
                logic = json!(["OR", logic, ["y", "==", "2"]]);
            }
            let expr = compile(logic);
            assert_eq!(expr.eval(&json!({"y": "2"})), Ok(true));
            assert_eq!(expr.eval(&json!({"x": "1"})), Ok(true));
            assert_eq!(expr.eval(&json!({})), Ok(false));
        })
        .unwrap()
        .join()
        .unwrap();
}

#[test]
fn contexts() {
    let expr = compile(json!([["a", "==", "1"], ["b", "has", "x"]]));
    let owned: HashMap<String, Value<'static>> = HashMap::from([
        ("a".to_owned(), Value::from("1".to_owned())),
        (
            "b".to_owned(),
            Value::Array(vec![Value::from(b"x".to_vec())]),
        ),
    ]);
    assert_eq!(expr.eval(&owned), Ok(true));
    let borrowed: HashMap<&str, Value<'_>> = HashMap::from([
        ("a", Value::from("1")),
        ("b", Value::Array(vec![Value::from("y")])),
    ]);
    assert_eq!(expr.eval(&borrowed), Ok(false));
    let map = json!({"a": "1", "b": ["x"]});
    assert_eq!(expr.eval(map.as_object().unwrap()), Ok(true));
    assert_eq!(expr.eval(&map), Ok(true));
    // A JSON value that is not an object sets no variable.
    assert_eq!(
        compile(json!([["a", "~="]])).eval(&json!([1, 2])),
        Ok(false)
    );
}

#[test]
fn values() {
    assert_eq!(Value::from("a"), Value::String(Cow::Borrowed(b"a")));
    assert_eq!(
        Value::from(&b"\xff"[..]),
        Value::String(Cow::Borrowed(b"\xff"))
    );
    assert_eq!(Value::from(1.5), Value::Number(1.5));
    assert_eq!(Value::from(true), Value::Bool(true));
    let json = json!([null, false, 2, "s", [1], {"k": "v"}]);
    let value = Value::from(&json);
    assert_eq!(
        value,
        Value::Array(vec![
            Value::Null,
            Value::Bool(false),
            Value::Number(2.0),
            Value::from("s"),
            Value::Array(vec![Value::Number(1.0)]),
            Value::Object,
        ])
    );
    let names: Vec<_> = match &value {
        Value::Array(values) => values.iter().map(Value::type_name).collect(),
        _ => unreachable!(),
    };
    assert_eq!(
        names,
        ["null", "boolean", "number", "string", "array", "object"]
    );
    let owned: Value<'static> = value.reborrow().into_owned();
    assert_eq!(owned, value);
    // Strings need not be UTF-8.
    let expr = compile(json!([["x", "~~", "^\\xff$"]]));
    let ctx = HashMap::from([("x", Value::from(&b"\xff"[..]))]);
    assert_eq!(expr.eval(&ctx), Ok(true));
}

#[test]
fn error_messages() {
    let cases = [
        (json!(false), "missing argument rule"),
        (
            json!(["x", "==", "1"]),
            "rule should be wrapped inside brackets",
        ),
        (json!([[]]), "rule too short"),
        (json!([["x"]]), "invalid expression"),
        (json!([["x", "==", "1", "2"]]), "bad 'not' expression"),
        (json!([["x", "=", "1"]]), "invalid operator '='"),
        (json!([["x", "ipmatch", ""]]), "invalid ip address"),
        (
            json!([["x", "ipmatch", "1.2.3.4.5/8"]]),
            "invalid ip address: 1.2.3.4.5",
        ),
        (
            json!([["x", "ipmatch", "::1/nan"]]),
            "invalid ip mask: ::1/nan",
        ),
        (json!(null), "bad rule: array expected, got null"),
        (
            json!([true]),
            "bad first element of a rule: string expected, got boolean",
        ),
        (
            json!([["x", null, "1"]]),
            "bad operator: string expected, got null",
        ),
        (
            json!([["x", "ipmatch", [1]]]),
            "bad ip address: string expected, got number",
        ),
        (
            json!([["x", "~~", "(?<=a)"]]),
            "unsupported regex '(?<=a)': lookbehind assertions",
        ),
        (nested(MAX_DEPTH + 1), "rule nested too deeply"),
    ];
    for (rule, message) in cases {
        assert_eq!(
            Expr::compile(&rule).unwrap_err().to_string(),
            message,
            "{rule}"
        );
    }
}
