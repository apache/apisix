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

//! Comparing apisix-jsonschema with the results of jsonschema 0.9.13 that
//! tests/parity/generate.lua writes.

#![allow(dead_code)]

use apisix_jsonschema::{Doc, Json, JsonOptions, Options, Schema, Value};

/// How lua-cjson decodes in APISIX, and so in generate.lua.
pub const DECODE: JsonOptions = JsonOptions { array_mt: true };

/// What a test gives.
#[derive(Debug, PartialEq)]
pub enum Outcome {
    /// The schema does not compile, with this message.
    Compile(String),
    /// The value is valid, or not, with the message.
    Validated { valid: bool, err: Option<String> },
}

/// A case of a group and the result of jsonschema 0.9.13.
pub struct Case<'j> {
    pub file: &'j str,
    pub group: &'j str,
    pub test: &'j str,
    /// The schema, as jsonschema 0.9.13 read it: in the order of pairs().
    pub schema: &'j Json,
    /// The value, as jsonschema 0.9.13 read it: in the order of pairs(),
    /// with the numbers of lua-cjson.
    pub data: &'j Json,
    /// The drafts of the official suite that have the case.
    pub drafts: Vec<u8>,
    /// The `valid` of the official suite, if any.
    pub official: Option<bool>,
    pub result: &'j Json,
}

impl Case<'_> {
    pub fn name(&self) -> String {
        format!("{} / {} / {}", self.file, self.group, self.test)
    }

    /// Whether the result of jsonschema does not depend on the order of
    /// pairs().
    pub fn stable(&self) -> bool {
        self.result.get("stable").and_then(Json::as_bool) != Some(false)
    }

    /// What jsonschema 0.9.13 gives, or `None` when it raises a Lua error
    /// while validating.
    pub fn lua(&self) -> Option<Outcome> {
        if let Some(message) = self.result.get("compile") {
            return Some(Outcome::Compile(text(message)));
        }
        if self.result.get("raise").is_some() {
            return None;
        }
        Some(Outcome::Validated {
            valid: self.result.get("valid").and_then(Json::as_bool).unwrap(),
            err: self.result.get("err").map(text),
        })
    }
}

/// The text of a string, or of `{"__lua": "bytes"}`, for messages.
pub fn text(json: &Json) -> String {
    match json {
        Json::String(s) => s.clone(),
        Json::Bytes(b) => String::from_utf8_lossy(b).into_owned(),
        other => panic!("not a string: {other:?}"),
    }
}

/// The groups of a file of cases and their results, paired.
pub fn cases<'j>(groups: &'j Json, results: &'j Json) -> Vec<Case<'j>> {
    let groups = groups.as_array().unwrap();
    let results = results.as_array().unwrap();
    assert_eq!(groups.len(), results.len(), "results for each group");
    let mut cases = Vec::new();
    for (group, results) in groups.iter().zip(results) {
        let tests = group.get("tests").and_then(Json::as_array).unwrap();
        let schema = results.get("schema").unwrap();
        let results = results.get("tests").and_then(Json::as_array).unwrap();
        assert_eq!(tests.len(), results.len(), "results for each test");
        for (test, result) in tests.iter().zip(results) {
            cases.push(Case {
                file: group.get("file").and_then(Json::as_str).unwrap_or(""),
                group: group.get("description").and_then(Json::as_str).unwrap(),
                test: test.get("description").and_then(Json::as_str).unwrap(),
                schema,
                data: result.get("input").unwrap(),
                drafts: group
                    .get("drafts")
                    .and_then(Json::as_array)
                    .unwrap_or_default()
                    .iter()
                    .filter_map(|d| d.as_f64().map(|d| d as u8))
                    .collect(),
                official: test.get("valid").and_then(Json::as_bool),
                result,
            });
        }
    }
    cases
}

/// What apisix-jsonschema gives, and whether its value after validation is
/// the `output` of jsonschema.
pub fn run(case: &Case<'_>, options: Options) -> (Outcome, bool) {
    run_with(case, options, None)
}

/// [`run`], where `$ref` can also refer to `remotes`, the schemas of
/// tests/suite/remotes.json by their URI.
pub fn run_with(case: &Case<'_>, options: Options, remotes: Option<&Json>) -> (Outcome, bool) {
    let mut schema_doc = Doc::new();
    let schema_value = schema_doc.add_json(case.schema, DECODE);
    let mut resources = Vec::new();
    for remote in remotes.and_then(Json::as_array).unwrap_or_default() {
        let uri = remote.get("uri").and_then(Json::as_str).unwrap();
        let value = schema_doc.add_json(remote.get("schema").unwrap(), DECODE);
        resources.push((uri.as_bytes(), value));
    }
    let schema = match Schema::compile_with(&schema_doc, schema_value, options, &resources) {
        Ok(schema) => schema,
        Err(e) => return (Outcome::Compile(e.to_string()), false),
    };
    let mut doc = Doc::new();
    let value = doc.add_json(case.data, DECODE);
    let result = schema.validate(&mut doc, value);
    let outcome = Outcome::Validated {
        valid: result.is_ok(),
        err: result.err().map(|e| e.to_string()),
    };
    let same_output = match case.result.get("output") {
        Some(output) => {
            let mut lua_doc = Doc::new();
            let lua_value = lua_doc.add_json(output, DECODE);
            same(&doc, value, &lua_doc, lua_value, &mut Vec::new())
        }
        None => true,
    };
    (outcome, same_output)
}

/// Whether two values of two documents are equal, as Lua values: tables by
/// their entries, whatever their order, and empty tables by their array
/// metatable too, which decides how lua-cjson encodes them.
pub fn same(
    a_doc: &Doc<'_>,
    a: Value<'_>,
    b_doc: &Doc<'_>,
    b: Value<'_>,
    seen: &mut Vec<(usize, usize)>,
) -> bool {
    match (a, b) {
        (Value::Table(x), Value::Table(y)) => {
            if let Some((_, other)) = seen.iter().find(|(s, _)| *s == x.index()) {
                return *other == y.index();
            }
            seen.push((x.index(), y.index()));
            let (tx, ty) = (a_doc.table(x), b_doc.table(y));
            if tx.len() != ty.len() || tx.border() != ty.border() {
                return false;
            }
            if tx.is_empty() && tx.array_mt() != ty.array_mt() {
                return false;
            }
            tx.entries().iter().all(|(k, v)| {
                let key = match k {
                    Value::Table(_) => return false,
                    k => *k,
                };
                // Keys of the two documents compare by value.
                ty.entries()
                    .iter()
                    .any(|(k2, w)| scalar_equal(key, *k2) && same(a_doc, *v, b_doc, *w, seen))
            })
        }
        (a, b) => scalar_equal(a, b),
    }
}

fn scalar_equal(a: Value<'_>, b: Value<'_>) -> bool {
    match (a, b) {
        (Value::Nil, Value::Nil) | (Value::Null, Value::Null) => true,
        (Value::Bool(x), Value::Bool(y)) => x == y,
        (Value::Number(x), Value::Number(y)) => x == y || (x.is_nan() && y.is_nan()),
        (Value::String(x), Value::String(y)) => x == y,
        (Value::Function(x), Value::Function(y))
        | (Value::Userdata(x), Value::Userdata(y))
        | (Value::Thread(x), Value::Thread(y)) => x == y,
        (Value::Cdata { id: x, .. }, Value::Cdata { id: y, .. }) => x == y,
        _ => false,
    }
}
