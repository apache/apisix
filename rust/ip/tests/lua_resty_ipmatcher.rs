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

//! The test cases of lua-resty-ipmatcher 0.6.1 (t/sanity.t), which APISIX
//! 3.21.0 uses. Each test names the case it ports. Tests 10 and 11 cover
//! `new_with_value()`, which this library does not have.

use std::net::{IpAddr, Ipv6Addr};

use apisix_ip::IpMatcher;

fn matcher(entries: &[&str]) -> IpMatcher {
    IpMatcher::new(entries).unwrap_or_else(|err| panic!("{entries:?}: {err}"))
}

/// `ip:match(ip)`: true, false, or false with an error (`None`).
fn ip_match(m: &IpMatcher, ip: &str) -> Option<bool> {
    m.matches(ip.as_bytes())
}

#[test]
fn sanity_01_ipv4_address() {
    let m = matcher(&["127.0.0.1", "127.0.0.2", "192.168.0.0/16"]);
    assert_eq!(ip_match(&m, "127.0.0.1"), Some(true));
    assert_eq!(ip_match(&m, "127.0.0.2"), Some(true));
    assert_eq!(ip_match(&m, "127.0.0.3"), Some(false));
    assert_eq!(ip_match(&m, "192.168.1.1"), Some(true));
    assert_eq!(ip_match(&m, "192.168.1.100"), Some(true));
    assert_eq!(ip_match(&m, "192.100.1.100"), Some(false));
}

#[test]
fn sanity_02_ipv6_address() {
    let m = matcher(&["::1", "fe80::/32"]);
    assert_eq!(ip_match(&m, "::1"), Some(true));
    assert_eq!(ip_match(&m, "::2"), Some(false));
    assert_eq!(ip_match(&m, "fe80::"), Some(true));
    assert_eq!(ip_match(&m, "fe80:1::"), Some(false));
    assert_eq!(ip_match(&m, "127.0.0.1"), Some(false));
}

#[test]
fn sanity_03_invalid_ip_address() {
    let err = IpMatcher::new(["127.0.0.ffff"]).unwrap_err();
    assert_eq!(err.to_string(), "invalid ip address: 127.0.0.ffff");
}

#[test]
fn sanity_04_invalid_ip_address() {
    // match() returns false with "invalid ip address, not ipv4 and ipv6"
    let m = matcher(&["127.0.0.1"]);
    assert_eq!(ip_match(&m, "127.0.0.ffff"), None);
}

#[test]
fn sanity_05_ipv6_address_short_mask() {
    let m = matcher(&["fe80::/8"]);
    assert_eq!(ip_match(&m, "fe81::"), Some(true));
    assert_eq!(ip_match(&m, "ff80::"), Some(false));
}

#[test]
fn sanity_06_parse_ipv6_address() {
    for ip in ["127.0.0.ffff", "", "[", "[]", "[:1:]", "[::1x", "127.0.0.1"] {
        assert_eq!(apisix_ip::parse_ipv6(ip.as_bytes()), None, "{ip}");
    }
    for ip in ["::1", "[::1]", "ff80::"] {
        assert!(apisix_ip::parse_ipv6(ip.as_bytes()).is_some(), "{ip}");
    }
}

#[test]
fn sanity_07_match_binary_ip() {
    // The case reads $binary_remote_addr of requests with X-Real-IP.
    let m = matcher(&["127.0.0.1", "192.168.0.0/16", "::1", "fe80::/8"]);
    for (ip, matched) in [
        ("127.0.0.1", true),
        ("127.0.0.2", false),
        ("192.168.0.22", true),
        ("182.168.0.22", false),
        ("::1", true),
        ("::2", false),
        ("fe80::1", true),
    ] {
        let bin = match ip.parse::<IpAddr>().unwrap() {
            IpAddr::V4(addr) => addr.octets().to_vec(),
            IpAddr::V6(addr) => addr.octets().to_vec(),
        };
        assert_eq!(m.matches_bin(&bin), Some(matched), "{ip}");
    }
}

#[test]
fn sanity_08_zero_mask() {
    let m = matcher(&["::/0", "0.0.0.0/0"]);
    assert_eq!(ip_match(&m, "127.0.0.1"), Some(true));
    assert_eq!(ip_match(&m, "0.0.0.0"), Some(true));
    assert_eq!(ip_match(&m, "fe81::"), Some(true));
    assert_eq!(ip_match(&m, "ff80::"), Some(true));
}

#[test]
fn sanity_09_ipv6_special_notation() {
    let m = matcher(&["2001:0db8:85a3:0000:0000:8a2e:0370:7334"]);
    assert_eq!(
        ip_match(&m, "2001:0db8:85a3:0000:0000:8a2e:0370:7334"),
        Some(true)
    );
    // zero in some occasions can be omitted
    assert_eq!(ip_match(&m, "2001:db8:85a3:0:0:8a2e:370:7334"), Some(true));
    assert_eq!(ip_match(&m, "2001:db8:85a3::8a2e:370:7334"), Some(true));

    let m = matcher(&["::ffff:192.0.2.128"]);
    assert_eq!(ip_match(&m, "::ffff:192.0.2.128"), Some(true));
    // ipv4-mapped address
    assert_eq!(ip_match(&m, "::ffff:c000:0280"), Some(true));
}

#[test]
fn sanity_12_ipv4_networks_with_the_same_mask() {
    let m = matcher(&["192.168.0.0/16", "192.0.0.0/16"]);
    assert_eq!(ip_match(&m, "192.168.1.1"), Some(true));
    assert_eq!(ip_match(&m, "192.0.1.100"), Some(true));
}

#[test]
fn sanity_13_ipv6_networks_with_the_same_prefix_and_mask() {
    let m = matcher(&["2409:8928:6a00::/39", "2409:8928:a000::/39"]);
    assert_eq!(
        ip_match(&m, "2409:8928:6a00:2a57:1:1:d823:4521"),
        Some(true)
    );
    assert_eq!(ip_match(&m, "2409:8928:6a01::"), Some(true));
    assert_eq!(
        ip_match(&m, "2409:8928:a0f8:2a57:1:1:d823:4521"),
        Some(true)
    );
    assert_eq!(ip_match(&m, "2409:8928:a100::"), Some(true));
    assert_eq!(ip_match(&m, "2409:8928:a200::"), Some(false));
}

#[test]
fn contains_takes_parsed_addresses() {
    // Rust callers that hold an address, such as the peer of a connection,
    // match it without formatting it.
    let m = matcher(&["10.0.0.0/8", "::1"]);
    assert!(m.contains("10.20.30.40".parse().unwrap()));
    assert!(!m.contains("11.0.0.1".parse().unwrap()));
    assert!(m.contains(IpAddr::V6(Ipv6Addr::LOCALHOST)));
}
