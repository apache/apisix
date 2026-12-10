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

//! The LuaJIT FFI functions of apisix-expr, called by `apisix/utils/expr.lua`.
//!
//! Lua compiles a rule once, from its JSON text, and keeps the handle until
//! the garbage collector frees it. To evaluate the rule, Lua passes one slot
//! per variable of the rule, in the order of [`Expr::variables`], all of
//! them unfetched at first. When the evaluation reads a variable whose slot
//! is unfetched, [`apisix_rs_expr_eval`] returns [`EVAL_NEED`] plus the index
//! of that variable. Lua reads the variable from `ctx.var`, which may yield,
//! fills in its slot and calls again. [`apisix_rs_expr_eval1`] takes the
//! first variable as arguments instead, so that a rule that it decides takes
//! one call and no slots: LuaJIT's interpreter, which runs most of the
//! router, makes every write to a slot costly.
//!
//! The evaluation has no side effects, so each call starts from the
//! beginning of the rule. A rule that reads k variables takes k + 1 calls,
//! and reads the same variables, in the same order, as one evaluation by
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

/// The variables of an evaluation that has only the first one.
struct First<'a> {
    names: &'a [Box<str>],
    first: RawValue,
    need: Cell<Option<usize>>,
}

impl Context for First<'_> {
    fn get(&self, name: &str) -> Option<Value<'_>> {
        let index = self.names.iter().position(|n| &**n == name)?;
        if index != 0 {
            if self.need.get().is_none() {
                self.need.set(Some(index));
            }
            return None;
        }
        // SAFETY: Lua passes a valid scalar value, and keeps its string
        // alive for the duration of apisix_rs_expr_eval1().
        unsafe { value(&self.first, false) }
    }
}

/// Evaluates the rule `handle` with the value of its first variable given
/// as arguments, and the others unfetched. `kind` is that of a [`RawValue`]
/// other than `ARRAY` and `OBJECT`; `num` is the value of a `NUMBER`, and
/// `ptr` and `len` that of a `STRING`. Returns what [`apisix_rs_expr_eval`]
/// returns.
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
    guard(EVAL_ERROR, || {
        let handle = &*handle;
        if handle.vars.is_empty() || !matches!(kind, NIL | NULL | FALSE | TRUE | NUMBER | STRING) {
            set_error("apisix_rs_expr_eval1 needs a rule with variables and a scalar value");
            return EVAL_ERROR;
        }
        let ctx = First {
            names: &handle.vars,
            first: RawValue {
                kind,
                len,
                num,
                ptr: ptr.cast(),
            },
            need: Cell::new(None),
        };
        let result = handle.expr.eval(&ctx);
        result_code(result, ctx.need.get())
    })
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
