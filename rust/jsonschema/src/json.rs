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

//! Lua values from JSON text, as lua-cjson decodes it in APISIX: an array
//! is a sequence, and an object is a table with string keys, in the order
//! of the text. `null` is `cjson.null`, and numbers are doubles.
//!
//! An object with a `"__lua"` member stands for a Lua value that JSON text
//! cannot hold, for the tests that compare with jsonschema 0.9.13:
//!
//! - `{"__lua": "nil"}`, `{"__lua": "nan"}`, `{"__lua": "inf"}` and
//!   `{"__lua": "-inf"}`;
//! - `{"__lua": "bytes", "hex": "ff00"}`: a string that is not UTF-8;
//! - `{"__lua": "table", "entries": [[key, value], ...], "border": n,
//!   "array_mt": false, "label": "t1"}`: a table with any keys, in the order
//!   of `pairs()`, where `border` is what `#` gives; `array_mt` and `label`
//!   are optional;
//! - `{"__lua": "ref", "label": "t1"}`: the table labeled `t1`, which may
//!   contain this reference;
//! - `{"__lua": "function", "id": 1}`, and the same for `"userdata"` and
//!   `"thread"`, and `{"__lua": "cdata", "id": 1, "number": 5}`, where
//!   `number` is what `tonumber()` gives, or `null`.

use std::collections::HashMap;
use std::fmt;

use serde::de::{self, DeserializeSeed, Deserializer, MapAccess, SeqAccess, Visitor};

use crate::value::{Doc, TableId, Value};

/// A JSON value, with the members of objects in the order of the text.
#[derive(Clone, Debug, PartialEq)]
pub enum Json {
    /// `null`.
    Null,
    /// A boolean.
    Bool(bool),
    /// A number.
    Number(f64),
    /// A string.
    String(String),
    /// A string that is not UTF-8, written as `{"__lua": "bytes", "hex": ...}`.
    Bytes(Vec<u8>),
    /// An array.
    Array(Vec<Json>),
    /// An object, with its members in order.
    Object(Vec<(String, Json)>),
}

impl Json {
    /// Parses JSON text. Numbers are read as the nearest double.
    pub fn parse(text: &str) -> Result<Json, serde_json::Error> {
        let mut de = serde_json::Deserializer::from_str(text);
        let json = JsonSeed.deserialize(&mut de)?;
        de.end()?;
        Ok(json)
    }

    /// The member `name` of an object.
    pub fn get(&self, name: &str) -> Option<&Json> {
        match self {
            Json::Object(members) => members.iter().find(|(k, _)| k == name).map(|(_, v)| v),
            _ => None,
        }
    }

    /// The string, if this is one.
    pub fn as_str(&self) -> Option<&str> {
        match self {
            Json::String(s) => Some(s),
            _ => None,
        }
    }

    /// The elements, if this is an array.
    pub fn as_array(&self) -> Option<&[Json]> {
        match self {
            Json::Array(items) => Some(items),
            _ => None,
        }
    }

    /// The number, if this is one.
    pub fn as_f64(&self) -> Option<f64> {
        match self {
            Json::Number(n) => Some(*n),
            _ => None,
        }
    }

    /// The boolean, if this is one.
    pub fn as_bool(&self) -> Option<bool> {
        match self {
            Json::Bool(b) => Some(*b),
            _ => None,
        }
    }
}

struct JsonSeed;

impl<'de> DeserializeSeed<'de> for JsonSeed {
    type Value = Json;

    fn deserialize<D: Deserializer<'de>>(self, deserializer: D) -> Result<Json, D::Error> {
        deserializer.deserialize_any(JsonVisitor)
    }
}

struct JsonVisitor;

impl<'de> Visitor<'de> for JsonVisitor {
    type Value = Json;

    fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("a JSON value")
    }

    fn visit_unit<E>(self) -> Result<Json, E> {
        Ok(Json::Null)
    }

    fn visit_bool<E>(self, b: bool) -> Result<Json, E> {
        Ok(Json::Bool(b))
    }

    fn visit_i64<E>(self, n: i64) -> Result<Json, E> {
        Ok(Json::Number(n as f64))
    }

    fn visit_u64<E>(self, n: u64) -> Result<Json, E> {
        Ok(Json::Number(n as f64))
    }

    fn visit_f64<E>(self, n: f64) -> Result<Json, E> {
        Ok(Json::Number(n))
    }

    fn visit_str<E>(self, s: &str) -> Result<Json, E> {
        Ok(Json::String(s.to_owned()))
    }

    fn visit_string<E>(self, s: String) -> Result<Json, E> {
        Ok(Json::String(s))
    }

    fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Json, A::Error> {
        let mut items = Vec::new();
        while let Some(item) = seq.next_element_seed(JsonSeed)? {
            items.push(item);
        }
        Ok(Json::Array(items))
    }

    fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Json, A::Error> {
        let mut members: Vec<(String, Json)> = Vec::new();
        while let Some(key) = map.next_key::<String>()? {
            let value = map.next_value_seed(JsonSeed)?;
            // A repeated member keeps its place, as a key set again in a
            // Lua table does, and takes the last value.
            match members.iter_mut().find(|(k, _)| *k == key) {
                Some(member) => member.1 = value,
                None => members.push((key, value)),
            }
        }
        let object = Json::Object(members);
        if object.get("__lua").and_then(Json::as_str) == Some("bytes") {
            let hex = object.get("hex").and_then(Json::as_str).unwrap_or_default();
            return Ok(Json::Bytes(decode_hex(hex)));
        }
        Ok(object)
    }
}

/// How [`Doc::add_json`] reads JSON arrays.
#[derive(Clone, Copy, Debug, Default)]
pub struct JsonOptions {
    /// Whether arrays get the array metatable of lua-cjson, as with
    /// `cjson.decode_array_with_array_mt(true)`, which APISIX sets.
    pub array_mt: bool,
}

fn decode_hex(hex: &str) -> Vec<u8> {
    hex.as_bytes()
        .chunks(2)
        .filter_map(|pair| u8::from_str_radix(std::str::from_utf8(pair).ok()?, 16).ok())
        .collect()
}

struct Builder<'j, 'a> {
    doc: &'j mut Doc<'a>,
    options: JsonOptions,
    labels: HashMap<&'a str, TableId>,
}

impl<'a> Doc<'a> {
    /// Adds a value from JSON, as lua-cjson decodes it, and returns it.
    pub fn add_json(&mut self, json: &'a Json, options: JsonOptions) -> Value<'a> {
        let mut builder = Builder {
            doc: self,
            options,
            labels: HashMap::new(),
        };
        builder.value(json)
    }
}

impl<'a> Builder<'_, 'a> {
    fn value(&mut self, json: &'a Json) -> Value<'a> {
        match json {
            Json::Null => Value::Null,
            Json::Bool(b) => Value::Bool(*b),
            Json::Number(n) => Value::Number(*n),
            Json::String(s) => Value::String(s.as_bytes()),
            Json::Bytes(s) => Value::String(s),
            Json::Array(items) => {
                let t = self.doc.add_table(items.len(), self.options.array_mt);
                for (i, item) in items.iter().enumerate() {
                    let v = self.value(item);
                    self.doc.push(t, Value::Number((i + 1) as f64), v);
                }
                Value::Table(t)
            }
            Json::Object(members) => {
                if let Some(Json::String(tag)) = json.get("__lua") {
                    return self.tagged(tag, json);
                }
                let t = self.doc.add_table(0, false);
                for (k, v) in members {
                    let v = self.value(v);
                    self.doc.push(t, Value::String(k.as_bytes()), v);
                }
                Value::Table(t)
            }
        }
    }

    fn id(json: &Json) -> u32 {
        json.get("id").and_then(Json::as_f64).unwrap_or_default() as u32
    }

    fn tagged(&mut self, tag: &str, json: &'a Json) -> Value<'a> {
        match tag {
            "nil" => Value::Nil,
            "nan" => Value::Number(f64::NAN),
            "inf" => Value::Number(f64::INFINITY),
            "-inf" => Value::Number(f64::NEG_INFINITY),
            "table" => {
                let border = json
                    .get("border")
                    .and_then(Json::as_f64)
                    .unwrap_or_default() as usize;
                let array_mt = json
                    .get("array_mt")
                    .and_then(Json::as_bool)
                    .unwrap_or_default();
                let t = self.doc.add_table(border, array_mt);
                if let Some(label) = json.get("label").and_then(Json::as_str) {
                    self.labels.insert(label, t);
                }
                for entry in json
                    .get("entries")
                    .and_then(Json::as_array)
                    .unwrap_or_default()
                {
                    if let Some([k, v]) = entry.as_array() {
                        let k = self.value(k);
                        let v = self.value(v);
                        self.doc.push(t, k, v);
                    }
                }
                Value::Table(t)
            }
            "ref" => {
                let label = json.get("label").and_then(Json::as_str).unwrap_or_default();
                self.labels
                    .get(label)
                    .map_or(Value::Nil, |t| Value::Table(*t))
            }
            "function" => Value::Function(Self::id(json)),
            "userdata" => Value::Userdata(Self::id(json)),
            "thread" => Value::Thread(Self::id(json)),
            "cdata" => Value::Cdata {
                id: Self::id(json),
                number: json.get("number").and_then(Json::as_f64),
            },
            _ => Value::Nil,
        }
    }
}

impl<'de> de::Deserialize<'de> for Json {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Json, D::Error> {
        JsonSeed.deserialize(deserializer)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_the_order_and_lua_semantics() {
        let json =
            Json::parse(r#"{"b": 1, "a": [true, null, "x"], "b": 2, "e": [], "o": {}}"#).unwrap();
        let mut doc = Doc::new();
        let v = doc.add_json(&json, JsonOptions { array_mt: true });
        let Value::Table(t) = v else { panic!() };
        let keys: Vec<_> = doc
            .table(t)
            .entries()
            .iter()
            .map(|(k, _)| match k {
                Value::String(s) => std::str::from_utf8(s).unwrap(),
                _ => panic!(),
            })
            .collect();
        assert_eq!(keys, ["b", "a", "e", "o"]);
        assert!(matches!(doc.table(t).get_str(b"b"), Some(Value::Number(n)) if n == 2.0));
        let Some(Value::Table(a)) = doc.table(t).get_str(b"a") else {
            panic!()
        };
        assert_eq!(doc.table(a).border(), 3);
        assert!(matches!(doc.table(a).get_int(2), Some(Value::Null)));
        let Some(Value::Table(e)) = doc.table(t).get_str(b"e") else {
            panic!()
        };
        let Some(Value::Table(o)) = doc.table(t).get_str(b"o") else {
            panic!()
        };
        assert!(doc.table(e).array_mt() && !doc.table(o).array_mt());
        assert_eq!(
            (doc.kind(e), doc.kind(o), doc.kind(a), doc.kind(t)),
            (1, 1, 2, 0)
        );
    }

    #[test]
    fn reads_lua_values() {
        let json = Json::parse(
            r#"{"__lua": "table", "label": "t", "border": 1, "entries": [
                [1, {"__lua": "bytes", "hex": "ff00"}],
                ["self", {"__lua": "ref", "label": "t"}],
                [true, {"__lua": "cdata", "id": 3, "number": 7}]]}"#,
        )
        .unwrap();
        let mut doc = Doc::new();
        let Value::Table(t) = doc.add_json(&json, JsonOptions::default()) else {
            panic!()
        };
        let table = doc.table(t);
        assert!(matches!(table.get_int(1), Some(Value::String(b"\xff\0"))));
        assert!(matches!(table.get_str(b"self"), Some(Value::Table(s)) if s == t));
        assert!(matches!(
            table.get(Value::Bool(true)),
            Some(Value::Cdata { id: 3, number: Some(n) }) if n == 7.0
        ));
        assert_eq!(doc.kind(t), 0);
    }
}
