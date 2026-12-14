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

//! Parity with APISIX 3.21.0. tests/parity/numbers.json holds the results of
//! tonumber() and tostring() on apisix-runtime 1.4.3, written by
//! rust/parity/generate.lua.

use apisix_lua::{number_to_string, tonumber};

const NUMBERS: &str = include_str!("parity/numbers.json");

/// The text of a double as `%.17g` writes it, which is exact.
fn parse_repr(text: &str) -> f64 {
    text.parse().unwrap_or_else(|_| panic!("{text}"))
}

#[test]
fn tonumber_parity() {
    let fixture: serde_json::Value = serde_json::from_str(NUMBERS).unwrap();
    for case in fixture["tonumber"].as_array().unwrap() {
        let input = case[0].as_str().unwrap();
        let got = tonumber(input.as_bytes());
        match case[1].as_str() {
            None => assert_eq!(got, None, "tonumber({input:?})"),
            Some(want) => {
                let want = parse_repr(want);
                let got = got.unwrap_or_else(|| panic!("tonumber({input:?})"));
                if want.is_nan() {
                    assert!(got.is_nan(), "tonumber({input:?}) = {got:?}");
                } else {
                    assert_eq!(got.to_bits(), want.to_bits(), "tonumber({input:?})");
                }
            }
        }
    }
}

#[test]
fn tostring_parity() {
    let fixture: serde_json::Value = serde_json::from_str(NUMBERS).unwrap();
    for case in fixture["tostring"].as_array().unwrap() {
        let n = parse_repr(case[0].as_str().unwrap());
        assert_eq!(
            number_to_string(n),
            case[1].as_str().unwrap(),
            "tostring({n:?})"
        );
    }
}
