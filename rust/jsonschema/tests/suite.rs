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

//! The test cases of jsonschema 0.9.13: drafts 4, 6 and 7 of the official
//! JSON Schema Test Suite, optional tests included, at the revision that it
//! pins, and its own cases (tests/suite/import.py). Each case must be valid,
//! or not, as its test says, except where APISIX keeps what jsonschema
//! 0.9.13 does (`EXCEPTIONS`). Where jsonschema 0.9.13 gives the same
//! validity, the message and the defaults must be its own, as
//! tests/parity/generate.lua records them.

mod common;

use apisix_jsonschema::{Json, Options};
use common::{cases, run, run_with, Case, Outcome};

const SUITE: &str = include_str!("suite/suite.json");
const SUITE_RESULTS: &str = include_str!("parity/suite.results.json");
const REMOTES: &str = include_str!("suite/remotes.json");
const EXTRA: &str = include_str!("suite/extra.json");
const EXTRA_RESULTS: &str = include_str!("parity/extra.results.json");

/// What a case of `EXCEPTIONS` gives.
enum Except {
    /// What jsonschema 0.9.13 gives, and not what the test says.
    Lua,
    /// The schema does not compile, with this message.
    Compile(&'static str),
    /// What the test says, and this message: that of jsonschema depends on
    /// the order of an internal table, which is random in each LuaJIT
    /// process.
    Message(&'static str),
}

/// The cases, by file, group and test (all the tests of the group when
/// `None`), that `Except` checks.
const EXCEPTIONS: &[(&str, &str, Option<&str>, Except)] = &[
    // An empty Lua table is both an empty object and an empty array, as in
    // jsonschema: APISIX cannot tell `{}` from `[]` in a schema written in
    // Lua, nor in a value that does not come from lua-cjson.
    (
        "type.json",
        "object type matches objects",
        Some("an array is not an object"),
        Except::Lua,
    ),
    (
        "type.json",
        "array type matches arrays",
        Some("an object is not an array"),
        Except::Lua,
    ),
    (
        "minProperties.json",
        "minProperties validation",
        Some("ignores arrays"),
        Except::Lua,
    ),
    (
        "required.json",
        "required validation",
        Some("ignores arrays"),
        Except::Lua,
    ),
    (
        "contains.json",
        "contains keyword validation",
        Some("not array is valid"),
        Except::Lua,
    ),
    // Lua has one type of number: 1.0 is 1.
    (
        "optional/zeroTerminatedFloats.json",
        "some languages do not distinguish between different types of numeric value",
        None,
        Except::Lua,
    ),
    // jsonschema does not check property names against a schema of
    // propertyNames, and this change keeps it.
    (
        "propertyNames.json",
        "propertyNames validation",
        Some("some property names invalid"),
        Except::Lua,
    ),
    // Patterns are those of PCRE, as ngx.re.find() matches them, not those
    // of ECMA 262.
    (
        "optional/ecmascript-regex.json",
        "ECMA 262 regex non-compliance",
        None,
        Except::Lua,
    ),
    (
        "optional/ecmascript-regex.json",
        "ECMA 262 regex $ does not match trailing newline",
        None,
        Except::Lua,
    ),
    (
        "optional/ecmascript-regex.json",
        "ECMA 262 \\D matches everything but ascii digits",
        None,
        Except::Lua,
    ),
    (
        "optional/ecmascript-regex.json",
        "ECMA 262 \\w matches everything but ascii letters",
        None,
        Except::Lua,
    ),
    (
        "optional/ecmascript-regex.json",
        "ECMA 262 \\S matches everything but ascii whitespace",
        None,
        Except::Lua,
    ),
    // Optional: formats are checked as jsonschema checks them, and
    // contentMediaType and contentEncoding are not checked.
    (
        "optional/format.json",
        "validation of host names",
        None,
        Except::Lua,
    ),
    (
        "optional/format.json",
        "validation of URI References",
        None,
        Except::Lua,
    ),
    (
        "optional/format.json",
        "format: uri-template",
        None,
        Except::Lua,
    ),
    (
        "optional/format.json",
        "validation of JSON-pointers (JSON String Representation)",
        None,
        Except::Lua,
    ),
    (
        "optional/format/hostname.json",
        "validation of host names",
        None,
        Except::Lua,
    ),
    (
        "optional/format/idn-email.json",
        "validation of an internationalized e-mail addresses",
        None,
        Except::Lua,
    ),
    (
        "optional/format/idn-hostname.json",
        "validation of internationalized host names",
        None,
        Except::Lua,
    ),
    (
        "optional/format/iri-reference.json",
        "validation of IRI References",
        None,
        Except::Lua,
    ),
    (
        "optional/format/iri.json",
        "validation of IRIs",
        None,
        Except::Lua,
    ),
    (
        "optional/format/json-pointer.json",
        "validation of JSON-pointers (JSON String Representation)",
        None,
        Except::Lua,
    ),
    (
        "optional/format/regex.json",
        "validation of regular expressions",
        None,
        Except::Lua,
    ),
    (
        "optional/format/relative-json-pointer.json",
        "validation of Relative JSON Pointers (RJP)",
        None,
        Except::Lua,
    ),
    (
        "optional/format/time.json",
        "validation of time strings",
        None,
        Except::Lua,
    ),
    (
        "optional/format/uri-reference.json",
        "validation of URI References",
        None,
        Except::Lua,
    ),
    (
        "optional/format/uri-template.json",
        "format: uri-template",
        None,
        Except::Lua,
    ),
    (
        "optional/content.json",
        "validation of string-encoded content based on media type",
        None,
        Except::Lua,
    ),
    (
        "optional/content.json",
        "validation of binary string-encoding",
        None,
        Except::Lua,
    ),
    (
        "optional/content.json",
        "validation of binary-encoded media type documents",
        None,
        Except::Lua,
    ),
    // Several required properties that are not in `properties` are missing.
    (
        "required.json",
        "required with escaped characters",
        Some("object with some properties missing is invalid"),
        Except::Message("property \"foo\\bar\" is required"),
    ),
    // The metaschemas are external schemas, which are not fetched.
    (
        "definitions.json",
        "valid definition",
        None,
        Except::Compile(METASCHEMA),
    ),
    (
        "definitions.json",
        "invalid definition",
        None,
        Except::Compile(METASCHEMA),
    ),
    (
        "ref.json",
        "remote ref, containing refs itself",
        None,
        Except::Compile(METASCHEMA),
    ),
];

const METASCHEMA: &str =
    "invalid schema: an external resolver is required to fetch http://json-schema.org/draft-0";

fn check(groups: &str, results: &str, remotes: Option<&Json>) -> usize {
    let groups = Json::parse(groups).unwrap();
    let results = Json::parse(results).unwrap();
    let mut failures = Vec::new();
    let mut used = vec![false; EXCEPTIONS.len()];
    let all = cases(&groups, &results);
    for case in &all {
        let (got, same_output) = run_with(case, Options::default(), remotes);
        let except = EXCEPTIONS.iter().position(|(file, group, test, _)| {
            (*file, *group) == (case.file, case.group) && test.is_none_or(|t| t == case.test)
        });
        let checked = match except.map(|i| {
            used[i] = true;
            &EXCEPTIONS[i].3
        }) {
            Some(Except::Lua) => compare(case, &got, same_output),
            Some(Except::Compile(message)) => match &got {
                Outcome::Compile(err) if err.starts_with(message) => Ok(()),
                _ => Err(format!("got {got:?}, expected {message:?}")),
            },
            Some(Except::Message(message)) => match &got {
                Outcome::Validated {
                    valid: false,
                    err: Some(err),
                } if case.official == Some(false) && err == message => Ok(()),
                _ => Err(format!("got {got:?}, expected {message:?}")),
            },
            None => follow(case, &got, same_output),
        };
        if let Err(why) = checked {
            failures.push(format!("{}: {why}", case.name()));
        }
    }
    for (i, (file, group, test, _)) in EXCEPTIONS.iter().enumerate() {
        if remotes.is_some() && !used[i] {
            failures.push(format!("{file} / {group} / {test:?}: no such case"));
        }
    }
    assert!(
        failures.is_empty(),
        "{} failures:\n{}",
        failures.len(),
        failures.join("\n")
    );
    all.len()
}

/// A case is valid, or not, as its test says; with the message and the
/// defaults of jsonschema 0.9.13 where it gives the same validity.
fn follow(case: &Case<'_>, got: &Outcome, same_output: bool) -> Result<(), String> {
    let Some(official) = case.official else {
        return Err("no validity in the test".into());
    };
    match (got, case.lua()) {
        (Outcome::Validated { valid, .. }, Some(Outcome::Validated { valid: lua, .. }))
            if *valid == official && lua == official =>
        {
            compare(case, got, same_output)
        }
        (Outcome::Validated { valid, .. }, _) if *valid == official => Ok(()),
        _ => Err(format!("got {got:?}, the test says valid {official}")),
    }
}

fn compare(case: &Case<'_>, got: &Outcome, same_output: bool) -> Result<(), String> {
    let Some(lua) = case.lua() else {
        return Err(format!(
            "jsonschema raises {:?}; got {got:?}",
            case.result.get("raise")
        ));
    };
    match (&lua, got) {
        (Outcome::Compile(_), Outcome::Compile(_)) => Ok(()),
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

#[test]
fn official_suite() {
    let remotes = Json::parse(REMOTES).unwrap();
    assert_eq!(check(SUITE, SUITE_RESULTS, Some(&remotes)), 948);
}

#[test]
fn jsonschema_cases() {
    assert_eq!(check(EXTRA, EXTRA_RESULTS, None), 105);
}

/// The test runners of jsonschema 0.9.13, t/draft4.lua, t/draft6.lua and
/// t/draft7.lua: the files that each runs, and the cases that each skips.
/// Every case that jsonschema 0.9.13 tests itself with is valid or not as the
/// suite says.
struct Runner {
    draft: u8,
    extra: &'static [&'static str],
    /// The files of the suite, with the draft whose copy the runner reads.
    files: &'static [(u8, &'static str)],
    /// Skipped groups, and tests of groups.
    skip: &'static [(&'static str, Option<&'static str>)],
    cases: usize,
}

const COMMON_SKIP: &[(&str, Option<&str>)] = &[
    (
        "object type matches objects",
        Some("an array is not an object"),
    ),
    (
        "array type matches arrays",
        Some("an object is not an array"),
    ),
    (
        "regexes are not anchored by default and are case sensitive",
        Some("recognized members are accounted for"),
    ),
    ("required validation", Some("ignores arrays")),
    ("minProperties validation", Some("ignores arrays")),
];

const RUNNERS: &[Runner] = &[
    Runner {
        draft: 4,
        extra: &[
            "sanity.json",
            "empty.json",
            "dependencies.json",
            "table.json",
            "ref.json",
            "multipleOf.json",
        ],
        files: &[
            (4, "type.json"),
            (4, "default.json"),
            (4, "dependencies.json"),
            (4, "additionalProperties.json"),
            (4, "properties.json"),
            (4, "required.json"),
            (4, "patternProperties.json"),
            (4, "minProperties.json"),
            (4, "maxProperties.json"),
            (4, "minLength.json"),
            (4, "maxLength.json"),
            (4, "pattern.json"),
            (4, "multipleOf.json"),
            (4, "minimum.json"),
            (4, "maximum.json"),
            (4, "additionalItems.json"),
            (4, "items.json"),
            (4, "minItems.json"),
            (4, "maxItems.json"),
            (4, "uniqueItems.json"),
            (4, "allOf.json"),
            (4, "anyOf.json"),
            (4, "oneOf.json"),
            (4, "not.json"),
        ],
        skip: &[
            (
                "exclusiveMinimum validation",
                Some("above the minimum is still valid"),
            ),
            (
                "exclusiveMinimum validation",
                Some("boundary point is invalid"),
            ),
            (
                "exclusiveMaximum validation",
                Some("below the maximum is still valid"),
            ),
            (
                "exclusiveMaximum validation",
                Some("boundary point is invalid"),
            ),
        ],
        cases: 391,
    },
    Runner {
        draft: 6,
        extra: &[
            "sanity.json",
            "empty.json",
            "dependencies.json",
            "table.json",
            "ref.json",
            "format.json",
        ],
        files: &[
            (6, "type.json"),
            (6, "default.json"),
            (6, "dependencies.json"),
            (6, "properties.json"),
            (6, "required.json"),
            (6, "additionalProperties.json"),
            (6, "patternProperties.json"),
            (6, "minProperties.json"),
            (6, "maxProperties.json"),
            (6, "propertyNames.json"),
            (6, "boolean_schema.json"),
            (6, "minLength.json"),
            (6, "maxLength.json"),
            (6, "pattern.json"),
            (6, "multipleOf.json"),
            (6, "minimum.json"),
            (6, "maximum.json"),
            (6, "exclusiveMaximum.json"),
            (6, "exclusiveMinimum.json"),
            (6, "items.json"),
            (6, "additionalItems.json"),
            (6, "minItems.json"),
            (6, "maxItems.json"),
            (6, "uniqueItems.json"),
            (6, "allOf.json"),
            (6, "anyOf.json"),
            (6, "oneOf.json"),
            (6, "not.json"),
            (6, "enum.json"),
            (6, "format.json"),
            (6, "const.json"),
            (6, "contains.json"),
        ],
        skip: &[
            (
                "propertyNames validation",
                Some("some property names invalid"),
            ),
            ("contains keyword validation", Some("not array is valid")),
        ],
        cases: 610,
    },
    Runner {
        draft: 7,
        extra: &[
            "sanity.json",
            "empty.json",
            "dependencies.json",
            "table.json",
            "ref.json",
            "format.json",
            "default.json",
            "multipleOf.json",
        ],
        files: &[
            (7, "type.json"),
            (7, "default.json"),
            (6, "dependencies.json"),
            (7, "properties.json"),
            (7, "required.json"),
            (7, "additionalProperties.json"),
            (7, "patternProperties.json"),
            (7, "minProperties.json"),
            (7, "maxProperties.json"),
            (7, "propertyNames.json"),
            (7, "boolean_schema.json"),
            (7, "minLength.json"),
            (7, "maxLength.json"),
            (7, "pattern.json"),
            (7, "multipleOf.json"),
            (7, "minimum.json"),
            (7, "maximum.json"),
            (7, "exclusiveMaximum.json"),
            (7, "exclusiveMinimum.json"),
            (7, "items.json"),
            (7, "additionalItems.json"),
            (7, "minItems.json"),
            (7, "maxItems.json"),
            (7, "uniqueItems.json"),
            (7, "allOf.json"),
            (7, "anyOf.json"),
            (7, "oneOf.json"),
            (7, "not.json"),
            (7, "enum.json"),
            (7, "format.json"),
            (7, "const.json"),
            (7, "contains.json"),
            (7, "if-then-else.json"),
            (7, "ref.json"),
        ],
        skip: &[
            (
                "propertyNames validation",
                Some("some property names invalid"),
            ),
            ("contains keyword validation", Some("not array is valid")),
            ("remote ref, containing refs itself", None),
            ("Recursive references between schemas", None),
            ("Location-independent identifier with absolute URI", None),
            (
                "Location-independent identifier with base URI change in subschema",
                None,
            ),
        ],
        cases: 713,
    },
];

#[test]
fn jsonschema_runners() {
    let suite = Json::parse(SUITE).unwrap();
    let suite_results = Json::parse(SUITE_RESULTS).unwrap();
    let extra = Json::parse(EXTRA).unwrap();
    let extra_results = Json::parse(EXTRA_RESULTS).unwrap();
    let suite = cases(&suite, &suite_results);
    let extra = cases(&extra, &extra_results);
    for runner in RUNNERS {
        let skipped = |case: &Case<'_>| {
            COMMON_SKIP
                .iter()
                .chain(runner.skip)
                .any(|(group, test)| *group == case.group && test.is_none_or(|t| t == case.test))
        };
        let mut count = 0;
        // The runner reads the extra files first, then those of the suite,
        // each in the order of its list.
        let selected = runner
            .extra
            .iter()
            .flat_map(|file| extra.iter().filter(move |c| c.file == *file))
            .chain(runner.files.iter().flat_map(|(draft, file)| {
                suite
                    .iter()
                    .filter(move |c| c.file == *file && c.drafts.contains(draft))
            }));
        for case in selected.filter(|c| !skipped(c)) {
            let (got, _) = run(case, Options::default());
            let Outcome::Validated { valid, err } = got else {
                panic!("draft {}: {}: does not compile", runner.draft, case.name());
            };
            assert_eq!(
                Some(valid),
                case.official,
                "draft {}: {}: {err:?}",
                runner.draft,
                case.name()
            );
            count += 1;
        }
        assert_eq!(
            count, runner.cases,
            "the cases of t/draft{}.lua",
            runner.draft
        );
    }
}
