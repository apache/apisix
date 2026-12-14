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

//! Lua values, as jsonschema sees them.
//!
//! A [`Doc`] holds the tables of a schema or of a value to validate. A table
//! keeps its entries in the order of Lua's `pairs()`, the length that Lua's
//! `#` gives, and whether it has the array metatable of lua-cjson. Tables
//! are referred to by [`TableId`], so that a table that appears twice in a
//! value, or in itself, is the same table, as it is in Lua.

use std::cell::OnceCell;
use std::collections::HashMap;

/// A table of a [`Doc`].
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct TableId(u32);

impl TableId {
    /// The position of the table in its [`Doc`]: tables are numbered in the
    /// order in which they were added, from 0.
    pub fn index(self) -> usize {
        self.0 as usize
    }
}

/// A Lua value.
///
/// Strings are bytes, as Lua strings are. Functions, userdata, threads and
/// cdata are identified by a number: two values with the same number are
/// the same Lua object.
#[derive(Clone, Copy, Debug)]
pub enum Value<'a> {
    /// `nil`.
    Nil,
    /// `cjson.null`, the light userdata `NULL`, which `ngx.null` also is.
    Null,
    /// A boolean.
    Bool(bool),
    /// A number.
    Number(f64),
    /// A string.
    String(&'a [u8]),
    /// A table.
    Table(TableId),
    /// A function.
    Function(u32),
    /// A userdata other than `NULL`.
    Userdata(u32),
    /// A coroutine.
    Thread(u32),
    /// A cdata object, with the number that Lua's `tonumber()` returns for
    /// it, if any: 64-bit integers have one.
    Cdata {
        /// The identity of the object.
        id: u32,
        /// `tonumber()` of the object.
        number: Option<f64>,
    },
}

impl Value<'_> {
    /// The name of the type, as Lua's `type()` gives it.
    pub fn type_name(&self) -> &'static str {
        match self {
            Value::Nil => "nil",
            Value::Null | Value::Userdata(_) => "userdata",
            Value::Bool(_) => "boolean",
            Value::Number(_) => "number",
            Value::String(_) => "string",
            Value::Table(_) => "table",
            Value::Function(_) => "function",
            Value::Thread(_) => "thread",
            Value::Cdata { .. } => "cdata",
        }
    }

    /// Whether the value is `nil`.
    pub fn is_nil(&self) -> bool {
        matches!(self, Value::Nil)
    }

    /// Lua's `==`: values of different types differ, except a 64-bit
    /// integer cdata and a number with the same value.
    pub(crate) fn raw_equal(&self, other: &Value<'_>) -> bool {
        match (self, other) {
            (Value::Nil, Value::Nil) | (Value::Null, Value::Null) => true,
            (Value::Bool(a), Value::Bool(b)) => a == b,
            (Value::Number(a), Value::Number(b)) => a == b,
            (Value::String(a), Value::String(b)) => a == b,
            (Value::Table(a), Value::Table(b)) => a == b,
            (Value::Function(a), Value::Function(b))
            | (Value::Userdata(a), Value::Userdata(b))
            | (Value::Thread(a), Value::Thread(b)) => a == b,
            (Value::Cdata { id: a, number: na }, Value::Cdata { id: b, number: nb }) => {
                match (na, nb) {
                    (Some(x), Some(y)) => x == y,
                    _ => a == b,
                }
            }
            (
                Value::Cdata {
                    number: Some(x), ..
                },
                Value::Number(y),
            )
            | (
                Value::Number(y),
                Value::Cdata {
                    number: Some(x), ..
                },
            ) => x == y,
            _ => false,
        }
    }
}

/// A key of a Lua table, compared as Lua compares keys: numbers by value,
/// with `-0` the same key as `0`, strings by their bytes, and objects by
/// identity. `nil` and NaN cannot be keys.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(crate) enum Key<'a> {
    Null,
    Bool(bool),
    Number(u64),
    String(&'a [u8]),
    Table(TableId),
    Function(u32),
    Userdata(u32),
    Thread(u32),
    Cdata(u32),
}

impl<'a> Key<'a> {
    pub(crate) fn of(value: Value<'a>) -> Option<Self> {
        Some(match value {
            Value::Nil => return None,
            Value::Number(n) if n.is_nan() => return None,
            Value::Null => Key::Null,
            Value::Bool(b) => Key::Bool(b),
            Value::Number(n) => Key::Number(if n == 0.0 { 0 } else { n.to_bits() }),
            Value::String(s) => Key::String(s),
            Value::Table(t) => Key::Table(t),
            Value::Function(id) => Key::Function(id),
            Value::Userdata(id) => Key::Userdata(id),
            Value::Thread(id) => Key::Thread(id),
            Value::Cdata { id, .. } => Key::Cdata(id),
        })
    }
}

/// Tables with more entries than this get a hash index for lookups.
const INDEX_FROM: usize = 16;

/// A Lua table.
#[derive(Clone, Debug, Default)]
pub struct Table<'a> {
    entries: Vec<(Value<'a>, Value<'a>)>,
    border: usize,
    array_mt: bool,
    /// The number of first entries whose keys are 1, 2, ... in order.
    sequence: usize,
    index: OnceCell<HashMap<Key<'a>, usize>>,
    /// What the `__index` metamethod of the table gives for names that it
    /// does not hold.
    indexed: Vec<(&'a [u8], Value<'a>)>,
}

impl<'a> Table<'a> {
    /// The entries, in the order of `pairs()`.
    pub fn entries(&self) -> &[(Value<'a>, Value<'a>)] {
        &self.entries
    }

    /// What Lua's `#` gives for the table.
    pub fn border(&self) -> usize {
        self.border
    }

    /// Whether the table has `cjson.array_mt` or `cjson.empty_array_mt` as
    /// its metatable, so that lua-cjson encodes it as an array.
    pub fn array_mt(&self) -> bool {
        self.array_mt
    }

    /// The number of entries: `table.nkeys()`.
    pub fn len(&self) -> usize {
        self.entries.len()
    }

    /// Whether the table has no entries.
    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    fn position(&self, key: Key<'_>) -> Option<usize> {
        if self.entries.len() <= INDEX_FROM {
            return self
                .entries
                .iter()
                .position(|(k, _)| Key::of(*k) == Some(key));
        }
        let index = self.index.get_or_init(|| {
            let mut index = HashMap::with_capacity(self.entries.len());
            for (i, (k, _)) in self.entries.iter().enumerate() {
                if let Some(k) = Key::of(*k) {
                    index.entry(k).or_insert(i);
                }
            }
            index
        });
        lookup(index, &key)
    }

    pub(crate) fn get_key(&self, key: Key<'_>) -> Option<Value<'a>> {
        self.position(key).map(|i| self.entries[i].1)
    }

    /// The value of a key, as a raw lookup `rawget(t, key)` gives it.
    pub fn get(&self, key: Value<'_>) -> Option<Value<'a>> {
        self.get_key(Key::of(key)?)
    }

    /// `rawget(t, name)`.
    pub fn get_str(&self, name: &[u8]) -> Option<Value<'a>> {
        self.get_key(Key::String(name))
    }

    /// `t[name]`, as jsonschema reads a property: the entry, or else what
    /// the `__index` metamethod of the table gives, which
    /// [`Doc::push_indexed`] recorded.
    pub fn property(&self, name: &[u8]) -> Option<Value<'a>> {
        self.get_str(name).or_else(|| {
            self.indexed
                .iter()
                .find(|(k, _)| *k == name)
                .map(|(_, v)| *v)
        })
    }

    /// `t[i]`, for an integer `i`.
    pub fn get_int(&self, i: usize) -> Option<Value<'a>> {
        // The array part comes first in pairs(), in order.
        if (1..=self.sequence).contains(&i) {
            return Some(self.entries[i - 1].1);
        }
        if self.sequence == self.entries.len() {
            // Every key is one of 1, 2, ..., sequence.
            return None;
        }
        self.get_key(Key::Number((i as f64).to_bits()))
    }

    fn append(&mut self, key: Value<'a>, value: Value<'a>) {
        if self.sequence == self.entries.len()
            && matches!(key, Value::Number(n) if n == (self.sequence + 1) as f64)
        {
            self.sequence += 1;
        }
        self.entries.push((key, value));
    }

    fn push(&mut self, key: Value<'a>, value: Value<'a>) {
        let Some(k) = Key::of(key) else {
            return;
        };
        if let Some(i) = self.position(k) {
            // As Lua does, a key that is set again keeps its place.
            self.entries[i].1 = value;
            return;
        }
        if let Some(index) = self.index.get_mut() {
            index.insert(k, self.entries.len());
        }
        self.append(key, value);
    }
}

/// A lookup with a key that may live shorter than the keys of the index:
/// the index is covariant in their lifetime.
fn lookup<'k>(index: &HashMap<Key<'k>, usize>, key: &Key<'k>) -> Option<usize> {
    index.get(key).copied()
}

/// A default value that the validator inserted into a table, in the order in
/// which jsonschema inserts it.
#[derive(Clone, Copy, Debug)]
pub struct Insert<'a> {
    /// The table that got the value.
    pub table: TableId,
    /// The key: the name of the property.
    pub key: &'a [u8],
    /// The default, as [`crate::Schema::default_value`] numbers them.
    pub default: usize,
}

/// The tables of a schema, or of a value to validate.
#[derive(Clone, Debug, Default)]
pub struct Doc<'a> {
    tables: Vec<Table<'a>>,
    inserts: Vec<Insert<'a>>,
}

impl<'a> Doc<'a> {
    /// An empty document.
    pub fn new() -> Self {
        Self::default()
    }

    /// Adds an empty table. `border` is what `#` gives for the finished
    /// table, and `array_mt` whether it has the array metatable of
    /// lua-cjson.
    pub fn add_table(&mut self, border: usize, array_mt: bool) -> TableId {
        let id = TableId(u32::try_from(self.tables.len()).expect("fewer than 2^32 tables"));
        self.tables.push(Table {
            entries: Vec::new(),
            border,
            array_mt,
            sequence: 0,
            index: OnceCell::new(),
            indexed: Vec::new(),
        });
        id
    }

    /// Records what the `__index` metamethod of a table gives for a name that
    /// the table does not hold. jsonschema reads properties with `t[name]`,
    /// so `properties`, `required` and `dependencies` see it, but `pairs()`
    /// does not. A `nil` value records nothing.
    pub fn push_indexed(&mut self, table: TableId, name: &'a [u8], value: Value<'a>) {
        if value.is_nil() {
            return;
        }
        self.tables[table.index()].indexed.push((name, value));
    }

    /// Adds an entry to a table that is being built, in the order of
    /// `pairs()`. A `nil` key or value, or a NaN key, adds nothing, as in
    /// Lua.
    pub fn push(&mut self, table: TableId, key: Value<'a>, value: Value<'a>) {
        if value.is_nil() {
            return;
        }
        self.tables[table.index()].push(key, value);
    }

    /// Adds an entry whose key the table does not have yet, such as one that
    /// `pairs()` gives, without looking for it. A `nil` key or value, or a
    /// NaN key, adds nothing, as in Lua.
    pub fn push_new(&mut self, table: TableId, key: Value<'a>, value: Value<'a>) {
        if value.is_nil() || Key::of(key).is_none() {
            return;
        }
        let t = &mut self.tables[table.index()];
        if let Some(index) = t.index.get_mut() {
            if let Some(k) = Key::of(key) {
                index.entry(k).or_insert(t.entries.len());
            }
        }
        t.append(key, value);
    }

    /// A table.
    pub fn table(&self, table: TableId) -> &Table<'a> {
        &self.tables[table.index()]
    }

    /// The number of tables.
    pub fn table_count(&self) -> usize {
        self.tables.len()
    }

    /// The defaults that validation inserted, in order. A default that is a
    /// table was added to the document as new tables, numbered in pre-order
    /// after those that existed: [`Doc::table_count`] before and after an
    /// insert tells which.
    pub fn inserts(&self) -> &[Insert<'a>] {
        &self.inserts
    }

    pub(crate) fn record_insert(&mut self, insert: Insert<'a>) {
        self.inserts.push(insert);
    }

    /// jsonschema's `tablekind()`: 1 for an empty table, 2 for a sequence
    /// whose length is the number of keys, and 0 for any other table.
    pub(crate) fn kind(&self, table: TableId) -> u8 {
        let t = self.table(table);
        if t.border == 0 {
            u8::from(t.entries.is_empty())
        } else if t.entries.len() == t.border {
            2
        } else {
            0
        }
    }
}
