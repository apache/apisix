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

//! The LuaJIT FFI functions of apisix-expr, called by `apisix/native/expr.lua`.
//!
//! Lua compiles a rule once, from its JSON text, and keeps the handle until
//! the garbage collector frees it. To evaluate the rule, Lua passes the
//! variables that it has read, in the order of [`Expr::variables`]. When the
//! evaluation reads a variable that Lua has not passed, the call returns
//! [`EVAL_NEED`] plus the index of that variable. Lua reads the variable from
//! `ctx.var`, which may yield, and calls again with it.
//!
//! The evaluation starts with the first condition of the rule, so it reads
//! the variable 0 first. [`apisix_rs_expr_eval1`], [`apisix_rs_expr_eval2`]
//! and [`apisix_rs_expr_eval3`] take the values of up to three variables as
//! arguments, because LuaJIT compiles such a call to a few instructions, but
//! makes every write to a C struct costly where it interprets the code, as
//! in most of the router. [`apisix_rs_expr_eval`] takes one slot per variable
//! instead, for a rule that reads more variables, or a variable that is a
//! table.
//!
//! The evaluation has no side effects, so each call starts from the
//! beginning of the rule. A rule that reads k variables takes k calls, and
//! reads the same variables, in the same order, as one evaluation by
//! lua-resty-expr.
//!
//! Every function catches panics, so that a panic fails only the call.

use std::borrow::Cow;
use std::cell::{Cell, RefCell};
use std::ffi::{c_char, c_int, c_void};
use std::fmt::Display;
use std::io::Write;
use std::panic::{self, AssertUnwindSafe};
use std::{ptr, slice};

use apisix_expr::{Context, Expr, Value};

/// [`apisix_rs_expr_eval`]: the rule is false.
pub const EVAL_FALSE: c_int = 0;
/// [`apisix_rs_expr_eval`]: the rule is true.
pub const EVAL_TRUE: c_int = 1;
/// [`apisix_rs_expr_eval`]: `EVAL_NEED + i` asks for the variable `i`.
pub const EVAL_NEED: c_int = 2;
/// [`apisix_rs_expr_eval`]: the evaluation failed, see [`apisix_rs_expr_errmsg`].
pub const EVAL_ERROR: c_int = -1;

/// The kinds of [`RawValue`].
const UNFETCHED: c_int = 0;
const NIL: c_int = 1;
const NULL: c_int = 2;
const FALSE: c_int = 3;
const TRUE: c_int = 4;
const NUMBER: c_int = 5;
const STRING: c_int = 6;
const ARRAY: c_int = 7;
const OBJECT: c_int = 8;

/// The value of a variable, as Lua passes it.
///
/// `STRING` points to `len` bytes, which Lua keeps alive during the call.
/// `ARRAY` points to `len` elements of the sequence of a Lua table; an
/// element that is a table is an `OBJECT`, because no operator reads the
/// contents of a nested table.
#[repr(C)]
pub struct RawValue {
    kind: c_int,
    len: usize,
    num: f64,
    ptr: *const c_void,
}

/// A compiled rule and the names of its variables.
pub struct Handle {
    expr: Expr,
    vars: Vec<Box<str>>,
}

thread_local! {
    static ERROR: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
}

fn set_error(msg: impl Display) {
    ERROR.with(|error| {
        let mut error = error.borrow_mut();
        error.clear();
        let _ = write!(error, "{msg}");
    });
}

fn guard<T>(on_panic: T, f: impl FnOnce() -> T) -> T {
    panic::catch_unwind(AssertUnwindSafe(f)).unwrap_or_else(|_| {
        set_error("apisix-expr panicked");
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

/// # Safety
///
/// `raw` must be a valid [`RawValue`], as described there.
unsafe fn value(raw: &RawValue, nested: bool) -> Option<Value<'_>> {
    Some(match raw.kind {
        NIL => return None,
        NULL => Value::Null,
        FALSE => Value::Bool(false),
        TRUE => Value::Bool(true),
        NUMBER => Value::Number(raw.num),
        STRING => Value::String(Cow::Borrowed(bytes(raw.ptr, raw.len))),
        ARRAY if !nested => {
            let elements: &[RawValue] = if raw.len == 0 || raw.ptr.is_null() {
                &[]
            } else {
                slice::from_raw_parts(raw.ptr.cast(), raw.len)
            };
            Value::Array(elements.iter().filter_map(|e| value(e, true)).collect())
        }
        // A nested table equals nothing, whatever it holds.
        OBJECT | ARRAY => Value::Object,
        _ => Value::Object,
    })
}

/// The variables of one evaluation: the slots that Lua has filled in.
struct Slots<'a> {
    names: &'a [Box<str>],
    values: &'a [RawValue],
    need: Cell<Option<usize>>,
}

impl Context for Slots<'_> {
    fn get(&self, name: &str) -> Option<Value<'_>> {
        let index = self.names.iter().position(|n| &**n == name)?;
        let raw = &self.values[index];
        if raw.kind == UNFETCHED {
            // Only the first unfetched variable counts: the rest of this
            // evaluation saw nil in its place, so its result is discarded.
            if self.need.get().is_none() {
                self.need.set(Some(index));
            }
            return None;
        }
        // SAFETY: Lua passes valid slots and keeps their strings and arrays
        // alive for the duration of apisix_rs_expr_eval().
        unsafe { value(raw, false) }
    }
}

/// Compiles the rule whose JSON text is `json`. Returns NULL if the rule is
/// invalid; [`apisix_rs_expr_errmsg`] then gives the reason.
///
/// # Safety
///
/// `json` must point to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_expr_compile(json: *const c_char, len: usize) -> *mut Handle {
    guard(ptr::null_mut(), || {
        let rule: serde_json::Value = match serde_json::from_slice(bytes(json.cast(), len)) {
            Ok(rule) => rule,
            Err(err) => {
                set_error(format_args!("invalid JSON: {err}"));
                return ptr::null_mut();
            }
        };
        match Expr::compile(&rule) {
            Ok(expr) => {
                let vars = expr.variables().into_iter().map(Box::from).collect();
                Box::into_raw(Box::new(Handle { expr, vars }))
            }
            Err(err) => {
                set_error(err);
                ptr::null_mut()
            }
        }
    })
}

/// Frees a rule returned by [`apisix_rs_expr_compile`].
///
/// # Safety
///
/// `handle` must be NULL or a rule from [`apisix_rs_expr_compile`] that has
/// not been freed.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_expr_free(handle: *mut Handle) {
    if !handle.is_null() {
        guard((), || drop(Box::from_raw(handle)));
    }
}

/// The number of variables of a rule.
///
/// # Safety
///
/// `handle` must be a live rule from [`apisix_rs_expr_compile`].
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_expr_nvars(handle: *const Handle) -> usize {
    let handle = &*handle;
    handle.vars.len()
}

/// The name of the variable `index` of a rule, valid as long as the rule.
///
/// # Safety
///
/// `handle` must be a live rule from [`apisix_rs_expr_compile`], and `len`
/// must be writable.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_expr_var(
    handle: *const Handle,
    index: usize,
    len: *mut usize,
) -> *const c_char {
    let handle = &*handle;
    match handle.vars.get(index) {
        Some(name) => {
            *len = name.len();
            name.as_ptr().cast()
        }
        None => {
            *len = 0;
            ptr::null()
        }
    }
}

/// The return code of an evaluation: its result, [`EVAL_ERROR`], or
/// [`EVAL_NEED`] plus the index of the variable that it needs.
fn result_code<E: Display>(result: Result<bool, E>, need: Option<usize>) -> c_int {
    if let Some(index) = need {
        return match c_int::try_from(index) {
            Ok(i) if i <= c_int::MAX - EVAL_NEED => EVAL_NEED + i,
            _ => {
                set_error("too many variables");
                EVAL_ERROR
            }
        };
    }
    match result {
        Ok(true) => EVAL_TRUE,
        Ok(false) => EVAL_FALSE,
        Err(err) => {
            set_error(err);
            EVAL_ERROR
        }
    }
}

/// Evaluates the rule `handle` with the slots `values`. Returns
/// [`EVAL_TRUE`], [`EVAL_FALSE`], [`EVAL_NEED`] plus the index of the
/// variable to fill in, or [`EVAL_ERROR`].
///
/// # Safety
///
/// `handle` must be a live rule from [`apisix_rs_expr_compile`], and
/// `values` must point to `n` valid [`RawValue`]s.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_expr_eval(
    handle: *const Handle,
    values: *const RawValue,
    n: usize,
) -> c_int {
    guard(EVAL_ERROR, || {
        let handle = &*handle;
        if n < handle.vars.len() {
            set_error(format_args!(
                "{} values given for {} variables",
                n,
                handle.vars.len()
            ));
            return EVAL_ERROR;
        }
        let values: &[RawValue] = if n == 0 {
            &[]
        } else {
            slice::from_raw_parts(values, n)
        };
        let slots = Slots {
            names: &handle.vars,
            values,
            need: Cell::new(None),
        };
        let result = handle.expr.eval(&slots);
        result_code(result, slots.need.get())
    })
}

/// The variables of an evaluation that Lua passes as arguments: `values[i]`
/// is the value of the variable `index[i]`, and the others are unfetched.
struct Given<'a, const N: usize> {
    names: &'a [Box<str>],
    index: [usize; N],
    values: [RawValue; N],
    need: Cell<Option<usize>>,
}

impl<const N: usize> Context for Given<'_, N> {
    fn get(&self, name: &str) -> Option<Value<'_>> {
        let index = self.names.iter().position(|n| &**n == name)?;
        match self.index.iter().position(|&i| i == index) {
            // SAFETY: Lua passes valid scalar values, and keeps their strings
            // alive for the duration of the call.
            Some(i) => unsafe { value(&self.values[i], false) },
            None => {
                if self.need.get().is_none() {
                    self.need.set(Some(index));
                }
                None
            }
        }
    }
}

/// A value that Lua passes as arguments: `kind` is that of a [`RawValue`]
/// other than `ARRAY` and `OBJECT`; `num` is the value of a `NUMBER`, and
/// `ptr` and `len` that of a `STRING`.
fn scalar(kind: c_int, num: f64, ptr: *const c_char, len: usize) -> RawValue {
    RawValue {
        kind,
        len,
        num,
        ptr: ptr.cast(),
    }
}

/// Evaluates the rule `handle` with the variables `index` set to `values`.
///
/// # Safety
///
/// `handle` must be a live rule from [`apisix_rs_expr_compile`], and each
/// `STRING` of `values` must point to `len` readable bytes.
unsafe fn eval_given<const N: usize>(
    handle: *const Handle,
    index: [usize; N],
    values: [RawValue; N],
) -> c_int {
    guard(EVAL_ERROR, || {
        let handle = &*handle;
        let n = handle.vars.len();
        if index.iter().any(|&i| i >= n)
            || values
                .iter()
                .any(|v| !matches!(v.kind, NIL | NULL | FALSE | TRUE | NUMBER | STRING))
        {
            set_error("apisix-expr needs variables of the rule, with scalar values");
            return EVAL_ERROR;
        }
        let ctx = Given {
            names: &handle.vars,
            index,
            values,
            need: Cell::new(None),
        };
        let result = handle.expr.eval(&ctx);
        result_code(result, ctx.need.get())
    })
}

/// Evaluates the rule `handle` with the value of the variable 0 given as
/// arguments, as described at [`scalar`], and the others unfetched. Returns
/// what [`apisix_rs_expr_eval`] returns.
///
/// # Safety
///
/// `handle` must be a live rule from [`apisix_rs_expr_compile`], and `ptr`
/// must point to `len` readable bytes if `kind` is `STRING`.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_expr_eval1(
    handle: *const Handle,
    kind: c_int,
    num: f64,
    ptr: *const c_char,
    len: usize,
) -> c_int {
    eval_given(handle, [0], [scalar(kind, num, ptr, len)])
}

/// [`apisix_rs_expr_eval1`] with the value of the variable `index1` too.
///
/// # Safety
///
/// As for [`apisix_rs_expr_eval1`], for both values.
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn apisix_rs_expr_eval2(
    handle: *const Handle,
    kind0: c_int,
    num0: f64,
    ptr0: *const c_char,
    len0: usize,
    index1: usize,
    kind1: c_int,
    num1: f64,
    ptr1: *const c_char,
    len1: usize,
) -> c_int {
    eval_given(
        handle,
        [0, index1],
        [
            scalar(kind0, num0, ptr0, len0),
            scalar(kind1, num1, ptr1, len1),
        ],
    )
}

/// [`apisix_rs_expr_eval2`] with the value of the variable `index2` too.
///
/// # Safety
///
/// As for [`apisix_rs_expr_eval1`], for the three values.
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn apisix_rs_expr_eval3(
    handle: *const Handle,
    kind0: c_int,
    num0: f64,
    ptr0: *const c_char,
    len0: usize,
    index1: usize,
    kind1: c_int,
    num1: f64,
    ptr1: *const c_char,
    len1: usize,
    index2: usize,
    kind2: c_int,
    num2: f64,
    ptr2: *const c_char,
    len2: usize,
) -> c_int {
    eval_given(
        handle,
        [0, index1, index2],
        [
            scalar(kind0, num0, ptr0, len0),
            scalar(kind1, num1, ptr1, len1),
            scalar(kind2, num2, ptr2, len2),
        ],
    )
}

/// The message of the last error of this thread. It stays valid until the
/// next call that fails.
///
/// # Safety
///
/// `len` must be writable.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_expr_errmsg(len: *mut usize) -> *const c_char {
    ERROR.with(|error| {
        let error = error.borrow();
        *len = error.len();
        error.as_ptr().cast()
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn compile(rule: &str) -> *mut Handle {
        unsafe { apisix_rs_expr_compile(rule.as_ptr().cast(), rule.len()) }
    }

    fn errmsg() -> String {
        let mut len = 0;
        let ptr = unsafe { apisix_rs_expr_errmsg(&mut len) };
        String::from_utf8_lossy(unsafe { bytes(ptr.cast(), len) }).into_owned()
    }

    fn unfetched() -> RawValue {
        RawValue {
            kind: UNFETCHED,
            len: 0,
            num: 0.0,
            ptr: ptr::null(),
        }
    }

    fn string(s: &'static str) -> RawValue {
        RawValue {
            kind: STRING,
            len: s.len(),
            num: 0.0,
            ptr: s.as_ptr().cast(),
        }
    }

    fn eval(handle: *const Handle, values: &[RawValue]) -> c_int {
        unsafe { apisix_rs_expr_eval(handle, values.as_ptr(), values.len()) }
    }

    #[test]
    fn asks_for_variables_in_order_and_short_circuits() {
        let h = compile(r#"[["OR", ["arg_a", "==", "x"], ["arg_b", "==", "y"]]]"#);
        assert!(!h.is_null());
        assert_eq!(unsafe { apisix_rs_expr_nvars(h) }, 2);

        let mut values = [unfetched(), unfetched()];
        assert_eq!(eval(h, &values), EVAL_NEED);

        // arg_a matches: OR stops, so arg_b is never asked for.
        values[0] = string("x");
        assert_eq!(eval(h, &values), EVAL_TRUE);

        values[0] = string("z");
        assert_eq!(eval(h, &values), EVAL_NEED + 1);
        values[1] = RawValue {
            kind: NIL,
            ..unfetched()
        };
        assert_eq!(eval(h, &values), EVAL_FALSE);
        unsafe { apisix_rs_expr_free(h) };
    }

    #[test]
    fn eval1_takes_the_first_variable_as_arguments() {
        let h = compile(r#"[["arg_a", "==", "x"], ["arg_b", "==", 1]]"#);
        let eval1 = |kind, num, s: &str| unsafe {
            apisix_rs_expr_eval1(h, kind, num, s.as_ptr().cast(), s.len())
        };
        assert_eq!(eval1(STRING, 0.0, "x"), EVAL_NEED + 1);
        assert_eq!(eval1(STRING, 0.0, "z"), EVAL_FALSE);
        assert_eq!(eval1(NIL, 0.0, ""), EVAL_FALSE);
        assert_eq!(eval1(ARRAY, 0.0, ""), EVAL_ERROR);
        unsafe { apisix_rs_expr_free(h) };

        let h = compile(r#"[["arg_n", "==", 1]]"#);
        let rc = unsafe { apisix_rs_expr_eval1(h, NUMBER, 1.0, ptr::null(), 0) };
        assert_eq!(rc, EVAL_TRUE);
        unsafe { apisix_rs_expr_free(h) };

        // a rule without variables has no variable 0
        let h = compile("[]");
        assert!(!h.is_null());
        let rc = unsafe { apisix_rs_expr_eval1(h, NIL, 0.0, ptr::null(), 0) };
        assert_eq!(rc, EVAL_ERROR);
        assert_eq!(eval(h, &[]), EVAL_TRUE);
        unsafe { apisix_rs_expr_free(h) };
    }

    #[test]
    fn eval2_and_eval3_take_the_variables_that_were_asked_for() {
        // OR stops at a, so c is the next variable that the rule reads
        let h = compile(
            r#"[["OR", ["a", "==", "x"], ["b", "==", "y"]], ["c", "~~", "^v"], ["d", "==", 1]]"#,
        );
        assert_eq!(unsafe { apisix_rs_expr_nvars(h) }, 4);
        type Arg = (c_int, f64, *const c_char, usize);
        let s = |s: &'static str| -> Arg { (STRING, 0.0, s.as_ptr().cast(), s.len()) };
        let eval2 = |v0: Arg, i1, v1: Arg| unsafe {
            apisix_rs_expr_eval2(h, v0.0, v0.1, v0.2, v0.3, i1, v1.0, v1.1, v1.2, v1.3)
        };
        let eval3 = |v0: Arg, i1, v1: Arg, i2, v2: Arg| unsafe {
            apisix_rs_expr_eval3(
                h, v0.0, v0.1, v0.2, v0.3, i1, v1.0, v1.1, v1.2, v1.3, i2, v2.0, v2.1, v2.2, v2.3,
            )
        };
        let nil: Arg = (NIL, 0.0, ptr::null(), 0);
        let one: Arg = (NUMBER, 1.0, ptr::null(), 0);

        let x = s("x");
        assert_eq!(
            unsafe { apisix_rs_expr_eval1(h, x.0, x.1, x.2, x.3) },
            EVAL_NEED + 2
        );
        assert_eq!(eval2(x, 2, s("v2")), EVAL_NEED + 3);
        assert_eq!(eval2(x, 2, s("w2")), EVAL_FALSE);
        assert_eq!(eval3(x, 2, s("v2"), 3, one), EVAL_TRUE);
        assert_eq!(eval3(x, 2, s("v2"), 3, nil), EVAL_FALSE);
        // the order of the given variables does not matter
        assert_eq!(eval3(x, 3, one, 2, s("v2")), EVAL_TRUE);

        // a does not match: b is next, then c; d is a fourth variable
        assert_eq!(eval2(s("z"), 1, s("y")), EVAL_NEED + 2);
        assert_eq!(eval3(s("z"), 1, s("y"), 2, s("v2")), EVAL_NEED + 3);
        assert_eq!(eval3(s("z"), 1, s("n"), 2, s("v2")), EVAL_FALSE);

        // a variable that the rule does not have, or a table
        assert_eq!(eval2(x, 4, s("v2")), EVAL_ERROR);
        assert_eq!(eval2(x, 2, (ARRAY, 0.0, ptr::null(), 0)), EVAL_ERROR);
        unsafe { apisix_rs_expr_free(h) };
    }

    #[test]
    fn has_reads_the_elements_of_an_array() {
        let h = compile(r#"[["graphql_root_fields", "has", "owner"]]"#);
        let elements = [string("repo"), string("owner")];
        let values = [RawValue {
            kind: ARRAY,
            len: elements.len(),
            num: 0.0,
            ptr: elements.as_ptr().cast(),
        }];
        assert_eq!(eval(h, &values), EVAL_TRUE);
        unsafe { apisix_rs_expr_free(h) };
    }

    #[test]
    fn reports_errors() {
        assert!(compile(r#"[["arg_a", "~~", "("]]"#).is_null());
        assert!(errmsg().contains("regex"), "{}", errmsg());

        assert!(compile("[[").is_null());
        assert!(errmsg().starts_with("invalid JSON"), "{}", errmsg());

        let h = compile(r#"[["remote_addr", "ipmatch", "10.0.0.0/8"]]"#);
        let values = [RawValue {
            kind: NUMBER,
            num: 1.0,
            ..unfetched()
        }];
        assert_eq!(eval(h, &values), EVAL_ERROR);
        assert!(!errmsg().is_empty());
        unsafe { apisix_rs_expr_free(h) };
    }
}
