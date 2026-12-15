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

//! The string formatting of LuaJIT and lua-cjson that the messages of
//! jsonschema 0.9.13 are made of.

use std::fmt::Write;

use crate::value::{Doc, Value};

/// `tostring()` of a number in LuaJIT: `%.14g`, and `nan`, `inf` or `-inf`.
pub(crate) fn number(n: f64) -> String {
    if n.is_nan() {
        return "nan".to_owned();
    }
    if n.is_infinite() {
        return if n > 0.0 { "inf" } else { "-inf" }.to_owned();
    }
    // 14 significant digits, correctly rounded with ties to even, like the
    // formatter of LuaJIT.
    let sci = format!("{n:.13e}");
    let (mantissa, exp) = sci.split_once('e').expect("an exponent");
    let exp: i32 = exp.parse().expect("a decimal exponent");
    let (sign, mantissa) = match mantissa.strip_prefix('-') {
        Some(m) => ("-", m),
        None => ("", mantissa),
    };
    let digits: String = mantissa.chars().filter(|&c| c != '.').collect();
    let digits = match digits.trim_end_matches('0') {
        "" => "0",
        d => d,
    };

    let mut out = String::from(sign);
    if !(-4..14).contains(&exp) {
        out.push_str(&digits[..1]);
        if digits.len() > 1 {
            out.push('.');
            out.push_str(&digits[1..]);
        }
        let sign = if exp < 0 { '-' } else { '+' };
        let _ = write!(out, "e{sign}{:02}", exp.unsigned_abs());
    } else if exp >= 0 {
        let int_len = exp as usize + 1;
        if digits.len() <= int_len {
            out.push_str(digits);
            out.extend(std::iter::repeat_n('0', int_len - digits.len()));
        } else {
            out.push_str(&digits[..int_len]);
            out.push('.');
            out.push_str(&digits[int_len..]);
        }
    } else {
        out.push_str("0.");
        out.extend(std::iter::repeat_n('0', (-exp - 1) as usize));
        out.push_str(digits);
    }
    out
}

/// A number of a default as jsonschema inserts it: it writes the default
/// into the code that it generates with `%s`, so the number keeps 14
/// significant digits. `inf` and `nan` read back as an undefined global
/// variable, which is `nil`.
pub(crate) fn literal(n: f64) -> Option<f64> {
    number(n).parse::<f64>().ok().filter(|n| n.is_finite())
}

/// `string.format("%q", s)` of LuaJIT 2.1: a double-quoted string, with
/// `"`, `\` and newlines escaped by a backslash, and the other control
/// characters as decimal escapes, of three digits when a digit follows.
pub(crate) fn quote(s: &[u8], out: &mut Vec<u8>) {
    out.push(b'"');
    for (i, &c) in s.iter().enumerate() {
        match c {
            b'"' | b'\\' | b'\n' => {
                out.push(b'\\');
                out.push(c);
            }
            0..=31 | 127 => {
                out.push(b'\\');
                let next_is_digit = s.get(i + 1).is_some_and(u8::is_ascii_digit);
                if c >= 100 || next_is_digit {
                    out.push(b'0' + c / 100);
                    out.push(b'0' + c / 10 % 10);
                } else if c >= 10 {
                    out.push(b'0' + c / 10);
                }
                out.push(b'0' + c % 10);
            }
            _ => out.push(c),
        }
    }
    out.push(b'"');
}

/// The length of a string as jsonschema counts it for `minLength` and
/// `maxLength`: a valid UTF-8 sequence is one character, and so is each
/// byte of an invalid one.
pub(crate) fn utf8_len(s: &[u8]) -> usize {
    // (lo, hi) of the byte after a lead byte: the default, and those that
    // follow E0, ED, F0 and F4.
    const RANGES: [(u8, u8); 5] = [
        (0x80, 0xBF),
        (0xA0, 0xBF),
        (0x80, 0x9F),
        (0x90, 0xBF),
        (0x80, 0x8F),
    ];
    let n = s.len();
    let (mut i, mut count) = (0, 0);
    while i < n {
        let first = s[i];
        if (0x80..=0xF4).contains(&first) {
            let mut left = 0;
            let mut range = 0;
            match first {
                0xC2..=0xDF => left = 1,
                0xE0..=0xEF => {
                    left = 2;
                    range = match first {
                        0xE0 => 1,
                        0xED => 2,
                        _ => 0,
                    };
                }
                0xF0..=0xF4 => {
                    left = 3;
                    range = match first {
                        0xF0 => 3,
                        0xF4 => 4,
                        _ => 0,
                    };
                }
                _ => {}
            }
            if i + left >= n {
                left = 0;
            }
            for j in 1..=left {
                let (lo, hi) = RANGES[range];
                if !(lo..=hi).contains(&s[i + j]) {
                    left = 0;
                    break;
                }
                range = 0;
            }
            i += left;
        }
        i += 1;
        count += 1;
    }
    count
}

/// lua-cjson's escape of a string byte, or `None` for one written as is.
/// APISIX 3.x does not escape `/`.
fn cjson_escape(c: u8) -> Option<&'static str> {
    const CONTROL: [&str; 32] = [
        "\\u0000", "\\u0001", "\\u0002", "\\u0003", "\\u0004", "\\u0005", "\\u0006", "\\u0007",
        "\\b", "\\t", "\\n", "\\u000b", "\\f", "\\r", "\\u000e", "\\u000f", "\\u0010", "\\u0011",
        "\\u0012", "\\u0013", "\\u0014", "\\u0015", "\\u0016", "\\u0017", "\\u0018", "\\u0019",
        "\\u001a", "\\u001b", "\\u001c", "\\u001d", "\\u001e", "\\u001f",
    ];
    match c {
        b'"' => Some("\\\""),
        b'\\' => Some("\\\\"),
        0..=0x1f => Some(CONTROL[usize::from(c)]),
        0x7f => Some("\\u007f"),
        _ => None,
    }
}

fn cjson_string(s: &[u8], out: &mut Vec<u8>) {
    out.push(b'"');
    for &c in s {
        match cjson_escape(c) {
            Some(e) => out.extend_from_slice(e.as_bytes()),
            None => out.push(c),
        }
    }
    out.push(b'"');
}

/// `cjson.encode()` of a value, as APISIX 3.x configures lua-cjson, for the
/// message of `anyOf`. A table is an array when its keys are the integers
/// from 1 to its number of keys, or when it is empty and has the array
/// metatable; numbers have 14 significant digits. Returns `None` where
/// lua-cjson fails, and jsonschema leaves the value out of the message.
pub(crate) fn cjson_encode(
    doc: &Doc<'_>,
    value: Value<'_>,
    out: &mut Vec<u8>,
    depth: usize,
) -> Option<()> {
    if depth > 1000 {
        return None;
    }
    match value {
        Value::Null => out.extend_from_slice(b"null"),
        Value::Bool(b) => out.extend_from_slice(if b { b"true" } else { b"false" }),
        Value::Number(n) => {
            if !n.is_finite() {
                return None;
            }
            out.extend_from_slice(number(n).as_bytes());
        }
        Value::String(s) => cjson_string(s, out),
        Value::Table(t) => {
            let table = doc.table(t);
            let entries = table.entries();
            let n = entries.len();
            let is_array = if n == 0 {
                table.array_mt()
            } else {
                // lua-cjson's sparse-array rule never applies here: every
                // key from 1 to n is present.
                (1..=n).all(|i| table.get_int(i).is_some())
            };
            if is_array {
                out.push(b'[');
                for i in 1..=n {
                    if i > 1 {
                        out.push(b',');
                    }
                    cjson_encode(doc, table.get_int(i)?, out, depth + 1)?;
                }
                out.push(b']');
            } else {
                out.push(b'{');
                for (i, (k, v)) in entries.iter().enumerate() {
                    if i > 0 {
                        out.push(b',');
                    }
                    match k {
                        Value::String(s) => cjson_string(s, out),
                        Value::Number(n) if n.is_finite() => {
                            cjson_string(number(*n).as_bytes(), out)
                        }
                        _ => return None,
                    }
                    out.push(b':');
                    cjson_encode(doc, *v, out, depth + 1)?;
                }
                out.push(b'}');
            }
        }
        _ => return None,
    }
    Some(())
}

/// Lua's `tostring()` of a value that a message concatenates: the key of a
/// property. Only strings and numbers can be concatenated in Lua.
pub(crate) fn concat(value: Value<'_>, out: &mut Vec<u8>) {
    match value {
        Value::String(s) => out.extend_from_slice(s),
        Value::Number(n) => out.extend_from_slice(number(n).as_bytes()),
        // Lua raises "attempt to concatenate" here.
        other => out.extend_from_slice(other.type_name().as_bytes()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn q(s: &[u8]) -> String {
        let mut out = Vec::new();
        quote(s, &mut out);
        String::from_utf8_lossy(&out).into_owned()
    }

    #[test]
    fn quote_is_luajit_percent_q() {
        // From LuaJIT 2.1: string.format("%q", "a\0b\1c\0019\r\n\t\"\\\127'")
        assert_eq!(
            q(b"a\0b\x01c\x019\r\n\t\"\\\x7f'"),
            "\"a\\0b\\1c\\0019\\13\\\n\\9\\\"\\\\\\127'\""
        );
        assert_eq!(q(b"\x80\xff"), "\"\u{fffd}\u{fffd}\"");
        assert_eq!(q(b""), "\"\"");
        assert_eq!(q(b"\x1f0"), "\"\\0310\"");
    }

    #[test]
    fn number_is_luajit_tostring() {
        for (n, s) in [
            (0.1, "0.1"),
            (1.0 / 3.0, "0.33333333333333"),
            (100.0, "100"),
            (-0.0, "-0"),
            (1e20, "1e+20"),
            (1e14, "1e+14"),
            (12_345_678_901_234.0, "12345678901234"),
            (2f64.powi(53), "9.007199254741e+15"),
            (0.0001, "0.0001"),
            (0.00001, "1e-05"),
            (-1.5e-7, "-1.5e-07"),
            (f64::INFINITY, "inf"),
            (f64::NEG_INFINITY, "-inf"),
            (f64::NAN, "nan"),
        ] {
            assert_eq!(number(n), s, "{n:?}");
        }
    }

    #[test]
    fn literals_keep_fourteen_digits() {
        assert_eq!(literal(0.1), Some(0.1));
        assert_eq!(literal(1.0 / 3.0), Some(0.33333333333333));
        assert_eq!(literal(123_456_789_012_345.0), Some(1.2345678901234e14));
        assert_eq!(literal(f64::INFINITY), None);
        assert_eq!(literal(f64::NAN), None);
    }

    #[test]
    fn utf8_len_counts_as_jsonschema() {
        // The cases of jsonschema 0.9.13, t/default.lua.
        for (s, n) in [
            (&b"abcd"[..], 4),
            ("☺☻☹".as_bytes(), 3),
            (b"1,2,3,4", 7),
            (b"\xff", 1),
            (b"\xc2\x80", 1),
            (b"\xe0\x00", 2),
            (b"\xe2\x80a", 3),
            (b"\xed\x80\x80", 1),
            (b"\xf0\x80", 2),
            (b"\xf4\x80", 2),
        ] {
            assert_eq!(utf8_len(s), n, "{s:?}");
        }
    }
}
