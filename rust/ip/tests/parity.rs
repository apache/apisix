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

//! Parity with APISIX 3.21.0. tests/parity/ipmatcher.json holds the results
//! of `parse_ipv4()`, `parse_ipv6()`, and of the matchers of `new()` with
//! `match()` and `match_bin()`, of lua-resty-ipmatcher 0.6.1, written by
//! rust/parity/generate.lua.

use apisix_ip::{Error, IpMatcher};
use serde_json::Value as Json;

const IPMATCHER: &str = include_str!("parity/ipmatcher.json");

fn load() -> Json {
    serde_json::from_str(IPMATCHER).expect("a fixture")
}

fn hex(text: &str) -> Vec<u8> {
    (0..text.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&text[i..i + 2], 16).expect("hex"))
        .collect()
}

#[test]
fn parse() {
    for case in load()["parse"].as_array().unwrap() {
        let text = case[0].as_str().unwrap();
        let v4 = apisix_ip::parse_ipv4(text.as_bytes()).map(u32::from);
        assert_eq!(v4.map(u64::from), case[1].as_u64(), "parse_ipv4({text:?})");

        let v6 = apisix_ip::parse_ipv6(text.as_bytes()).map(|addr| {
            let n = u128::from(addr);
            (0..4)
                .map(|i| u64::from((n >> (96 - 32 * i)) as u32))
                .collect::<Vec<_>>()
        });
        let want = case[2]
            .as_array()
            .map(|words| words.iter().map(|w| w.as_u64().unwrap()).collect());
        assert_eq!(v6, want, "parse_ipv6({text:?})");
    }
}

/// A result of `match()` or `match_bin()`, as the fixture writes it.
fn result(matched: Option<bool>) -> char {
    match matched {
        Some(true) => '1',
        Some(false) => '0',
        None => 'I',
    }
}

#[test]
fn matchers() {
    let fixture = load();
    let subjects: Vec<&str> = fixture["subjects"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| s.as_str().unwrap())
        .collect();
    let bin_subjects: Vec<Vec<u8>> = fixture["bin_subjects"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| hex(s.as_str().unwrap()))
        .collect();

    for case in fixture["matchers"].as_array().unwrap() {
        let entries: Vec<&str> = case["entries"]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| e.as_str().unwrap())
            .collect();
        let matcher = IpMatcher::new(&entries);
        if case.get("throw").is_some() {
            // Lua raises "table index is NaN" for a prefix length of nan.
            assert!(
                matches!(matcher, Err(Error::InvalidPrefix(_))),
                "{entries:?}: {matcher:?}"
            );
            continue;
        }
        if let Some(error) = case.get("error") {
            let err = matcher.expect_err(&format!("{entries:?}"));
            assert_eq!(err.to_string(), error.as_str().unwrap(), "{entries:?}");
            continue;
        }
        let matcher = matcher.unwrap_or_else(|err| panic!("{entries:?}: {err}"));

        let results = case["results"].as_str().unwrap();
        assert_eq!(results.len(), subjects.len(), "{entries:?}");
        for (subject, expected) in subjects.iter().zip(results.chars()) {
            let got = result(matcher.matches(subject.as_bytes()));
            assert_eq!(got, expected, "{entries:?} on {subject:?}");
        }

        let results = case["bin"].as_str().unwrap();
        assert_eq!(results.len(), bin_subjects.len(), "{entries:?}");
        for (subject, expected) in bin_subjects.iter().zip(results.chars()) {
            let got = result(matcher.matches_bin(subject));
            assert_eq!(got, expected, "{entries:?} on binary {subject:02x?}");
        }
    }
}
