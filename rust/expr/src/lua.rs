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

//! The Lua and LuaJIT behaviors that lua-resty-expr relies on: `tonumber()`
//! and `tostring()` of numbers, and `bit.tobit()`.
//!
//! The number scanner is a port of `lj_strscan_scan()` from LuaJIT 2.1
//! (`src/lj_strscan.c`), limited to the `STRSCAN_OPT_TONUM` mode that
//! `tonumber()` uses. Porting LuaJIT's own algorithm, instead of using a
//! generic float parser, keeps every spelling that APISIX 3.x accepts and
//! every rounding decision it makes.

use std::fmt::Write;

/// Decimal digits kept by the scanner (`STRSCAN_MAXDIG`).
const MAXDIG: u32 = 800;
/// Size of the circular base-100 digit buffer (`STRSCAN_DDIG`).
const DDIG: usize = 512;
const DMASK: u32 = DDIG as u32 - 1;
/// Exponent limit (`STRSCAN_MAXEXP`).
const MAXEXP: u32 = 1 << 20;

fn dnext(a: u32) -> u32 {
    a.wrapping_add(1) & DMASK
}

fn dprev(a: u32) -> u32 {
    a.wrapping_sub(1) & DMASK
}

fn dlen(lo: u32, hi: u32) -> i32 {
    (lo.wrapping_sub(hi) & DMASK) as i32
}

/// `lj_char_isspace()`: the C locale's white space.
fn is_space(c: u8) -> bool {
    matches!(c, b'\t' | b'\n' | 0x0b | 0x0c | b'\r' | b' ')
}

/// `casecmp()` of lj_strscan.c.
fn casecmp(c: u8, k: u8) -> bool {
    c | 0x20 == k
}

/// The byte at `i`, or NUL past the end, as when reading a C string.
fn at(s: &[u8], i: usize) -> u8 {
    s.get(i).copied().unwrap_or(0)
}

/// Reads the digit at `p`, stepping over one decimal point first
/// (`*p != '.' ? *p : *++p`).
fn digit(s: &[u8], p: &mut usize) -> u8 {
    if at(s, *p) == b'.' {
        *p += 1;
    }
    at(s, *p)
}

/// LuaJIT's `tonumber()` of a string.
pub(super) fn tonumber(s: &[u8]) -> Option<f64> {
    let len = s.len();
    let mut p = 0;
    let mut neg = false;

    // Leading space, the sign, and "inf", "infinity" or "nan".
    if !at(s, p).is_ascii_digit() {
        while is_space(at(s, p)) {
            p += 1;
        }
        if matches!(at(s, p), b'+' | b'-') {
            neg = at(s, p) == b'-';
            p += 1;
        }
        if at(s, p) >= b'A' {
            let mut n = f64::NAN;
            if casecmp(at(s, p), b'i') && casecmp(at(s, p + 1), b'n') && casecmp(at(s, p + 2), b'f')
            {
                n = if neg {
                    f64::NEG_INFINITY
                } else {
                    f64::INFINITY
                };
                p += 3;
                if casecmp(at(s, p), b'i')
                    && casecmp(at(s, p + 1), b'n')
                    && casecmp(at(s, p + 2), b'i')
                    && casecmp(at(s, p + 3), b't')
                    && casecmp(at(s, p + 4), b'y')
                {
                    p += 5;
                }
            } else if casecmp(at(s, p), b'n')
                && casecmp(at(s, p + 1), b'a')
                && casecmp(at(s, p + 2), b'n')
            {
                p += 3;
            }
            while is_space(at(s, p)) {
                p += 1;
            }
            if at(s, p) != 0 || p < len {
                return None;
            }
            return Some(n);
        }
    }

    let mut is_num = false; // STRSCAN_NUM rather than STRSCAN_INT
    let mut base = 10;
    let mut dp: Option<usize> = None;
    let mut dig: u32 = 0;
    let mut hasdig = false;
    let mut x: u32 = 0;
    let mut ex: i32 = 0;

    // The base prefix and leading zeros.
    if at(s, p) <= b'0' {
        if at(s, p) == b'0' {
            if casecmp(at(s, p + 1), b'x') {
                base = 16;
                p += 2;
            } else if casecmp(at(s, p + 1), b'b') {
                base = 2;
                p += 2;
            }
        }
        loop {
            match at(s, p) {
                b'0' => hasdig = true,
                b'.' => {
                    if dp.is_some() {
                        return None;
                    }
                    dp = Some(p);
                }
                _ => break,
            }
            p += 1;
        }
    }

    // The digits and the decimal point.
    let sp = p;
    loop {
        let c = at(s, p);
        let is_digit = if base == 16 {
            c.is_ascii_hexdigit()
        } else {
            c.is_ascii_digit()
        };
        if is_digit {
            x = x.wrapping_mul(10).wrapping_add(u32::from(c & 15));
            dig += 1;
        } else if c == b'.' {
            if dp.is_some() {
                return None;
            }
            dp = Some(p);
        } else {
            break;
        }
        p += 1;
    }
    if !hasdig && dig == 0 {
        return None;
    }

    if let Some(dp) = dp {
        if base == 2 {
            return None;
        }
        is_num = true;
        if dig != 0 {
            ex = (dp as i64 - (p as i64 - 1)) as i32;
            // Drop trailing zeros.
            let mut q = p - 1;
            while ex < 0 && at(s, q) == b'0' {
                ex += 1;
                dig -= 1;
                q -= 1;
            }
            if ex <= -(MAXEXP as i32) {
                return None;
            }
            if base == 16 {
                ex *= 4;
            }
        }
    }

    // The exponent.
    if base >= 10 && casecmp(at(s, p), if base == 16 { b'p' } else { b'e' }) {
        is_num = true;
        p += 1;
        let mut negx = false;
        if matches!(at(s, p), b'+' | b'-') {
            negx = at(s, p) == b'-';
            p += 1;
        }
        if !at(s, p).is_ascii_digit() {
            return None;
        }
        let mut xx = u32::from(at(s, p) & 15);
        p += 1;
        while at(s, p).is_ascii_digit() {
            xx = xx * 10 + u32::from(at(s, p) & 15);
            if xx >= MAXEXP {
                return None;
            }
            p += 1;
        }
        let xx = xx as i32;
        ex = ex.wrapping_add(if negx { -xx } else { xx });
    }

    // Only white space may follow: tonumber() accepts none of the C suffixes
    // (i, u, l, ll ...), and stops at no embedded NUL.
    while is_space(at(s, p)) {
        p += 1;
    }
    if at(s, p) != 0 || p < len {
        return None;
    }

    // The fast path for decimal integers that fit in 32 bits.
    if !is_num
        && base == 10
        && (dig < 10 || (dig == 10 && at(s, sp) <= b'2' && x < 0x8000_0000 + u32::from(neg)))
    {
        let n = f64::from(x);
        return Some(if neg { -n } else { n });
    }

    match base {
        16 => Some(scan_hex(s, sp, neg, ex, dig)),
        2 => scan_bin(s, sp, neg, ex, dig),
        _ => Some(scan_dec(s, sp, neg, ex, dig)),
    }
}

/// `strscan_double()`: the final conversion, which rounds denormals only once.
fn to_double(mut x: u64, ex2: i32, neg: bool) -> f64 {
    if ex2 <= -1075 && x != 0 {
        let b = 63 - x.leading_zeros() as i32;
        if b + ex2 <= -1023 && b + ex2 >= -1075 {
            let rb = 1u64 << (-1075 - ex2);
            if x & rb != 0 && x & (rb.wrapping_mul(3).wrapping_sub(1)) != 0 {
                x = x.wrapping_add(rb.wrapping_mul(2));
            }
            x &= !(rb.wrapping_mul(2).wrapping_sub(1));
        }
    }
    let mut n = x as i64 as f64;
    if neg {
        n = -n;
    }
    if ex2 != 0 {
        n = ldexp(n, ex2);
    }
    n
}

/// `ldexp()`, rounded once, as in musl's `scalbn()`.
fn ldexp(x: f64, mut n: i32) -> f64 {
    let p1023 = f64::from_bits(0x7fe0_0000_0000_0000);
    let m1022_p53 = f64::from_bits(0x0010_0000_0000_0000) * f64::from_bits(0x4340_0000_0000_0000);
    let mut y = x;
    if n > 1023 {
        y *= p1023;
        n -= 1023;
        if n > 1023 {
            y *= p1023;
            n -= 1023;
            n = n.min(1023);
        }
    } else if n < -1022 {
        // Keep the final n below -53 so that a denormal result is rounded once.
        y *= m1022_p53;
        n += 1022 - 53;
        if n < -1022 {
            y *= m1022_p53;
            n += 1022 - 53;
            n = n.max(-1022);
        }
    }
    y * f64::from_bits(((0x3ff + n) as u64) << 52)
}

/// `strscan_hex()`.
fn scan_hex(s: &[u8], mut p: usize, neg: bool, mut ex2: i32, dig: u32) -> f64 {
    let mut x: u64 = 0;
    for _ in 0..dig.min(16) {
        let mut d = u32::from(digit(s, &mut p));
        if d > u32::from(b'9') {
            d += 9;
        }
        x = (x << 4).wrapping_add(u64::from(d & 15));
        p += 1;
    }
    // Excess digits only decide the rounding.
    for _ in 16..dig {
        if digit(s, &mut p) != b'0' {
            x |= 1;
        }
        ex2 += 4;
        p += 1;
    }
    if x & 0xc000_0000_0000_0000 != 0 {
        x = (x >> 2) | (x & 3);
        ex2 += 2;
    }
    to_double(x, ex2, neg)
}

/// `strscan_bin()`.
fn scan_bin(s: &[u8], mut p: usize, neg: bool, mut ex2: i32, dig: u32) -> Option<f64> {
    if ex2 != 0 || dig > 64 {
        return None;
    }
    let mut x: u64 = 0;
    for _ in 0..dig {
        let c = at(s, p);
        if c & !1 != b'0' {
            return None;
        }
        x = (x << 1) | u64::from(c & 1);
        p += 1;
    }
    if x & 0xc000_0000_0000_0000 != 0 {
        x = (x >> 2) | (x & 3);
        ex2 += 2;
    }
    Some(to_double(x, ex2, neg))
}

/// `strscan_dec()`: decimal to binary through a circular buffer of base-100
/// digits.
fn scan_dec(s: &[u8], mut p: usize, neg: bool, mut ex10: i32, mut dig: u32) -> f64 {
    let mut xi = [0u8; DDIG];
    let mut xip = 0usize;

    if dig != 0 {
        let mut i = dig;
        if i > MAXDIG {
            ex10 += (i - MAXDIG) as i32;
            i = MAXDIG;
        }
        // An unaligned leading digit.
        if ((ex10 as u32) ^ i) & 1 != 0 {
            xi[xip] = digit(s, &mut p) & 15;
            xip += 1;
            i -= 1;
            p += 1;
        }
        // Aligned double digits.
        while i > 1 {
            let d = 10 * (digit(s, &mut p) & 15);
            p += 1;
            xi[xip] = d + (digit(s, &mut p) & 15);
            xip += 1;
            p += 1;
            i -= 2;
        }
        // Realign a trailing digit.
        if i != 0 {
            xi[xip] = 10 * (digit(s, &mut p) & 15);
            xip += 1;
            ex10 -= 1;
            dig += 1;
            p += 1;
        }
        if dig > MAXDIG {
            // Excess digits only decide the rounding.
            loop {
                if digit(s, &mut p) != b'0' {
                    xi[xip - 1] |= 1;
                    break;
                }
                p += 1;
                dig -= 1;
                if dig <= MAXDIG {
                    break;
                }
            }
        } else {
            while ex10 > 0 && dig < 36 {
                xi[xip] = 0;
                xip += 1;
                ex10 -= 2;
                dig += 2;
            }
        }
    } else {
        ex10 = 0;
        xi[0] = 0;
    }

    // The fast path for numbers in integer format, including 1e6 and the like.
    if dig <= 20 && ex10 == 0 {
        let mut x = u64::from(xi[0]);
        for &d in &xi[1..xip.max(1)] {
            x = x.wrapping_mul(100).wrapping_add(u64::from(d));
        }
        if !(dig == 20 && (xi[0] > 18 || x as i64 >= 0)) && x as i64 >= 0 {
            let n = x as i64 as f64;
            return if neg { -n } else { n };
        }
    }

    // The slow path.
    let mut hi: u32 = 0;
    let mut lo = xip as u32;
    let mut ex2: i32 = 0;
    let mut idig = lo as i32 + (ex10 >> 1);

    // Simple overflow and underflow.
    if idig > 310 / 2 {
        return if neg {
            f64::NEG_INFINITY
        } else {
            f64::INFINITY
        };
    } else if idig < -326 / 2 {
        return if neg { -0.0 } else { 0.0 };
    }

    // Scale up until there are at least 17 or 18 integer digits.
    while idig < 9 && idig < dlen(lo, hi) {
        let mut cy: u32 = 0;
        ex2 -= 6;
        let mut i = dprev(lo);
        loop {
            let mut d = (u32::from(xi[i as usize]) << 6) + cy;
            cy = ((d >> 2) * 5243) >> 17;
            d -= cy * 100; // divide and modulo 100
            xi[i as usize] = d as u8;
            if i == hi {
                break;
            }
            if d == 0 && i == dprev(lo) {
                lo = i;
            }
            i = dprev(i);
        }
        if cy != 0 {
            hi = dprev(hi);
            if xi[dprev(lo) as usize] == 0 {
                lo = dprev(lo);
            } else if hi == lo {
                lo = dprev(lo);
                xi[dprev(lo) as usize] |= xi[lo as usize];
            }
            xi[hi as usize] = cy as u8;
            idig += 1;
        }
    }

    // Scale down until no more than 17 or 18 integer digits remain.
    while idig > 9 {
        let mut i = hi;
        let mut cy: u32 = 0;
        ex2 += 6;
        loop {
            cy += u32::from(xi[i as usize]);
            xi[i as usize] = (cy >> 6) as u8;
            cy = 100 * (cy & 0x3f);
            if xi[i as usize] == 0 && i == hi {
                hi = dnext(hi);
                idig -= 1;
            }
            i = dnext(i);
            if i == lo {
                break;
            }
        }
        while cy != 0 {
            if hi == lo {
                xi[dprev(lo) as usize] |= 1;
                break;
            }
            xi[lo as usize] = (cy >> 6) as u8;
            lo = dnext(lo);
            cy = 100 * (cy & 0x3f);
        }
    }

    // Collect the integer digits and convert them to a rescaled double.
    let mut x = u64::from(xi[hi as usize]);
    let mut i = dnext(hi);
    loop {
        idig -= 1;
        if !(idig > 0 && i != lo) {
            break;
        }
        x = x.wrapping_mul(100).wrapping_add(u64::from(xi[i as usize]));
        i = dnext(i);
    }
    if i == lo {
        loop {
            idig -= 1;
            if idig < 0 {
                break;
            }
            x = x.wrapping_mul(100);
        }
    } else {
        // Gather the round bit from the remaining digits.
        x <<= 1;
        ex2 -= 1;
        loop {
            if xi[i as usize] != 0 {
                x |= 1;
                break;
            }
            i = dnext(i);
            if i == lo {
                break;
            }
        }
    }
    to_double(x, ex2, neg)
}

/// LuaJIT's `tostring()` of a number: `%.14g`, and `nan`, `inf` or `-inf`.
pub(super) fn number_to_string(n: f64) -> String {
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

/// LuaJIT's `bit.tobit()`: the low 32 bits of `x + 2^52 + 2^51`.
pub(super) fn tobit(x: f64) -> i32 {
    (x + 6_755_399_441_055_744.0).to_bits() as u32 as i32
}

#[cfg(test)]
mod tests {
    use super::*;

    fn num(s: &[u8]) -> Option<String> {
        tonumber(s).map(|n| format!("{n:?}"))
    }

    // Results of tonumber() in apisix-runtime 1.4.3 (LuaJIT 2.1).
    #[test]
    fn tonumber_matches_luajit() {
        let cases: &[(&[u8], Option<f64>)] = &[
            (b"10", Some(10.0)),
            (b" 10 ", Some(10.0)),
            (b"\t10\n", Some(10.0)),
            (b"+5", Some(5.0)),
            (b"-5", Some(-5.0)),
            (b"0x10", Some(16.0)),
            (b"0X1F", Some(31.0)),
            (b"0x", None),
            (b"0x.8", Some(0.5)),
            (b"0x1p4", Some(16.0)),
            (b"0x1P-1", Some(0.5)),
            (b"1e2", Some(100.0)),
            (b"1E2", Some(100.0)),
            (b"1e", None),
            (b"1e+", None),
            (b".5", Some(0.5)),
            (b"5.", Some(5.0)),
            (b".", None),
            (b"", None),
            (b" ", None),
            (b"0b101", Some(5.0)),
            (b"0B11", Some(3.0)),
            (b"0b", None),
            (b"1LL", None),
            (b"1i", None),
            (b"1u", None),
            (b"010", Some(10.0)),
            (b"1 2", None),
            (b"1e2.5", None),
            (b"1e999", Some(f64::INFINITY)),
            (b"1e1048576", None),
            (b"0.1", Some(0.1)),
            (b"1.5e+3", Some(1500.0)),
            (b"1_000", None),
            (b"0x1.8p1", Some(3.0)),
            (
                b"123456789012345678901234567890",
                Some(1.2345678901234568e29),
            ),
            (b"4.35", Some(4.35)),
            (b"0x7fffffffffffffffff", Some(2.3611832414348226e21)),
            (b"1e-400", Some(0.0)),
            (b"+0x10", Some(16.0)),
            (b"-0x10", Some(-16.0)),
            (b"0x-1", None),
            (b"--1", None),
            (b"+-1", None),
            (b"\x0b1", Some(1.0)),
            (b"\x0c1", Some(1.0)),
            (b"1\0", None),
            ("\u{661}".as_bytes(), None),
            (b"0e0", Some(0.0)),
            (b"00", Some(0.0)),
            (b"00.5", Some(0.5)),
            (b"0..5", None),
            (b"1.2.3", None),
        ];
        for (s, want) in cases {
            assert_eq!(
                tonumber(s),
                *want,
                "tonumber({:?})",
                String::from_utf8_lossy(s)
            );
        }
    }

    #[test]
    fn tonumber_special_values() {
        for s in [&b"inf"[..], b"INF", b"Infinity", b"infinity ", b"+inf"] {
            assert_eq!(tonumber(s), Some(f64::INFINITY));
        }
        for s in [&b"-inf"[..], b"-Infinity"] {
            assert_eq!(tonumber(s), Some(f64::NEG_INFINITY));
        }
        for s in [&b"nan"[..], b"NaN", b"-nan"] {
            assert!(tonumber(s).unwrap().is_nan());
        }
        assert_eq!(tonumber(b"infx"), None);
        assert_eq!(num(b"-0").as_deref(), Some("-0.0"));
    }

    // Results of tostring() in apisix-runtime 1.4.3 (LuaJIT 2.1).
    #[test]
    fn number_to_string_matches_luajit() {
        let cases: &[(f64, &str)] = &[
            (0.0, "0"),
            (-0.0, "-0"),
            (1.0, "1"),
            (-1.0, "-1"),
            (100.0, "100"),
            (1e14, "1e+14"),
            (1e15, "1e+15"),
            (123456789012345.0, "1.2345678901234e+14"),
            (1234567890123456.0, "1.2345678901235e+15"),
            (0.1, "0.1"),
            (1.0 / 3.0, "0.33333333333333"),
            (1e-5, "1e-05"),
            (1e-4, "0.0001"),
            (1.5, "1.5"),
            (100000000000000.5, "1e+14"),
            (9007199254740992.0, "9.007199254741e+15"),
            (9223372036854775808.0, "9.2233720368548e+18"),
            (1e300, "1e+300"),
            (f64::INFINITY, "inf"),
            (f64::NEG_INFINITY, "-inf"),
            (f64::NAN, "nan"),
            (12345678901234.5, "12345678901234"),
            (0.00001234, "1.234e-05"),
            (1e100, "1e+100"),
        ];
        for (n, want) in cases {
            assert_eq!(number_to_string(*n), *want, "tostring({n:?})");
        }
    }

    /// The text of a double as `%.17g` writes it, which is exact.
    fn parse_repr(text: &str) -> f64 {
        text.parse().unwrap_or_else(|_| panic!("{text}"))
    }

    // tests/parity/numbers.json: tonumber() and tostring() on
    // apisix-runtime 1.4.3, from tests/parity/generate.lua.
    #[test]
    fn numbers_parity() {
        let fixture: serde_json::Value =
            serde_json::from_str(include_str!("../tests/parity/numbers.json")).unwrap();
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
        for case in fixture["tostring"].as_array().unwrap() {
            let n = parse_repr(case[0].as_str().unwrap());
            assert_eq!(
                number_to_string(n),
                case[1].as_str().unwrap(),
                "tostring({n:?})"
            );
        }
    }

    #[test]
    fn tobit_matches_luajit() {
        assert_eq!(tobit(8.0), 8);
        assert_eq!(tobit(7.5), 8);
        assert_eq!(tobit(8.5), 8);
        assert_eq!(tobit(-1.0), -1);
        assert_eq!(tobit(4294967295.0), -1);
        assert_eq!(tobit(f64::INFINITY), 0);
        assert_eq!(tobit(f64::NEG_INFINITY), 0);
    }
}
