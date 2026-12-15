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

//! Validation, as the code that jsonschema 0.9.13 generates runs it: the
//! keywords of a schema in a fixed order, the first failure returned with
//! the message that jsonschema builds, and defaults inserted into the value
//! as they are met.

use std::collections::hash_map::Entry;
use std::collections::HashMap;

use crate::compile::{
    Additional, Bound, Checks, Compiled, ConstValue, Contains, Count, DefaultValue, Dependency,
    EnumValue, Items, JsonType, Node, NodeId, NumberChecks, ObjectChecks,
};
use crate::lua;
use crate::value::{Doc, Insert, Key, TableId, Value};

/// The deepest nesting of schemas that a validation enters.
pub(crate) const MAX_DEPTH: usize = 250;

type Result = std::result::Result<(), Vec<u8>>;

fn fail(message: &[u8]) -> Result {
    Err(message.to_vec())
}

/// `prefix .. err`.
fn wrap(prefix: &[u8], err: Vec<u8>) -> Vec<u8> {
    let mut message = Vec::with_capacity(prefix.len() + err.len());
    message.extend_from_slice(prefix);
    message.extend_from_slice(&err);
    message
}

/// `"name"`: how jsonschema quotes the name of a property in a message. It
/// writes the name with `%q` into a string literal of the generated code,
/// which reads back as the name itself.
fn quoted(name: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(name.len() + 2);
    out.push(b'"');
    out.extend_from_slice(name);
    out.push(b'"');
    out
}

/// Lua's `a % b`: `a - floor(a / b) * b`.
fn lua_mod(a: f64, b: f64) -> f64 {
    a - (a / b).floor() * b
}

/// Whether a string is a secret reference of APISIX: `$secret://`, or
/// `$env://` in any case.
pub(crate) fn is_secret_ref(s: &[u8]) -> bool {
    s.starts_with(b"$secret://")
        || s.get(..7)
            .is_some_and(|p| p.eq_ignore_ascii_case(b"$env://"))
}

pub(crate) struct Validator<'d, 'a> {
    pub(crate) compiled: &'a Compiled,
    pub(crate) doc: &'d mut Doc<'a>,
    pub(crate) secret_refs: bool,
    pub(crate) depth: usize,
}

impl<'a> Validator<'_, 'a> {
    pub(crate) fn validate(&mut self, node: NodeId, value: Value<'a>) -> Result {
        if self.depth >= MAX_DEPTH {
            return fail(b"the schema nests too deeply for the value");
        }
        self.depth += 1;
        let result = match &self.compiled.nodes[node] {
            Node::Valid => Ok(()),
            Node::Invalid => fail(b"expect false always"),
            Node::Pending => fail(b"the schema is not compiled"),
            Node::Schema(checks) => self.checks(checks, value),
        };
        self.depth -= 1;
        result
    }

    fn kind(&self, value: Value<'a>) -> Option<u8> {
        match value {
            Value::Table(t) => Some(self.doc.kind(t)),
            _ => None,
        }
    }

    fn checks(&mut self, checks: &'a Checks, value: Value<'a>) -> Result {
        // As in the generated code, the kind of a table is read once, before
        // any default is inserted into it.
        let kind = self.kind(value);

        if self.secret_refs && checks.secret_skip {
            if let Value::String(s) = value {
                if is_secret_ref(s) {
                    return Ok(());
                }
            }
        }

        if let Some(types) = &checks.types {
            if !types.list.iter().any(|&t| type_matches(t, value, kind)) {
                let mut message = b"wrong type: ".to_vec();
                message.extend_from_slice(&types.expected);
                message.extend_from_slice(b", got ");
                message.extend_from_slice(value.type_name().as_bytes());
                return Err(message);
            }
        }

        if let Some(object) = &checks.object {
            if let (Value::Table(t), Some(0 | 1)) = (value, kind) {
                self.object(object, t)?;
            }
            if checks.required_empty && kind != Some(1) {
                return fail(b"the input data should be an empty table");
            }
        }

        if let Some(array) = &checks.array {
            match array.early {
                Some(true) => return Ok(()),
                Some(false) => {
                    return if kind == Some(1) {
                        Ok(())
                    } else {
                        fail(b"expect false always")
                    }
                }
                None => {}
            }
            if let (Value::Table(t), Some(1 | 2)) = (value, kind) {
                self.array(array, t)?;
            }
        }

        if let (Some(string), Value::String(s)) = (&checks.string, value) {
            if string.min_length.is_some() || string.max_length.is_some() {
                let c = lua::utf8_len(s) as u64;
                if let Some(min) = &string.min_length {
                    if c < min.limit {
                        let m =
                            format!("string too short, expected at least {}, got {c}", min.text);
                        return Err(m.into_bytes());
                    }
                }
                if let Some(max) = &string.max_length {
                    if c > max.limit {
                        let m = format!("string too long, expected at most {}, got {c}", max.text);
                        return Err(m.into_bytes());
                    }
                }
            }
            if let Some((regex, pattern)) = &string.pattern {
                if !regex.is_match(s) {
                    let mut message = b"failed to match pattern ".to_vec();
                    message.extend_from_slice(pattern);
                    message.extend_from_slice(b" with ");
                    lua::quote(s, &mut message);
                    return Err(message);
                }
            }
        }

        if let (Some(number), Value::Number(n)) = (&checks.number, value) {
            number_checks(number, n)?;
        }

        if let Some(values) = &checks.enumeration {
            if !values.iter().any(|e| self.enum_equal(value, e)) {
                return fail(b"matches none of the enum values");
            }
        }

        for (i, &node) in checks.all_of.iter().enumerate() {
            if let Err(e) = self.validate(node, value) {
                return Err(wrap(format!("allOf {} failed: ", i + 1).as_bytes(), e));
            }
        }

        if let Some(any_of) = &checks.any_of {
            let mut matched = false;
            for &node in &any_of.branches {
                if self.validate(node, value).is_ok() {
                    matched = true;
                    break;
                }
            }
            if !matched {
                return Err(any_of.message.clone());
            }
        }

        if let Some(branches) = &checks.one_of {
            let mut matched = None;
            for (i, &node) in branches.iter().enumerate() {
                if self.validate(node, value).is_ok() {
                    if let Some(first) = matched {
                        let m = format!(
                            "value should match only one schema, but matches both schemas {first} and {}",
                            i + 1
                        );
                        return Err(m.into_bytes());
                    }
                    matched = Some(i + 1);
                }
            }
            if matched.is_none() {
                return fail(b"value should match only one schema, but matches none");
            }
        }

        if let Some(c) = &checks.conditional {
            if self.validate(c.cond, value).is_ok() {
                if let Some(then) = c.then {
                    if self.validate(then, value).is_err() {
                        return fail(b"then clause did not match");
                    }
                }
            } else if let Some(otherwise) = c.otherwise {
                if self.validate(otherwise, value).is_err() {
                    return fail(b"else clause did not match");
                }
            }
        }

        if let Some(not) = checks.not {
            if self.validate(not, value).is_ok() {
                return fail(b"value wasn't supposed to match schema");
            }
        }

        match checks.property_names {
            Some(true) => return Ok(()),
            Some(false) => {
                return if kind == Some(1) {
                    Ok(())
                } else {
                    fail(b"expect false always")
                }
            }
            None => {}
        }

        if let (Some(format), Value::String(s)) = (&checks.format, value) {
            if !format.check(s) {
                let mut message =
                    format!("expect valid {} format but got: ", format.name).into_bytes();
                message.extend_from_slice(s);
                return Err(message);
            }
        }

        if let Some(constant) = &checks.constant {
            if !deep_equal_const(self.doc, value, constant, &mut Vec::new()) {
                return fail(b"failed to check const value");
            }
        }

        match &checks.contains {
            None => {}
            Some(Contains::True) => {
                return if kind == Some(2) {
                    Ok(())
                } else {
                    fail(b"check contains: expect array table")
                }
            }
            Some(Contains::False) => {
                return if kind.is_none() {
                    Ok(())
                } else {
                    fail(b"check contains: expect table")
                }
            }
            Some(Contains::Schema(node)) => {
                if kind == Some(1) {
                    return fail(b"check contains: empty array is invalid");
                }
                // jsonschema calls ipairs() on any value, which raises a Lua
                // error for a value that is not a table: contains does not
                // apply to it, as in JSON Schema.
                if let Value::Table(t) = value {
                    let mut failed = 0;
                    let mut i = 1;
                    while let Some(item) = self.doc.table(t).get_int(i) {
                        if self.validate(*node, item).is_err() {
                            failed += 1;
                        }
                        i += 1;
                    }
                    let len = self.doc.table(t).border();
                    if len > 0 && failed == len {
                        return fail(b"failed to check contains");
                    }
                }
            }
        }

        Ok(())
    }

    fn object(&mut self, object: &'a ObjectChecks, t: TableId) -> Result {
        for property in &object.properties {
            let present = self.doc.table(t).property(&property.name);
            if let Some(v) = present {
                if let Err(e) = self.validate(property.node, v) {
                    let mut prefix = b"property ".to_vec();
                    prefix.extend_from_slice(&quoted(&property.name));
                    prefix.extend_from_slice(b" validation failed: ");
                    return Err(wrap(&prefix, e));
                }
                if let Some(dependency) = &property.dependency {
                    self.dependency(t, &property.name, dependency)?;
                }
            } else if property.required {
                let mut message = b"property ".to_vec();
                message.extend_from_slice(&quoted(&property.name));
                message.extend_from_slice(b" is required");
                return Err(message);
            }
            if present.is_none() {
                if let Some(default) = property.default {
                    self.insert(t, &property.name, default);
                }
            }
        }

        for name in &object.required_rest {
            if self.doc.table(t).property(name).is_none() {
                let mut message = b"property ".to_vec();
                message.extend_from_slice(&quoted(name));
                message.extend_from_slice(b" is required");
                return Err(message);
            }
        }

        for (name, dependency) in &object.dependencies_rest {
            if self.doc.table(t).property(name).is_some() {
                self.dependency(t, name, dependency)?;
            }
        }

        let walk = !object.patterns.is_empty() || object.additional != Additional::Allowed;
        let count = object.min_properties.is_some() || object.max_properties.is_some();
        let mut properties = 0;
        if walk {
            let entries = self.doc.table(t).entries().to_vec();
            for (key, value) in entries {
                let mut matched = false;
                for (regex, pattern, node) in &object.patterns {
                    let subject = match key {
                        Value::String(s) => std::borrow::Cow::Borrowed(s),
                        other => {
                            let mut s = Vec::new();
                            lua::concat(other, &mut s);
                            std::borrow::Cow::Owned(s)
                        }
                    };
                    if regex.is_match(&subject) {
                        if let Err(e) = self.validate(*node, value) {
                            let mut prefix = b"failed to validate ".to_vec();
                            lua::concat(key, &mut prefix);
                            prefix.extend_from_slice(b" (matching ");
                            prefix.extend_from_slice(&quoted(pattern));
                            prefix.extend_from_slice(b"): ");
                            return Err(wrap(&prefix, e));
                        }
                        matched = true;
                    }
                }
                let declared = matches!(key, Value::String(s) if object.names.contains(s));
                if !declared && !matched {
                    match object.additional {
                        Additional::Allowed => {}
                        Additional::Schema(node) => {
                            if let Err(e) = self.validate(node, value) {
                                let mut prefix =
                                    b"failed to validate additional property ".to_vec();
                                lua::concat(key, &mut prefix);
                                prefix.extend_from_slice(b": ");
                                return Err(wrap(&prefix, e));
                            }
                        }
                        Additional::Forbidden => {
                            let mut message = b"additional properties forbidden, found ".to_vec();
                            lua::concat(key, &mut message);
                            return Err(message);
                        }
                    }
                }
                properties += 1;
            }
        } else if count {
            properties = self.doc.table(t).len();
        }
        if let Some(min) = &object.min_properties {
            if (properties as u64) < min.limit {
                let m = format!("expect object to have at least {} properties", min.text);
                return Err(m.into_bytes());
            }
        }
        if let Some(max) = &object.max_properties {
            if (properties as u64) > max.limit {
                let m = format!("expect object to have at most {} properties", max.text);
                return Err(m.into_bytes());
            }
        }
        Ok(())
    }

    fn dependency(&mut self, t: TableId, name: &[u8], dependency: &'a Dependency) -> Result {
        match dependency {
            Dependency::Properties(names) => {
                for required in names {
                    if self.doc.table(t).property(required).is_none() {
                        let mut message = b"property ".to_vec();
                        message.extend_from_slice(&quoted(required));
                        message.extend_from_slice(b" is required when ");
                        message.extend_from_slice(&quoted(name));
                        message.extend_from_slice(b" is set");
                        return Err(message);
                    }
                }
                Ok(())
            }
            Dependency::Schema(node) => self.validate(*node, Value::Table(t)).map_err(|e| {
                let mut prefix = b"failed to validate dependent schema for ".to_vec();
                prefix.extend_from_slice(&quoted(name));
                prefix.extend_from_slice(b": ");
                wrap(&prefix, e)
            }),
        }
    }

    fn array(&mut self, array: &'a crate::compile::ArrayChecks, t: TableId) -> Result {
        let count = |limit: &Count| limit.limit;
        if array.min_items.is_some() || array.max_items.is_some() {
            let items = self.doc.table(t).border() as u64;
            if let Some(min) = &array.min_items {
                if items < count(min) {
                    let m = format!("expect array to have at least {} items", min.text);
                    return Err(m.into_bytes());
                }
            }
            if let Some(max) = &array.max_items {
                if items > count(max) {
                    let m = format!("expect array to have at most {} items", max.text);
                    return Err(m.into_bytes());
                }
            }
        }
        match &array.items {
            Items::None => {}
            Items::Tuple(nodes, additional) => 'tuple: {
                for (i, &node) in nodes.iter().enumerate() {
                    // A missing item ends the check, and skips
                    // additionalItems too.
                    let Some(item) = self.doc.table(t).get_int(i + 1) else {
                        break 'tuple;
                    };
                    if let Err(e) = self.validate(node, item) {
                        return Err(wrap(
                            format!("failed to validate item {}: ", i + 1).as_bytes(),
                            e,
                        ));
                    }
                }
                let n = nodes.len();
                match additional {
                    Additional::Allowed => {}
                    Additional::Forbidden => {
                        if self.doc.table(t).get_int(n + 1).is_some() {
                            return fail(b"found unexpected extra items in array");
                        }
                    }
                    Additional::Schema(node) => {
                        let border = self.doc.table(t).border();
                        for i in n + 1..=border {
                            let item = self.doc.table(t).get_int(i).unwrap_or(Value::Nil);
                            if let Err(e) = self.validate(*node, item) {
                                let prefix = format!("failed to validate additional item {i}: ");
                                return Err(wrap(prefix.as_bytes(), e));
                            }
                        }
                    }
                }
            }
            Items::List(node) => {
                let mut i = 1;
                while let Some(item) = self.doc.table(t).get_int(i) {
                    if let Err(e) = self.validate(*node, item) {
                        return Err(wrap(format!("failed to validate item {i}: ").as_bytes(), e));
                    }
                    i += 1;
                }
            }
        }
        if array.unique {
            if let Some((a, b)) = self.duplicate(t) {
                let m = format!("expected unique items but items {a} and {b} are equal");
                return Err(m.into_bytes());
            }
        }
        Ok(())
    }

    /// `unique_item_in_array()`: the positions of two equal items, if any.
    /// Items that are not tables are compared as table keys, and the first
    /// one met again is reported; tables are then compared with each other,
    /// pairwise, by their contents, and a table is at the position where it
    /// was met last.
    fn duplicate(&self, t: TableId) -> Option<(usize, usize)> {
        let table = self.doc.table(t);
        let items: Vec<Value<'a>> = (1..).map_while(|i| table.get_int(i)).collect();
        let mut tables = Vec::new();
        let mut last: HashMap<TableId, usize> = HashMap::new();
        for (i, item) in items.iter().enumerate() {
            if let Value::Table(id) = item {
                tables.push(*id);
                last.insert(*id, i + 1);
            }
        }
        if let Some(found) = duplicate_scalars(&items) {
            return Some(found);
        }
        for (x, &a) in tables.iter().enumerate() {
            for &b in &tables[x + 1..] {
                if deep_equal(self.doc, Value::Table(a), Value::Table(b), &mut Vec::new()) {
                    return Some((last[&a], last[&b]));
                }
            }
        }
        None
    }

    fn enum_equal(&self, value: Value<'a>, candidate: &EnumValue) -> bool {
        match candidate {
            EnumValue::Number(n) => value.raw_equal(&Value::Number(*n)),
            EnumValue::Bool(b) => matches!(value, Value::Bool(v) if v == *b),
            EnumValue::String(s) => matches!(value, Value::String(v) if v == &**s),
            EnumValue::Table(c) => deep_equal_const(self.doc, value, c, &mut Vec::new()),
        }
    }

    /// Inserts a copy of a default, as `p1[prop] = <constructor>` does.
    fn insert(&mut self, t: TableId, name: &'a [u8], default: usize) {
        self.doc.record_insert(Insert {
            table: t,
            key: name,
            default,
        });
        let value = self.materialize(&self.compiled.defaults[default]);
        self.doc.push(t, Value::String(name), value);
    }

    fn materialize(&mut self, default: &'a DefaultValue) -> Value<'a> {
        match default {
            DefaultValue::Bool(b) => Value::Bool(*b),
            DefaultValue::Number(n) => Value::Number(*n),
            DefaultValue::String(s) => Value::String(s),
            DefaultValue::Table { entries, border } => {
                let t = self.doc.add_table(*border, false);
                for (k, v) in entries {
                    let k = self.materialize(k);
                    let v = self.materialize(v);
                    self.doc.push(t, k, v);
                }
                Value::Table(t)
            }
        }
    }
}

/// The first item that is not a table and equals an earlier one, as a key
/// of a Lua table, with the position of that earlier one.
fn duplicate_scalars(items: &[Value<'_>]) -> Option<(usize, usize)> {
    // Integers in a small range, such as ports or status codes, take a slot
    // for each value, without hashing.
    const EXACT: f64 = 9_007_199_254_740_992.0;
    let (mut min, mut max, mut integers) = (f64::INFINITY, f64::NEG_INFINITY, true);
    for item in items {
        match *item {
            Value::Table(_) => {}
            Value::Number(x) if x.fract() == 0.0 && x.abs() < EXACT => {
                min = min.min(x);
                max = max.max(x);
            }
            _ => {
                integers = false;
                break;
            }
        }
    }
    if integers && (min > max || max - min <= (4 * items.len() + 1024) as f64) {
        // No slot when every item is a table.
        let slots = if min > max {
            0
        } else {
            (max - min) as usize + 1
        };
        let mut first = vec![0usize; slots];
        for (i, item) in items.iter().enumerate() {
            if let Value::Number(x) = *item {
                let slot = &mut first[(x - min) as usize];
                if *slot != 0 {
                    return Some((*slot, i + 1));
                }
                *slot = i + 1;
            }
        }
        return None;
    }
    let mut seen: HashMap<Key<'_>, usize> = HashMap::with_capacity(items.len());
    for (i, item) in items.iter().enumerate() {
        if matches!(item, Value::Table(_)) {
            continue;
        }
        // NaN is not a key: Lua raises an error on it.
        if let Some(key) = Key::of(*item) {
            match seen.entry(key) {
                Entry::Occupied(first) => return Some((*first.get(), i + 1)),
                Entry::Vacant(slot) => {
                    slot.insert(i + 1);
                }
            }
        }
    }
    None
}

fn type_matches(ty: JsonType, value: Value<'_>, kind: Option<u8>) -> bool {
    match ty {
        JsonType::Object => matches!(kind, Some(0 | 1)),
        JsonType::Array => matches!(kind, Some(1 | 2)),
        JsonType::Table => kind.is_some(),
        JsonType::Integer => match value {
            Value::Number(n)
            | Value::Cdata {
                number: Some(n), ..
            } => lua_mod(n, 1.0) == 0.0,
            _ => false,
        },
        JsonType::Number => matches!(value, Value::Number(_)),
        JsonType::String => matches!(value, Value::String(_)),
        JsonType::Boolean => matches!(value, Value::Bool(_)),
        JsonType::Null => matches!(value, Value::Null),
        JsonType::Function => matches!(value, Value::Function(_)),
    }
}

fn number_checks(number: &NumberChecks, n: f64) -> Result {
    let range = |bound: &Option<Bound>, fails: fn(f64, f64) -> bool, words: &str| match bound {
        Some(bound) if fails(n, bound.value) => {
            let m = format!("expected {} to be {words} {}", lua::number(n), bound.text);
            Err(m.into_bytes())
        }
        _ => Ok(()),
    };
    if number.minimum_exclusive {
        range(&number.minimum, |n, l| n <= l, "greater than")?;
    } else {
        range(&number.minimum, |n, l| n < l, "at least")?;
    }
    range(&number.exclusive_minimum, |n, l| n <= l, "greater than")?;
    if number.maximum_exclusive {
        range(&number.maximum, |n, l| n >= l, "smaller than")?;
    } else {
        range(&number.maximum, |n, l| n > l, "at most")?;
    }
    range(&number.exclusive_maximum, |n, l| n >= l, "smaller than")?;
    if let Some(multiple) = &number.multiple_of {
        if !is_multiple(n, multiple.divisor) {
            let m = format!(
                "expected {} to be a multiple of {}",
                lua::number(n),
                multiple.text
            );
            return Err(m.into_bytes());
        }
    }
    Ok(())
}

/// The digits and the exponent of the shortest decimal number that reads
/// back as `x`, a finite number greater than 0: `x` is `digits * 10^exp`.
fn decimal(x: f64) -> (u64, i32) {
    let written = format!("{x:e}");
    let (mantissa, exp) = written.split_once('e').unwrap_or((&written, "0"));
    let exp: i32 = exp.parse().unwrap_or(0);
    let (int, frac) = mantissa.split_once('.').unwrap_or((mantissa, ""));
    // At most 17 significant digits: a u64 holds them.
    let digits = format!("{int}{frac}").parse().unwrap_or(0);
    (digits, exp - frac.len() as i32)
}

/// Whether `n` is a multiple of `m`, a finite number greater than 0, as
/// JSON Schema defines it: `n / m` is an integer. JSON numbers are decimal,
/// so a number that is not an integer is the shortest decimal number that
/// reads back as it: 0.3 is a multiple of 0.1, though `0.3 / 0.1` gives
/// 2.9999999999999996.
pub(crate) fn is_multiple(n: f64, m: f64) -> bool {
    if n == 0.0 {
        return true;
    }
    if !n.is_finite() {
        return false;
    }
    if n.fract() == 0.0 && m.fract() == 0.0 {
        // The remainder of two integers is exact.
        return n % m == 0.0;
    }
    let (a, p) = decimal(n.abs());
    let (b, q) = decimal(m);
    let (a, b) = (u128::from(a), u128::from(b));
    if p >= q {
        // n / m = a * 10^(p - q) / b: b divides a * 10^(p - q). Both are
        // below 10^17, so the products below stay under 10^34.
        let (mut rest, mut power, mut exp) = (a % b, 10 % b, p - q);
        while exp > 0 {
            if exp & 1 == 1 {
                rest = rest * power % b;
            }
            power = power * power % b;
            exp >>= 1;
        }
        rest == 0
    } else {
        // n / m = a / (b * 10^(q - p)): a, below 10^17, is a multiple of
        // b * 10^(q - p).
        u32::try_from(q - p)
            .ok()
            .and_then(|e| 10u128.checked_pow(e))
            .and_then(|power| b.checked_mul(power))
            .is_some_and(|d| a % d == 0)
    }
}

/// `deepeq()` of two values of a document. `seen` pairs the tables already
/// entered, so that cyclic tables end, as jsonschema's `avoid_loops` does.
pub(crate) fn deep_equal(
    doc: &Doc<'_>,
    a: Value<'_>,
    b: Value<'_>,
    seen: &mut Vec<(TableId, TableId)>,
) -> bool {
    if a.type_name() != b.type_name() {
        return false;
    }
    let (Value::Table(x), Value::Table(y)) = (a, b) else {
        return a.raw_equal(&b);
    };
    if let Some((_, other)) = seen.iter().find(|(t, _)| *t == x) {
        return *other == y;
    }
    seen.push((x, y));
    let (tx, ty) = (doc.table(x), doc.table(y));
    if tx.len() != ty.len() {
        return false;
    }
    tx.entries().iter().all(|(k, v)| match ty.get(*k) {
        Some(w) if !matches!(k, Value::Table(_)) => deep_equal(doc, *v, w, seen),
        // A table key matches an equal table key of the other table.
        _ => {
            matches!(k, Value::Table(_))
                && ty.entries().iter().any(|(k2, w)| {
                    matches!(k2, Value::Table(_))
                        && deep_equal(doc, *k, *k2, seen)
                        && deep_equal(doc, *v, *w, seen)
                })
        }
    })
}

/// `deepeq()` of a value and a constant of the schema.
pub(crate) fn deep_equal_const(
    doc: &Doc<'_>,
    value: Value<'_>,
    constant: &ConstValue,
    seen: &mut Vec<(TableId, *const ConstValue)>,
) -> bool {
    if value.type_name() != constant.type_name() {
        return false;
    }
    match (value, constant) {
        (Value::Null, ConstValue::Null) => true,
        (Value::Bool(a), ConstValue::Bool(b)) => a == *b,
        (Value::Number(a), ConstValue::Number(b)) => a == *b,
        (Value::String(a), ConstValue::String(b)) => a == &**b,
        (Value::Table(t), ConstValue::Table(entries)) => {
            if let Some((_, other)) = seen.iter().find(|(x, _)| *x == t) {
                return std::ptr::eq(*other, constant);
            }
            seen.push((t, constant));
            let table = doc.table(t);
            if table.len() != entries.len() {
                return false;
            }
            entries.iter().all(|(k, c)| {
                let key = match k {
                    ConstValue::Null => Value::Null,
                    ConstValue::Bool(b) => Value::Bool(*b),
                    ConstValue::Number(n) => Value::Number(*n),
                    ConstValue::String(s) => Value::String(s),
                    // Tables and objects of the schema are not keys of a
                    // value.
                    _ => return false,
                };
                table
                    .get(key)
                    .is_some_and(|v| deep_equal_const(doc, v, c, seen))
            })
        }
        // Functions, userdata and threads of the schema are not those of the
        // value.
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn multiples_are_decimal() {
        for (n, m, multiple) in [
            (10.0, 2.0, true),
            (7.0, 2.0, false),
            (-10.0, 2.0, true),
            (0.0, 0.3, true),
            (4.5, 1.5, true),
            (35.0, 1.5, false),
            (0.0075, 0.0001, true),
            (0.00751, 0.0001, false),
            (0.3, 0.1, true),
            (0.30000000000000004, 0.1, false),
            (19.99, 0.01, true),
            (1e308, 0.5, true),
            (1e308, 0.123456789, false),
            (12391239123.0, 1e-8, true),
            (2.5, 2.0, false),
            (1e-300, 1e300, false),
            (1e300, 1e-300, true),
            (9007199254740993.0, 3.0, false),
            (f64::INFINITY, 2.0, false),
            (f64::NAN, 2.0, false),
        ] {
            assert_eq!(is_multiple(n, m), multiple, "{n} / {m}");
        }
    }
}
