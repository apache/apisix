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

//! `$ref` and the identifiers of a schema, as JSON Schema drafts 4, 6 and 7
//! define them, with fragments that are JSON pointers (RFC 6901).
//!
//! A schema in a place where a keyword takes a schema can have an
//! identifier, `$id`, or `id` of draft 4. One with a URI makes the schema a
//! resource of that URI, resolved against the base URI (RFC 3986), and the
//! base URI of its subschemas; one with a plain-name fragment, `#name`,
//! names the schema in its resource. The base URI of the root is `root:`,
//! unless the root has an identifier. A `$ref` is resolved against the base
//! URI of its schema, whose other keywords, an identifier included, are
//! ignored. Its target is a resource of the schema, or one given with it:
//! external schemas are not fetched. Its fragment is a plain name, or a
//! JSON pointer into the resource, where an array takes the index of an
//! item and an object the name of a member.

use std::collections::HashMap;

use crate::error::CompileError;
use crate::lua;
use crate::value::{Doc, Table, TableId, Value};

/// The deepest nesting of schemas that the walk enters, and the longest
/// chain of references.
const MAX_DEPTH: usize = 200;

/// The base URI of a schema without an identifier.
const ROOT: &[u8] = b"root:";

fn err(message: impl Into<String>) -> CompileError {
    CompileError::new(message)
}

fn text(s: &[u8]) -> String {
    String::from_utf8_lossy(s).into_owned()
}

/// The parts of a URI reference (RFC 3986).
#[derive(Default)]
struct Uri<'u> {
    scheme: Option<&'u [u8]>,
    authority: Option<&'u [u8]>,
    path: &'u [u8],
    query: Option<&'u [u8]>,
}

fn parse(s: &[u8]) -> Uri<'_> {
    let mut uri = Uri::default();
    let mut rest = s;
    if let Some(i) = rest
        .iter()
        .position(|&b| matches!(b, b':' | b'/' | b'?' | b'#'))
    {
        if rest[i] == b':' && i > 0 && rest[0].is_ascii_alphabetic() {
            uri.scheme = Some(&rest[..i]);
            rest = &rest[i + 1..];
        }
    }
    if let Some(after) = rest.strip_prefix(b"//") {
        let end = after
            .iter()
            .position(|&b| matches!(b, b'/' | b'?' | b'#'))
            .unwrap_or(after.len());
        uri.authority = Some(&after[..end]);
        rest = &after[end..];
    }
    let end = rest.iter().position(|&b| b == b'?').unwrap_or(rest.len());
    uri.path = &rest[..end];
    if end < rest.len() {
        uri.query = Some(&rest[end + 1..]);
    }
    uri
}

/// RFC 3986, section 5.2.4.
fn remove_dot_segments(path: &[u8]) -> Vec<u8> {
    let mut output: Vec<&[u8]> = Vec::new();
    let absolute = path.starts_with(b"/");
    let segments: Vec<&[u8]> = path.split(|&b| b == b'/').collect();
    let last = segments.len().saturating_sub(1);
    let mut trailing = false;
    for (i, segment) in segments.iter().enumerate() {
        match *segment {
            b"." => trailing = i == last,
            b".." => {
                if output.len() > usize::from(absolute) {
                    output.pop();
                }
                trailing = i == last;
            }
            s => {
                output.push(s);
                trailing = false;
            }
        }
    }
    if trailing {
        output.push(b"");
    }
    let mut joined = output.join(&b'/');
    if absolute && !joined.starts_with(b"/") {
        joined.insert(0, b'/');
    }
    joined
}

/// Resolves a reference without its fragment against a base URI
/// (RFC 3986, section 5.2.2).
fn resolve_uri(base: &[u8], reference: &[u8]) -> Vec<u8> {
    let (b, r) = (parse(base), parse(reference));
    let (scheme, authority, path, query);
    if r.scheme.is_some() {
        scheme = r.scheme;
        authority = r.authority;
        path = remove_dot_segments(r.path);
        query = r.query;
    } else if r.authority.is_some() {
        scheme = b.scheme;
        authority = r.authority;
        path = remove_dot_segments(r.path);
        query = r.query;
    } else {
        scheme = b.scheme;
        authority = b.authority;
        if r.path.is_empty() {
            path = b.path.to_vec();
            query = r.query.or(b.query);
        } else {
            path = if r.path.starts_with(b"/") {
                remove_dot_segments(r.path)
            } else if b.authority.is_some() && b.path.is_empty() {
                remove_dot_segments(&[b"/", r.path].concat())
            } else {
                let dir = b.path.iter().rposition(|&c| c == b'/').map_or(0, |i| i + 1);
                remove_dot_segments(&[&b.path[..dir], r.path].concat())
            };
            query = r.query;
        }
    }
    let mut out = Vec::new();
    if let Some(s) = scheme {
        out.extend(s.iter().map(u8::to_ascii_lowercase));
        out.push(b':');
    }
    if let Some(a) = authority {
        out.extend_from_slice(b"//");
        out.extend(a.iter().map(u8::to_ascii_lowercase));
    }
    out.extend_from_slice(&path);
    if let Some(q) = query {
        out.push(b'?');
        out.extend_from_slice(q);
    }
    out
}

/// Splits a URI at its first `#`.
fn split_fragment(uri: &[u8]) -> (&[u8], Option<&[u8]>) {
    match uri.iter().position(|&b| b == b'#') {
        Some(i) => (&uri[..i], Some(&uri[i + 1..])),
        None => (uri, None),
    }
}

/// Decodes the `%XX` of a URI (RFC 3986).
fn percent_decode(s: &[u8]) -> Vec<u8> {
    let hex = |b: u8| char::from(b).to_digit(16).map(|d| d as u8);
    let mut out = Vec::with_capacity(s.len());
    let mut i = 0;
    while i < s.len() {
        if let (b'%', Some(&a), Some(&b)) = (s[i], s.get(i + 1), s.get(i + 2)) {
            if let (Some(a), Some(b)) = (hex(a), hex(b)) {
                out.push(a << 4 | b);
                i += 3;
                continue;
            }
        }
        out.push(s[i]);
        i += 1;
    }
    out
}

/// A reference token of a JSON pointer (RFC 6901, section 4): `~1` is `/`
/// and `~0` is `~`. Any other `~` makes the pointer invalid.
fn unescape_token(token: &[u8]) -> Option<Vec<u8>> {
    let mut out = Vec::with_capacity(token.len());
    let mut i = 0;
    while i < token.len() {
        if token[i] == b'~' {
            match token.get(i + 1) {
                Some(b'0') => out.push(b'~'),
                Some(b'1') => out.push(b'/'),
                _ => return None,
            }
            i += 2;
        } else {
            out.push(token[i]);
            i += 1;
        }
    }
    Some(out)
}

/// The index of an array that a reference token gives: `0`, or digits
/// without a leading zero (RFC 6901, section 4).
fn array_index(token: &[u8]) -> Option<usize> {
    if token.is_empty()
        || (token.len() > 1 && token[0] == b'0')
        || !token.iter().all(u8::is_ascii_digit)
    {
        return None;
    }
    std::str::from_utf8(token).ok()?.parse().ok()
}

/// Whether a table is a JSON array: lua-cjson gave it `cjson.array_mt`, or
/// its keys are 1, 2, ... n.
fn is_array(table: &Table<'_>) -> bool {
    table.array_mt() || (table.border() > 0 && table.len() == table.border())
}

/// The keywords that take a schema; `items` can take an array of schemas.
const SCHEMA_KEYWORDS: &[&[u8]] = &[
    b"additionalItems",
    b"additionalProperties",
    b"not",
    b"contains",
    b"propertyNames",
    b"if",
    b"then",
    b"else",
    b"items",
];
/// The keywords that take an object whose members are schemas.
const SCHEMA_MAP_KEYWORDS: &[&[u8]] = &[
    b"properties",
    b"patternProperties",
    b"definitions",
    b"dependencies",
];
/// The keywords that take an array of schemas.
const SCHEMA_ARRAY_KEYWORDS: &[&[u8]] = &[b"allOf", b"anyOf", b"oneOf"];

pub(crate) struct Store<'d, 'a> {
    doc: &'d Doc<'a>,
    /// The resources by their URI, without a fragment.
    resources: HashMap<Vec<u8>, Value<'a>>,
    /// The schemas with a plain-name fragment, by their URI and name.
    anchors: HashMap<Vec<u8>, Value<'a>>,
    /// The base URI of each schema that the walk entered, as an index into
    /// `uris`.
    base: HashMap<TableId, usize>,
    uris: Vec<Vec<u8>>,
}

impl<'d, 'a> Store<'d, 'a> {
    /// Walks the schema, and the resources given with it by their URI, for
    /// their identifiers.
    pub(crate) fn new(
        doc: &'d Doc<'a>,
        schema: Value<'a>,
        resources: &[(&[u8], Value<'a>)],
    ) -> Self {
        let mut store = Store {
            doc,
            resources: HashMap::new(),
            anchors: HashMap::new(),
            base: HashMap::new(),
            uris: Vec::new(),
        };
        for &(uri, resource) in resources {
            let uri = resolve_uri(b"", split_fragment(uri).0);
            store.resources.insert(uri.clone(), resource);
            store.walk(resource, uri, 0, true);
        }
        store.resources.insert(ROOT.to_vec(), schema);
        store.walk(schema, ROOT.to_vec(), 0, true);
        store
    }

    /// Records the base URI of a schema and of its subschemas, and, when
    /// `register`, the resources and the names that their identifiers give.
    fn walk(&mut self, schema: Value<'a>, mut base: Vec<u8>, depth: usize, register: bool) {
        let Value::Table(t) = schema else {
            return;
        };
        if depth > MAX_DEPTH || self.base.contains_key(&t) {
            return;
        }
        let doc = self.doc;
        let table = doc.table(t);
        // A schema with $ref ignores its other keywords, its identifier too.
        if !matches!(table.get_str(b"$ref"), Some(Value::String(_))) {
            let id = match table.get_str(b"$id") {
                Some(Value::String(id)) => Some(id),
                _ => match table.get_str(b"id") {
                    Some(Value::String(id)) => Some(id),
                    _ => None,
                },
            };
            if let Some(id) = id {
                let (uri, fragment) = split_fragment(id);
                if !uri.is_empty() {
                    base = resolve_uri(&base, uri);
                    if register {
                        self.resources.entry(base.clone()).or_insert(schema);
                    }
                }
                match fragment {
                    Some(name) if register && !name.is_empty() && !name.starts_with(b"/") => {
                        let anchor = [&base[..], b"#", &percent_decode(name)].concat();
                        self.anchors.entry(anchor).or_insert(schema);
                    }
                    _ => {}
                }
            }
        }
        self.base.insert(t, self.uris.len());
        self.uris.push(base.clone());

        let each = |value: Value<'a>| -> Vec<Value<'a>> {
            match value {
                Value::Table(t) => doc.table(t).entries().iter().map(|(_, v)| *v).collect(),
                _ => Vec::new(),
            }
        };
        let mut children = Vec::new();
        for keyword in SCHEMA_KEYWORDS {
            match table.get_str(keyword) {
                Some(Value::Table(items)) if *keyword == b"items" && is_array(doc.table(items)) => {
                    children.extend(each(Value::Table(items)));
                }
                Some(sub) => children.push(sub),
                None => {}
            }
        }
        for keyword in SCHEMA_MAP_KEYWORDS.iter().chain(SCHEMA_ARRAY_KEYWORDS) {
            if let Some(map) = table.get_str(keyword) {
                children.extend(each(map));
            }
        }
        for child in children {
            self.walk(child, base.clone(), depth + 1, register);
        }
    }

    /// Follows the `$ref` of a schema, and of the schema that it refers to,
    /// ignoring the other keywords of a schema that has one.
    pub(crate) fn resolve(&mut self, mut schema: Value<'a>) -> Result<Value<'a>, CompileError> {
        for _ in 0..=MAX_DEPTH {
            let Value::Table(t) = schema else {
                return Ok(schema);
            };
            let reference = match self.doc.table(t).get_str(b"$ref") {
                None => return Ok(schema),
                Some(Value::String(r)) => r,
                Some(other) => return Err(err(format!("invalid $ref: a {}", other.type_name()))),
            };
            let base = self.base.get(&t).map_or(ROOT, |&i| &self.uris[i]);
            let (target, fragment) = split_fragment(reference);
            let uri = resolve_uri(base, target);
            let Some(&resource) = self.resources.get(&uri) else {
                return Err(err(format!(
                    "an external resolver is required to fetch {}",
                    text(&uri)
                )));
            };
            let fragment = fragment.unwrap_or_default();
            schema = if fragment.is_empty() {
                resource
            } else if fragment.starts_with(b"/") {
                let (target, base) = self.pointer(resource, &uri, fragment)?;
                // A pointer can lead where no keyword takes a schema, such as
                // into an unknown keyword: the target and its subschemas
                // have the base URI of the schema that holds them, and their
                // identifiers name nothing.
                if let Value::Table(t) = target {
                    if !self.base.contains_key(&t) {
                        self.walk(target, base, 0, false);
                    }
                }
                target
            } else {
                let anchor = [&uri[..], b"#", &percent_decode(fragment)].concat();
                *self
                    .anchors
                    .get(&anchor)
                    .ok_or_else(|| err(format!("reference not found: {}", text(&anchor))))?
            };
        }
        Err(err("too many nested references"))
    }

    /// The value that a JSON pointer, the fragment of a URI, gives in a
    /// resource. The pointer is split at each `/` before its `%XX` are
    /// decoded, as RFC 3986 (section 2.4) has it: `%2F` is a `/` in a
    /// reference token.
    ///
    /// Gives the value, and the base URI of the deepest schema on the way.
    fn pointer(
        &self,
        resource: Value<'a>,
        uri: &[u8],
        pointer: &[u8],
    ) -> Result<(Value<'a>, Vec<u8>), CompileError> {
        let mut current = resource;
        let mut base = uri;
        for raw in pointer[1..].split(|&b| b == b'/') {
            let not_found = || {
                let mut quoted = Vec::new();
                lua::quote(raw, &mut quoted);
                err(format!(
                    "reference not found: {}#{} (at {})",
                    text(uri),
                    text(pointer),
                    text(&quoted)
                ))
            };
            let token = unescape_token(&percent_decode(raw))
                .ok_or_else(|| err(format!("invalid JSON pointer: {}", text(pointer))))?;
            let Value::Table(t) = current else {
                return Err(not_found());
            };
            if let Some(&i) = self.base.get(&t) {
                base = &self.uris[i];
            }
            let table = self.doc.table(t);
            let found = if is_array(table) {
                array_index(&token).and_then(|i| table.get_int(i + 1))
            } else {
                table.get_str(&token)
            };
            current = found.ok_or_else(not_found)?;
        }
        if let Value::Table(t) = current {
            if let Some(&i) = self.base.get(&t) {
                base = &self.uris[i];
            }
        }
        Ok((current, base.to_vec()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_uris() {
        let r = |base: &str, reference: &str| {
            String::from_utf8(resolve_uri(base.as_bytes(), reference.as_bytes())).unwrap()
        };
        assert_eq!(
            r("http://localhost:1234/tree", "node"),
            "http://localhost:1234/node"
        );
        assert_eq!(
            r("http://localhost:1234/a/b", "../c"),
            "http://localhost:1234/c"
        );
        assert_eq!(
            r("http://localhost:1234/a/b", "/c/./d"),
            "http://localhost:1234/c/d"
        );
        assert_eq!(r("http://localhost:1234", "x"), "http://localhost:1234/x");
        assert_eq!(r("root:", ""), "root:");
        assert_eq!(r("root:", "other.json"), "root:other.json");
        assert_eq!(r("HTTP://Example.COM/x", "y"), "http://example.com/y");
        assert_eq!(r("http://x/y", "https://z/w"), "https://z/w");
    }

    #[test]
    fn reads_json_pointers() {
        assert_eq!(percent_decode(b"a%25b%2"), b"a%b%2");
        assert_eq!(unescape_token(b"a~1b~0c").unwrap(), b"a/b~c");
        assert_eq!(unescape_token(b"~01").unwrap(), b"~1");
        assert_eq!(unescape_token(b"a~2"), None);
        assert_eq!(unescape_token(b"a~"), None);
        assert_eq!(array_index(b"0"), Some(0));
        assert_eq!(array_index(b"12"), Some(12));
        assert_eq!(array_index(b"01"), None);
        assert_eq!(array_index(b"-1"), None);
        assert_eq!(array_index(b""), None);
    }
}
