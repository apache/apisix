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

//! The test cases of lua-resty-expr 1.3.2 (t/v1/*.t and t/validate.t), which
//! APISIX 3.21.0 uses. Each test names the case it ports. The cases read
//! `ngx.var`; here the context holds the variables of their request, as
//! strings.

use apisix_expr::Expr;
use serde_json::{json, Value};

fn compile(rule: Value) -> Expr {
    Expr::compile(&rule).unwrap_or_else(|err| panic!("{rule}: {err}"))
}

fn eval(rule: Value, ctx: Value) -> bool {
    compile(rule).eval(&ctx).unwrap()
}

fn error(rule: Value) -> String {
    Expr::compile(&rule).unwrap_err().to_string()
}

#[test]
fn sanity_01_uri_args() {
    assert!(eval(json!([["arg_k", "==", "v"]]), json!({"arg_k": "v"})));
}

#[test]
fn sanity_02_uri_args_not_hit() {
    assert!(!eval(json!([["arg_k", "v"]]), json!({"arg_k": "not_hit"})));
}

#[test]
fn sanity_03_http_header() {
    assert!(eval(
        json!([["http_test", "==", "v"]]),
        json!({"http_test": "v"})
    ));
}

#[test]
fn sanity_04_http_header_not_hit() {
    assert!(!eval(
        json!([["http_test", "v"]]),
        json!({"http_test": "not-hit"})
    ));
}

#[test]
fn sanity_05_uri_args_header_server_port() {
    let ctx = json!({"arg_k": "v", "host": "localhost", "server_port": "1984"});
    let rule = json!([
        ["arg_k", "==", "v"],
        ["host", "==", "localhost"],
        ["server_port", "==", "1984"],
    ]);
    assert!(eval(rule, ctx));
}

#[test]
fn sanity_06_uri_args_header_server_port_not_hit() {
    let ctx = json!({"arg_k": "v", "host": "localhost", "server_port": "1984"});
    let rule = json!([
        ["arg_k", "v"],
        ["host", "localhost"],
        ["server_port", "1984-not"]
    ]);
    assert!(!eval(rule, ctx));
}

#[test]
fn sanity_07_not_equal_not_hit() {
    assert!(!eval(json!([["arg_k", "~=", "v"]]), json!({"arg_k": "v"})));
}

#[test]
fn sanity_08_not_equal_hit() {
    assert!(eval(
        json!([["arg_k", "~=", "************"]]),
        json!({"arg_k": "v"})
    ));
}

#[test]
fn sanity_09_greater_hit() {
    assert!(eval(json!([["arg_k", ">", 10]]), json!({"arg_k": "11"})));
}

#[test]
fn sanity_10_greater_not_hit() {
    assert!(!eval(json!([["arg_k", ">", 10]]), json!({"arg_k": "9"})));
}

#[test]
fn sanity_11_invalid_operator() {
    assert_eq!(
        error(json!([["arg_k", "invalid", 10]])),
        "invalid operator 'invalid'"
    );
}

#[test]
fn sanity_12_no_uri_args() {
    assert!(!eval(json!([["arg_k", ">", 10]]), json!({})));
}

#[test]
fn sanity_13_not_equal_nil() {
    // {"arg_k", "~=", nil} has two elements in Lua; JSON null is the same.
    assert!(eval(json!([["arg_k", "~="]]), json!({"arg_k": "v"})));
    assert!(eval(json!([["arg_k", "~=", null]]), json!({"arg_k": "v"})));
}

#[test]
fn sanity_14_in() {
    let ex = compile(json!([["arg_k", "in", ["1", "2"]]]));
    assert!(ex.eval(&json!({"arg_k": "1"})).unwrap());
    assert!(ex.eval(&json!({"arg_k": "2"})).unwrap());
    assert!(!ex.eval(&json!({"arg_k": "4"})).unwrap());
    assert!(!ex.eval(&json!({})).unwrap());
}

#[test]
fn sanity_15_has() {
    let ex = compile(json!([["x", "has", "a"]]));
    assert!(ex.eval(&json!({"x": ["a", "b"]})).unwrap());
    assert!(ex.eval(&json!({"x": ["a"]})).unwrap());
    assert!(!ex.eval(&json!({"x": ["b"]})).unwrap());
    assert!(!ex.eval(&json!({"x": []})).unwrap());
}

#[test]
fn sanity_16_default_context() {
    // lua-resty-expr reads ngx.var without a context; the caller provides it.
    assert!(eval(json!([["arg_k", "==", "v"]]), json!({"arg_k": "v"})));
}

#[test]
fn sanity_17_not_operator() {
    let ex = compile(json!([["k", "!", ">", 10]]));
    assert!(!ex.eval(&json!({"k": 11})).unwrap());
    assert!(ex.eval(&json!({"k": 9})).unwrap());
}

#[test]
fn sanity_18_and_with_not() {
    let ex = compile(json!([["x", ">", 10], ["x", "!", ">", 15]]));
    assert!(ex.eval(&json!({"x": 11})).unwrap());
    assert!(!ex.eval(&json!({"x": 16})).unwrap());
}

#[test]
fn sanity_19_not_regex() {
    let ex = compile(json!([["k", "!", "~~", "[a-z]"]]));
    assert!(!ex.eval(&json!({"k": "a"})).unwrap());
    assert!(ex.eval(&json!({"k": "9"})).unwrap());
}

#[test]
fn sanity_20_not_in() {
    let ex = compile(json!([["k", "!", "in", [1, 2]]]));
    assert!(ex.eval(&json!({"k": 3})).unwrap());
    assert!(!ex.eval(&json!({"k": 1})).unwrap());
}

#[test]
fn sanity_21_not_has() {
    let ex = compile(json!([["k", "!", "has", 1]]));
    assert!(ex.eval(&json!({"k": [2, 3]})).unwrap());
    assert!(!ex.eval(&json!({"k": [1, 2]})).unwrap());
}

#[test]
fn sanity_22_caseless_regex() {
    let ex = compile(json!([["x", "~*", "A"]]));
    assert!(ex.eval(&json!({"x": "a"})).unwrap());
    assert!(ex.eval(&json!({"x": "A"})).unwrap());
    assert!(!ex.eval(&json!({"x": "b"})).unwrap());
    assert!(!ex.eval(&json!({"x": ""})).unwrap());
}

#[test]
fn sanity_23_not_caseless_regex() {
    let ex = compile(json!([["x", "!", "~*", "A"]]));
    assert!(!ex.eval(&json!({"x": "a"})).unwrap());
    assert!(!ex.eval(&json!({"x": "A"})).unwrap());
    assert!(ex.eval(&json!({"x": "b"})).unwrap());
    assert!(ex.eval(&json!({"x": ""})).unwrap());
}

#[test]
fn sanity_24_regex_without_variable() {
    assert!(!eval(json!([["arg_k", "~~", "A"]]), json!({})));
}

#[test]
fn sanity_25_caseless_regex_without_variable() {
    assert!(!eval(json!([["arg_k", "~*", "A"]]), json!({})));
}

#[test]
fn sanity_26_not_equal_number_equal() {
    assert!(!eval(
        json!([["arg_age", "~=", 18]]),
        json!({"arg_age": "18"})
    ));
}

#[test]
fn sanity_27_not_equal_number_not_equal() {
    assert!(eval(
        json!([["arg_age", "~=", 18]]),
        json!({"arg_age": "16"})
    ));
}

#[test]
fn sanity_28_not_equal_number_not_a_number() {
    assert!(eval(
        json!([["arg_age", "~=", 18]]),
        json!({"arg_age": "aa"})
    ));
}

#[test]
fn sanity_29_not_equal_numeric_string() {
    assert!(!eval(
        json!([["arg_age", "~=", "18"]]),
        json!({"arg_age": "18"})
    ));
}

#[test]
fn sanity_30_not_equal_without_variable() {
    assert!(eval(json!([["arg_name", "~=", "jack"]]), json!({})));
}

#[test]
fn sanity_31_regex_without_variable() {
    assert!(!eval(json!([["arg_name", "~~", "[a-z]{1,4}"]]), json!({})));
}

#[test]
fn sanity_32_caseless_regex_without_variable() {
    assert!(!eval(json!([["arg_name", "~*", "[a-z]{1,4}"]]), json!({})));
}

#[test]
fn sanity_33_operator_is_case_insensitive() {
    let ex = compile(json!(["or", ["x", "HAS", "a"], ["x", "HAS", "c"]]));
    assert!(ex.eval(&json!({"x": ["a", "b"]})).unwrap());
    assert!(ex.eval(&json!({"x": ["a"]})).unwrap());
    assert!(!ex.eval(&json!({"x": ["b"]})).unwrap());
    assert!(!ex.eval(&json!({"x": []})).unwrap());
    assert!(ex.eval(&json!({"x": ["c"]})).unwrap());
}

#[test]
fn sanity_34_greater_or_equal() {
    assert!(eval(json!([["arg_k", ">=", "2"]]), json!({"arg_k": "2"})));
    assert!(!eval(json!([["arg_k", ">=", 3]]), json!({"arg_k": "2"})));
}

#[test]
fn sanity_35_less_or_equal() {
    assert!(!eval(json!([["arg_k", "<=", "2"]]), json!({"arg_k": "3"})));
    assert!(eval(json!([["arg_k", "<=", 3]]), json!({"arg_k": "3"})));
}

#[test]
fn sanity_36_header_does_not_exist() {
    assert!(!eval(json!([["http_test", "~="]]), json!({})));
}

#[test]
fn and_01() {
    let rule = json!(["AND", ["arg_weight", ">", 10], ["arg_weight", "!", ">", 15]]);
    assert!(eval(rule, json!({"arg_weight": "12"})));
}

#[test]
fn and_02_one_rule_fails() {
    let rule = json!(["AND", ["arg_weight", ">", 10], ["arg_weight", "!", ">", 15]]);
    assert!(!eval(rule, json!({"arg_weight": "8"})));
}

#[test]
fn and_03_nested() {
    let rule = json!([
        "AND",
        ["AND", ["arg_weight", "<", 20], ["arg_weight", "!", "<", 15]],
        [["arg_height", ">", 10], ["arg_height", "!", "<", 15]],
    ]);
    assert!(eval(rule, json!({"arg_weight": "16", "arg_height": "16"})));
}

#[test]
fn and_04_nested_fails() {
    let rule = json!([
        "AND",
        [["arg_height", ">", 10], ["arg_height", "!", "<", 15]],
        ["AND", ["arg_weight", "<", 20], ["arg_weight", "!", "<", 15]],
    ]);
    assert!(!eval(rule, json!({"arg_weight": "14", "arg_height": "16"})));
}

#[test]
fn or_01() {
    let rule = json!(["OR", ["arg_weight", ">", 10], ["arg_weight", "!", ">", 15]]);
    assert!(eval(rule, json!({"arg_weight": "12"})));
}

#[test]
fn or_02_one_rule_fails() {
    let rule = json!(["OR", ["arg_weight", ">", 10], ["arg_weight", "!", ">", 15]]);
    assert!(eval(rule, json!({"arg_weight": "8"})));
}

#[test]
fn or_03_both_rules_fail() {
    let rule = json!(["OR", ["arg_weight", ">", 20], ["arg_weight", "!", ">", 15]]);
    assert!(!eval(rule, json!({"arg_weight": "16"})));
}

fn or_nested_logical() -> Value {
    json!([
        "OR",
        ["OR", ["arg_weight", ">", 20], ["arg_weight", "!", ">", 15]],
        ["AND", ["arg_height", ">", 10], ["arg_height", "!", "<", 15]],
    ])
}

#[test]
fn or_04_nested_logical() {
    let ctx = json!({"arg_weight": "16", "arg_height": "16"});
    assert!(eval(or_nested_logical(), ctx));
}

#[test]
fn or_05_nested_logical_both_fail() {
    let ctx = json!({"arg_weight": "16", "arg_height": "14"});
    assert!(!eval(or_nested_logical(), ctx));
}

fn or_nested_normal() -> Value {
    json!([
        "OR",
        [["arg_weight", "!", ">", 15]],
        [["arg_height", ">", 10], ["arg_height", "!", "<", 15]],
    ])
}

#[test]
fn or_06_nested_normal() {
    let ctx = json!({"arg_weight": "16", "arg_height": "16"});
    assert!(eval(or_nested_normal(), ctx));
}

#[test]
fn or_07_nested_normal_both_fail() {
    let ctx = json!({"arg_weight": "16", "arg_height": "14"});
    assert!(!eval(or_nested_normal(), ctx));
}

#[test]
fn not_01_not_and() {
    let rule = json!([
        "!AND",
        ["arg_weight", ">", 10],
        ["arg_weight", "!", ">", 15]
    ]);
    assert!(!eval(rule, json!({"arg_weight": "12"})));
}

#[test]
fn not_02_not_and_one_rule_fails() {
    let rule = json!([
        "!AND",
        ["arg_weight", ">", 10],
        ["arg_weight", "!", ">", 15]
    ]);
    assert!(eval(rule, json!({"arg_weight": "8"})));
}

#[test]
fn not_03_not_and_both_rules_fail() {
    let rule = json!([
        "!AND",
        ["arg_weight", ">", 10],
        ["arg_weight", "!", "<", 15]
    ]);
    assert!(eval(rule, json!({"arg_weight": "8"})));
}

#[test]
fn not_04_not_or() {
    let rule = json!(["!OR", ["arg_weight", ">", 10], ["arg_weight", "!", ">", 15]]);
    assert!(!eval(rule, json!({"arg_weight": "12"})));
}

#[test]
fn not_05_not_or_one_rule_fails() {
    let rule = json!(["!OR", ["arg_weight", ">", 10], ["arg_weight", "!", ">", 15]]);
    assert!(!eval(rule, json!({"arg_weight": "8"})));
}

#[test]
fn not_06_not_or_both_rules_fail() {
    let rule = json!(["!OR", ["arg_weight", ">", 10], ["arg_weight", "!", "<", 15]]);
    assert!(eval(rule, json!({"arg_weight": "8"})));
}

#[test]
fn not_07_nested() {
    let rule = json!([
        "!OR",
        ["AND", ["arg_weight", "<", 20], ["arg_weight", "!", "<", 15]],
        [["arg_height", ">", 10], ["arg_height", "!", "<", 15]],
        ["OR", ["arg_height", ">", 10], ["arg_height", "!", "<", 15]],
    ]);
    assert!(!eval(rule, json!({"arg_weight": "16", "arg_height": "16"})));
}

#[test]
fn not_08_nested_not() {
    let rule = json!([
        "!OR",
        [
            "!AND",
            ["arg_weight", "<", 20],
            ["arg_weight", "!", "<", 15]
        ],
        ["!OR", ["arg_height", ">", 10], ["arg_height", "!", "<", 15]],
    ]);
    assert!(eval(rule, json!({"arg_weight": "16", "arg_height": "16"})));
}

#[test]
fn not_09_mixed() {
    let rule = json!([
        "!AND",
        ["arg_name", "==", "json"],
        ["OR", ["arg_weight", ">", 10], ["arg_height", "!", ">", 15]],
    ]);
    let ctx = json!({"arg_weight": "6", "arg_height": "6", "arg_name": "json"});
    assert!(!eval(rule, ctx));
}

#[test]
fn not_10_mixed_success() {
    let rule = json!([
        "!AND",
        ["OR", ["arg_weight", ">", 10], ["arg_height", "!", ">", 15]],
        ["arg_name", "==", "json"],
    ]);
    let ctx = json!({"arg_weight": "6", "arg_height": "6", "arg_name": "xx"});
    assert!(eval(rule, ctx));
}

#[test]
fn not_11_mixed_layers() {
    let rule = json!([
        "!AND",
        ["arg_name", "==", "json"],
        [
            "OR",
            ["AND", ["arg_weight", ">", 10], ["arg_height", ">", 10]],
            ["arg_height", "!", ">", 15],
        ],
    ]);
    let ctx = json!({"arg_weight": "6", "arg_height": "6", "arg_name": "json"});
    assert!(!eval(rule, ctx));
}

#[test]
fn ipmatcher_01_sanity() {
    let rule = json!([["remote_addr", "ipmatch", "127.0.0.1"]]);
    assert!(eval(rule, json!({"remote_addr": "127.0.0.1"})));
}

#[test]
fn ipmatcher_02_invalid_address() {
    assert_eq!(
        error(json!([["remote_addr", "ipmatch"]])),
        "invalid ip address"
    );
    assert_eq!(
        error(json!([["remote_addr", "ipmatch", ""]])),
        "invalid ip address"
    );
    assert_eq!(
        error(json!([["remote_addr", "ipmatch", []]])),
        "invalid ip address"
    );
    assert_eq!(
        error(json!([["remote_addr", "ipmatch", {}]])),
        "invalid ip address"
    );
    assert_eq!(
        error(json!([["remote_addr", "ipmatch", [""]]])),
        "invalid ip address: "
    );
}

#[test]
fn ipmatcher_03_array() {
    let rule = json!([["remote_addr", "ipmatch", ["127.0.0.1"]]]);
    assert!(eval(rule, json!({"remote_addr": "127.0.0.1"})));
}

#[test]
fn ipmatcher_04_cidr() {
    let ctx = json!({"remote_addr": "127.0.0.1"});
    assert!(eval(
        json!([["remote_addr", "ipmatch", "127.0.0.0/16"]]),
        ctx.clone()
    ));
    assert!(eval(
        json!([["remote_addr", "ipmatch", ["127.0.0.0/16"]]]),
        ctx
    ));
}

#[test]
fn ipmatcher_05_several_addresses() {
    let ctx = json!({"remote_addr": "127.0.0.1"});
    let hit = json!([["remote_addr", "ipmatch", ["127.0.0.1", "127.0.0.2"]]]);
    let miss = json!([["remote_addr", "ipmatch", ["127.0.0.2", "127.0.0.3"]]]);
    assert!(eval(hit, ctx.clone()));
    assert!(!eval(miss, ctx));
}

#[test]
fn ipmatcher_06_address_in_args() {
    let ctx = json!({"arg_real_ip": "127.0.0.1"});
    assert!(eval(
        json!([["arg_real_ip", "ipmatch", ["127.0.0.1"]]]),
        ctx.clone()
    ));
    assert!(!eval(
        json!([["arg_real_ip", "ipmatch", ["127.0.0.2"]]]),
        ctx
    ));
}

#[test]
fn ipmatcher_07_address_in_headers() {
    let ctx = json!({"http_real_ip": "127.0.0.1"});
    assert!(eval(
        json!([["http_real_ip", "ipmatch", ["127.0.0.1"]]]),
        ctx.clone()
    ));
    assert!(!eval(
        json!([["http_real_ip", "ipmatch", ["127.0.0.2"]]]),
        ctx
    ));
}

#[test]
fn ipmatcher_08_with_other_operators() {
    let ctx = json!({"remote_addr": "127.0.0.1", "arg_k": "v"});
    let hit = json!([
        ["remote_addr", "ipmatch", ["127.0.0.1"]],
        ["arg_k", "==", "v"]
    ]);
    let miss = json!([
        ["remote_addr", "ipmatch", ["127.0.0.2"]],
        ["arg_k", "==", "v"]
    ]);
    assert!(eval(hit, ctx.clone()));
    assert!(!eval(miss, ctx));
}

#[test]
fn validate_01_invalid_operator() {
    assert_eq!(error(json!([["arg_k", "=", "v"]])), "invalid operator '='");
}

#[test]
fn validate_02_invalid_expression() {
    assert_eq!(error(json!([["arg_k"]])), "invalid expression");
    assert_eq!(error(json!([[]])), "rule too short");
}

#[test]
fn validate_03_bad_not_expression() {
    assert_eq!(
        error(json!([["!", "arg_k", "==", "1"]])),
        "bad 'not' expression"
    );
}

#[test]
fn validate_04_missing_rule() {
    // expr.new() without a rule; JSON has no nil, and false is the same.
    assert_eq!(error(json!(false)), "missing argument rule");
}

#[test]
fn validate_05_rule_too_short() {
    assert_eq!(
        error(json!(["OR", ["arg_weight", ">", 10]])),
        "rule too short"
    );
}

#[test]
fn validate_06_rule_too_short_nested() {
    let rule = json!(["OR", ["arg_weight", ">", 10], ["AND"]]);
    assert_eq!(error(rule), "rule too short");
}

#[test]
fn validate_07_empty_rule() {
    assert!(eval(json!([]), json!({"arg_weight": "12"})));
}

#[test]
fn validate_08_rule_without_brackets() {
    let rule = json!(["arg_k", "==", "v"]);
    assert_eq!(error(rule), "rule should be wrapped inside brackets");
}
