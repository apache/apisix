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

//! Parity with jsonschema 0.9.13 in APISIX 3.21.0, on the cases of
//! tests/parity/cases.json: the behaviors that APISIX depends on, the
//! messages, the defaults, and the Lua values that JSON cannot hold. The
//! results are those that tests/parity/generate.lua records.

mod common;

use apisix_jsonschema::{Json, Options};
use common::{cases, run, Case, Outcome};

const CASES: &str = include_str!("parity/cases.json");
const RESULTS: &str = include_str!("parity/cases.results.json");

/// What this library gives where it differs from jsonschema 0.9.13 on
/// purpose.
enum Differs {
    /// The schema compiles, and the value is valid, or fails with this
    /// message.
    Valid(Option<&'static str>),
    /// The schema does not compile.
    Compile,
}

const DIFFERENCES: &[(&str, &str, Differs)] = &[
    // jsonschema reads a property name that looks like a number, or that
    // holds %XX or ~0 and ~1, as a path into the schema, and fails to find
    // it.
    (
        "property names that look like numbers",
        "numeric name",
        Differs::Valid(Some(
            r#"property "1" validation failed: wrong type: expected string, got number"#,
        )),
    ),
    (
        "property names that look like numbers",
        "status",
        Differs::Valid(Some(
            r#"property "200" validation failed: wrong type: expected integer, got string"#,
        )),
    ),
    (
        "property names with escapes",
        "percent",
        Differs::Valid(Some(
            r#"property "a%41" validation failed: wrong type: expected string, got number"#,
        )),
    ),
    (
        "property names with escapes",
        "tilde",
        Differs::Valid(Some(
            r#"property "b~1c" validation failed: wrong type: expected string, got number"#,
        )),
    ),
    // jsonschema calls ipairs() on a value that is not a table.
    ("contains schema", "number", Differs::Valid(None)),
    ("contains schema", "string", Differs::Valid(None)),
    // A pattern that PCRE rejects never matches in jsonschema.
    ("invalid pattern", "compile", Differs::Compile),
    // jsonschema writes a string bound into its code, as code: a string that
    // is not a number literal compiles, and raises an error when it
    // validates.
    ("minimum string", "compile", Differs::Compile),
    ("bound inf string", "compile", Differs::Compile),
];

fn options(case: &Case<'_>, groups: &Json) -> Options {
    let group = groups
        .as_array()
        .unwrap()
        .iter()
        .find(|g| g.get("description").and_then(Json::as_str) == Some(case.group))
        .unwrap();
    let secret_refs = group
        .get("options")
        .and_then(|o| o.get("secret_refs"))
        .and_then(Json::as_bool)
        .unwrap_or_default();
    Options { secret_refs }
}

#[test]
fn parity_with_jsonschema() {
    let groups = Json::parse(CASES).unwrap();
    let results = Json::parse(RESULTS).unwrap();
    let all = cases(&groups, &results);
    let mut failures = Vec::new();
    let mut used = vec![false; DIFFERENCES.len()];
    for case in &all {
        let (got, same_output) = run(case, options(case, &groups));
        let differs = DIFFERENCES
            .iter()
            .position(|(group, test, _)| (*group, *test) == (case.group, case.test));
        let checked = match differs {
            Some(i) => {
                used[i] = true;
                match (&DIFFERENCES[i].2, &got) {
                    (Differs::Compile, Outcome::Compile) => Ok(()),
                    (Differs::Valid(None), Outcome::Validated { valid: true, .. }) => Ok(()),
                    (
                        Differs::Valid(Some(m)),
                        Outcome::Validated {
                            valid: false,
                            err: Some(err),
                        },
                    ) if m == err => Ok(()),
                    _ => Err(format!("got {got:?}")),
                }
            }
            None => compare(case, &got, same_output),
        };
        if let Err(why) = checked {
            failures.push(format!("{}: {why}", case.name()));
        }
    }
    for (i, (group, test, _)) in DIFFERENCES.iter().enumerate() {
        if !used[i] {
            failures.push(format!("{group} / {test}: no such case"));
        }
    }
    assert!(
        failures.is_empty(),
        "{} failures:\n{}",
        failures.len(),
        failures.join("\n")
    );
    assert_eq!(all.len(), 363);
}

fn compare(case: &Case<'_>, got: &Outcome, same_output: bool) -> Result<(), String> {
    let Some(lua) = case.lua() else {
        return Err(format!(
            "jsonschema raises {:?}; got {got:?}",
            case.result.get("raise")
        ));
    };
    match (&lua, got) {
        (Outcome::Compile, Outcome::Compile) => Ok(()),
        (Outcome::Validated { valid: v1, err: e1 }, Outcome::Validated { valid: v2, err: e2 }) => {
            if v1 != v2 {
                return Err(format!("valid {v2}, jsonschema {v1} ({e1:?} / {e2:?})"));
            }
            if case.stable() {
                if e1 != e2 {
                    return Err(format!("message {e2:?}, jsonschema {e1:?}"));
                }
                if !same_output {
                    return Err("the value after validation differs".into());
                }
            }
            Ok(())
        }
        _ => Err(format!("got {got:?}, jsonschema {lua:?}")),
    }
}
