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

//! The values of variables, and the contexts that provide them.

use std::borrow::Cow;
use std::collections::HashMap;
use std::hash::BuildHasher;

use apisix_luacompat::lua;

/// The value of a variable: a Lua value of APISIX 3.x.
///
/// Strings are bytes, because the variables of a request need not be valid
/// UTF-8. No operator reads the contents of an object, and `has` is the only
/// one that reads the elements of an array.
#[derive(Clone, Debug, PartialEq)]
pub enum Value<'a> {
    /// JSON `null` (`ngx.null` in Lua). It is a value: a variable that is
    /// not set is `None` in [`Context::get`].
    Null,
    /// A boolean.
    Bool(bool),
    /// A number.
    Number(f64),
    /// A string.
    String(Cow<'a, [u8]>),
    /// An array: a Lua table with a sequence.
    Array(Vec<Value<'a>>),
    /// An object: a Lua table without a sequence.
    Object,
}

impl Value<'_> {
    /// The JSON type of the value.
    pub fn type_name(&self) -> &'static str {
        match self {
            Value::Null => "null",
            Value::Bool(_) => "boolean",
            Value::Number(_) => "number",
            Value::String(_) => "string",
            Value::Array(_) => "array",
            Value::Object => "object",
        }
    }

    /// A value that borrows from this one.
    pub fn reborrow(&self) -> Value<'_> {
        match self {
            Value::Null => Value::Null,
            Value::Bool(b) => Value::Bool(*b),
            Value::Number(n) => Value::Number(*n),
            Value::String(s) => Value::String(Cow::Borrowed(s)),
            Value::Array(values) => Value::Array(values.iter().map(Value::reborrow).collect()),
            Value::Object => Value::Object,
        }
    }

    /// A value that owns its strings.
    pub fn into_owned(self) -> Value<'static> {
        match self {
            Value::Null => Value::Null,
            Value::Bool(b) => Value::Bool(b),
            Value::Number(n) => Value::Number(n),
            Value::String(s) => Value::String(Cow::Owned(s.into_owned())),
            Value::Array(values) => {
                Value::Array(values.into_iter().map(Value::into_owned).collect())
            }
            Value::Object => Value::Object,
        }
    }
}

impl<'a> From<&'a str> for Value<'a> {
    fn from(s: &'a str) -> Self {
        Value::String(Cow::Borrowed(s.as_bytes()))
    }
}

impl<'a> From<&'a [u8]> for Value<'a> {
    fn from(s: &'a [u8]) -> Self {
        Value::String(Cow::Borrowed(s))
    }
}

impl From<String> for Value<'_> {
    fn from(s: String) -> Self {
        Value::String(Cow::Owned(s.into_bytes()))
    }
}

impl From<Vec<u8>> for Value<'_> {
    fn from(s: Vec<u8>) -> Self {
        Value::String(Cow::Owned(s))
    }
}

impl From<bool> for Value<'_> {
    fn from(b: bool) -> Self {
        Value::Bool(b)
    }
}

impl From<f64> for Value<'_> {
    fn from(n: f64) -> Self {
        Value::Number(n)
    }
}

/// A JSON number as a Lua number.
pub(super) fn json_number(n: &serde_json::Number) -> f64 {
    n.as_f64()
        .or_else(|| lua::tonumber(n.to_string().as_bytes()))
        .unwrap_or(f64::NAN)
}

impl<'a> From<&'a serde_json::Value> for Value<'a> {
    fn from(value: &'a serde_json::Value) -> Self {
        match value {
            serde_json::Value::Null => Value::Null,
            serde_json::Value::Bool(b) => Value::Bool(*b),
            serde_json::Value::Number(n) => Value::Number(json_number(n)),
            serde_json::Value::String(s) => Value::from(s.as_str()),
            serde_json::Value::Array(values) => {
                Value::Array(values.iter().map(Value::from).collect())
            }
            serde_json::Value::Object(_) => Value::Object,
        }
    }
}

/// The variables that an expression reads, such as those of the current
/// request.
///
/// [`Expr::eval`](super::Expr::eval) calls [`get`](Context::get) only for
/// the conditions that it evaluates, so a variable that is expensive to
/// compute is computed only when a rule needs it.
pub trait Context {
    /// The value of the variable `name`, or `None` if it is not set (`nil`
    /// in Lua).
    fn get(&self, name: &str) -> Option<Value<'_>>;
}

impl Context for serde_json::Map<String, serde_json::Value> {
    fn get(&self, name: &str) -> Option<Value<'_>> {
        serde_json::Map::get(self, name).map(Value::from)
    }
}

/// A JSON object provides its members; any other JSON value provides none.
impl Context for serde_json::Value {
    fn get(&self, name: &str) -> Option<Value<'_>> {
        self.as_object().and_then(|map| Context::get(map, name))
    }
}

impl<S: BuildHasher> Context for HashMap<String, Value<'_>, S> {
    fn get(&self, name: &str) -> Option<Value<'_>> {
        HashMap::get(self, name).map(Value::reborrow)
    }
}

impl<S: BuildHasher> Context for HashMap<&str, Value<'_>, S> {
    fn get(&self, name: &str) -> Option<Value<'_>> {
        HashMap::get(self, name).map(Value::reborrow)
    }
}
