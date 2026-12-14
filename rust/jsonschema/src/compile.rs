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

//! Compiling a schema, as `generate_validator()` of jsonschema 0.9.13
//! generates its Lua code. Each subschema becomes a [`Node`]; a table that is
//! reached twice, through `$ref` or by being shared, is compiled once, so
//! recursive schemas work.

use std::collections::{BTreeSet, HashMap, HashSet};

use apisix_luacompat::lua as luacompat;
use apisix_luacompat::pcre;
use regex::bytes::Regex;

use crate::error::CompileError;
use crate::format::Format;
use crate::lua;
use crate::store::Store;
use crate::value::{Doc, TableId, Value};

/// The deepest nesting of subschemas, and of default and constant values.
pub(crate) const MAX_DEPTH: usize = 200;

pub(crate) type NodeId = usize;

pub(crate) enum Node {
    /// Being compiled: a reference to it from inside is recursion.
    Pending,
    /// `true`, or a schema with no keywords that jsonschema reads.
    Valid,
    /// `false`.
    Invalid,
    Schema(Box<Checks>),
}

/// The keywords of a schema, in the order in which jsonschema checks them.
pub(crate) struct Checks {
    /// Whether `skip_validation` applies: the schema has no `type`, or the
    /// type `"string"`.
    pub(crate) secret_skip: bool,
    pub(crate) types: Option<Types>,
    pub(crate) object: Option<ObjectChecks>,
    /// `required` is an empty array: the value must be an empty table.
    pub(crate) required_empty: bool,
    pub(crate) array: Option<ArrayChecks>,
    pub(crate) string: Option<StringChecks>,
    pub(crate) number: Option<NumberChecks>,
    pub(crate) enumeration: Option<Vec<EnumValue>>,
    pub(crate) all_of: Vec<NodeId>,
    pub(crate) any_of: Option<AnyOf>,
    pub(crate) one_of: Option<Vec<NodeId>>,
    pub(crate) conditional: Option<Conditional>,
    pub(crate) not: Option<NodeId>,
    /// `propertyNames` when it is a boolean; a schema is not checked.
    pub(crate) property_names: Option<bool>,
    pub(crate) format: Option<Format>,
    pub(crate) constant: Option<ConstValue>,
    pub(crate) contains: Option<Contains>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum JsonType {
    Object,
    Array,
    Table,
    Integer,
    Number,
    String,
    Boolean,
    Null,
    Function,
}

pub(crate) struct Types {
    pub(crate) list: Vec<JsonType>,
    /// `"expected string"` or `"expected one of string, null"`.
    pub(crate) expected: Vec<u8>,
}

pub(crate) struct Property {
    pub(crate) name: Box<[u8]>,
    pub(crate) node: NodeId,
    pub(crate) required: bool,
    pub(crate) dependency: Option<Dependency>,
    pub(crate) default: Option<usize>,
}

pub(crate) enum Dependency {
    Properties(Vec<Box<[u8]>>),
    Schema(NodeId),
}

#[derive(PartialEq, Eq)]
pub(crate) enum Additional {
    Allowed,
    Forbidden,
    Schema(NodeId),
}

/// A bound that jsonschema compares as an integer, `%d`, and writes in a
/// message as `%s` or `%d`.
pub(crate) struct Count {
    pub(crate) limit: i64,
    pub(crate) text: String,
}

pub(crate) struct ObjectChecks {
    pub(crate) properties: Vec<Property>,
    /// The required names that are not properties.
    pub(crate) required_rest: Vec<Box<[u8]>>,
    /// The dependencies of names that are not properties, in `pairs()`
    /// order.
    pub(crate) dependencies_rest: Vec<(Box<[u8]>, Dependency)>,
    pub(crate) patterns: Vec<(Regex, Box<[u8]>, NodeId)>,
    pub(crate) additional: Additional,
    /// The names of the properties, for `additionalProperties`.
    pub(crate) names: HashSet<Box<[u8]>>,
    pub(crate) min_properties: Option<Count>,
    pub(crate) max_properties: Option<Count>,
}

pub(crate) enum Items {
    None,
    List(NodeId),
    Tuple(Vec<NodeId>, Additional),
}

pub(crate) struct ArrayChecks {
    /// `items` is `true` or `false`: jsonschema returns at once.
    pub(crate) early: Option<bool>,
    pub(crate) min_items: Option<Count>,
    pub(crate) max_items: Option<Count>,
    pub(crate) items: Items,
    pub(crate) unique: bool,
}

pub(crate) struct StringChecks {
    pub(crate) min_length: Option<Count>,
    pub(crate) max_length: Option<Count>,
    /// The regex and the pattern quoted with `%q`.
    pub(crate) pattern: Option<(Regex, Vec<u8>)>,
}

/// A number of the schema as it reads back from the generated code, and as
/// `tostring()` writes it. `None` is `inf` or `nan`, which read back as
/// `nil`.
pub(crate) struct Bound {
    pub(crate) value: Option<f64>,
    pub(crate) text: String,
}

pub(crate) enum MultipleOf {
    Integer { modulus: f64, text: String },
    Float { divisor: Option<f64>, text: String },
}

#[derive(Default)]
pub(crate) struct NumberChecks {
    pub(crate) minimum: Option<Bound>,
    /// Set by a boolean `exclusiveMinimum` of draft 4.
    pub(crate) minimum_exclusive: bool,
    pub(crate) exclusive_minimum: Option<Bound>,
    pub(crate) maximum: Option<Bound>,
    pub(crate) maximum_exclusive: bool,
    pub(crate) exclusive_maximum: Option<Bound>,
    pub(crate) multiple_of: Option<MultipleOf>,
}

pub(crate) enum EnumValue {
    Number(f64),
    /// `inf` or `nan`, which never compare equal.
    Never,
    Bool(bool),
    String(Box<[u8]>),
    Table(ConstValue),
}

pub(crate) struct AnyOf {
    pub(crate) branches: Vec<NodeId>,
    pub(crate) message: Vec<u8>,
}

pub(crate) struct Conditional {
    pub(crate) cond: NodeId,
    pub(crate) then: Option<NodeId>,
    pub(crate) otherwise: Option<NodeId>,
}

pub(crate) enum Contains {
    True,
    False,
    Schema(NodeId),
}

/// A value of the schema that a value is compared with: `const` and the
/// tables of `enum`.
#[derive(Debug)]
pub(crate) enum ConstValue {
    Null,
    Bool(bool),
    Number(f64),
    String(Box<[u8]>),
    Table(Vec<(ConstValue, ConstValue)>),
    /// A function, userdata, thread or cdata, which only equals itself, and
    /// so no value of another document.
    Object(&'static str),
}

impl ConstValue {
    pub(crate) fn type_name(&self) -> &'static str {
        match self {
            ConstValue::Null => "userdata",
            ConstValue::Bool(_) => "boolean",
            ConstValue::Number(_) => "number",
            ConstValue::String(_) => "string",
            ConstValue::Table(_) => "table",
            ConstValue::Object(name) => name,
        }
    }
}

/// A default value, which jsonschema writes into the code that it generates
/// and so inserts as a new copy each time: numbers keep 14 significant
/// digits, and tables are new tables without a metatable.
#[derive(Clone, Debug, PartialEq)]
pub enum DefaultValue {
    /// A boolean.
    Bool(bool),
    /// A number.
    Number(f64),
    /// A string.
    String(Box<[u8]>),
    /// A table, with its entries in order, and what `#` gives for it.
    Table {
        /// The entries.
        entries: Vec<(DefaultValue, DefaultValue)>,
        /// What `#` gives.
        border: usize,
    },
}

pub(crate) struct Compiled {
    pub(crate) nodes: Vec<Node>,
    pub(crate) root: NodeId,
    pub(crate) defaults: Vec<DefaultValue>,
    /// The names that `properties`, `required` and `dependencies` read from
    /// a value, sorted.
    pub(crate) property_names: Vec<Box<[u8]>>,
}

struct Compiler<'d, 'a> {
    doc: &'d Doc<'a>,
    store: Store<'d, 'a>,
    nodes: Vec<Node>,
    by_table: HashMap<TableId, NodeId>,
    valid: Option<NodeId>,
    invalid: Option<NodeId>,
    defaults: Vec<DefaultValue>,
    depth: usize,
}

fn err(message: impl Into<String>) -> CompileError {
    CompileError::new(message)
}

fn text(s: &[u8]) -> String {
    String::from_utf8_lossy(s).into_owned()
}

pub(crate) fn compile<'a>(doc: &Doc<'a>, schema: Value<'a>) -> Result<Compiled, CompileError> {
    // jsonschema wraps a root that is not a table as {_org_val = schema}:
    // a boolean is that schema, nil and strings are schemas without
    // keywords, and indexing anything else is an error.
    if !matches!(
        schema,
        Value::Table(_) | Value::Bool(_) | Value::Nil | Value::String(_)
    ) {
        return Err(index_error(schema));
    }
    let mut c = Compiler {
        doc,
        store: Store::new(doc, schema)?,
        nodes: Vec::new(),
        by_table: HashMap::new(),
        valid: None,
        invalid: None,
        defaults: Vec::new(),
        depth: 0,
    };
    let root = c.node(schema)?;
    let property_names = property_names(&c.nodes);
    Ok(Compiled {
        nodes: c.nodes,
        root,
        defaults: c.defaults,
        property_names,
    })
}

/// The names that the object checks of the nodes read with `t[name]`.
fn property_names(nodes: &[Node]) -> Vec<Box<[u8]>> {
    fn add(names: &mut BTreeSet<Box<[u8]>>, dependency: Option<&Dependency>) {
        if let Some(Dependency::Properties(required)) = dependency {
            names.extend(required.iter().cloned());
        }
    }
    let mut names = BTreeSet::new();
    for node in nodes {
        let Node::Schema(checks) = node else {
            continue;
        };
        let Some(object) = &checks.object else {
            continue;
        };
        for property in &object.properties {
            names.insert(property.name.clone());
            add(&mut names, property.dependency.as_ref());
        }
        names.extend(object.required_rest.iter().cloned());
        for (name, dependency) in &object.dependencies_rest {
            names.insert(name.clone());
            add(&mut names, Some(dependency));
        }
    }
    names.into_iter().collect()
}

fn index_error(value: Value<'_>) -> CompileError {
    err(format!("attempt to index a {} value", value.type_name()))
}

impl<'d, 'a> Compiler<'d, 'a> {
    fn table(&self, t: TableId) -> &'d crate::value::Table<'a> {
        self.doc.table(t)
    }

    fn valid_node(&mut self) -> NodeId {
        *self.valid.get_or_insert_with(|| {
            self.nodes.push(Node::Valid);
            self.nodes.len() - 1
        })
    }

    fn invalid_node(&mut self) -> NodeId {
        *self.invalid.get_or_insert_with(|| {
            self.nodes.push(Node::Invalid);
            self.nodes.len() - 1
        })
    }

    /// `ctx:validator()`: the node of a subschema.
    fn node(&mut self, schema: Value<'a>) -> Result<NodeId, CompileError> {
        match self.store.resolve(schema)? {
            Value::Bool(false) => Ok(self.invalid_node()),
            // A string schema has no keywords: indexing a Lua string reads
            // the string library, where no keyword is a function, except
            // `format`, which jsonschema ignores then.
            Value::Bool(true) | Value::Nil | Value::String(_) => Ok(self.valid_node()),
            Value::Table(t) => {
                if let Some(&id) = self.by_table.get(&t) {
                    return Ok(id);
                }
                if self.depth >= MAX_DEPTH {
                    return Err(err("the schema is nested too deeply"));
                }
                let id = self.nodes.len();
                self.nodes.push(Node::Pending);
                self.by_table.insert(t, id);
                self.depth += 1;
                let checks = self.checks(t);
                self.depth -= 1;
                self.nodes[id] = Node::Schema(Box::new(checks?));
                Ok(id)
            }
            other => Err(index_error(other)),
        }
    }

    fn get(&self, t: TableId, name: &str) -> Option<Value<'a>> {
        self.table(t).get_str(name.as_bytes())
    }

    /// A keyword that jsonschema tests for truth: absent, `false` and `nil`
    /// are the same.
    fn truthy(&self, t: TableId, name: &str) -> Option<Value<'a>> {
        self.get(t, name)
            .filter(|v| !matches!(v, Value::Bool(false)))
    }

    /// The elements of a table that `ipairs()` visits.
    fn ipairs(&self, value: Value<'a>, keyword: &str) -> Result<Vec<Value<'a>>, CompileError> {
        let Value::Table(t) = value else {
            return Err(err(format!(
                "bad argument #1 to 'ipairs' (table expected, got {}) in {keyword}",
                value.type_name()
            )));
        };
        let table = self.table(t);
        Ok((1..).map_while(|i| table.get_int(i)).collect())
    }

    fn pairs(
        &self,
        value: Value<'a>,
        keyword: &str,
    ) -> Result<Vec<(Value<'a>, Value<'a>)>, CompileError> {
        match value {
            Value::Table(t) => Ok(self.table(t).entries().to_vec()),
            other => Err(err(format!(
                "bad argument #1 to 'pairs' (table expected, got {}) in {keyword}",
                other.type_name()
            ))),
        }
    }

    fn checks(&mut self, t: TableId) -> Result<Checks, CompileError> {
        let schema_type = self.get(t, "type");
        let mut checks = Checks {
            secret_skip: match schema_type {
                None => true,
                Some(Value::String(s)) => s == b"string",
                _ => false,
            },
            types: self.types(schema_type)?,
            object: None,
            required_empty: false,
            array: None,
            string: None,
            number: None,
            enumeration: None,
            all_of: Vec::new(),
            any_of: None,
            one_of: None,
            conditional: None,
            not: None,
            property_names: None,
            format: None,
            constant: None,
            contains: None,
        };
        self.object_checks(t, &mut checks)?;
        checks.array = self.array_checks(t)?;
        checks.string = self.string_checks(t)?;
        checks.number = self.number_checks(t)?;
        if let Some(values) = self.truthy(t, "enum") {
            let mut list = Vec::new();
            for value in self.ipairs(values, "enum")? {
                list.push(match value {
                    Value::Number(n) => lua::literal(n).map_or(EnumValue::Never, EnumValue::Number),
                    Value::Bool(b) => EnumValue::Bool(b),
                    Value::String(s) => EnumValue::String(s.into()),
                    Value::Table(_) => EnumValue::Table(self.constant(value, 0)?),
                    other => {
                        return Err(err(format!("unsupported enum type: {}", other.type_name())))
                    }
                });
            }
            if list.is_empty() {
                // jsonschema generates `if not () then`, which Lua refuses.
                return Err(err("enum has no value"));
            }
            checks.enumeration = Some(list);
        }
        if let Some(list) = self.truthy(t, "allOf") {
            for sub in self.ipairs(list, "allOf")? {
                checks.all_of.push(self.node(sub)?);
            }
        }
        if let Some(list) = self.truthy(t, "anyOf") {
            let subs = self.ipairs(list, "anyOf")?;
            if subs.is_empty() {
                return Err(err("anyOf has no schema"));
            }
            let mut branches = Vec::new();
            let mut requires = Vec::new();
            for sub in subs {
                branches.push(self.node(sub)?);
                if let Value::Table(st) = sub {
                    if let Some(required) = self.truthy(st, "required") {
                        let mut encoded = Vec::new();
                        if lua::cjson_encode(self.doc, required, &mut encoded, 0).is_some() {
                            requires.push(encoded);
                        }
                    }
                }
            }
            let mut message = b"object matches none of the required".to_vec();
            if !requires.is_empty() {
                message.extend_from_slice(b": ");
                message.extend_from_slice(&requires.join(&b" or "[..]));
            }
            checks.any_of = Some(AnyOf { branches, message });
        }
        if let Some(list) = self.truthy(t, "oneOf") {
            let mut branches = Vec::new();
            for sub in self.ipairs(list, "oneOf")? {
                branches.push(self.node(sub)?);
            }
            checks.one_of = Some(branches);
        }
        if let Some(cond) = self.truthy(t, "if") {
            let cond = self.node(cond)?;
            let then = self.truthy(t, "then").map(|s| self.node(s)).transpose()?;
            let otherwise = self.truthy(t, "else").map(|s| self.node(s)).transpose()?;
            checks.conditional = Some(Conditional {
                cond,
                then,
                otherwise,
            });
        }
        if let Some(not) = self.truthy(t, "not") {
            checks.not = Some(self.node(not)?);
        }
        checks.property_names = match self.get(t, "propertyNames") {
            Some(Value::Bool(b)) => Some(b),
            _ => None,
        };
        if let Some(Value::String(name)) = self.get(t, "format") {
            checks.format = Format::from_name(name);
        }
        if let Some(value) = self.get(t, "const") {
            checks.constant = Some(self.constant(value, 0)?);
        }
        checks.contains = match self.get(t, "contains") {
            None => None,
            Some(Value::Bool(true)) => Some(Contains::True),
            Some(Value::Bool(false)) => Some(Contains::False),
            Some(sub) => Some(Contains::Schema(self.node(sub)?)),
        };
        Ok(checks)
    }

    fn types(&self, value: Option<Value<'a>>) -> Result<Option<Types>, CompileError> {
        fn parse(name: &[u8]) -> Option<JsonType> {
            Some(match name {
                b"object" => JsonType::Object,
                b"array" => JsonType::Array,
                b"table" => JsonType::Table,
                b"integer" => JsonType::Integer,
                b"number" => JsonType::Number,
                b"string" => JsonType::String,
                b"boolean" => JsonType::Boolean,
                b"null" => JsonType::Null,
                b"function" => JsonType::Function,
                _ => return None,
            })
        }
        let invalid = |v: Value<'_>| {
            let mut name = Vec::new();
            lua::concat(v, &mut name);
            err(format!("invalid JSON type: {}", text(&name)))
        };
        match value {
            None => Ok(None),
            Some(Value::String(name)) => {
                let ty = parse(name).ok_or_else(|| invalid(Value::String(name)))?;
                let mut expected = b"expected ".to_vec();
                expected.extend_from_slice(name);
                Ok(Some(Types {
                    list: vec![ty],
                    expected,
                }))
            }
            Some(list @ Value::Table(_)) => {
                let mut types = Vec::new();
                let mut names = Vec::new();
                for v in self.ipairs(list, "type")? {
                    match v {
                        Value::String(name) => {
                            types.push(parse(name).ok_or_else(|| invalid(v))?);
                            names.push(name);
                        }
                        other => return Err(invalid(other)),
                    }
                }
                let mut expected = b"expected one of ".to_vec();
                expected.extend_from_slice(&names.join(&b", "[..]));
                Ok(Some(Types {
                    list: types,
                    expected,
                }))
            }
            Some(other) => Err(err(format!(
                "invalid \"type\" type: got {}",
                other.type_name()
            ))),
        }
    }

    /// A count, which jsonschema writes into its code with `%d`, and into a
    /// message with `%d`, when `d_text`, or `%s`. `%d` reads a string as
    /// `tonumber()` does, and `%s` writes it as it is.
    fn count(&self, value: Value<'a>, keyword: &str, d_text: bool) -> Result<Count, CompileError> {
        let (n, written) = match value {
            Value::Number(n) => (n, None),
            // A line break would end the string of the message.
            Value::String(s) if d_text || !s.iter().any(|&b| b == b'\n' || b == b'\r') => {
                match luacompat::tonumber(s) {
                    Some(n) => (n, Some(s)),
                    None => return Err(err(format!("{keyword} must be a number"))),
                }
            }
            _ => return Err(err(format!("{keyword} must be a number"))),
        };
        let limit = lua::integer(n);
        Ok(Count {
            limit,
            text: match written {
                _ if d_text => limit.to_string(),
                Some(s) => String::from_utf8_lossy(s).into_owned(),
                None => lua::number(n),
            },
        })
    }

    fn name(&self, key: Value<'a>, keyword: &str) -> Result<Box<[u8]>, CompileError> {
        match key {
            Value::String(s) => Ok(s.into()),
            other => Err(err(format!(
                "failed to find schema by node: a {} key in {keyword}",
                other.type_name()
            ))),
        }
    }

    fn dependency(
        &mut self,
        value: Value<'a>,
        in_properties: bool,
    ) -> Result<Dependency, CompileError> {
        let border = match value {
            Value::Table(t) => self.table(t).border(),
            Value::String(s) if in_properties => s.len(),
            Value::Bool(_) if in_properties => {
                return Err(err(
                    "attempt to get length of a boolean value in dependencies",
                ))
            }
            _ => 0,
        };
        if border > 0 {
            let mut names = Vec::new();
            for name in self.ipairs(value, "dependencies")? {
                names.push(self.name(name, "dependencies")?);
            }
            Ok(Dependency::Properties(names))
        } else {
            Ok(Dependency::Schema(self.node(value)?))
        }
    }

    fn object_checks(&mut self, t: TableId, checks: &mut Checks) -> Result<(), CompileError> {
        let properties = self.truthy(t, "properties");
        let additional = self.get(t, "additionalProperties");
        let patterns = self.truthy(t, "patternProperties");
        let min = self.truthy(t, "minProperties");
        let max = self.truthy(t, "maxProperties");
        let dependencies = self.truthy(t, "dependencies");
        let required = self.truthy(t, "required");
        if properties.is_none()
            && additional.is_none()
            && patterns.is_none()
            && min.is_none()
            && max.is_none()
            && dependencies.is_none()
            && required.is_none()
        {
            return Ok(());
        }

        let mut required_names: Vec<Value<'a>> = Vec::new();
        if let Some(required) = required {
            required_names = self.ipairs(required, "required")?;
            if let Value::Table(rt) = required {
                checks.required_empty = self.table(rt).border() == 0;
            }
        }
        let dependency_entries = match dependencies {
            Some(d) => self.pairs(d, "dependencies")?,
            None => Vec::new(),
        };
        let property_entries = match properties {
            Some(p) => self.pairs(p, "properties")?,
            None => Vec::new(),
        };

        let mut object = ObjectChecks {
            properties: Vec::new(),
            required_rest: Vec::new(),
            dependencies_rest: Vec::new(),
            patterns: Vec::new(),
            additional: Additional::Allowed,
            names: HashSet::new(),
            min_properties: min
                .map(|v| self.count(v, "minProperties", false))
                .transpose()?,
            max_properties: max
                .map(|v| self.count(v, "maxProperties", false))
                .transpose()?,
        };

        let mut in_properties: HashSet<&[u8]> = HashSet::new();
        for (key, sub) in &property_entries {
            let name = self.name(*key, "properties")?;
            let node = self.node(*sub)?;
            let required = required_names
                .iter()
                .any(|r| matches!(r, Value::String(s) if *s == &*name));
            let dependency = match dependency_entries
                .iter()
                .find(|(k, _)| matches!(k, Value::String(s) if *s == &*name))
            {
                Some((_, d)) => Some(self.dependency(*d, true)?),
                None => None,
            };
            let default = match sub {
                Value::Table(st) => match self.get(*st, "default") {
                    Some(d) => self.default_value(d)?,
                    None => None,
                },
                _ => None,
            };
            if let Value::String(s) = key {
                in_properties.insert(s);
            }
            object.names.insert(name.clone());
            object.properties.push(Property {
                name,
                node,
                required,
                dependency,
                default,
            });
        }

        for r in &required_names {
            if let Value::String(s) = r {
                if !in_properties.contains(s) && !object.required_rest.iter().any(|n| &**n == *s) {
                    object.required_rest.push((*s).into());
                }
            }
        }
        for (key, d) in &dependency_entries {
            // jsonschema tests `not properties[prop]`, so a property whose
            // schema is `false` has its dependency checked here too.
            let declared = property_entries
                .iter()
                .any(|(k, v)| k.raw_equal(key) && !matches!(v, Value::Bool(false)));
            if !declared {
                let name = self.name(*key, "dependencies")?;
                let dependency = self.dependency(*d, false)?;
                object.dependencies_rest.push((name, dependency));
            }
        }

        if let Some(patterns) = patterns {
            for (key, sub) in self.pairs(patterns, "patternProperties")? {
                let pattern = self.name(key, "patternProperties")?;
                let regex = regex(&pattern)?;
                let node = self.node(sub)?;
                object.patterns.push((regex, pattern, node));
            }
        }
        object.additional = match additional {
            None | Some(Value::Bool(true)) => Additional::Allowed,
            Some(sub @ Value::Table(_)) => Additional::Schema(self.node(sub)?),
            Some(_) => Additional::Forbidden,
        };
        checks.object = Some(object);
        Ok(())
    }

    fn array_checks(&mut self, t: TableId) -> Result<Option<ArrayChecks>, CompileError> {
        let items = self.get(t, "items");
        let min = self.truthy(t, "minItems");
        let max = self.truthy(t, "maxItems");
        let unique = self.truthy(t, "uniqueItems").is_some();
        if items.is_none() && min.is_none() && max.is_none() && !unique {
            return Ok(None);
        }
        let mut array = ArrayChecks {
            early: match items {
                Some(Value::Bool(b)) => Some(b),
                _ => None,
            },
            min_items: min.map(|v| self.count(v, "minItems", false)).transpose()?,
            max_items: max.map(|v| self.count(v, "maxItems", false)).transpose()?,
            items: Items::None,
            unique,
        };
        match items {
            Some(Value::Table(it)) if self.table(it).border() > 0 => {
                let mut nodes = Vec::new();
                for sub in self.ipairs(Value::Table(it), "items")? {
                    nodes.push(self.node(sub)?);
                }
                let additional = match self.get(t, "additionalItems") {
                    Some(Value::Bool(false)) => Additional::Forbidden,
                    Some(sub @ Value::Table(_)) => Additional::Schema(self.node(sub)?),
                    _ => Additional::Allowed,
                };
                array.items = Items::Tuple(nodes, additional);
            }
            Some(Value::Bool(_)) | None => {}
            Some(sub) => array.items = Items::List(self.node(sub)?),
        }
        Ok(Some(array))
    }

    fn string_checks(&mut self, t: TableId) -> Result<Option<StringChecks>, CompileError> {
        let min = self.truthy(t, "minLength");
        let max = self.truthy(t, "maxLength");
        let pattern = self.truthy(t, "pattern");
        if min.is_none() && max.is_none() && pattern.is_none() {
            return Ok(None);
        }
        let pattern = match pattern {
            None => None,
            Some(Value::String(p)) => {
                let mut quoted = Vec::new();
                lua::quote(p, &mut quoted);
                Some((regex(p)?, quoted))
            }
            Some(other) => {
                return Err(err(format!(
                    "pattern must be a string, got {}",
                    other.type_name()
                )))
            }
        };
        Ok(Some(StringChecks {
            min_length: min.map(|v| self.count(v, "minLength", true)).transpose()?,
            max_length: max.map(|v| self.count(v, "maxLength", true)).transpose()?,
            pattern,
        }))
    }

    /// A bound, which jsonschema writes into its code and its message: a
    /// number with `%.14g`, and a string as it is, so that only a number
    /// literal of Lua compiles.
    fn bound(&self, value: Value<'a>, keyword: &str) -> Result<Bound, CompileError> {
        match value {
            Value::Number(n) => Ok(Bound {
                value: lua::literal(n),
                text: lua::number(n),
            }),
            Value::String(s) if code_number(s).is_some() => Ok(Bound {
                value: code_number(s),
                text: String::from_utf8_lossy(s).into_owned(),
            }),
            other => Err(err(format!(
                "{keyword} must be a number, got {}",
                other.type_name()
            ))),
        }
    }

    fn number_checks(&mut self, t: TableId) -> Result<Option<NumberChecks>, CompileError> {
        let minimum = self.truthy(t, "minimum");
        let maximum = self.truthy(t, "maximum");
        let multiple_of = self.truthy(t, "multipleOf");
        let exclusive_minimum = self.truthy(t, "exclusiveMinimum");
        let exclusive_maximum = self.truthy(t, "exclusiveMaximum");
        if minimum.is_none()
            && maximum.is_none()
            && multiple_of.is_none()
            && exclusive_minimum.is_none()
            && exclusive_maximum.is_none()
        {
            return Ok(None);
        }
        let mut number = NumberChecks {
            minimum: minimum.map(|v| self.bound(v, "minimum")).transpose()?,
            maximum: maximum.map(|v| self.bound(v, "maximum")).transpose()?,
            ..NumberChecks::default()
        };
        // A boolean of draft 4 makes `minimum` or `maximum` exclusive.
        // jsonschema 0.9.13 compares the number with the boolean, which
        // raises a Lua error.
        match exclusive_minimum {
            Some(Value::Bool(true)) => number.minimum_exclusive = true,
            Some(v) => number.exclusive_minimum = Some(self.bound(v, "exclusiveMinimum")?),
            None => {}
        }
        match exclusive_maximum {
            Some(Value::Bool(true)) => number.maximum_exclusive = true,
            Some(v) => number.exclusive_maximum = Some(self.bound(v, "exclusiveMaximum")?),
            None => {}
        }
        if let Some(value) = multiple_of {
            number.multiple_of = Some(match value {
                Value::Number(m) if m.trunc() == m || m.is_infinite() => MultipleOf::Integer {
                    modulus: lua::integer(m) as f64,
                    text: lua::number(m),
                },
                Value::Number(m) => MultipleOf::Float {
                    divisor: lua::literal(m),
                    text: lua::number(m),
                },
                // A string is never equal to the number that math.modf()
                // reads from it, so jsonschema divides by it, as written.
                Value::String(s) if code_number(s).is_some() => MultipleOf::Float {
                    divisor: code_number(s),
                    text: String::from_utf8_lossy(s).into_owned(),
                },
                other => {
                    return Err(err(format!(
                        "multipleOf must be a number, got {}",
                        other.type_name()
                    )))
                }
            });
        }
        Ok(Some(number))
    }

    /// The value of `const`, or a table of `enum`.
    fn constant(&self, value: Value<'a>, depth: usize) -> Result<ConstValue, CompileError> {
        if depth > MAX_DEPTH {
            return Err(err("a constant is nested too deeply, or is cyclic"));
        }
        Ok(match value {
            Value::Nil | Value::Null => ConstValue::Null,
            Value::Bool(b) => ConstValue::Bool(b),
            Value::Number(n) => ConstValue::Number(n),
            Value::String(s) => ConstValue::String(s.into()),
            Value::Table(t) => {
                let mut entries = Vec::new();
                for (k, v) in self.table(t).entries() {
                    entries.push((self.constant(*k, depth + 1)?, self.constant(*v, depth + 1)?));
                }
                ConstValue::Table(entries)
            }
            other => ConstValue::Object(other.type_name()),
        })
    }

    /// The default of a property: jsonschema inserts numbers, strings,
    /// booleans and tables.
    fn default_value(&mut self, value: Value<'a>) -> Result<Option<usize>, CompileError> {
        let copied = match value {
            Value::Number(n) => lua::literal(n).map(DefaultValue::Number),
            Value::String(s) => Some(DefaultValue::String(s.into())),
            Value::Bool(b) => Some(DefaultValue::Bool(b)),
            Value::Table(t) => Some(self.default_table(t, 0)?),
            _ => None,
        };
        Ok(copied.map(|d| {
            self.defaults.push(d);
            self.defaults.len() - 1
        }))
    }

    /// `to_lua_code()` of a table: a table constructor with its entries in
    /// the order of `pairs()`.
    fn default_table(&self, t: TableId, depth: usize) -> Result<DefaultValue, CompileError> {
        if depth > MAX_DEPTH {
            return Err(err("a default value is nested too deeply, or is cyclic"));
        }
        let unsupported =
            |v: Value<'_>| err(format!("a default value cannot hold a {}", v.type_name()));
        let mut entries = Vec::new();
        for (k, v) in self.table(t).entries() {
            let key = match *k {
                Value::String(s) => DefaultValue::String(s.into()),
                Value::Bool(b) => DefaultValue::Bool(b),
                Value::Number(n) => {
                    DefaultValue::Number(lua::literal(n).ok_or_else(|| err("table index is nil"))?)
                }
                other => return Err(unsupported(other)),
            };
            let value = match *v {
                Value::String(s) => DefaultValue::String(s.into()),
                Value::Bool(b) => DefaultValue::Bool(b),
                // `inf` and `nan` read back as nil: no entry.
                Value::Number(n) => match lua::literal(n) {
                    Some(n) => DefaultValue::Number(n),
                    None => continue,
                },
                Value::Table(child) => self.default_table(child, depth + 1)?,
                other => return Err(unsupported(other)),
            };
            entries.push((key, value));
        }
        let border = (1..)
            .take_while(|&i| {
                entries
                    .iter()
                    .any(|(k, _)| matches!(k, DefaultValue::Number(n) if *n == i as f64))
            })
            .count();
        Ok(DefaultValue::Table { entries, border })
    }
}

/// The number of a string that jsonschema writes into its code, where
/// only a number literal of Lua, maybe negative and with spaces around it,
/// compiles. A line break would end the string of the message.
fn code_number(s: &[u8]) -> Option<f64> {
    if s.iter().any(|&b| b == b'\n' || b == b'\r') {
        return None;
    }
    let s = s.trim_ascii();
    let (negative, literal) = match s.strip_prefix(b"-") {
        Some(rest) => (true, rest),
        None => (false, s),
    };
    // A literal starts with a digit, or with a dot and a digit: not with a
    // sign or a space, and it is not "inf" or "nan", which tonumber() reads.
    let starts = match literal {
        [d, ..] if d.is_ascii_digit() => true,
        [b'.', d, ..] => d.is_ascii_digit(),
        _ => false,
    };
    if !starts {
        return None;
    }
    luacompat::tonumber(literal).map(|n| if negative { -n } else { n })
}

/// A pattern, as `ngx.re.find(subject, pattern, "jo")` compiles it.
pub(crate) fn regex(pattern: &[u8]) -> Result<Regex, CompileError> {
    pcre::compile(pattern, false).map_err(|e| match e {
        pcre::Error::Invalid(reason) => err(format!("invalid regex '{}': {reason}", text(pattern))),
        pcre::Error::Unsupported(reason) => {
            err(format!("unsupported regex '{}': {reason}", text(pattern)))
        }
    })
}
