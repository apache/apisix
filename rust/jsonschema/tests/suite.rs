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
//! pins, and its own cases (tests/suite/import.py). Each case must give the
//! result of jsonschema 0.9.13 (tests/parity/generate.lua): the same
//! validity, the same message and the same defaults, except where this
//! library differs on purpose.

mod common;

use apisix_jsonschema::{Json, Options};
use common::{cases, run, Case, Outcome};

const SUITE: &str = include_str!("suite/suite.json");
const SUITE_RESULTS: &str = include_str!("parity/suite.results.json");
const EXTRA: &str = include_str!("suite/extra.json");
const EXTRA_RESULTS: &str = include_str!("parity/extra.results.json");

/// What this library gives where it differs from jsonschema 0.9.13 on
/// purpose.
enum Differs {
    /// The `valid` of the official suite: jsonschema 0.9.13 raises a Lua
    /// error, while validating or while compiling.
    Official,
    /// This validity, where jsonschema 0.9.13 raises a Lua error.
    Valid(bool),
    /// This message: the result of jsonschema depends on the order of an
    /// internal table, which is random in each LuaJIT process.
    Message(&'static str),
}

const DIFFERENCES: &[(&str, &str, &str, Differs)] = &[
    // jsonschema compares the number with the boolean exclusiveMinimum or
    // exclusiveMaximum of draft 4.
    (
        "minimum.json",
        "exclusiveMinimum validation",
        "above the minimum is still valid",
        Differs::Official,
    ),
    (
        "minimum.json",
        "exclusiveMinimum validation",
        "boundary point is invalid",
        Differs::Official,
    ),
    (
        "maximum.json",
        "exclusiveMaximum validation",
        "below the maximum is still valid",
        Differs::Official,
    ),
    (
        "maximum.json",
        "exclusiveMaximum validation",
        "boundary point is invalid",
        Differs::Official,
    ),
    // The same, where the maximum keeps 14 significant digits, as all the
    // bounds of jsonschema do, and so is above the value.
    (
        "optional/bignum.json",
        "float comparison with high precision",
        "comparison works for high numbers",
        Differs::Valid(true),
    ),
    (
        "optional/bignum.json",
        "float comparison with high precision on negative numbers",
        "comparison works for very negative numbers",
        Differs::Valid(true),
    ),
    // jsonschema indexes the string of an `id` of draft 4 that is a fragment.
    (
        "ref.json",
        "Location-independent identifier",
        "match",
        Differs::Official,
    ),
    (
        "ref.json",
        "Location-independent identifier",
        "mismatch",
        Differs::Official,
    ),
    // Several required properties that are not in `properties` are missing.
    (
        "required.json",
        "required with escaped characters",
        "object with some properties missing is invalid",
        Differs::Message("property \"foo\\bar\" is required"),
    ),
];

fn check(groups: &str, results: &str) -> usize {
    let groups = Json::parse(groups).unwrap();
    let results = Json::parse(results).unwrap();
    let mut failures = Vec::new();
    let all = cases(&groups, &results);
    for case in &all {
        let (got, same_output) = run(case, Options::default());
        // A group of draft 4 can have the description of one of drafts 6
        // and 7 that jsonschema validates.
        let raises = !matches!(case.lua(), Some(Outcome::Validated { .. }));
        let differs = DIFFERENCES.iter().find(|(file, group, test, differs)| {
            (*file, *group, *test) == (case.file, case.group, case.test)
                && (raises || matches!(differs, Differs::Message(_)))
        });
        let checked = match differs {
            None => compare(case, &got, same_output),
            Some((.., Differs::Official)) => match &got {
                Outcome::Validated { valid, .. } if Some(*valid) == case.official => Ok(()),
                _ => Err(format!(
                    "got {got:?}, the official suite {:?}",
                    case.official
                )),
            },
            Some((.., Differs::Valid(expected))) => match &got {
                Outcome::Validated { valid, .. } if valid == expected => Ok(()),
                _ => Err(format!("got {got:?}, expected valid {expected}")),
            },
            Some((.., Differs::Message(message))) => match &got {
                Outcome::Validated {
                    valid: false,
                    err: Some(err),
                } if err == message => Ok(()),
                _ => Err(format!("got {got:?}, expected {message:?}")),
            },
        };
        if let Err(why) = checked {
            failures.push(format!("{}: {why}", case.name()));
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

#[test]
fn official_suite() {
    assert_eq!(check(SUITE, SUITE_RESULTS), 948);
}

#[test]
fn jsonschema_cases() {
    assert_eq!(check(EXTRA, EXTRA_RESULTS), 105);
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
