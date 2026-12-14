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

//! What the LuaJIT FFI functions of the libraries share: the message of the
//! last error, catching panics, and reading the strings that Lua passes.
//!
//! A function that fails sets the message, and Lua reads it right after the
//! call, through the `errmsg` function of the library. A worker runs Lua on
//! one thread, so a message cannot be replaced before Lua reads it.

use std::cell::RefCell;
use std::ffi::{c_char, c_void};
use std::fmt::Display;
use std::io::Write;
use std::panic::{self, AssertUnwindSafe};
use std::slice;

thread_local! {
    static ERROR: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
}

/// Sets the message of the last error of this thread.
pub(super) fn set_error(msg: impl Display) {
    ERROR.with(|error| {
        let mut error = error.borrow_mut();
        error.clear();
        let _ = write!(error, "{msg}");
    });
}

/// Sets the message of the last error of this thread to bytes that need not
/// be UTF-8.
pub(super) fn set_error_bytes(msg: &[u8]) {
    ERROR.with(|error| {
        let mut error = error.borrow_mut();
        error.clear();
        error.extend_from_slice(msg);
    });
}

/// Runs `f`, and returns `on_panic` if it panics, with the error message
/// "`library` panicked", so that a panic fails only the call.
pub(super) fn guard<T>(library: &str, on_panic: T, f: impl FnOnce() -> T) -> T {
    panic::catch_unwind(AssertUnwindSafe(f)).unwrap_or_else(|_| {
        set_error(format_args!("{library} panicked"));
        on_panic
    })
}

/// The message of the last error of this thread, valid until the next call
/// that fails.
///
/// # Safety
///
/// `len` must be writable.
pub(super) unsafe fn errmsg(len: *mut usize) -> *const c_char {
    ERROR.with(|error| {
        let error = error.borrow();
        *len = error.len();
        error.as_ptr().cast()
    })
}

/// The `len` bytes at `ptr`, which Lua keeps alive during the call.
///
/// # Safety
///
/// `ptr` must point to `len` readable bytes, or `len` must be 0.
pub(super) unsafe fn bytes<'a>(ptr: *const c_void, len: usize) -> &'a [u8] {
    if len == 0 || ptr.is_null() {
        &[]
    } else {
        slice::from_raw_parts(ptr.cast(), len)
    }
}
