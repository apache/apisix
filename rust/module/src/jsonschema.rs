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

//! The LuaJIT FFI functions of apisix-jsonschema, called by
//! `apisix/native/jsonschema.lua`.
//!
//! Lua passes a schema, and then each value to validate, as an array of
//! [`Node`]s: the value in pre-order, where a table is followed by its
//! entries, a key and a value each, in the order of `pairs()`. A table that
//! appears again is a [`REF`] to it, by its position among the tables, so
//! that a table shared by two parts of the value, or that contains itself,
//! is one table, as in Lua. Strings point to the bytes of Lua strings, which
//! Lua keeps alive during the call.
//!
//! Validation can insert defaults into the tables of the value. Lua applies
//! them after the call, in order, from [`apisix_rs_jsonschema_inserts`]: an
//! insert names the table by its position, the key, and the default, which
//! [`apisix_rs_jsonschema_default`] gives as nodes. A default that is a
//! table adds tables, numbered after those that exist, in pre-order.
//!
//! Every function catches panics, so that a panic fails only the call.

use std::cell::RefCell;
use std::ffi::{c_char, c_int};
use std::fmt::Display;
use std::io::Write;
use std::panic::{self, AssertUnwindSafe};
use std::{ptr, slice};

use apisix_jsonschema::{DefaultValue, Doc, Options, Schema, TableId, Value};

/// The kinds of [`Node`].
const NIL: c_int = 0;
const NULL: c_int = 1;
const FALSE: c_int = 2;
const TRUE: c_int = 3;
const NUMBER: c_int = 4;
const STRING: c_int = 5;
const TABLE: c_int = 6;
const REF: c_int = 7;
const FUNCTION: c_int = 8;
const USERDATA: c_int = 9;
const THREAD: c_int = 10;
const CDATA: c_int = 11;
const ARRAY: c_int = 12;

/// [`Node::flags`] of a table that has `cjson.array_mt` or
/// `cjson.empty_array_mt`.
const ARRAY_MT: c_int = 1;
/// [`Node::flags`] of a table followed by what its `__index` metamethod
/// gives for names of properties.
const INDEXED: c_int = 2;

/// The deepest nesting of tables in a schema or a value. lua-cjson decodes
/// at most 1000 levels.
const MAX_DEPTH: usize = 1000;

/// A Lua value, or the start of a table.
///
/// - `STRING`: `ptr` points to `len` bytes.
/// - `TABLE`: `len` entries follow; `aux` is what `#` gives; `flags` holds
///   [`ARRAY_MT`], and [`INDEXED`] when `num` pairs follow the entries: the
///   name of a property that the table does not hold, a `STRING`, and what
///   `t[name]` gives through the `__index` metamethod of the table.
/// - `ARRAY`: a table whose keys are the integers from 1 to `len`, which
///   `#` gives: their values follow, in order; `flags` holds [`ARRAY_MT`].
/// - `REF`: the table at position `len` among the tables, counted from 0.
/// - `NUMBER`: `num`.
/// - `FUNCTION`, `USERDATA`, `THREAD` and `CDATA`: `len` identifies the
///   object; a `CDATA` with `aux` 1 has the number `num`, from `tonumber()`.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Node {
    kind: c_int,
    flags: c_int,
    num: f64,
    ptr: *const c_char,
    len: usize,
    aux: usize,
}

/// A default that validation inserted: `tables[table][key] = default`.
#[repr(C)]
pub struct Insert {
    table: usize,
    key: *const c_char,
    key_len: usize,
    default: usize,
}

/// The name of a property that a schema reads.
#[repr(C)]
pub struct Name {
    ptr: *const c_char,
    len: usize,
}

/// A compiled schema, its defaults as nodes, and the names of the
/// properties that it reads.
pub struct Handle {
    schema: Schema,
    defaults: Vec<Vec<Node>>,
    names: Vec<Name>,
}

thread_local! {
    static ERROR: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
    static INSERTS: RefCell<Vec<Insert>> = const { RefCell::new(Vec::new()) };
}

fn set_error(msg: impl Display) {
    ERROR.with(|error| {
        let mut error = error.borrow_mut();
        error.clear();
        let _ = write!(error, "{msg}");
    });
}

fn set_error_bytes(msg: &[u8]) {
    ERROR.with(|error| {
        let mut error = error.borrow_mut();
        error.clear();
        error.extend_from_slice(msg);
    });
}

fn guard<T>(on_panic: T, f: impl FnOnce() -> T) -> T {
    panic::catch_unwind(AssertUnwindSafe(f)).unwrap_or_else(|_| {
        set_error("apisix-jsonschema panicked");
        on_panic
    })
}

/// Reads the nodes of a value into a document.
struct Decoder<'a> {
    nodes: &'a [Node],
    next: usize,
    /// The tables added so far, by position.
    tables: Vec<TableId>,
}

impl<'a> Decoder<'a> {
    fn value(&mut self, doc: &mut Doc<'a>, depth: usize) -> Result<Value<'a>, &'static str> {
        if depth > MAX_DEPTH {
            return Err("the value is nested too deeply");
        }
        let node = *self.nodes.get(self.next).ok_or("the nodes end early")?;
        self.next += 1;
        let id = || u32::try_from(node.len).map_err(|_| "too many objects");
        Ok(match node.kind {
            NIL => Value::Nil,
            NULL => Value::Null,
            FALSE => Value::Bool(false),
            TRUE => Value::Bool(true),
            NUMBER => Value::Number(node.num),
            STRING => {
                let bytes = if node.len == 0 || node.ptr.is_null() {
                    &[][..]
                } else {
                    // SAFETY: Lua passes the bytes of a live string.
                    unsafe { slice::from_raw_parts(node.ptr.cast::<u8>(), node.len) }
                };
                Value::String(bytes)
            }
            TABLE => {
                let t = doc.add_table(node.aux, node.flags & ARRAY_MT != 0);
                self.tables.push(t);
                for _ in 0..node.len {
                    let key = self.value(doc, depth + 1)?;
                    let value = self.value(doc, depth + 1)?;
                    // pairs() gives each key once
                    doc.push_new(t, key, value);
                }
                if node.flags & INDEXED != 0 {
                    for _ in 0..node.num as usize {
                        let Value::String(name) = self.value(doc, depth + 1)? else {
                            return Err("the name of a property is not a string");
                        };
                        let value = self.value(doc, depth + 1)?;
                        doc.push_indexed(t, name, value);
                    }
                }
                Value::Table(t)
            }
            ARRAY => {
                let t = doc.add_table(node.len, node.flags & ARRAY_MT != 0);
                self.tables.push(t);
                for i in 1..=node.len {
                    let value = self.value(doc, depth + 1)?;
                    doc.push_new(t, Value::Number(i as f64), value);
                }
                Value::Table(t)
            }
            REF => Value::Table(
                *self
                    .tables
                    .get(node.len)
                    .ok_or("a reference to an unknown table")?,
            ),
            FUNCTION => Value::Function(id()?),
            USERDATA => Value::Userdata(id()?),
            THREAD => Value::Thread(id()?),
            CDATA => Value::Cdata {
                id: id()?,
                number: (node.aux == 1).then_some(node.num),
            },
            _ => return Err("unknown node kind"),
        })
    }
}

/// # Safety
///
/// `nodes` must point to `n` valid nodes, whose strings stay alive for the
/// lifetime `'a`.
unsafe fn decode<'a>(
    nodes: *const Node,
    n: usize,
    doc: &mut Doc<'a>,
) -> Result<Value<'a>, &'static str> {
    let nodes: &'a [Node] = if n == 0 || nodes.is_null() {
        &[]
    } else {
        slice::from_raw_parts(nodes, n)
    };
    let mut decoder = Decoder {
        nodes,
        next: 0,
        tables: Vec::new(),
    };
    let value = decoder.value(doc, 0)?;
    if decoder.next != nodes.len() {
        return Err("nodes are left after the value");
    }
    Ok(value)
}

/// The nodes of a default, in pre-order, pointing to its strings.
fn default_nodes(value: &DefaultValue, out: &mut Vec<Node>) {
    let mut node = Node {
        kind: NIL,
        flags: 0,
        num: 0.0,
        ptr: ptr::null(),
        len: 0,
        aux: 0,
    };
    match value {
        DefaultValue::Bool(b) => node.kind = if *b { TRUE } else { FALSE },
        DefaultValue::Number(n) => {
            node.kind = NUMBER;
            node.num = *n;
        }
        DefaultValue::String(s) => {
            node.kind = STRING;
            node.ptr = s.as_ptr().cast();
            node.len = s.len();
        }
        DefaultValue::Table { entries, border } => {
            node.kind = TABLE;
            node.len = entries.len();
            node.aux = *border;
            out.push(node);
            for (k, v) in entries {
                default_nodes(k, out);
                default_nodes(v, out);
            }
            return;
        }
    }
    out.push(node);
}

/// Compiles the schema whose nodes are `nodes`. With `secret_refs`, the
/// checks of a string that is a secret reference are skipped, where the
/// schema has no type or the type string. Returns NULL if the schema is
/// invalid; [`apisix_rs_jsonschema_errmsg`] then gives the reason.
///
/// # Safety
///
/// `nodes` must point to `n` valid nodes, as described at [`Node`].
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_jsonschema_compile(
    nodes: *const Node,
    n: usize,
    secret_refs: c_int,
) -> *mut Handle {
    guard(ptr::null_mut(), || {
        let mut doc = Doc::new();
        let schema = match decode(nodes, n, &mut doc) {
            Ok(schema) => schema,
            Err(err) => {
                set_error(err);
                return ptr::null_mut();
            }
        };
        let options = Options {
            secret_refs: secret_refs != 0,
        };
        match Schema::compile(&doc, schema, options) {
            Ok(schema) => {
                let defaults = schema
                    .defaults()
                    .iter()
                    .map(|d| {
                        let mut nodes = Vec::new();
                        default_nodes(d, &mut nodes);
                        nodes
                    })
                    .collect();
                // The names live in the schema, which the handle owns.
                let names = schema
                    .property_names()
                    .iter()
                    .map(|n| Name {
                        ptr: n.as_ptr().cast(),
                        len: n.len(),
                    })
                    .collect();
                Box::into_raw(Box::new(Handle {
                    schema,
                    defaults,
                    names,
                }))
            }
            Err(err) => {
                set_error(err);
                ptr::null_mut()
            }
        }
    })
}

/// Frees a schema returned by [`apisix_rs_jsonschema_compile`].
///
/// # Safety
///
/// `handle` must be NULL or a schema from [`apisix_rs_jsonschema_compile`]
/// that has not been freed.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_jsonschema_free(handle: *mut Handle) {
    if !handle.is_null() {
        guard((), || drop(Box::from_raw(handle)));
    }
}

/// Validates the value whose nodes are `nodes`. Returns 1 if it is valid,
/// 0 if not, and -1 if the nodes are invalid; [`apisix_rs_jsonschema_errmsg`]
/// then gives the message. In every case, [`apisix_rs_jsonschema_inserts`]
/// gives the defaults to insert.
///
/// # Safety
///
/// `handle` must be a live schema from [`apisix_rs_jsonschema_compile`], and
/// `nodes` must point to `n` valid nodes.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_jsonschema_validate(
    handle: *const Handle,
    nodes: *const Node,
    n: usize,
) -> c_int {
    INSERTS.with(|inserts| inserts.borrow_mut().clear());
    guard(-1, || {
        let handle = &*handle;
        let mut doc = Doc::new();
        let value = match decode(nodes, n, &mut doc) {
            Ok(value) => value,
            Err(err) => {
                set_error(err);
                return -1;
            }
        };
        let result = handle.schema.validate(&mut doc, value);
        INSERTS.with(|inserts| {
            let mut inserts = inserts.borrow_mut();
            for insert in doc.inserts() {
                inserts.push(Insert {
                    table: insert.table.index(),
                    key: insert.key.as_ptr().cast(),
                    key_len: insert.key.len(),
                    default: insert.default,
                });
            }
        });
        match result {
            Ok(()) => 1,
            Err(err) => {
                set_error_bytes(err.as_bytes());
                0
            }
        }
    })
}

/// The defaults that the last validation of this thread inserted, valid
/// until the next validation. The keys stay valid as long as the schema.
///
/// # Safety
///
/// `n` must be writable.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_jsonschema_inserts(n: *mut usize) -> *const Insert {
    INSERTS.with(|inserts| {
        let inserts = inserts.borrow();
        *n = inserts.len();
        inserts.as_ptr()
    })
}

/// The nodes of the default `index` of a schema, valid as long as the
/// schema. Returns NULL for an unknown default.
///
/// # Safety
///
/// `handle` must be a live schema from [`apisix_rs_jsonschema_compile`], and
/// `n` must be writable.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_jsonschema_default(
    handle: *const Handle,
    index: usize,
    n: *mut usize,
) -> *const Node {
    let handle = &*handle;
    match handle.defaults.get(index) {
        Some(nodes) => {
            *n = nodes.len();
            nodes.as_ptr()
        }
        None => {
            *n = 0;
            ptr::null()
        }
    }
}

/// The names of the properties that the schema reads, for `properties`,
/// `required` and `dependencies`, valid as long as the schema. For a table
/// of a value that has an `__index` metamethod, Lua writes what `t[name]`
/// gives for those that the table does not hold.
///
/// # Safety
///
/// `handle` must be a live schema from [`apisix_rs_jsonschema_compile`], and
/// `n` must be writable.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_jsonschema_names(
    handle: *const Handle,
    n: *mut usize,
) -> *const Name {
    let handle = &*handle;
    *n = handle.names.len();
    handle.names.as_ptr()
}

/// The message of the last error of this thread. It stays valid until the
/// next call that fails.
///
/// # Safety
///
/// `len` must be writable.
#[no_mangle]
pub unsafe extern "C" fn apisix_rs_jsonschema_errmsg(len: *mut usize) -> *const c_char {
    ERROR.with(|error| {
        let error = error.borrow();
        *len = error.len();
        error.as_ptr().cast()
    })
}
