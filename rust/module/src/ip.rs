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

//! The LuaJIT FFI functions of apisix-ip, called by `apisix/native/ip.lua`.
//!
//! Lua parses an address with [`apisix_rs_ip_parse_v4`] or
//! [`apisix_rs_ip_parse_v6`]. It builds a matcher once, from its entries, with
//! [`apisix_rs_ip_matcher_new`], and keeps the handle until the garbage
//! collector frees it with [`apisix_rs_ip_matcher_free`]. Matching an address
//! takes one call, with the Lua string of the address, which LuaJIT compiles
//! to a few instructions.
//!
//! Every function catches panics, so that a panic fails only the call.

use std::cell::RefCell;
use std::ffi::{c_char, c_int, c_void};
use std::panic::{self, AssertUnwindSafe};
use std::{ptr, slice};

use apisix_ip::IpMatcher;

/// [`apisix_rs_ip_matcher_match`]: the address matches.
pub const MATCH_TRUE: c_int = 1;
/// [`apisix_rs_ip_matcher_match`]: the address does not match.
pub const MATCH_FALSE: c_int = 0;
/// [`apisix_rs_ip_matcher_match`]: the string is not an IPv4 or IPv6
/// address. The call fails with this code too if it panics.
pub const MATCH_INVALID: c_int = -1;

thread_local! {
    static ERROR: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
}

fn set_error(msg: &[u8]) {
    ERROR.with(|error| {
        let mut error = error.borrow_mut();
        error.clear();
        error.extend_from_slice(msg);
    });
}

fn guard<T>(on_panic: T, f: impl FnOnce() -> T) -> T {
    panic::catch_unwind(AssertUnwindSafe(f)).unwrap_or_else(|_| {
        set_error(b"apisix-ip panicked");
        on_panic
    })
}

/// # Safety
///
/// `ptr` must point to `len` readable bytes, or `len` must be 0.
unsafe fn bytes<'a>(ptr: *const c_void, len: usize) -> &'a [u8] {
    if len == 0 || ptr.is_null() {
        &[]
    } else {
        slice::from_raw_parts(ptr.cast(), len)
    }
}

/// Parses `ip` as an IPv4 address. Returns 1 and writes the address, as a
/// number in host order, to `out`; or returns 0.
///
/// # Safety
///
/// `ip` must point to `len` readable bytes, and `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_ip_parse_v4(
    ip: *const c_char,
    len: usize,
    out: *mut u32,
) -> c_int {
    guard(0, || match apisix_ip::parse_ipv4(bytes(ip.cast(), len)) {
        Some(addr) => {
            *out = u32::from(addr);
            1
        }
        None => 0,
    })
}

/// Parses `ip` as an IPv6 address, which may be enclosed in brackets.
/// Returns 1 and writes the four 32-bit words of the address, each in host
/// order, to `out`; or returns 0.
///
/// # Safety
///
/// `ip` must point to `len` readable bytes, and `out` must point to four
/// writable words.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_ip_parse_v6(
    ip: *const c_char,
    len: usize,
    out: *mut u32,
) -> c_int {
    guard(0, || match apisix_ip::parse_ipv6(bytes(ip.cast(), len)) {
        Some(addr) => {
            let n = u128::from(addr);
            let out = slice::from_raw_parts_mut(out, 4);
            for (i, word) in out.iter_mut().enumerate() {
                *word = (n >> (96 - 32 * i)) as u32;
            }
            1
        }
        None => 0,
    })
}

/// Builds a matcher from `n` entries: entry `i` is the `lens[i]` bytes at
/// `entries[i]`. Returns NULL if an entry is not a valid address or network;
/// [`apisix_rs_ip_errmsg`] then gives the reason.
///
/// # Safety
///
/// `entries` and `lens` must point to `n` elements, and entry `i` must point
/// to `lens[i]` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_ip_matcher_new(
    entries: *const *const c_char,
    lens: *const usize,
    n: usize,
) -> *mut IpMatcher {
    guard(ptr::null_mut(), || {
        let (entries, lens) = if n == 0 {
            (&[][..], &[][..])
        } else {
            (
                slice::from_raw_parts(entries, n),
                slice::from_raw_parts(lens, n),
            )
        };
        let entries = entries
            .iter()
            .zip(lens)
            .map(|(&entry, &len)| bytes(entry.cast(), len));
        match IpMatcher::new(entries) {
            Ok(matcher) => Box::into_raw(Box::new(matcher)),
            Err(err) => {
                set_error(&err.message());
                ptr::null_mut()
            }
        }
    })
}

/// Frees a matcher returned by [`apisix_rs_ip_matcher_new`].
///
/// # Safety
///
/// `matcher` must be NULL or a matcher from [`apisix_rs_ip_matcher_new`]
/// that has not been freed.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_ip_matcher_free(matcher: *mut IpMatcher) {
    if !matcher.is_null() {
        guard((), || drop(Box::from_raw(matcher)));
    }
}

fn match_code(result: Option<bool>) -> c_int {
    match result {
        Some(true) => MATCH_TRUE,
        Some(false) => MATCH_FALSE,
        None => MATCH_INVALID,
    }
}

/// Matches the address in the `len` bytes at `ip`. Returns [`MATCH_TRUE`],
/// [`MATCH_FALSE`], or [`MATCH_INVALID`] if they are not an address.
///
/// # Safety
///
/// `matcher` must be a live matcher from [`apisix_rs_ip_matcher_new`], and
/// `ip` must point to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_ip_matcher_match(
    matcher: *const IpMatcher,
    ip: *const c_char,
    len: usize,
) -> c_int {
    guard(MATCH_INVALID, || {
        match_code((*matcher).matches(bytes(ip.cast(), len)))
    })
}

/// Matches the binary address in the `len` bytes at `ip`: 4 bytes are an
/// IPv4 address and 16 bytes an IPv6 address. Returns what
/// [`apisix_rs_ip_matcher_match`] returns.
///
/// # Safety
///
/// As for [`apisix_rs_ip_matcher_match`].
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_ip_matcher_match_bin(
    matcher: *const IpMatcher,
    ip: *const c_char,
    len: usize,
) -> c_int {
    guard(MATCH_INVALID, || {
        match_code((*matcher).matches_bin(bytes(ip.cast(), len)))
    })
}

/// The message of the last error of this thread. It stays valid until the
/// next call that fails.
///
/// # Safety
///
/// `len` must be writable.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_ip_errmsg(len: *mut usize) -> *const c_char {
    ERROR.with(|error| {
        let error = error.borrow();
        *len = error.len();
        error.as_ptr().cast()
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn new(entries: &[&[u8]]) -> *mut IpMatcher {
        let ptrs: Vec<*const c_char> = entries.iter().map(|e| e.as_ptr().cast()).collect();
        let lens: Vec<usize> = entries.iter().map(|e| e.len()).collect();
        unsafe { apisix_rs_ip_matcher_new(ptrs.as_ptr(), lens.as_ptr(), ptrs.len()) }
    }

    fn errmsg() -> Vec<u8> {
        let mut len = 0;
        let ptr = unsafe { apisix_rs_ip_errmsg(&mut len) };
        unsafe { bytes(ptr.cast(), len) }.to_vec()
    }

    fn matches(m: *const IpMatcher, ip: &[u8]) -> c_int {
        unsafe { apisix_rs_ip_matcher_match(m, ip.as_ptr().cast(), ip.len()) }
    }

    #[test]
    fn parses_addresses_in_host_order() {
        let mut v4 = 0;
        let ip = b"192.168.0.1";
        assert_eq!(
            unsafe { apisix_rs_ip_parse_v4(ip.as_ptr().cast(), ip.len(), &mut v4) },
            1
        );
        assert_eq!(v4, 0xc0a8_0001);
        let ip = b"::1";
        assert_eq!(
            unsafe { apisix_rs_ip_parse_v4(ip.as_ptr().cast(), ip.len(), &mut v4) },
            0
        );
        assert_eq!(unsafe { apisix_rs_ip_parse_v4(ptr::null(), 0, &mut v4) }, 0);

        let mut v6 = [0u32; 4];
        let ip = b"[2001:db8::ff:1]";
        let rc = unsafe { apisix_rs_ip_parse_v6(ip.as_ptr().cast(), ip.len(), v6.as_mut_ptr()) };
        assert_eq!(rc, 1);
        assert_eq!(v6, [0x2001_0db8, 0, 0, 0x00ff_0001]);
        let ip = b"1.2.3.4";
        let rc = unsafe { apisix_rs_ip_parse_v6(ip.as_ptr().cast(), ip.len(), v6.as_mut_ptr()) };
        assert_eq!(rc, 0);
    }

    #[test]
    fn matches_addresses() {
        let m = new(&[b"127.0.0.1", b"10.0.0.0/8", b"fe80::/10"]);
        assert!(!m.is_null());
        assert_eq!(matches(m, b"10.1.2.3"), MATCH_TRUE);
        assert_eq!(matches(m, b"fe80::1"), MATCH_TRUE);
        assert_eq!(matches(m, b"11.0.0.1"), MATCH_FALSE);
        assert_eq!(matches(m, b"localhost"), MATCH_INVALID);
        assert_eq!(matches(m, b""), MATCH_INVALID);

        let bin =
            |ip: &[u8]| unsafe { apisix_rs_ip_matcher_match_bin(m, ip.as_ptr().cast(), ip.len()) };
        assert_eq!(bin(&[10, 0, 0, 1]), MATCH_TRUE);
        assert_eq!(bin(&[11, 0, 0, 1]), MATCH_FALSE);
        assert_eq!(bin(b"10.0.0.1"), MATCH_INVALID);
        unsafe { apisix_rs_ip_matcher_free(m) };

        // no entries: matches nothing
        let m = new(&[]);
        assert!(!m.is_null());
        assert_eq!(matches(m, b"10.1.2.3"), MATCH_FALSE);
        unsafe { apisix_rs_ip_matcher_free(m) };
        unsafe { apisix_rs_ip_matcher_free(ptr::null_mut()) };
    }

    #[test]
    fn reports_errors() {
        assert!(new(&[b"127.0.0.1", b"1.2.3.\xff/8"]).is_null());
        assert_eq!(errmsg(), b"invalid ip address: 1.2.3.\xff");

        assert!(new(&[b"10.0.0.0/33"]).is_null());
        assert_eq!(errmsg(), b"invalid ip mask: 10.0.0.0/33");
    }
}
