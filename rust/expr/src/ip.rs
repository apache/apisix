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

//! `ipmatch`: the address matching of lua-resty-ipmatcher 0.6.1.
//!
//! lua-resty-ipmatcher parses addresses with glibc's `inet_pton()`, which
//! reads its argument as a C string, so an address ends at its first NUL
//! byte. The address parsers of the standard library accept the same
//! spellings as `inet_pton()`: four decimal octets without leading zeros,
//! and the IPv6 forms of RFC 4291, where `::` stands for at least one group.
//!
//! The prefix length after `/` is read with Lua's `tonumber()`, and is not
//! checked. Like lua-resty-ipmatcher, this module compares the address
//! words shifted right by `32 - prefix`, with LuaJIT's `bit.rshift()`
//! semantics: the shift count is rounded to an integer and taken modulo 32.
//! So `/33` keeps one bit, `/0` matches every address of its family, and a
//! prefix that is not a number means the whole address.

use std::net::{Ipv4Addr, Ipv6Addr};

use apisix_luacompat::lua;

/// Why an address is refused, as lua-resty-ipmatcher 0.6.1 refuses it.
#[derive(Debug, PartialEq, Eq)]
pub(super) enum Error {
    /// The part before `/` is neither an IPv4 nor an IPv6 address.
    InvalidAddress,
    /// The prefix length is `nan`, which makes Lua raise "table index is
    /// NaN".
    NanPrefix,
}

/// The addresses of one `ipmatch` condition.
#[derive(Clone, Debug, Default)]
pub(super) struct IpMatcher {
    v4_any: bool,
    /// For each shift, the sorted network numbers shifted by it.
    v4: Vec<(u32, Vec<u32>)>,
    v6_any: bool,
    /// For each list of shifts, one for each compared 32-bit word, the
    /// sorted shifted words. The words that are not compared are zero.
    v6: Vec<(Vec<u32>, Vec<[u32; 4]>)>,
}

/// The shift that `bit.rshift(x, 32 - prefix)` applies.
fn shift(prefix: f64) -> u32 {
    (lua::tobit(32.0 - prefix) & 31) as u32
}

/// `gen_ipv6_idxs()` of lua-resty-ipmatcher: the shift of each word that a
/// prefix compares.
fn v6_shifts(prefix: f64) -> Vec<u32> {
    let mut shifts = Vec::with_capacity(4);
    let mut prefix = prefix;
    for _ in 0..4 {
        let valid = if prefix > 32.0 { 32.0 } else { prefix };
        shifts.push(if valid == 32.0 { 0 } else { shift(valid) });
        prefix -= 32.0;
        if prefix <= 0.0 {
            break;
        }
    }
    shifts
}

fn v6_key(words: [u32; 4], shifts: &[u32]) -> [u32; 4] {
    let mut key = [0; 4];
    for (i, &s) in shifts.iter().enumerate() {
        key[i] = words[i] >> s;
    }
    key
}

/// The bytes that `inet_pton()` reads: those before the first NUL.
fn c_string(s: &[u8]) -> &[u8] {
    s.split(|&b| b == 0).next().unwrap_or_default()
}

fn parse_v4(ip: &[u8]) -> Option<u32> {
    let ip = std::str::from_utf8(c_string(ip)).ok()?;
    ip.parse::<Ipv4Addr>().ok().map(u32::from)
}

fn parse_v6(ip: &[u8]) -> Option<[u32; 4]> {
    // lua-resty-ipmatcher strips the brackets of "[::1]" from the whole
    // string, before the C string ends at a NUL byte.
    let ip = match ip {
        [b'[', inner @ .., b']'] => inner,
        _ => ip,
    };
    let ip = std::str::from_utf8(c_string(ip)).ok()?;
    let n = u128::from(ip.parse::<Ipv6Addr>().ok()?);
    Some([
        (n >> 96) as u32,
        (n >> 64) as u32,
        (n >> 32) as u32,
        n as u32,
    ])
}

impl IpMatcher {
    /// Adds an address or a network, such as `192.168.0.0/16` or `::1`.
    pub(super) fn add(&mut self, entry: &str) -> Result<(), Error> {
        let (ip, prefix) = match entry.split_once('/') {
            Some((ip, prefix)) => (ip.as_bytes(), lua::tonumber(prefix.as_bytes())),
            None => (entry.as_bytes(), None),
        };
        if let Some(addr) = parse_v4(ip) {
            let prefix = prefix.unwrap_or(32.0);
            if prefix.is_nan() {
                return Err(Error::NanPrefix);
            }
            if prefix == 0.0 {
                self.v4_any = true;
            } else {
                let s = if prefix == 32.0 { 0 } else { shift(prefix) };
                let net = addr >> s;
                match self.v4.iter_mut().find(|(shift, _)| *shift == s) {
                    Some((_, nets)) => nets.push(net),
                    None => self.v4.push((s, vec![net])),
                }
            }
            return Ok(());
        }
        if let Some(words) = parse_v6(ip) {
            let prefix = prefix.unwrap_or(128.0);
            if prefix.is_nan() {
                return Err(Error::NanPrefix);
            }
            if prefix == 0.0 {
                self.v6_any = true;
            } else {
                let shifts = v6_shifts(prefix);
                let key = v6_key(words, &shifts);
                match self.v6.iter_mut().find(|(s, _)| *s == shifts) {
                    Some((_, keys)) => keys.push(key),
                    None => self.v6.push((shifts, vec![key])),
                }
            }
            return Ok(());
        }
        Err(Error::InvalidAddress)
    }

    /// Sorts the networks for lookups. Call it once, after the last `add`.
    pub(super) fn finish(&mut self) {
        for (_, nets) in &mut self.v4 {
            nets.sort_unstable();
            nets.dedup();
        }
        for (_, keys) in &mut self.v6 {
            keys.sort_unstable();
            keys.dedup();
        }
    }

    /// Whether `ip` is one of the addresses or networks. Like
    /// lua-resty-ipmatcher, a string that is not an address matches nothing.
    pub(super) fn matches(&self, ip: &[u8]) -> bool {
        if let Some(addr) = parse_v4(ip) {
            return self.v4_any
                || self
                    .v4
                    .iter()
                    .any(|(s, nets)| nets.binary_search(&(addr >> s)).is_ok());
        }
        if let Some(words) = parse_v6(ip) {
            return self.v6_any
                || self
                    .v6
                    .iter()
                    .any(|(shifts, keys)| keys.binary_search(&v6_key(words, shifts)).is_ok());
        }
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn matcher(entries: &[&str]) -> IpMatcher {
        let mut m = IpMatcher::default();
        for entry in entries {
            m.add(entry).unwrap();
        }
        m.finish();
        m
    }

    #[test]
    fn ipv4() {
        let m = matcher(&["127.0.0.1", "192.168.0.0/16", "10.0.0.0/8"]);
        for ip in ["127.0.0.1", "192.168.1.1", "192.168.255.255", "10.255.0.1"] {
            assert!(m.matches(ip.as_bytes()), "{ip}");
        }
        for ip in [
            "127.0.0.2",
            "192.169.0.1",
            "11.0.0.1",
            "::1",
            "",
            "1.2.3",
            "01.2.3.4",
        ] {
            assert!(!m.matches(ip.as_bytes()), "{ip}");
        }
    }

    #[test]
    fn ipv6() {
        let m = matcher(&["::1", "fe80::/32", "[2001:db8::]/48"]);
        for ip in [
            "::1",
            "[::1]",
            "0:0:0:0:0:0:0:1",
            "fe80:0:1::",
            "2001:db8:0:ffff::1",
        ] {
            assert!(m.matches(ip.as_bytes()), "{ip}");
        }
        for ip in ["::2", "fe81::", "2001:db8:1::", "127.0.0.1", "[::1", "::1]"] {
            assert!(!m.matches(ip.as_bytes()), "{ip}");
        }
    }

    #[test]
    fn prefixes_as_lua_resty_ipmatcher_reads_them() {
        // Prefix 0 matches every address of the family.
        assert!(matcher(&["1.2.3.4/0"]).matches(b"200.1.1.1"));
        assert!(!matcher(&["1.2.3.4/0"]).matches(b"::1"));
        assert!(matcher(&["::1/0"]).matches(b"fe80::1"));
        assert!(matcher(&["1.2.3.4/-0"]).matches(b"9.9.9.9"));
        // A prefix that is not a number means the whole address.
        assert!(matcher(&["1.2.3.4/abc"]).matches(b"1.2.3.4"));
        assert!(!matcher(&["1.2.3.4/abc"]).matches(b"1.2.3.5"));
        assert!(matcher(&["1.2.3.4/"]).matches(b"1.2.3.4"));
        // tonumber() accepts hexadecimal and spaces.
        assert!(matcher(&["1.2.3.4/0x18"]).matches(b"1.2.3.200"));
        assert!(matcher(&["1.2.3.4/ 24 "]).matches(b"1.2.3.200"));
        // The shift is 32 - prefix modulo 32: /33 keeps the top bit, /64 all.
        assert!(matcher(&["128.0.0.0/33"]).matches(b"200.1.2.3"));
        assert!(!matcher(&["128.0.0.0/33"]).matches(b"100.1.2.3"));
        assert!(!matcher(&["1.2.3.4/64"]).matches(b"1.2.3.5"));
        // Fractions round to even: 32 - 24.5 = 7.5 shifts by 8.
        assert!(matcher(&["1.2.3.4/24.5"]).matches(b"1.2.3.200"));
        // A prefix close to 0 that is not 0 shifts by 32 mod 32 = 0.
        assert!(!matcher(&["1.2.3.4/0.4"]).matches(b"1.2.3.5"));
        // IPv6 prefixes over 32 compare whole words first.
        assert!(matcher(&["2001:db8::/33"]).matches(b"2001:db8:7fff::"));
        assert!(!matcher(&["2001:db8::/33"]).matches(b"2001:db8:8000::"));
        assert!(matcher(&["::1/200"]).matches(b"::1"));
        assert!(!matcher(&["::1/200"]).matches(b"::2"));
    }

    #[test]
    fn c_strings() {
        let m = matcher(&["1.2.3.4\0junk", "[::2\0x]"]);
        assert!(m.matches(b"1.2.3.4"));
        assert!(m.matches(b"1.2.3.4\0other"));
        assert!(m.matches(b"::2"));
        assert!(m.matches(b"1.2.3.4\0\xff"));
        assert!(!m.matches(b"1.2.3.4\xff"));
        assert!(m.matches(b"[::2\0\xff]"));
        assert!(!m.matches(b"[::2]\0"));
    }

    #[test]
    fn errors() {
        let mut m = IpMatcher::default();
        for entry in [
            "1.2.3.400",
            "",
            "/24",
            "1.2.3.4.5",
            "::1::",
            "[]",
            "[1.2.3.4]",
            "localhost",
        ] {
            assert_eq!(m.add(entry), Err(Error::InvalidAddress), "{entry}");
        }
        assert_eq!(m.add("1.2.3.4/nan"), Err(Error::NanPrefix));
        assert_eq!(m.add("::1/NaN"), Err(Error::NanPrefix));
        assert_eq!(m.add("1.2.3.4/inf"), Ok(()));
    }
}
