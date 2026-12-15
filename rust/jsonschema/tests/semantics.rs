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

//! The numeric keywords and `$ref` as JSON Schema (drafts 4, 6 and 7) and
//! JSON Pointer (RFC 6901) define them, where jsonschema 0.9.13 does not
//! follow them, and the defaults that APISIX depends on.

mod common;

use apisix_jsonschema::{Doc, Json, Options, Schema, Value};
use common::DECODE;

/// Compiles `schema`, with `resources` by their URI, and validates `value`:
/// the message of a schema that does not compile, or the result.
fn check_with(
    schema: &str,
    resources: &[(&str, &str)],
    value: &str,
) -> Result<Result<(), String>, String> {
    let schema = Json::parse(schema).unwrap();
    let resources: Vec<(&str, Json)> = resources
        .iter()
        .map(|(uri, text)| (*uri, Json::parse(text).unwrap()))
        .collect();
    let mut schema_doc = Doc::new();
    let root = schema_doc.add_json(&schema, DECODE);
    let resources: Vec<(&[u8], Value<'_>)> = resources
        .iter()
        .map(|(uri, json)| (uri.as_bytes(), schema_doc.add_json(json, DECODE)))
        .collect();
    let schema = Schema::compile_with(&schema_doc, root, Options::default(), &resources)
        .map_err(|e| e.to_string())?;
    let value = Json::parse(value).unwrap();
    let mut doc = Doc::new();
    let value = doc.add_json(&value, DECODE);
    Ok(schema.validate(&mut doc, value).map_err(|e| e.to_string()))
}

fn check(schema: &str, value: &str) -> Result<(), String> {
    check_with(schema, &[], value).unwrap_or_else(|e| panic!("{schema}: {e}"))
}

fn compile_error(schema: &str) -> String {
    match check_with(schema, &[], "null") {
        Err(message) => message,
        Ok(_) => panic!("{schema} compiles"),
    }
}

#[test]
fn bounds_compare_exactly() {
    // 0.1 + 0.2 is 0.30000000000000004: above 0.3, though both write as 0.3
    // with 14 significant digits, as jsonschema compares them.
    assert!(check(r#"{"maximum": 0.3}"#, "0.30000000000000004").is_err());
    assert!(check(r#"{"exclusiveMaximum": 0.30000000000000004}"#, "0.3").is_ok());
    assert!(check(r#"{"minimum": 0.30000000000000004}"#, "0.3").is_err());
    assert!(check(r#"{"exclusiveMinimum": 0.3}"#, "0.30000000000000004").is_ok());
    // 2^53 + 2 is above 2^53, though both write as 9.007199254741e+15.
    assert!(check(r#"{"maximum": 9007199254740992}"#, "9007199254740994").is_err());
    assert_eq!(
        check(r#"{"minimum": 1.5}"#, "1"),
        Err("expected 1 to be at least 1.5".into())
    );
    assert_eq!(
        check(r#"{"exclusiveMaximum": 10}"#, "10"),
        Err("expected 10 to be smaller than 10".into())
    );
    // A boolean exclusiveMinimum or exclusiveMaximum, of draft 4.
    assert_eq!(
        check(r#"{"minimum": 1, "exclusiveMinimum": true}"#, "1"),
        Err("expected 1 to be greater than 1".into())
    );
    assert!(check(r#"{"minimum": 1, "exclusiveMinimum": false}"#, "1").is_ok());
    assert_eq!(
        check(r#"{"maximum": 1, "exclusiveMaximum": true}"#, "1"),
        Err("expected 1 to be smaller than 1".into())
    );
}

#[test]
fn enum_and_const_compare_exactly() {
    assert!(check(r#"{"enum": [0.30000000000000004]}"#, "0.3").is_err());
    assert!(check(r#"{"enum": [0.30000000000000004]}"#, "0.30000000000000004").is_ok());
    assert!(check(r#"{"enum": [1e100]}"#, "1e100").is_ok());
    assert!(check(r#"{"const": 0.30000000000000004}"#, "0.3").is_err());
}

#[test]
fn multiples_are_decimal() {
    assert!(check(r#"{"multipleOf": 2}"#, "10").is_ok());
    assert_eq!(
        check(r#"{"multipleOf": 2}"#, "7"),
        Err("expected 7 to be a multiple of 2".into())
    );
    // 0.3 / 0.1 is 2.9999999999999996 in binary floating point.
    assert!(check(r#"{"multipleOf": 0.1}"#, "0.3").is_ok());
    assert_eq!(
        check(r#"{"multipleOf": 0.1}"#, "0.35"),
        Err("expected 0.35 to be a multiple of 0.1".into())
    );
    assert!(check(r#"{"multipleOf": 0.01}"#, "19.99").is_ok());
    assert!(check(r#"{"multipleOf": 0.0001}"#, "0.0075").is_ok());
    assert!(check(r#"{"multipleOf": 0.0001}"#, "0.00751").is_err());
    assert!(check(r#"{"multipleOf": 1.5}"#, "-4.5").is_ok());
    // 1e308 / 0.5 overflows to inf.
    assert!(check(r#"{"multipleOf": 0.5}"#, "1e308").is_ok());
    assert!(check(r#"{"multipleOf": 0.123456789}"#, "1e308").is_err());
}

#[test]
fn counts_are_non_negative_integers() {
    assert_eq!(
        check(r#"{"minLength": 2}"#, r#""a""#),
        Err("string too short, expected at least 2, got 1".into())
    );
    assert_eq!(
        check(r#"{"maxItems": 1}"#, "[1, 2]"),
        Err("expect array to have at most 1 items".into())
    );
    assert!(check(r#"{"minItems": 0}"#, "[]").is_ok());
    assert!(check(r#"{"maxProperties": 1e300}"#, r#"{"a": 1}"#).is_ok());
    assert!(check(r#"{"minLength": 2.0}"#, r#""ab""#).is_ok());
}

#[test]
fn keyword_values_must_be_valid() {
    for (schema, message) in [
        (
            r#"{"minimum": "5"}"#,
            "minimum must be a number, got string",
        ),
        (
            r#"{"maximum": false}"#,
            "maximum must be a number, got boolean",
        ),
        (
            r#"{"exclusiveMinimum": "0"}"#,
            "exclusiveMinimum must be a number, got string",
        ),
        (
            r#"{"exclusiveMaximum": null}"#,
            "exclusiveMaximum must be a number, got userdata",
        ),
        (
            r#"{"multipleOf": 0}"#,
            "multipleOf must be a number greater than 0, got 0",
        ),
        (
            r#"{"multipleOf": -3}"#,
            "multipleOf must be a number greater than 0, got -3",
        ),
        (
            r#"{"multipleOf": "2"}"#,
            "multipleOf must be a number greater than 0, got string",
        ),
        (
            r#"{"minLength": 2.5}"#,
            "minLength must be a non-negative integer, got 2.5",
        ),
        (
            r#"{"maxLength": "2"}"#,
            "maxLength must be a non-negative integer, got string",
        ),
        (
            r#"{"minItems": -1}"#,
            "minItems must be a non-negative integer, got -1",
        ),
        (
            r#"{"maxItems": true}"#,
            "maxItems must be a non-negative integer, got boolean",
        ),
        (
            r#"{"minProperties": 0.5}"#,
            "minProperties must be a non-negative integer, got 0.5",
        ),
        (
            r#"{"maxProperties": "1"}"#,
            "maxProperties must be a non-negative integer, got string",
        ),
    ] {
        assert_eq!(
            compile_error(schema),
            format!("invalid schema: {message}"),
            "{schema}"
        );
    }
}

#[test]
fn json_pointers() {
    let schema = r##"{
        "definitions": {
            "a/b": {"type": "integer"},
            "c~d": {"type": "string"},
            "e%f": {"type": "boolean"},
            "g h": {"type": "null"},
            "list": [{"type": "integer"}, {"type": "string"}],
            "10": {"type": "array"}
        },
        "properties": {
            "slash": {"$ref": "#/definitions/a~1b"},
            "tilde": {"$ref": "#/definitions/c~0d"},
            "percent": {"$ref": "#/definitions/e%25f"},
            "space": {"$ref": "#/definitions/g%20h"},
            "encoded slash": {"$ref": "#/definitions/a%2Fb"},
            "index": {"$ref": "#/definitions/list/1"},
            "name": {"$ref": "#/definitions/10"},
            "root": {"$ref": "#"}
        }
    }"##;
    assert!(check(
        schema,
        r#"{"slash": 1, "tilde": "x", "percent": true, "space": null,
            "encoded slash": 2, "index": "y", "name": [], "root": {"slash": 3}}"#
    )
    .is_ok());
    for (value, message) in [
        (
            r#"{"slash": "1"}"#,
            r#"property "slash" validation failed: wrong type: expected integer, got string"#,
        ),
        (
            r#"{"tilde": 1}"#,
            r#"property "tilde" validation failed: wrong type: expected string, got number"#,
        ),
        (
            r#"{"percent": 1}"#,
            r#"property "percent" validation failed: wrong type: expected boolean, got number"#,
        ),
        (
            r#"{"encoded slash": "x"}"#,
            r#"property "encoded slash" validation failed: wrong type: expected integer, got string"#,
        ),
        (
            r#"{"index": 1}"#,
            r#"property "index" validation failed: wrong type: expected string, got number"#,
        ),
        (
            r#"{"root": {"slash": "x"}}"#,
            r#"property "root" validation failed: property "slash" validation failed: wrong type: expected integer, got string"#,
        ),
    ] {
        assert_eq!(check(schema, value), Err(message.into()), "{value}");
    }

    for (pointer, message) in [
        // An index has no leading zero, and is below the length.
        (
            "#/definitions/list/01",
            r#"reference not found: root:#/definitions/list/01 (at "01")"#,
        ),
        (
            "#/definitions/list/2",
            r#"reference not found: root:#/definitions/list/2 (at "2")"#,
        ),
        (
            "#/definitions/list/-",
            r#"reference not found: root:#/definitions/list/- (at "-")"#,
        ),
        (
            "#/definitions/list/type",
            r#"reference not found: root:#/definitions/list/type (at "type")"#,
        ),
        (
            "#/definitions/missing",
            r#"reference not found: root:#/definitions/missing (at "missing")"#,
        ),
        // ~ is followed by 0 or 1.
        (
            "#/definitions/a~2b",
            "invalid JSON pointer: /definitions/a~2b",
        ),
        ("#/definitions/a~", "invalid JSON pointer: /definitions/a~"),
        ("#missing", "reference not found: root:#missing"),
    ] {
        let schema =
            format!(r#"{{"definitions": {{"list": [{{}}], "a~b": {{}}}}, "$ref": "{pointer}"}}"#);
        assert_eq!(
            compile_error(&schema),
            format!("invalid schema: {message}"),
            "{pointer}"
        );
    }
}

#[test]
fn identifiers_set_base_uris() {
    let schema = r##"{
        "$id": "http://example.com/root.json",
        "definitions": {
            "a": {"$id": "#foo", "type": "integer"},
            "b": {
                "$id": "other.json",
                "definitions": {"c": {"$id": "#bar", "type": "string"}}
            },
            "d": {"$id": "folder/", "items": {"$ref": "item.json"}},
            "e": {"$id": "folder/item.json", "type": "boolean"},
            "f": {"id": "#draft4", "type": "null"}
        },
        "properties": {
            "foo": {"$ref": "#foo"},
            "bar": {"$ref": "other.json#bar"},
            "absolute": {"$ref": "http://example.com/other.json#/definitions/c"},
            "folder": {"$ref": "#/definitions/d"},
            "draft4": {"$ref": "#draft4"}
        }
    }"##;
    assert!(check(
        schema,
        r#"{"foo": 1, "bar": "x", "absolute": "y", "folder": [true], "draft4": null}"#
    )
    .is_ok());
    for (value, message) in [
        (
            r#"{"foo": "1"}"#,
            r#"property "foo" validation failed: wrong type: expected integer, got string"#,
        ),
        (
            r#"{"bar": 1}"#,
            r#"property "bar" validation failed: wrong type: expected string, got number"#,
        ),
        (
            r#"{"absolute": 1}"#,
            r#"property "absolute" validation failed: wrong type: expected string, got number"#,
        ),
        (
            r#"{"folder": [1]}"#,
            r#"property "folder" validation failed: failed to validate item 1: wrong type: expected boolean, got number"#,
        ),
    ] {
        assert_eq!(check(schema, value), Err(message.into()), "{value}");
    }
}

#[test]
fn ref_ignores_its_siblings() {
    // The $id next to $ref sets no base URI, and minLength is not checked.
    let schema = r##"{
        "definitions": {"a": {"$ref": "#/definitions/b"}, "b": {"type": "string"}},
        "properties": {
            "x": {"$id": "http://other.example/", "$ref": "#/definitions/a", "minLength": 5}
        }
    }"##;
    assert!(check(schema, r#"{"x": "abc"}"#).is_ok());
    assert!(check(schema, r#"{"x": 1}"#).is_err());
}

#[test]
fn pointers_into_unknown_keywords() {
    // The target and its subschemas have the base URI of the schema that
    // holds them, and their identifiers set the base URI of what they hold.
    let schema = r##"{
        "$id": "http://example.com/root.json",
        "x-extra": {"inner": {"$id": "sub/", "properties": {"a": {"$ref": "leaf.json"}}}},
        "definitions": {"leaf": {"$id": "sub/leaf.json", "type": "integer"}},
        "$ref": "#/x-extra/inner"
    }"##;
    assert!(check(schema, r#"{"a": 1}"#).is_ok());
    assert_eq!(
        check(schema, r#"{"a": "x"}"#),
        Err(r#"property "a" validation failed: wrong type: expected integer, got string"#.into())
    );
}

#[test]
fn external_schemas_are_not_fetched() {
    assert_eq!(
        compile_error(r#"{"$ref": "http://example.com/schema.json"}"#),
        "invalid schema: an external resolver is required to fetch http://example.com/schema.json"
    );
    assert_eq!(
        compile_error(r#"{"$ref": "http://json-schema.org/draft-07/schema#"}"#),
        "invalid schema: an external resolver is required to fetch http://json-schema.org/draft-07/schema"
    );
    // Resources given with the schema.
    let resources = [(
        "http://example.com/schemas/port.json",
        r#"{"definitions": {"port": {"type": "integer", "maximum": 65535}}}"#,
    )];
    let schema = r#"{"$id": "http://example.com/schemas/route.json",
        "properties": {"port": {"$ref": "port.json#/definitions/port"}}}"#;
    assert_eq!(
        check_with(schema, &resources, r#"{"port": 80}"#),
        Ok(Ok(()))
    );
    assert_eq!(
        check_with(schema, &resources, r#"{"port": 65536}"#),
        Ok(Err(
            r#"property "port" validation failed: expected 65536 to be at most 65535"#.into()
        ))
    );
}

#[test]
fn defaults_are_inserted() {
    // APISIX fills its configuration with the defaults of its schemas,
    // though JSON Schema only annotates values with them. A number keeps
    // the 14 significant digits with which jsonschema writes it.
    let schema = Json::parse(
        r#"{
            "properties": {
                "timeout": {"type": "number", "minimum": 0, "default": 0.5},
                "ratio": {"type": "number", "default": 0.3333333333333333},
                "retries": {"type": "integer", "minimum": 0, "default": 2},
                "name": {"type": "string", "default": "x"},
                "nested": {
                    "type": "object",
                    "properties": {"on": {"type": "boolean", "default": true}},
                    "default": {}
                }
            }
        }"#,
    )
    .unwrap();
    let mut schema_doc = Doc::new();
    let root = schema_doc.add_json(&schema, DECODE);
    let schema = Schema::compile(&schema_doc, root, Options::default()).unwrap();
    let value = Json::parse(r#"{"name": "y"}"#).unwrap();
    let mut doc = Doc::new();
    let value = doc.add_json(&value, DECODE);
    assert!(schema.validate(&mut doc, value).is_ok());
    let Value::Table(t) = value else {
        unreachable!()
    };
    let table = doc.table(t);
    let number = |name: &[u8]| match table.get_str(name) {
        Some(Value::Number(n)) => n,
        other => panic!("{other:?}"),
    };
    assert_eq!(number(b"timeout"), 0.5);
    assert_eq!(number(b"ratio"), 0.33333333333333);
    assert_eq!(number(b"retries"), 2.0);
    assert!(matches!(table.get_str(b"name"), Some(Value::String(b"y"))));
    // As in jsonschema, a default is inserted as it is, and not checked.
    let Some(Value::Table(nested)) = table.get_str(b"nested") else {
        panic!("no default for nested")
    };
    assert!(doc.table(nested).is_empty());
}
