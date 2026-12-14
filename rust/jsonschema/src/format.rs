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

//! The `format` keyword. jsonschema 0.9.13 checks eight formats, and
//! ignores the others: `ipv4` and `ipv6` with glibc's `inet_pton()`, as it
//! does in OpenResty, and the others with its own PCRE patterns.

use std::net::{Ipv4Addr, Ipv6Addr};
use std::sync::OnceLock;

use apisix_luacompat::pcre;
use regex::bytes::Regex;

/// A format that jsonschema checks.
#[derive(Clone, Copy)]
pub(crate) struct Format {
    pub(crate) name: &'static str,
    kind: Kind,
}

#[derive(Clone, Copy)]
enum Kind {
    Ipv4,
    Ipv6,
    Pattern(usize),
}

/// The patterns of `reg_map` in jsonschema 0.9.13.
const PATTERNS: [(&str, &str); 6] = [
    (
        "email",
        r"^([A-Za-z0-9_\-\.])+\@([A-Za-z0-9_\-\.])+\.([A-Za-z]{2,4})$",
    ),
    ("hostname", r"^[a-zA-Z0-9\-\.]+$"),
    (
        "uuid",
        r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$",
    ),
    ("date", r"^\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])$"),
    (
        "date-time",
        r"^\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])[Tt](?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d+)?(?:[Zz]|[+-](?:[01]\d|2[0-3]):[0-5]\d)$",
    ),
    ("uri", r"^[a-zA-Z][a-zA-Z0-9+\-.]*:[^\s]*$"),
];

fn pattern(index: usize) -> &'static Regex {
    static COMPILED: OnceLock<Vec<Regex>> = OnceLock::new();
    &COMPILED.get_or_init(|| {
        PATTERNS
            .iter()
            .map(|(_, p)| pcre::compile(p, false).expect("the patterns of jsonschema translate"))
            .collect()
    })[index]
}

/// The bytes that `inet_pton()` reads: those before the first NUL.
fn c_string(s: &[u8]) -> &[u8] {
    s.split(|&b| b == 0).next().unwrap_or_default()
}

impl Format {
    pub(crate) fn from_name(name: &[u8]) -> Option<Self> {
        let (name, kind) = match name {
            b"ipv4" => ("ipv4", Kind::Ipv4),
            b"ipv6" => ("ipv6", Kind::Ipv6),
            _ => {
                let i = PATTERNS.iter().position(|(n, _)| n.as_bytes() == name)?;
                (PATTERNS[i].0, Kind::Pattern(i))
            }
        };
        Some(Self { name, kind })
    }

    /// Whether a string has the format.
    pub(crate) fn check(&self, s: &[u8]) -> bool {
        match self.kind {
            // The parsers of the standard library accept what inet_pton()
            // accepts: four decimal octets without leading zeros, and the
            // IPv6 forms of RFC 4291, without a zone.
            Kind::Ipv4 => {
                std::str::from_utf8(c_string(s)).is_ok_and(|s| s.parse::<Ipv4Addr>().is_ok())
            }
            Kind::Ipv6 => {
                std::str::from_utf8(c_string(s)).is_ok_and(|s| s.parse::<Ipv6Addr>().is_ok())
            }
            Kind::Pattern(i) => pattern(i).is_match(s),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_patterns_translate() {
        for i in 0..PATTERNS.len() {
            pattern(i);
        }
    }

    #[test]
    fn checks_formats() {
        let check = |name: &str, s: &[u8]| Format::from_name(name.as_bytes()).unwrap().check(s);
        assert!(check("ipv4", b"127.0.0.1"));
        assert!(check("ipv4", b"127.0.0.1\0junk"));
        assert!(!check("ipv4", b"127.0.0.01"));
        assert!(!check("ipv4", b"1.2.3"));
        assert!(check("ipv6", b"::ffff:1.2.3.4"));
        assert!(!check("ipv6", b"fe80::1%eth0"));
        assert!(check("email", b"a.b@example.com"));
        assert!(!check("email", b"a@b.example"));
        assert!(check("date-time", b"2021-01-01T00:00:00Z"));
        assert!(check("uri", b"http://example.com/a b"[..20].as_ref()));
        assert!(Format::from_name(b"time").is_none());
    }
}
