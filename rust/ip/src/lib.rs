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
//! apisix-ip parses IP addresses, and matches them against addresses and
//! networks in CIDR notation. It is the IP matching of APISIX: Rust code uses
//! it directly, Lua code through ngx_http_apisix_rs_module and
//! `apisix.native.ip`, and apisix-expr for the `ipmatch` operator.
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
//! # Addresses and networks
//!
//! - An IPv4 address has four decimal octets without leading zeros, and an
//!   IPv6 address one of the forms of RFC 4291. The parsers of the standard
//!   library read them. An IPv6 address may be enclosed in brackets, as in
//!   `[::1]`.
//! - A network is an address, `/` and a prefix length: a decimal integer
//!   without leading zeros, from 0 to 32 for IPv4 and to 128 for IPv6. The
//!   bits of the address after the prefix are not compared, so
//!   `192.168.1.1/16` is `192.168.0.0/16`, and `/0` matches every address of
//!   its family. An IPv4 address never matches an IPv6 network, nor an IPv6
//!   address an IPv4 one, IPv4-mapped addresses included.
//!
//! For these addresses and networks, the results are those of
//! lua-resty-ipmatcher 0.6.1, which APISIX 3.21.0 uses. lua-resty-ipmatcher
//! also reads other prefix lengths with Lua's `tonumber()`, such as `/33` or
//! `/24.5`, and reads an address up to its first NUL byte; apisix-ip refuses
//! them.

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
    /// The prefix length of the entry, the part after `/`, is not an integer
    /// from 0 to 32, or to 128 for IPv6, without leading zeros. It holds the
    /// entry.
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

/// Parses an IPv4 address.
///
/// ```
/// use std::net::Ipv4Addr;
///
/// assert_eq!(apisix_ip::parse_ipv4(b"127.0.0.1"), Some(Ipv4Addr::LOCALHOST));
/// assert_eq!(apisix_ip::parse_ipv4(b"127.0.0.01"), None);
/// ```
pub fn parse_ipv4(ip: &[u8]) -> Option<Ipv4Addr> {
    std::str::from_utf8(ip).ok()?.parse().ok()
}

/// Parses an IPv6 address, which may be enclosed in brackets.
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
    std::str::from_utf8(ip).ok()?.parse().ok()
}

/// Parses an IPv4 address, or else an IPv6 address.
pub fn parse(ip: &[u8]) -> Option<IpAddr> {
    match parse_ipv4(ip) {
        Some(addr) => Some(IpAddr::V4(addr)),
        None => parse_ipv6(ip).map(IpAddr::V6),
    }
}

/// Reads a binary address: 4 bytes are an IPv4 address and 16 bytes an IPv6
/// address, in network order, as nginx writes `$binary_remote_addr`.
fn parse_bin(ip: &[u8]) -> Option<IpAddr> {
    if let Ok(octets) = <[u8; 4]>::try_from(ip) {
        return Some(IpAddr::V4(Ipv4Addr::from(octets)));
    }
    <[u8; 16]>::try_from(ip)
        .ok()
        .map(|octets| IpAddr::V6(Ipv6Addr::from(octets)))
}

/// A prefix length: a decimal integer without leading zeros, at most `max`.
fn prefix_len(text: &[u8], max: u8) -> Option<u8> {
    match text {
        [b'0'] => Some(0),
        [b'1'..=b'9', rest @ ..] if rest.len() <= 2 && rest.iter().all(u8::is_ascii_digit) => {
            let len = text
                .iter()
                .fold(0u32, |len, &digit| len * 10 + u32::from(digit - b'0'));
            u8::try_from(len).ok().filter(|&len| len <= max)
        }
        _ => None,
    }
}

/// The mask of an IPv4 prefix length.
fn mask_v4(len: u8) -> u32 {
    u32::MAX.checked_shl(32 - u32::from(len)).unwrap_or(0)
}

/// The mask of an IPv6 prefix length.
fn mask_v6(len: u8) -> u128 {
    u128::MAX.checked_shl(128 - u32::from(len)).unwrap_or(0)
}

fn insert<T>(groups: &mut Vec<(u8, Vec<T>)>, len: u8, network: T) {
    match groups.iter_mut().find(|(l, _)| *l == len) {
        Some((_, networks)) => networks.push(network),
        None => groups.push((len, vec![network])),
    }
}

/// A set of addresses and networks. Matching an address looks it up in one
/// sorted array for each prefix length of the entries.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct IpMatcher {
    /// For each IPv4 prefix length, the sorted network addresses.
    v4: Vec<(u8, Vec<u32>)>,
    /// For each IPv6 prefix length, the sorted network addresses.
    v6: Vec<(u8, Vec<u128>)>,
}

impl IpMatcher {
    /// Builds a matcher from its entries: addresses, such as `127.0.0.1` or
    /// `::1`, and networks, such as `192.168.0.0/16` or `fe80::/10`. It fails
    /// at the first entry that is neither. A matcher without entries matches
    /// nothing.
    pub fn new<I>(entries: I) -> Result<Self, Error>
    where
        I: IntoIterator,
        I::Item: AsRef<[u8]>,
    {
        let mut matcher = Self::default();
        for entry in entries {
            matcher.add(entry.as_ref())?;
        }
        for (_, networks) in &mut matcher.v4 {
            networks.sort_unstable();
            networks.dedup();
        }
        for (_, networks) in &mut matcher.v6 {
            networks.sort_unstable();
            networks.dedup();
        }
        Ok(matcher)
    }

    fn add(&mut self, entry: &[u8]) -> Result<(), Error> {
        let (ip, prefix) = match entry.iter().position(|&b| b == b'/') {
            Some(slash) => (&entry[..slash], Some(&entry[slash + 1..])),
            None => (entry, None),
        };
        let len = |max| match prefix {
            Some(prefix) => {
                prefix_len(prefix, max).ok_or_else(|| Error::InvalidPrefix(entry.to_vec()))
            }
            None => Ok(max),
        };
        match parse(ip) {
            Some(IpAddr::V4(addr)) => {
                let len = len(32)?;
                insert(&mut self.v4, len, u32::from(addr) & mask_v4(len));
            }
            Some(IpAddr::V6(addr)) => {
                let len = len(128)?;
                insert(&mut self.v6, len, u128::from(addr) & mask_v6(len));
            }
            None => return Err(Error::InvalidAddress(ip.to_vec())),
        }
        Ok(())
    }

    /// Whether `addr` is one of the addresses, or in one of the networks.
    pub fn contains(&self, addr: IpAddr) -> bool {
        match addr {
            IpAddr::V4(addr) => {
                let addr = u32::from(addr);
                self.v4
                    .iter()
                    .any(|(len, networks)| networks.binary_search(&(addr & mask_v4(*len))).is_ok())
            }
            IpAddr::V6(addr) => {
                let addr = u128::from(addr);
                self.v6
                    .iter()
                    .any(|(len, networks)| networks.binary_search(&(addr & mask_v6(*len))).is_ok())
            }
        }
    }

    /// Matches the address in `ip`. `None` if `ip` is neither an IPv4 nor an
    /// IPv6 address, which `match()` of lua-resty-ipmatcher reports as
    /// "invalid ip address, not ipv4 and ipv6".
    pub fn matches(&self, ip: &[u8]) -> Option<bool> {
        parse(ip).map(|addr| self.contains(addr))
    }

    /// Matches the binary address in `ip`: 4 bytes are an IPv4 address and
    /// 16 bytes an IPv6 address, in network order, as in
    /// `$binary_remote_addr`. `None` for any other length.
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
        for ip in ["", "1.2.3", "01.2.3.4", "1.2.3.4 ", "localhost"] {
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
        for ip in ["[::1", "::1]", "[]", "fe80::1%eth0"] {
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
    fn networks() {
        // The bits after the prefix are not compared.
        assert!(hit(&matcher(&["192.168.1.1/16"]), "192.168.200.7"));
        assert!(!hit(&matcher(&["192.168.1.1/16"]), "192.169.0.0"));
        // /0 matches every address of its family, and only of it.
        assert!(hit(&matcher(&["1.2.3.4/0"]), "200.1.1.1"));
        assert!(!hit(&matcher(&["1.2.3.4/0"]), "::1"));
        assert!(hit(&matcher(&["::1/0"]), "fe80::1"));
        assert!(!hit(&matcher(&["::1/0"]), "1.2.3.4"));
        // /32 and /128 are the address itself.
        assert!(hit(&matcher(&["1.2.3.4/32"]), "1.2.3.4"));
        assert!(!hit(&matcher(&["1.2.3.4/32"]), "1.2.3.5"));
        assert!(hit(&matcher(&["::1/128"]), "::1"));
        assert!(!hit(&matcher(&["::1/128"]), "::2"));
        // IPv6 prefixes that do not end on a 32-bit word.
        assert!(hit(&matcher(&["2001:db8::/33"]), "2001:db8:7fff::"));
        assert!(!hit(&matcher(&["2001:db8::/33"]), "2001:db8:8000::"));
        assert!(hit(&matcher(&["2001:db8::/127"]), "2001:db8::1"));
        assert!(!hit(&matcher(&["2001:db8::/127"]), "2001:db8::2"));
        // IPv4-mapped IPv6 addresses are IPv6 addresses.
        assert!(!hit(&matcher(&["1.2.3.0/24"]), "::ffff:1.2.3.4"));
        assert!(hit(&matcher(&["::ffff:1.2.3.0/120"]), "::ffff:1.2.3.4"));
    }

    #[test]
    fn prefixes_must_be_integers_in_range() {
        for entry in [
            "1.2.3.4/33",
            "1.2.3.4/64",
            "1.2.3.4/-8",
            "1.2.3.4/-0",
            "1.2.3.4/+24",
            "1.2.3.4/24.5",
            "1.2.3.4/24.0",
            "1.2.3.4/0x18",
            "1.2.3.4/1e1",
            "1.2.3.4/ 24",
            "1.2.3.4/24 ",
            "1.2.3.4/024",
            "1.2.3.4/00",
            "1.2.3.4/abc",
            "1.2.3.4/inf",
            "1.2.3.4/nan",
            "1.2.3.4/",
            "1.2.3.4/24/8",
            "::1/129",
            "::1/200",
            "::1/0128",
            "::1/64.5",
            "[::1]/1000",
        ] {
            assert_eq!(
                IpMatcher::new([entry]),
                Err(Error::InvalidPrefix(entry.into())),
                "{entry}"
            );
        }
        for entry in [
            "1.2.3.4/0",
            "1.2.3.4/9",
            "1.2.3.4/10",
            "1.2.3.4/32",
            "::1/128",
            "::1/99",
        ] {
            assert!(IpMatcher::new([entry]).is_ok(), "{entry}");
        }
    }

    #[test]
    fn nul_bytes_are_not_part_of_an_address() {
        assert_eq!(parse_ipv4(b"1.2.3.4\0x"), None);
        assert_eq!(parse_ipv6(b"[::1\0x]"), None);
        let m = matcher(&["1.2.3.4"]);
        assert_eq!(m.matches(b"1.2.3.4\0"), None);
        assert_eq!(
            IpMatcher::new([&b"1.2.3.4\0junk"[..]]),
            Err(Error::InvalidAddress(b"1.2.3.4\0junk".to_vec()))
        );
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
        assert_eq!(parse_ipv4(b"1.2.3.4"), Some(Ipv4Addr::new(1, 2, 3, 4)));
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
        // The address is checked before the prefix length.
        let err = IpMatcher::new(["1.2.3.4", "1.2.3.4.5/nan"]).unwrap_err();
        assert_eq!(err.to_string(), "invalid ip address: 1.2.3.4.5");
        let err = IpMatcher::new(["1.2.3.4/nan"]).unwrap_err();
        assert_eq!(err.to_string(), "invalid ip mask: 1.2.3.4/nan");
        let err = IpMatcher::new([&b"1.2.3.\xff"[..]]).unwrap_err();
        assert_eq!(err.message(), b"invalid ip address: 1.2.3.\xff");
    }

    #[test]
    fn matcher_is_send_and_sync() {
        fn check<T: Send + Sync + Clone + std::fmt::Debug>() {}
        check::<IpMatcher>();
        check::<Error>();
    }
}
