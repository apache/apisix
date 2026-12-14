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

//! The JSON Schema validation of Apache APISIX: the schemas of plugins,
//! routes and the other resources, and those that plugins such as
//! `request-validation` take from their configuration.
//!
//! A schema and the values it checks are Lua values, held in a [`Doc`]:
//! APISIX passes them from Lua, and [`Json`] reads them from JSON text, as
//! lua-cjson decodes it. A schema is compiled once, and then validates
//! values. Validation can insert the defaults of the schema into the value.
//!
//! ```
//! use apisix_jsonschema::{Doc, Json, JsonOptions, Options, Schema};
//!
//! let schema = Json::parse(r#"{
//!     "type": "object",
//!     "properties": {
//!         "policy": {"type": "string", "default": "local"},
//!         "count": {"type": "integer", "minimum": 1}
//!     },
//!     "required": ["count"]
//! }"#).unwrap();
//! let mut doc = Doc::new();
//! let schema = doc.add_json(&schema, JsonOptions::default());
//! let schema = Schema::compile(&doc, schema, Options::default()).unwrap();
//!
//! let conf = Json::parse(r#"{"count": 0}"#).unwrap();
//! let mut doc = Doc::new();
//! let conf = doc.add_json(&conf, JsonOptions::default());
//! let err = schema.validate(&mut doc, conf).unwrap_err();
//! assert_eq!(
//!     err.to_string(),
//!     r#"property "count" validation failed: expected 0 to be at least 1"#
//! );
//! // Properties are checked in order, and defaults inserted as they are
//! // met, even when the value then fails.
//! assert_eq!(doc.inserts().len(), 1);
//! ```
//!
//! # Compatibility
//!
//! Validation gives the results and the messages of jsonschema 0.9.13, the
//! Lua library of APISIX 3.21.0, and inserts the same defaults:
//!
//! - The keywords of drafts 4, 6 and 7 are read the same way in every
//!   schema; `$schema` is ignored. The keywords are checked in the order of
//!   jsonschema, and the first failure is returned, with the names of the
//!   properties and the positions of the items that lead to it.
//!   `properties`, `patternProperties` and `dependencies` are checked in the
//!   order of `pairs()` of the schema, and the properties of a value in the
//!   order of `pairs()` of the value, which [`Doc`] keeps.
//! - Lua does not tell an empty array from an empty object: an empty table
//!   is both. A table is an array when it is a sequence, and an object
//!   otherwise. `required` and `minProperties` apply to an empty array, and
//!   `required: []` means an empty table. The types `table` and `function`
//!   are those of Lua.
//! - A property that is missing and not required gets the `default` of its
//!   schema, when it is a number, a string, a boolean or a table, as soon as
//!   the property is checked: defaults are inserted by every subschema that
//!   jsonschema checks, including the branches of `anyOf`, `oneOf` and
//!   `if` that do not match, and those of a value that then fails. Numbers
//!   of the schema keep the 14 significant digits with which jsonschema
//!   writes them into the code that it generates.
//! - `items`, `propertyNames` and `contains` that are `true` or `false`
//!   end the checks of their schema, and `propertyNames` that is a schema
//!   is ignored. `format` checks `email`, `ipv4`, `ipv6`, `hostname`,
//!   `uuid`, `date`, `date-time` and `uri`, as jsonschema does, and no
//!   other format.
//! - `$ref` refers to a part of the same schema, by a JSON pointer or a
//!   location-independent identifier. External schemas are not fetched.
//! - [`Options::secret_refs`] skips the checks of a string that is a secret
//!   reference of APISIX, `$secret://` or `$env://`, where the schema has no
//!   `type` or the type `string`, as `core.schema` of APISIX 3.21.0 does
//!   with the `skip_validation` hook of jsonschema.
//!
//! This library differs from APISIX 3.21.0 where 3.21.0 depends on
//! backtracking, on memory addresses or on errors at run time:
//!
//! - A pattern is compiled with the schema, as `ngx.re.find()` reads it:
//!   PCRE without the UTF-8 option. One that PCRE rejects, or that needs
//!   backtracking or a feature that the linear-time engine does not have,
//!   such as a lookaround assertion or a back reference, makes the schema
//!   invalid; 3.21.0 accepts the schema, and the pattern never matches.
//! - Where jsonschema raises a Lua error while it validates, the result is
//!   that of JSON Schema: a boolean `exclusiveMinimum` or
//!   `exclusiveMaximum` of draft 4 makes `minimum` or `maximum` exclusive,
//!   and `contains` does not apply to a value that is not a table. Where
//!   JSON Schema has no answer, the value fails, with a message.
//! - Where jsonschema raises a Lua error while it compiles a schema, because
//!   of a property name that looks like a number or holds `%`, a draft 4
//!   `id` that is a fragment, a pattern with `]]`, or a cyclic table, the
//!   schema compiles here.
//! - jsonschema writes the numbers of keywords into the Lua code that it
//!   generates, so a number given as a string works there: a count, such
//!   as `minLength`, read as `tonumber()` reads it, and a bound or
//!   `multipleOf`, read as a number literal of Lua. Such strings work here
//!   too. Any other value of the wrong type makes the schema invalid, where
//!   jsonschema writes it into its code as code: the code then fails to
//!   compile, raises an error, or does what the string says.
//! - When several required properties that are not in `properties` are
//!   missing, the first one of `required` is reported; 3.21.0 reports the
//!   first in the order of an internal table.
//! - Values are read as `rawget()` and `pairs()` read them. jsonschema reads
//!   properties with `t[name]`, and so with the `__index` metamethod of a
//!   table: `properties`, `required` and `dependencies` also read what
//!   [`Doc::push_indexed`] records for the names of
//!   [`Schema::property_names`]. Items are read without `__index`.
//! - Schemas nest at most 200 levels deep, and validation goes at most 250
//!   levels deep, so a value nested deeper under a recursive schema fails.

#![forbid(unsafe_code)]
#![warn(missing_docs)]

mod compile;
mod error;
mod format;
mod json;
mod lua;
mod store;
mod validate;
mod value;

pub use compile::DefaultValue;
pub use error::{CompileError, ValidationError};
pub use json::{Json, JsonOptions};
pub use value::{Doc, Insert, Table, TableId, Value};

/// How a schema is compiled.
#[derive(Clone, Copy, Debug, Default)]
pub struct Options {
    /// Skip the checks of a string that is a secret reference, `$secret://`
    /// or `$env://` in any case, where the schema has no `type`, or the type
    /// `string`. `core.schema` of APISIX does, because the reference is
    /// resolved after the configuration is validated.
    pub secret_refs: bool,
}

/// A compiled schema.
pub struct Schema {
    compiled: compile::Compiled,
    options: Options,
}

impl Schema {
    /// Compiles the schema `schema` of `doc`, as
    /// `jsonschema.generate_validator()` does.
    pub fn compile<'a>(
        doc: &Doc<'a>,
        schema: Value<'a>,
        options: Options,
    ) -> Result<Self, CompileError> {
        Ok(Self {
            compiled: compile::compile(doc, schema)?,
            options,
        })
    }

    /// Validates `value`, a value of `doc`. Defaults are inserted into the
    /// tables of `doc` as they are met, and recorded in
    /// [`Doc::inserts`], even when the value is not valid.
    pub fn validate<'a>(
        &'a self,
        doc: &mut Doc<'a>,
        value: Value<'a>,
    ) -> Result<(), ValidationError> {
        let mut validator = validate::Validator {
            compiled: &self.compiled,
            doc,
            secret_refs: self.options.secret_refs,
            depth: 0,
        };
        validator
            .validate(self.compiled.root, value)
            .map_err(ValidationError::new)
    }

    /// The defaults that [`Doc::inserts`] refers to.
    pub fn defaults(&self) -> &[DefaultValue] {
        &self.compiled.defaults
    }

    /// The names of the properties that validation reads from a table, for
    /// `properties`, `required` and `dependencies`, sorted. A table of the
    /// value that has an `__index` metamethod gives what it holds for them
    /// through [`Doc::push_indexed`].
    pub fn property_names(&self) -> &[Box<[u8]>] {
        &self.compiled.property_names
    }
}

/// Whether a string is a secret reference of APISIX: `$secret://`, or
/// `$env://` in any case.
pub fn is_secret_ref(s: &[u8]) -> bool {
    validate::is_secret_ref(s)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn schema_is_send_and_sync() {
        fn check<T: Send + Sync>() {}
        check::<Schema>();
    }

    /// A table of request headers holds lower case names, and its `__index`
    /// metamethod finds "User-Agent" under "user-agent".
    #[test]
    fn properties_read_through_index() {
        let schema = Json::parse(
            r#"{
                "type": "object",
                "properties": {
                    "User-Agent": {"type": "string", "pattern": "^curl"},
                    "Missing": {"type": "string", "default": "d"}
                },
                "required": ["Host"],
                "dependencies": {"User-Agent": ["Host"]}
            }"#,
        )
        .unwrap();
        let mut schema_doc = Doc::new();
        let schema_value = schema_doc.add_json(&schema, JsonOptions::default());
        let schema = Schema::compile(&schema_doc, schema_value, Options::default()).unwrap();
        let names: Vec<&[u8]> = schema.property_names().iter().map(|n| &**n).collect();
        assert_eq!(names, [&b"Host"[..], b"Missing", b"User-Agent"]);

        let validate = |user_agent: &'static [u8], host: bool| {
            let mut doc = Doc::new();
            let t = doc.add_table(0, false);
            doc.push(t, Value::String(b"user-agent"), Value::String(user_agent));
            doc.push_indexed(t, b"User-Agent", Value::String(user_agent));
            if host {
                doc.push(t, Value::String(b"host"), Value::String(b"localhost"));
                doc.push_indexed(t, b"Host", Value::String(b"localhost"));
            }
            let result = schema.validate(&mut doc, Value::Table(t));
            let inserted: Vec<&[u8]> = doc.inserts().iter().map(|i| i.key).collect();
            (result.map_err(|e| e.to_string()), inserted)
        };
        assert_eq!(validate(b"curl/8", true), (Ok(()), vec![&b"Missing"[..]]));
        assert_eq!(
            validate(b"wget", true).0,
            Err(r#"property "User-Agent" validation failed: failed to match pattern "^curl" with "wget""#.to_owned())
        );
        assert_eq!(
            validate(b"curl/8", false).0,
            Err(r#"property "Host" is required when "User-Agent" is set"#.to_owned())
        );

        // pairs() does not give the names that __index finds
        let schema =
            Json::parse(r#"{"properties": {"User-Agent": {}}, "additionalProperties": false}"#)
                .unwrap();
        let mut schema_doc = Doc::new();
        let schema_value = schema_doc.add_json(&schema, JsonOptions::default());
        let schema = Schema::compile(&schema_doc, schema_value, Options::default()).unwrap();
        let mut doc = Doc::new();
        let t = doc.add_table(0, false);
        doc.push(t, Value::String(b"user-agent"), Value::String(b"curl"));
        doc.push_indexed(t, b"User-Agent", Value::String(b"curl"));
        assert_eq!(
            schema
                .validate(&mut doc, Value::Table(t))
                .unwrap_err()
                .to_string(),
            "additional properties forbidden, found user-agent"
        );
    }
}
