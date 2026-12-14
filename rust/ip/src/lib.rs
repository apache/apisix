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

//! IP addresses and networks, as Apache APISIX matches them.
//!
//! APISIX 3.21.0 parses and matches IP addresses with lua-resty-ipmatcher
//! 0.6.1: the `remote_addrs` of routes, the `ipmatch` operator of
//! expressions, the addresses of stream routes, the `ip-restriction` and
//! `real-ip` plugins, `apisix.trusted_addresses`, and `core.ip` and the
//! `parse_ipv4()` and `parse_ipv6()` of `core.utils` in the plugin SDK. This
//! library gives the same results. Rust code uses it directly, and Lua through
//! ngx_http_apisix_rs_module and `apisix.native.ip`, so both share one
//! implementation. apisix-expr uses it for `ipmatch`.
//!
//! ```
//! use apisix_ip::IpMatcher;
//!
//! let matcher = IpMatcher::new(["127.0.0.1", "10.0.0.0/8", "fe80::/10"]).unwrap();
//! assert_eq!(matcher.matches(b"10.1.2.3"), Some(true));
//! assert_eq!(matcher.matches(b"[fe80::1]"), Some(true));
//! assert_eq!(matcher.matches(b"192.168.0.1"), Some(false));
//! // Not an address.
//! assert_eq!(matcher.matches(b"localhost"), None);
//! assert!(matcher.contains("127.0.0.1".parse().unwrap()));
//! ```
//!
//! # Compatibility
//!
//! Text is read as lua-resty-ipmatcher reads it, with glibc's `inet_pton()`:
//!
//! - An IPv4 address has four decimal octets without leading zeros, as
//!   `inet_pton4()` of glibc, which this library ports, reads them. An IPv6
//!   address has one of the forms of RFC 4291, where `::` stands for at least
//!   one group. The IPv6 address parser of the standard library accepts the
//!   same spellings.
//! - `inet_pton()` reads its argument as a C string, so an address ends at
//!   its first NUL byte.
//! - An IPv6 address may be enclosed in brackets, such as `[::1]`. They are
//!   removed from the whole text, before the address ends at a NUL byte.
//!
//! An entry of an [`IpMatcher`] is an address, which matches itself, or a
//! network: an address, `/` and a prefix length. The prefix length is read
//! with Lua's `tonumber()`, and is not checked. Like lua-resty-ipmatcher, the
//! matcher compares the 32-bit words of the addresses shifted right by
//! `32 - prefix`, with the semantics of LuaJIT's `bit.rshift()`: the shift
//! count is rounded to an integer and taken modulo 32. So `/33` keeps one bit,
//! `/0` matches every address of its family, and a prefix that is not a number
//! means the whole address. The configuration of APISIX limits most prefix
//! lengths with its JSON schemas; the `ipmatch` operator does not.
//!
//! The library differs from lua-resty-ipmatcher where that raises a Lua error:
//! a prefix length of `nan` is an [`Error::InvalidPrefix`], where Lua raises
//! "table index is NaN". `new_with_value()` of lua-resty-ipmatcher, which
//! APISIX does not use, has no counterpart.

#![forbid(unsafe_code)]
#![warn(missing_docs)]

use std::fmt;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

/// Why an entry of an [`IpMatcher`] is refused.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Error {
    /// The address of the entry, the part before `/`, is neither an IPv4 nor
    /// an IPv6 address. It holds that address.
    InvalidAddress(Vec<u8>),
    /// The prefix length of the entry is `nan`. It holds the entry.
    InvalidPrefix(Vec<u8>),
}

impl Error {
    /// The message, as bytes: what `to_string()` returns, with the bytes of
    /// the entry as they are, even if they are not UTF-8. For an invalid
    /// address, it is the message of lua-resty-ipmatcher.
    pub fn message(&self) -> Vec<u8> {
        let (what, text): (&[u8], &[u8]) = match self {
            Self::InvalidAddress(address) => (b"invalid ip address: ", address),
            Self::InvalidPrefix(entry) => (b"invalid ip mask: ", entry),
        };
        [what, text].concat()
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&String::from_utf8_lossy(&self.message()))
    }
}

impl std::error::Error for Error {}

/// The bytes that `inet_pton()` reads: those before the first NUL.
fn c_string(s: &[u8]) -> &[u8] {
    s.split(|&b| b == 0).next().unwrap_or_default()
}

/// `inet_pton4()` of glibc: four decimal octets of at most 255, separated by
/// dots, without leading zeros.
fn inet_pton4(src: &[u8]) -> Option<u32> {
    let mut octets = [0u32; 4];
    let mut tp = 0;
    let mut seen = 0;
    let mut saw_digit = false;
    for &ch in src {
        if ch.is_ascii_digit() {
            let new = octets[tp] * 10 + u32::from(ch - b'0');
            if saw_digit && octets[tp] == 0 {
                return None;
            }
            if new > 255 {
                return None;
            }
            octets[tp] = new;
            if !saw_digit {
                seen += 1;
                if seen > 4 {
                    return None;
                }
                saw_digit = true;
            }
        } else if ch == b'.' && saw_digit {
            if seen == 4 {
                return None;
            }
            tp += 1;
            saw_digit = false;
        } else {
            return None;
        }
    }
    if seen < 4 {
        return None;
    }
    Some(octets[0] << 24 | octets[1] << 16 | octets[2] << 8 | octets[3])
}

/// Parses an IPv4 address, as `parse_ipv4()` of lua-resty-ipmatcher does.
///
/// ```
/// use std::net::Ipv4Addr;
///
/// assert_eq!(apisix_ip::parse_ipv4(b"127.0.0.1"), Some(Ipv4Addr::LOCALHOST));
/// assert_eq!(apisix_ip::parse_ipv4(b"127.0.0.01"), None);
/// ```
pub fn parse_ipv4(ip: &[u8]) -> Option<Ipv4Addr> {
    inet_pton4(c_string(ip)).map(Ipv4Addr::from)
}

/// Parses an IPv6 address, as `parse_ipv6()` of lua-resty-ipmatcher does:
/// brackets around the address are removed first.
///
/// ```
/// use std::net::Ipv6Addr;
///
/// assert_eq!(apisix_ip::parse_ipv6(b"::1"), Some(Ipv6Addr::LOCALHOST));
/// assert_eq!(apisix_ip::parse_ipv6(b"[::1]"), Some(Ipv6Addr::LOCALHOST));
/// assert_eq!(apisix_ip::parse_ipv6(b"127.0.0.1"), None);
/// ```
pub fn parse_ipv6(ip: &[u8]) -> Option<Ipv6Addr> {
    let ip = match ip {
        [b'[', inner @ .., b']'] => inner,
        _ => ip,
    };
    std::str::from_utf8(c_string(ip)).ok()?.parse().ok()
}

/// Parses an IPv4 address, or else an IPv6 address, as `match()` of
/// lua-resty-ipmatcher does.
pub fn parse(ip: &[u8]) -> Option<IpAddr> {
    match parse_ipv4(ip) {
        Some(addr) => Some(IpAddr::V4(addr)),
        None => parse_ipv6(ip).map(IpAddr::V6),
    }
}

/// Reads a binary address, as `match_bin()` of lua-resty-ipmatcher does: 4
/// bytes are an IPv4 address and 16 bytes an IPv6 address, in network order,
/// as nginx writes `$binary_remote_addr`.
fn parse_bin(ip: &[u8]) -> Option<IpAddr> {
    if let Ok(octets) = <[u8; 4]>::try_from(ip) {
        return Some(IpAddr::V4(Ipv4Addr::from(octets)));
    }
    <[u8; 16]>::try_from(ip)
        .ok()
        .map(|octets| IpAddr::V6(Ipv6Addr::from(octets)))
}

/// The four 32-bit words of an IPv6 address, as lua-resty-ipmatcher splits it.
fn words(addr: Ipv6Addr) -> [u32; 4] {
    let n = u128::from(addr);
    [
        (n >> 96) as u32,
        (n >> 64) as u32,
        (n >> 32) as u32,
        n as u32,
    ]
}

/// The shift that `bit.rshift(x, 32 - prefix)` applies.
fn shift(prefix: f64) -> u32 {
    (apisix_lua::tobit(32.0 - prefix) & 31) as u32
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

/// A set of addresses and networks, as `new()` of lua-resty-ipmatcher builds
/// it. Matching an address looks it up in a few sorted arrays, one for each
/// prefix length of the entries.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct IpMatcher {
    v4_any: bool,
    /// For each shift, the sorted network numbers shifted by it.
    v4: Vec<(u32, Vec<u32>)>,
    v6_any: bool,
    /// For each list of shifts, one for each compared 32-bit word, the
    /// sorted shifted words. The words that are not compared are zero.
    v6: Vec<(Vec<u32>, Vec<[u32; 4]>)>,
}

impl IpMatcher {
    /// Builds a matcher from its entries: addresses, such as `127.0.0.1` or
    /// `::1`, and networks, such as `192.168.0.0/16` or `fe80::/10`. It fails
    /// at the first entry that lua-resty-ipmatcher refuses. A matcher without
    /// entries matches nothing.
    pub fn new<I>(entries: I) -> Result<Self, Error>
    where
        I: IntoIterator,
        I::Item: AsRef<[u8]>,
    {
        let mut matcher = Self::default();
        for entry in entries {
            matcher.add(entry.as_ref())?;
        }
        for (_, nets) in &mut matcher.v4 {
            nets.sort_unstable();
            nets.dedup();
        }
        for (_, keys) in &mut matcher.v6 {
            keys.sort_unstable();
            keys.dedup();
        }
        Ok(matcher)
    }

    fn add(&mut self, entry: &[u8]) -> Result<(), Error> {
        let (ip, prefix) = match entry.iter().position(|&b| b == b'/') {
            Some(slash) => (&entry[..slash], apisix_lua::tonumber(&entry[slash + 1..])),
            None => (entry, None),
        };
        if let Some(addr) = parse_ipv4(ip) {
            let prefix = prefix.unwrap_or(32.0);
            if prefix.is_nan() {
                return Err(Error::InvalidPrefix(entry.to_vec()));
            }
            if prefix == 0.0 {
                self.v4_any = true;
            } else {
                // A prefix of 32 shifts by 0: the address itself.
                let s = shift(prefix);
                let net = u32::from(addr) >> s;
                match self.v4.iter_mut().find(|(shift, _)| *shift == s) {
                    Some((_, nets)) => nets.push(net),
                    None => self.v4.push((s, vec![net])),
                }
            }
            return Ok(());
        }
        if let Some(addr) = parse_ipv6(ip) {
            let prefix = prefix.unwrap_or(128.0);
            if prefix.is_nan() {
                return Err(Error::InvalidPrefix(entry.to_vec()));
            }
            if prefix == 0.0 {
                self.v6_any = true;
            } else {
                let shifts = v6_shifts(prefix);
                let key = v6_key(words(addr), &shifts);
                match self.v6.iter_mut().find(|(s, _)| *s == shifts) {
                    Some((_, keys)) => keys.push(key),
                    None => self.v6.push((shifts, vec![key])),
                }
            }
            return Ok(());
        }
        Err(Error::InvalidAddress(ip.to_vec()))
    }

    /// Whether `addr` is one of the addresses, or in one of the networks.
    pub fn contains(&self, addr: IpAddr) -> bool {
        match addr {
            IpAddr::V4(addr) => {
                let addr = u32::from(addr);
                self.v4_any
                    || self
                        .v4
                        .iter()
                        .any(|(s, nets)| nets.binary_search(&(addr >> s)).is_ok())
            }
            IpAddr::V6(addr) => {
                let words = words(addr);
                self.v6_any
                    || self
                        .v6
                        .iter()
                        .any(|(shifts, keys)| keys.binary_search(&v6_key(words, shifts)).is_ok())
            }
        }
    }

    /// Matches the address in `ip`, as `match()` of lua-resty-ipmatcher
    /// does. `None` if `ip` is neither an IPv4 nor an IPv6 address, which
    /// `match()` reports as "invalid ip address, not ipv4 and ipv6".
    pub fn matches(&self, ip: &[u8]) -> Option<bool> {
        parse(ip).map(|addr| self.contains(addr))
    }

    /// Matches the binary address in `ip`, as `match_bin()` of
    /// lua-resty-ipmatcher does: 4 bytes are an IPv4 address and 16 bytes an
    /// IPv6 address, in network order, as in `$binary_remote_addr`. `None`
    /// for any other length.
    pub fn matches_bin(&self, ip: &[u8]) -> Option<bool> {
        parse_bin(ip).map(|addr| self.contains(addr))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn matcher(entries: &[&str]) -> IpMatcher {
        IpMatcher::new(entries).unwrap_or_else(|err| panic!("{entries:?}: {err}"))
    }

    fn hit(m: &IpMatcher, ip: &str) -> bool {
        m.matches(ip.as_bytes()) == Some(true)
    }

    #[test]
    fn ipv4() {
        let m = matcher(&["127.0.0.1", "192.168.0.0/16", "10.0.0.0/8"]);
        for ip in ["127.0.0.1", "192.168.1.1", "192.168.255.255", "10.255.0.1"] {
            assert!(hit(&m, ip), "{ip}");
        }
        for ip in ["127.0.0.2", "192.169.0.1", "11.0.0.1", "::1"] {
            assert_eq!(m.matches(ip.as_bytes()), Some(false), "{ip}");
        }
        for ip in ["", "1.2.3", "01.2.3.4", "localhost"] {
            assert_eq!(m.matches(ip.as_bytes()), None, "{ip}");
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
            assert!(hit(&m, ip), "{ip}");
        }
        for ip in ["::2", "fe81::", "2001:db8:1::", "127.0.0.1"] {
            assert_eq!(m.matches(ip.as_bytes()), Some(false), "{ip}");
        }
        for ip in ["[::1", "::1]", "[]"] {
            assert_eq!(m.matches(ip.as_bytes()), None, "{ip}");
        }
    }

    #[test]
    fn empty() {
        let m = IpMatcher::new(Vec::<&str>::new()).unwrap();
        assert_eq!(m, IpMatcher::default());
        assert_eq!(m.matches(b"0.0.0.0"), Some(false));
        assert_eq!(m.matches(b"::"), Some(false));
    }

    #[test]
    fn prefixes_as_lua_resty_ipmatcher_reads_them() {
        // Prefix 0 matches every address of the family.
        assert!(hit(&matcher(&["1.2.3.4/0"]), "200.1.1.1"));
        assert!(!hit(&matcher(&["1.2.3.4/0"]), "::1"));
        assert!(hit(&matcher(&["::1/0"]), "fe80::1"));
        assert!(hit(&matcher(&["1.2.3.4/-0"]), "9.9.9.9"));
        // A prefix that is not a number means the whole address.
        assert!(hit(&matcher(&["1.2.3.4/abc"]), "1.2.3.4"));
        assert!(!hit(&matcher(&["1.2.3.4/abc"]), "1.2.3.5"));
        assert!(hit(&matcher(&["1.2.3.4/"]), "1.2.3.4"));
        // tonumber() accepts hexadecimal and spaces.
        assert!(hit(&matcher(&["1.2.3.4/0x18"]), "1.2.3.200"));
        assert!(hit(&matcher(&["1.2.3.4/ 24 "]), "1.2.3.200"));
        // The shift is 32 - prefix modulo 32: /33 keeps the top bit, /64 all.
        assert!(hit(&matcher(&["128.0.0.0/33"]), "200.1.2.3"));
        assert!(!hit(&matcher(&["128.0.0.0/33"]), "100.1.2.3"));
        assert!(!hit(&matcher(&["1.2.3.4/64"]), "1.2.3.5"));
        // Fractions round to even: 32 - 24.5 = 7.5 shifts by 8.
        assert!(hit(&matcher(&["1.2.3.4/24.5"]), "1.2.3.200"));
        // A prefix close to 0 that is not 0 shifts by 32 mod 32 = 0.
        assert!(!hit(&matcher(&["1.2.3.4/0.4"]), "1.2.3.5"));
        // IPv6 prefixes over 32 compare whole words first.
        assert!(hit(&matcher(&["2001:db8::/33"]), "2001:db8:7fff::"));
        assert!(!hit(&matcher(&["2001:db8::/33"]), "2001:db8:8000::"));
        assert!(hit(&matcher(&["::1/200"]), "::1"));
        assert!(!hit(&matcher(&["::1/200"]), "::2"));
    }

    #[test]
    fn c_strings() {
        let m = matcher(&["1.2.3.4\0junk", "[::2\0x]"]);
        assert!(hit(&m, "1.2.3.4"));
        assert!(hit(&m, "1.2.3.4\0other"));
        assert!(hit(&m, "::2"));
        assert_eq!(m.matches(b"1.2.3.4\0\xff"), Some(true));
        assert_eq!(m.matches(b"1.2.3.4\xff"), None);
        assert_eq!(m.matches(b"[::2\0\xff]"), Some(true));
        assert_eq!(m.matches(b"[::2]\0"), None);
    }

    #[test]
    fn binary_addresses() {
        let m = matcher(&["127.0.0.1", "192.168.0.0/16", "::1", "fe80::/8"]);
        assert_eq!(m.matches_bin(&[127, 0, 0, 1]), Some(true));
        assert_eq!(m.matches_bin(&[127, 0, 0, 2]), Some(false));
        assert_eq!(m.matches_bin(&[192, 168, 0, 22]), Some(true));
        assert_eq!(m.matches_bin(&Ipv6Addr::LOCALHOST.octets()), Some(true));
        let fe80: Ipv6Addr = "fe80::1".parse().unwrap();
        assert_eq!(m.matches_bin(&fe80.octets()), Some(true));
        assert_eq!(m.matches_bin(b"127.0.0.1"), None);
        assert_eq!(m.matches_bin(b""), None);
    }

    #[test]
    fn parse_functions() {
        assert_eq!(parse_ipv4(b"1.2.3.4\0x"), Some(Ipv4Addr::new(1, 2, 3, 4)));
        assert_eq!(parse_ipv4(b"[1.2.3.4]"), None);
        assert_eq!(parse_ipv6(b"[::1]"), Some(Ipv6Addr::LOCALHOST));
        assert_eq!(parse_ipv6(b"["), None);
        assert_eq!(parse_ipv6(b"[]"), None);
        assert_eq!(parse(b"::ffff:1.2.3.4"), "::ffff:1.2.3.4".parse().ok());
        assert_eq!(parse(b"1.2.3.4"), "1.2.3.4".parse().ok());
        assert_eq!(parse(b"1.2.3.4/8"), None);
    }

    #[test]
    fn errors() {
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
            let address = entry.split('/').next().unwrap();
            assert_eq!(
                IpMatcher::new([entry]),
                Err(Error::InvalidAddress(address.into())),
                "{entry}"
            );
        }
        let err = IpMatcher::new(["1.2.3.4", "1.2.3.4.5/8"]).unwrap_err();
        assert_eq!(err.to_string(), "invalid ip address: 1.2.3.4.5");
        let err = IpMatcher::new(["1.2.3.4/nan"]).unwrap_err();
        assert_eq!(err, Error::InvalidPrefix(b"1.2.3.4/nan".to_vec()));
        assert_eq!(err.to_string(), "invalid ip mask: 1.2.3.4/nan");
        assert!(matches!(
            IpMatcher::new(["::1/NaN"]),
            Err(Error::InvalidPrefix(_))
        ));
        assert!(IpMatcher::new(["1.2.3.4/inf"]).is_ok());
        let err = IpMatcher::new([&b"1.2.3.\xff"[..]]).unwrap_err();
        assert_eq!(err.message(), b"invalid ip address: 1.2.3.\xff");
    }

    /// The IPv4 parser of the standard library accepts the same spellings as
    /// glibc: compare them on every string of up to 7 bytes, the shortest
    /// address, made of digits and dots, and on a few longer ones.
    #[test]
    fn inet_pton4_agrees_with_the_standard_library() {
        fn check(s: &[u8]) {
            let std = std::str::from_utf8(s)
                .ok()
                .and_then(|s| s.parse::<Ipv4Addr>().ok());
            assert_eq!(
                inet_pton4(s).map(Ipv4Addr::from),
                std,
                "{:?}",
                String::from_utf8_lossy(s)
            );
        }

        let alphabet = b"0123456789.";
        let mut buf = [0u8; 7];
        for len in 0..=buf.len() {
            for mut n in 0..alphabet.len().pow(len as u32) {
                for b in &mut buf[..len] {
                    *b = alphabet[n % alphabet.len()];
                    n /= alphabet.len();
                }
                check(&buf[..len]);
            }
        }
        for s in [
            &b"255.255.255.255"[..],
            b"255.255.255.256",
            b"192.168.100.200",
            b"00.0.0.0",
            b"1.2.3.4.",
            b".1.2.3.4",
            b"1.2.3.4 ",
            b"1.2.3.+4",
            b"1.2.3.0x4",
            b"1.2.3.\xff",
            b"100.200.300.1",
            b"1.2.3.4/8",
        ] {
            check(s);
        }
    }

    #[test]
    fn matcher_is_send_and_sync() {
        fn check<T: Send + Sync + Clone + std::fmt::Debug>() {}
        check::<IpMatcher>();
        check::<Error>();
    }
}
