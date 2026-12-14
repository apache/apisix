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

//! `$ref` and the identifiers of a schema, as `jsonschema.store` of
//! jsonschema 0.9.13 resolves them.
//!
//! The root of a schema has the URI of its `id`, or `root:`. A subschema
//! whose `id` (draft 4) is a URL starts a new root, with that URL resolved
//! against the URI of its root. `$id` (drafts 6 and 7) must have a
//! fragment, which is an alias of its schema, as an `id` that is only a
//! fragment is. A `$ref` is resolved against the URI of the root of the
//! schema that holds it; the fragment is an alias of that root, or a JSON
//! pointer into the schema of the URI. External schemas are not fetched.

use std::collections::{HashMap, HashSet};

use apisix_luacompat::lua as luajit;

use crate::error::CompileError;
use crate::lua;
use crate::value::{Doc, TableId, Value};

/// The deepest nesting of tables that the walk enters, and the longest
/// chain of references.
const MAX_DEPTH: usize = 200;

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

/// `urlunescape()` of the store: `%XX`, then `~0` and `~1`.
fn unescape(part: &[u8]) -> Vec<u8> {
    let hex = |b: u8| char::from(b).to_digit(16).map(|d| d as u8);
    let mut decoded = Vec::with_capacity(part.len());
    let mut i = 0;
    while i < part.len() {
        if let (b'%', Some(&a), Some(&b)) = (part[i], part.get(i + 1), part.get(i + 2)) {
            if let (Some(a), Some(b)) = (hex(a), hex(b)) {
                decoded.push(a << 4 | b);
                i += 3;
                continue;
            }
        }
        decoded.push(part[i]);
        i += 1;
    }
    let mut out = Vec::with_capacity(decoded.len());
    let mut i = 0;
    while i < decoded.len() {
        match (decoded[i], decoded.get(i + 1)) {
            (b'~', Some(b'0')) => {
                out.push(b'~');
                i += 2;
            }
            (b'~', Some(b'1')) => {
                out.push(b'/');
                i += 2;
            }
            (c, _) => {
                out.push(c);
                i += 1;
            }
        }
    }
    out
}

/// A step of the path to a table, for `is_schema()` of the store.
#[derive(Clone, Copy)]
enum Step<'a> {
    Key(&'a [u8]),
    Index,
}

/// Whether a table at this path is a schema, where an `id` counts.
fn is_schema(path: &[Step<'_>]) -> bool {
    let key = |step: Option<&Step<'_>>, names: &[&[u8]]| matches!(step, Some(Step::Key(k)) if names.contains(k));
    let n = path.len();
    let parent = n.checked_sub(1).and_then(|i| path.get(i));
    let grandparent = n.checked_sub(2).and_then(|i| path.get(i));
    n == 0
        || key(
            parent,
            &[
                b"additionalItems",
                b"additionalProperties",
                b"items",
                b"not",
            ],
        )
        || (matches!(parent, Some(Step::Index))
            && key(grandparent, &[b"items", b"allOf", b"anyOf", b"oneOf"]))
        || key(
            grandparent,
            &[
                b"properties",
                b"patternProperties",
                b"definitions",
                b"dependencies",
            ],
        )
}

pub(crate) struct Store<'d, 'a> {
    doc: &'d Doc<'a>,
    /// The main root: the schema that is compiled.
    main: Option<TableId>,
    /// The roots by their URI.
    roots: HashMap<Vec<u8>, TableId>,
    /// The URI of each root.
    uris: HashMap<TableId, Vec<u8>>,
    /// The root of each table that the walk entered.
    base: HashMap<TableId, TableId>,
    /// The aliases of each root.
    aliases: HashMap<TableId, HashMap<Vec<u8>, TableId>>,
}

impl<'d, 'a> Store<'d, 'a> {
    /// `store.new()`: walks the schema for its identifiers.
    pub(crate) fn new(doc: &'d Doc<'a>, schema: Value<'a>) -> Result<Self, CompileError> {
        let mut store = Store {
            doc,
            main: None,
            roots: HashMap::new(),
            uris: HashMap::new(),
            base: HashMap::new(),
            aliases: HashMap::new(),
        };
        if let Value::Table(root) = schema {
            store.main = Some(root);
            let id = match doc.table(root).get_str(b"id") {
                Some(Value::String(id)) => resolve_uri(b"", id),
                _ => b"root:".to_vec(),
            };
            store.insert(root, id, &mut HashSet::new())?;
        }
        Ok(store)
    }

    fn insert(
        &mut self,
        root: TableId,
        uri: Vec<u8>,
        visited: &mut HashSet<TableId>,
    ) -> Result<(), CompileError> {
        if split_fragment(&uri).1.is_some_and(|f| !f.is_empty()) {
            return Err(err("schema ids should not have fragments"));
        }
        self.roots.insert(uri.clone(), root);
        self.uris.insert(root, uri);
        self.aliases.entry(root).or_default();
        self.walk(root, root, &mut Vec::new(), visited)
    }

    fn walk(
        &mut self,
        root: TableId,
        t: TableId,
        path: &mut Vec<Step<'a>>,
        visited: &mut HashSet<TableId>,
    ) -> Result<(), CompileError> {
        if !visited.insert(t) || path.len() > MAX_DEPTH {
            return Ok(());
        }
        let doc = self.doc;
        let table = doc.table(t);
        if let Some(Value::String(id)) = table.get_str(b"$id") {
            match split_fragment(id).1 {
                Some(fragment) => {
                    self.aliases
                        .entry(root)
                        .or_default()
                        .insert(fragment.to_vec(), t);
                }
                None => {
                    return Err(err(format!(
                        "Only location independent id is supported. Unsupported $id: {}",
                        text(id)
                    )))
                }
            }
        }
        if t != root && is_schema(path) {
            if let Some(Value::String(id)) = table.get_str(b"id") {
                match id.strip_prefix(b"#") {
                    // An alias. jsonschema 0.9.13 raises a Lua error here,
                    // indexing the string as a URL.
                    Some(fragment) => {
                        self.aliases
                            .entry(root)
                            .or_default()
                            .insert(fragment.to_vec(), t);
                    }
                    // A new root, which the walk of this root does not
                    // enter.
                    None => {
                        let base = self.uris[&root].clone();
                        let uri = resolve_uri(&base, id);
                        return self.insert(t, uri, visited);
                    }
                }
            }
        }
        self.base.insert(t, root);
        for (k, v) in table.entries() {
            let Value::Table(child) = v else {
                continue;
            };
            let step = match k {
                Value::Number(_) => Step::Index,
                Value::String(name) if *name != b"enum" && !name.starts_with(b"_") => {
                    Step::Key(name)
                }
                _ => continue,
            };
            path.push(step);
            self.walk(root, *child, path, visited)?;
            path.pop();
        }
        Ok(())
    }

    /// `resolve()` of the store: follows `$ref`, ignoring the other keywords
    /// of a schema that has one.
    pub(crate) fn resolve(&self, mut schema: Value<'a>) -> Result<Value<'a>, CompileError> {
        for _ in 0..=MAX_DEPTH {
            let Value::Table(t) = schema else {
                return Ok(schema);
            };
            let reference = match self.doc.table(t).get_str(b"$ref") {
                None => return Ok(schema),
                Some(Value::String(r)) => r,
                Some(other) => return Err(err(format!("invalid $ref: a {}", other.type_name()))),
            };
            let Some(main) = self.main else {
                return Ok(schema);
            };
            let base = self.base.get(&t).copied().unwrap_or(main);
            let (target, fragment) = split_fragment(reference);
            let uri = resolve_uri(&self.uris[&base], target);
            let Some(&root) = self.roots.get(&uri) else {
                return Err(err(format!(
                    "an external resolver is required to fetch {}",
                    text(&uri)
                )));
            };
            let Some(fragment) = fragment else {
                return Ok(Value::Table(root));
            };
            if let Some(&alias) = self.aliases.get(&base).and_then(|a| a.get(fragment)) {
                schema = Value::Table(alias);
                continue;
            }
            schema = Value::Table(root);
            for part in fragment.split(|&b| b == b'/').filter(|p| !p.is_empty()) {
                let Value::Table(t) = schema else {
                    return Err(err(format!(
                        "attempt to index a {} value",
                        schema.type_name()
                    )));
                };
                let found = match luajit::tonumber(part) {
                    Some(n) => self.doc.table(t).get(Value::Number(n + 1.0)),
                    None => self.doc.table(t).get_str(&unescape(part)),
                };
                schema = found.ok_or_else(|| {
                    let mut quoted = Vec::new();
                    lua::quote(&unescape(part), &mut quoted);
                    err(format!(
                        "reference not found: {}#{} (at {})",
                        text(&uri),
                        text(fragment),
                        text(&quoted)
                    ))
                })?;
            }
        }
        Err(err("too many nested references"))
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
    fn unescapes_pointers() {
        assert_eq!(unescape(b"a~1b~0c%25d%2"), b"a/b~c%d%2");
    }
}
