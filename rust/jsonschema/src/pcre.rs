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

//! Translation of PCRE patterns into patterns of the `regex` library.
//!
//! jsonschema 0.9.13 matches the `pattern` and `patternProperties` keywords,
//! and some formats, with `ngx.re.find(subject, pattern, "jo")`: PCRE 8.x
//! without the UTF-8 option, with LF as the newline and with the character
//! tables of the C locale. A pattern is a C string, so it ends at its first
//! NUL byte. apisix-expr translates the patterns of lua-resty-expr with a
//! translator of its own.
//!
//! This module parses a pattern the way `pcre_compile()` does and rejects
//! what PCRE rejects. It then writes an equivalent pattern for
//! `regex::bytes`, which matches in time linear in the subject. The pattern
//! it writes uses only byte sets, groups, repetitions and assertions, so no
//! flag of the `regex` library changes its meaning: case-insensitive matching
//! is folded into the byte sets here, with the ASCII-only case folding of
//! PCRE's C locale tables. Features that need backtracking (back references,
//! lookaround, atomic groups, possessive quantifiers, recursion,
//! conditionals and backtracking verbs), and the few that the `regex` library
//! cannot express, are refused.

use std::fmt::Write;

use regex::bytes::{Regex, RegexBuilder};

/// Why a pattern is not translated.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Error {
    /// PCRE rejects the pattern.
    Invalid(&'static str),
    /// PCRE accepts the pattern, but it cannot be translated.
    Unsupported(String),
}

/// `PARENS_NEST_LIMIT` of PCRE.
const PARENS_NEST_LIMIT: u32 = 250;
/// `MAX_NAME_SIZE` of PCRE.
const MAX_NAME_SIZE: usize = 32;
/// The largest count of a `{n,m}` quantifier.
const MAX_REPEAT: u32 = 65535;

/// Compiles `pattern` as `ngx.re.find()` does with the options `"jo"`, or
/// `"joi"` when `caseless`. A pattern is a sequence of bytes, as a Lua
/// string is: it does not have to be UTF-8.
pub(crate) fn compile(pattern: impl AsRef<[u8]>, caseless: bool) -> Result<Regex, Error> {
    let bytes = pattern.as_ref();
    let end = bytes.iter().position(|&b| b == 0).unwrap_or(bytes.len());
    let node = Parser::new(&bytes[..end]).parse(caseless)?;
    let mut out = String::new();
    emit(&node, true, &mut out)?;
    // The default nesting limit of the regex library keeps its recursive
    // compiler within a thread stack of 2 MiB; PCRE allows deeper patterns.
    RegexBuilder::new(&out)
        .unicode(false)
        .build()
        .map_err(|err| match err {
            regex::Error::CompiledTooBig(_) => {
                Error::Unsupported("the pattern is too large for the linear-time engine".into())
            }
            err if err.to_string().contains("nest") => {
                Error::Unsupported("the pattern nests too deeply for the linear-time engine".into())
            }
            err => Error::Unsupported(err.to_string()),
        })
}

/// A set of bytes.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct ByteSet([u64; 4]);

impl ByteSet {
    const fn range(lo: u8, hi: u8) -> Self {
        let mut set = [0u64; 4];
        let mut b = lo as usize;
        while b <= hi as usize {
            set[b / 64] |= 1 << (b % 64);
            b += 1;
        }
        Self(set)
    }

    const fn with(self, other: Self) -> Self {
        let Self(a) = self;
        let Self(b) = other;
        Self([a[0] | b[0], a[1] | b[1], a[2] | b[2], a[3] | b[3]])
    }

    const fn byte(b: u8) -> Self {
        Self::range(b, b)
    }

    const fn not(self) -> Self {
        let Self(a) = self;
        Self([!a[0], !a[1], !a[2], !a[3]])
    }

    fn contains(self, b: u8) -> bool {
        self.0[usize::from(b) / 64] & (1 << (b % 64)) != 0
    }

    fn insert(&mut self, b: u8) {
        self.0[usize::from(b) / 64] |= 1 << (b % 64);
    }

    /// Adds the other case of every ASCII letter, as PCRE's C locale table
    /// `fcc` does.
    fn fold_case(self) -> Self {
        let mut set = self;
        for b in (b'A'..=b'Z').chain(b'a'..=b'z') {
            if self.contains(b) {
                set.insert(b ^ 0x20);
            }
        }
        set
    }

    fn len(self) -> u32 {
        self.0.iter().map(|w| w.count_ones()).sum()
    }
}

const ANY: ByteSet = ByteSet::range(0, 255);
const NEWLINE: ByteSet = ByteSet::byte(b'\n');
const DIGIT: ByteSet = ByteSet::range(b'0', b'9');
const UPPER: ByteSet = ByteSet::range(b'A', b'Z');
const LOWER: ByteSet = ByteSet::range(b'a', b'z');
const ALPHA: ByteSet = UPPER.with(LOWER);
const ALNUM: ByteSet = ALPHA.with(DIGIT);
const WORD: ByteSet = ALNUM.with(ByteSet::byte(b'_'));
const SPACE: ByteSet = ByteSet::range(0x09, 0x0d).with(ByteSet::byte(b' '));
const HSPACE: ByteSet = ByteSet::byte(0x09)
    .with(ByteSet::byte(b' '))
    .with(ByteSet::byte(0xa0));
const VSPACE: ByteSet = ByteSet::range(0x0a, 0x0d).with(ByteSet::byte(0x85));

/// The general categories of Unicode that bytes have, read as code points
/// of Latin-1: without the UTF-8 option, PCRE tests `\p` on the code point
/// that a byte is.
#[derive(Clone, Copy, PartialEq, Eq)]
#[rustfmt::skip]
enum Category {
    Cc, Cf, Ll, Lo, Lu, Nd, No, Pc, Pd, Pe, Pf, Pi, Po, Ps, Sc, Sk, Sm, So, Zs,
}

use Category::*;

/// The category of each byte, as PCRE 8.45 gives it.
#[rustfmt::skip]
const CATEGORIES: [Category; 256] = [
    Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc,
    Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc,
    Zs, Po, Po, Po, Sc, Po, Po, Po, Ps, Pe, Po, Sm, Po, Pd, Po, Po,
    Nd, Nd, Nd, Nd, Nd, Nd, Nd, Nd, Nd, Nd, Po, Po, Sm, Sm, Sm, Po,
    Po, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu,
    Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Ps, Po, Pe, Sk, Pc,
    Sk, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll,
    Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ps, Sm, Pe, Sm, Cc,
    Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc,
    Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc, Cc,
    Zs, Po, Sc, Sc, Sc, Sc, So, Po, Sk, So, Lo, Pi, Sm, Cf, So, Sk,
    So, Sm, No, No, Sk, Ll, Po, Po, Sk, No, Lo, Pf, No, No, No, Po,
    Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Lu,
    Lu, Lu, Lu, Lu, Lu, Lu, Lu, Sm, Lu, Lu, Lu, Lu, Lu, Lu, Lu, Ll,
    Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll,
    Ll, Ll, Ll, Ll, Ll, Ll, Ll, Sm, Ll, Ll, Ll, Ll, Ll, Ll, Ll, Ll,
];

impl Category {
    fn name(self) -> &'static [u8] {
        match self {
            Cc => b"Cc",
            Cf => b"Cf",
            Ll => b"Ll",
            Lo => b"Lo",
            Lu => b"Lu",
            Nd => b"Nd",
            No => b"No",
            Pc => b"Pc",
            Pd => b"Pd",
            Pe => b"Pe",
            Pf => b"Pf",
            Pi => b"Pi",
            Po => b"Po",
            Ps => b"Ps",
            Sc => b"Sc",
            Sk => b"Sk",
            Sm => b"Sm",
            So => b"So",
            Zs => b"Zs",
        }
    }
}

/// The general categories that PCRE knows.
const CATEGORY_NAMES: [&[u8]; 30] = [
    b"Cc", b"Cf", b"Cn", b"Co", b"Cs", b"Ll", b"Lm", b"Lo", b"Lt", b"Lu", b"Mc", b"Me", b"Mn",
    b"Nd", b"Nl", b"No", b"Pc", b"Pd", b"Pe", b"Pf", b"Pi", b"Po", b"Ps", b"Sc", b"Sk", b"Sm",
    b"So", b"Zl", b"Zp", b"Zs",
];

/// The bytes of a category, or of a major category, such as `L`.
fn category(test: impl Fn(&[u8]) -> bool) -> ByteSet {
    let mut set = ByteSet::default();
    for b in 0..=255u8 {
        if test(CATEGORIES[usize::from(b)].name()) {
            set.insert(b);
        }
    }
    set
}

/// The bytes with the property `name` of `\p{name}`. `None` is a script
/// other than Latin and Common, which no byte has, or a name that PCRE does
/// not know.
fn property(name: &[u8]) -> Option<ByteSet> {
    let letters = || category(|c| c[0] == b'L');
    let alnum = || letters().with(category(|c| c[0] == b'N'));
    let latin = ByteSet::range(b'A', b'Z')
        .with(ByteSet::range(b'a', b'z'))
        .with(ByteSet::byte(0xaa))
        .with(ByteSet::byte(0xba))
        .with(ByteSet::range(0xc0, 0xd6))
        .with(ByteSet::range(0xd8, 0xf6))
        .with(ByteSet::range(0xf8, 0xff));
    Some(match name {
        b"Any" => ANY,
        b"L&" => category(|c| matches!(c, b"Ll" | b"Lt" | b"Lu")),
        [major @ (b'C' | b'L' | b'M' | b'N' | b'P' | b'S' | b'Z')] => category(|c| c[0] == *major),
        _ if CATEGORY_NAMES.contains(&name) => category(|c| c == name),
        b"Latin" => latin,
        b"Common" => latin.not(),
        b"Xan" => alnum(),
        b"Xwd" => alnum().with(ByteSet::byte(b'_')),
        // The spaces of Perl and of POSIX are the same in PCRE 8.34 and
        // later: \h, \v and the separators.
        b"Xps" | b"Xsp" => HSPACE.with(VSPACE).with(category(|c| c[0] == b'Z')),
        b"Xuc" => ByteSet::byte(b'$')
            .with(ByteSet::byte(b'@'))
            .with(ByteSet::byte(b'`'))
            .with(ByteSet::range(0xa0, 0xff)),
        _ => return None,
    })
}

/// The POSIX classes of the C locale, by name.
fn posix_class(name: &[u8]) -> Option<ByteSet> {
    Some(match name {
        b"alpha" => ALPHA,
        b"lower" => LOWER,
        b"upper" => UPPER,
        b"alnum" => ALNUM,
        b"ascii" => ByteSet::range(0, 0x7f),
        b"blank" => ByteSet::byte(b'\t').with(ByteSet::byte(b' ')),
        b"cntrl" => ByteSet::range(0, 0x1f).with(ByteSet::byte(0x7f)),
        b"digit" => DIGIT,
        b"graph" => ByteSet::range(0x21, 0x7e),
        b"print" => ByteSet::range(0x20, 0x7e),
        b"punct" => ByteSet::range(0x21, 0x2f)
            .with(ByteSet::range(0x3a, 0x40))
            .with(ByteSet::range(0x5b, 0x60))
            .with(ByteSet::range(0x7b, 0x7e)),
        b"space" => SPACE,
        b"word" => WORD,
        b"xdigit" => DIGIT
            .with(ByteSet::range(b'A', b'F'))
            .with(ByteSet::range(b'a', b'f')),
        _ => return None,
    })
}

/// A parsed pattern.
#[derive(Debug, PartialEq)]
enum Node {
    Empty,
    /// One byte of the set.
    Set(ByteSet),
    Concat(Vec<Node>),
    Alt(Vec<Node>),
    Repeat {
        node: Box<Node>,
        min: u32,
        max: Option<u32>,
        greedy: bool,
    },
    Look(Look),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Look {
    /// `^` without the multiline option, `\A` and `\G`: the start of the
    /// subject. (`\G` is the start offset of the match, which is 0.)
    Start,
    /// `^` with the multiline option: the start, or after a newline that is
    /// not the last byte.
    LineStart,
    /// `\z`.
    End,
    /// `$` without the multiline option, and `\Z`: the end, or before a
    /// newline that is the last byte.
    EndOrFinalNewline,
    /// `$` with the multiline option: the end, or before any newline.
    LineEnd,
    WordBoundary,
    NotWordBoundary,
}

/// The options that a pattern can set with `(?imsxJUX)`.
#[derive(Clone, Copy, Debug, Default)]
struct Flags {
    caseless: bool,
    multiline: bool,
    dotall: bool,
    extended: bool,
    dupnames: bool,
    ungreedy: bool,
    extra: bool,
}

/// What an escape sequence stands for.
enum Escape {
    Byte(u8),
    Set(ByteSet),
    Look(Look),
    QuoteStart,
    QuoteEnd,
    BackReference(u32),
    /// A feature that is not translated. `repeatable` is whether PCRE
    /// accepts a quantifier after it.
    Unsupported {
        what: &'static str,
        repeatable: bool,
    },
}

/// What a parenthesis opens.
enum Group {
    Node(Node),
    /// `(?flags)`, which changes the options of the rest of the group.
    Options,
}

struct Parser<'p> {
    pattern: &'p [u8],
    pos: usize,
    /// Capturing groups opened so far.
    groups: u32,
    names: Vec<&'p [u8]>,
    depth: u32,
    /// The highest group that a back reference names.
    back_reference: u32,
    /// The first feature found that is not translated.
    unsupported: Option<&'static str>,
}

fn is_word(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

fn hex_value(b: u8) -> Option<u32> {
    char::from(b).to_digit(16)
}

/// `is_counted_repeat()` of PCRE: whether `{` starts a quantifier, given the
/// bytes after it.
fn is_counted_repeat(p: &[u8]) -> bool {
    let digits = |i: usize| {
        p[i.min(p.len())..]
            .iter()
            .take_while(|b| b.is_ascii_digit())
            .count()
    };
    let n = digits(0);
    if n == 0 {
        return false;
    }
    match p.get(n) {
        Some(b'}') => true,
        Some(b',') => {
            if p.get(n + 1) == Some(&b'}') {
                return true;
            }
            let m = digits(n + 1);
            m > 0 && p.get(n + 1 + m) == Some(&b'}')
        }
        _ => false,
    }
}

impl<'p> Parser<'p> {
    fn new(pattern: &'p [u8]) -> Self {
        Self {
            pattern,
            pos: 0,
            groups: 0,
            names: Vec::new(),
            depth: 0,
            back_reference: 0,
            unsupported: None,
        }
    }

    fn parse(mut self, caseless: bool) -> Result<Node, Error> {
        let mut flags = Flags {
            caseless,
            ..Flags::default()
        };
        let node = self.alternation(&mut flags)?;
        if self.pos < self.pattern.len() {
            return Err(Error::Invalid("unmatched parentheses"));
        }
        if self.back_reference > self.groups {
            return Err(Error::Invalid("reference to non-existent subpattern"));
        }
        match self.unsupported {
            Some(what) => Err(Error::Unsupported(what.into())),
            None => Ok(node),
        }
    }

    fn peek(&self) -> Option<u8> {
        self.pattern.get(self.pos).copied()
    }

    fn peek_at(&self, n: usize) -> Option<u8> {
        self.pattern.get(self.pos + n).copied()
    }

    fn rest(&self) -> &'p [u8] {
        &self.pattern[self.pos.min(self.pattern.len())..]
    }

    fn unsupported(&mut self, what: &'static str) {
        self.unsupported.get_or_insert(what);
    }

    /// Branches separated by `|`, up to `)` or the end of the pattern.
    fn alternation(&mut self, flags: &mut Flags) -> Result<Node, Error> {
        let mut branches = vec![self.branch(flags)?];
        while self.peek() == Some(b'|') {
            self.pos += 1;
            branches.push(self.branch(flags)?);
        }
        Ok(if branches.len() == 1 {
            branches.remove(0)
        } else {
            Node::Alt(branches)
        })
    }

    /// One branch: `compile_branch()` of PCRE. A quantifier applies to the
    /// last item, which PCRE calls `previous`; `repeatable` is whether there
    /// is one.
    fn branch(&mut self, flags: &mut Flags) -> Result<Node, Error> {
        let mut items: Vec<Node> = Vec::new();
        let mut repeatable = false;
        let mut quoting = false;
        loop {
            if quoting {
                match self.peek() {
                    None => {}
                    Some(b'\\') if self.peek_at(1) == Some(b'E') => {
                        quoting = false;
                        self.pos += 2;
                        continue;
                    }
                    Some(b) => {
                        self.pos += 1;
                        items.push(literal(b, flags));
                        repeatable = true;
                        continue;
                    }
                }
            }
            if flags.extended && self.skip_extended() {
                continue;
            }
            if self.rest().starts_with(b"(?#") {
                match self.rest().iter().position(|&b| b == b')') {
                    Some(i) => self.pos += i + 1,
                    None => return Err(Error::Invalid("missing ) after comment")),
                }
                continue;
            }
            let Some(c) = self.peek() else { break };
            match c {
                b'|' | b')' => break,
                b'*' | b'+' | b'?' => {
                    self.pos += 1;
                    let (min, max) = match c {
                        b'*' => (0, None),
                        b'+' => (1, None),
                        _ => (0, Some(1)),
                    };
                    self.repeat(&mut items, &mut repeatable, min, max, flags)?;
                }
                b'{' if is_counted_repeat(&self.rest()[1..]) => {
                    self.pos += 1;
                    let (min, max) = self.repeat_counts()?;
                    self.repeat(&mut items, &mut repeatable, min, max, flags)?;
                }
                b'^' | b'$' => {
                    self.pos += 1;
                    items.push(Node::Look(match (c, flags.multiline) {
                        (b'^', false) => Look::Start,
                        (b'^', true) => Look::LineStart,
                        (_, false) => Look::EndOrFinalNewline,
                        (_, true) => Look::LineEnd,
                    }));
                    repeatable = false;
                }
                b'.' => {
                    self.pos += 1;
                    items.push(Node::Set(if flags.dotall { ANY } else { NEWLINE.not() }));
                    repeatable = true;
                }
                b'[' => {
                    items.push(Node::Set(self.class(flags)?));
                    repeatable = true;
                }
                b'(' => match self.group(flags)? {
                    Group::Node(node) => {
                        items.push(node);
                        repeatable = true;
                    }
                    Group::Options => repeatable = false,
                },
                b'\\' => {
                    self.pos += 1;
                    match self.escape(flags, false)? {
                        Escape::Byte(b) => {
                            items.push(literal(b, flags));
                            repeatable = true;
                        }
                        Escape::Set(set) => {
                            items.push(Node::Set(set));
                            repeatable = true;
                        }
                        Escape::Look(look) => {
                            items.push(Node::Look(look));
                            repeatable = false;
                        }
                        Escape::QuoteStart => {
                            if self.rest().starts_with(b"\\E") {
                                self.pos += 2;
                            } else {
                                quoting = true;
                            }
                        }
                        Escape::QuoteEnd => {}
                        Escape::BackReference(n) => {
                            self.back_reference = self.back_reference.max(n);
                            self.unsupported("back references");
                            items.push(Node::Empty);
                            repeatable = true;
                        }
                        Escape::Unsupported {
                            what,
                            repeatable: r,
                        } => {
                            self.unsupported(what);
                            items.push(Node::Empty);
                            repeatable = r;
                        }
                    }
                }
                _ => {
                    self.pos += 1;
                    items.push(literal(c, flags));
                    repeatable = true;
                }
            }
        }
        Ok(concat(items))
    }

    /// Skips white space and `#` comments in extended mode.
    fn skip_extended(&mut self) -> bool {
        let start = self.pos;
        loop {
            while self.peek().is_some_and(|b| SPACE.contains(b)) {
                self.pos += 1;
            }
            if self.peek() != Some(b'#') {
                break;
            }
            match self.rest().iter().position(|&b| b == b'\n') {
                Some(i) => self.pos += i + 1,
                None => self.pos = self.pattern.len(),
            }
        }
        self.pos > start
    }

    /// Applies a quantifier to the last item. After a quantifier there is
    /// none, so `a**` is invalid, as in PCRE.
    fn repeat(
        &mut self,
        items: &mut Vec<Node>,
        repeatable: &mut bool,
        min: u32,
        max: Option<u32>,
        flags: &Flags,
    ) -> Result<(), Error> {
        if !*repeatable {
            return Err(Error::Invalid("nothing to repeat"));
        }
        let mut greedy = !flags.ungreedy;
        match self.peek() {
            Some(b'+') => {
                self.pos += 1;
                self.unsupported("possessive quantifiers");
            }
            Some(b'?') => {
                self.pos += 1;
                greedy = !greedy;
            }
            _ => {}
        }
        let node = items.pop().unwrap_or(Node::Empty);
        items.push(Node::Repeat {
            node: Box::new(node),
            min,
            max,
            greedy,
        });
        *repeatable = false;
        Ok(())
    }

    /// `read_repeat_counts()` of PCRE, after `{`.
    fn repeat_counts(&mut self) -> Result<(u32, Option<u32>), Error> {
        let mut number = || {
            let mut n: u32 = 0;
            while let Some(b) = self.peek().filter(u8::is_ascii_digit) {
                self.pos += 1;
                n = n * 10 + u32::from(b - b'0');
                if n > MAX_REPEAT {
                    return Err(Error::Invalid("number too big in {} quantifier"));
                }
            }
            Ok(n)
        };
        let min = number()?;
        let max = if self.peek() == Some(b'}') {
            Some(min)
        } else {
            self.pos += 1; // ','
            if self.peek() == Some(b'}') {
                None
            } else {
                let mut n: u32 = 0;
                while let Some(b) = self.peek().filter(u8::is_ascii_digit) {
                    self.pos += 1;
                    n = n * 10 + u32::from(b - b'0');
                    if n > MAX_REPEAT {
                        return Err(Error::Invalid("number too big in {} quantifier"));
                    }
                }
                if n < min {
                    return Err(Error::Invalid("numbers out of order in {} quantifier"));
                }
                Some(n)
            }
        };
        self.pos += 1; // '}'
        Ok((min, max))
    }

    /// A parenthesis, at `(`.
    fn group(&mut self, flags: &mut Flags) -> Result<Group, Error> {
        self.pos += 1;
        if self.peek() == Some(b'*')
            && self
                .peek_at(1)
                .is_some_and(|b| b == b':' || b.is_ascii_alphabetic())
        {
            // A backtracking verb, or an option such as (*UTF8).
            match self.rest().iter().position(|&b| b == b')') {
                Some(i) => self.pos += i + 1,
                None => return Err(Error::Invalid("(*VERB) not recognized or malformed")),
            }
            self.unsupported("(*VERB) items");
            return Ok(Group::Node(Node::Empty));
        }
        if self.peek() != Some(b'?') {
            self.groups += 1;
            return self.group_body(*flags).map(Group::Node);
        }
        self.pos += 1;
        let c = self.peek();
        match c {
            Some(b':') => {
                self.pos += 1;
                self.group_body(*flags).map(Group::Node)
            }
            Some(b'|' | b'>' | b'=' | b'!') => {
                self.pos += 1;
                self.unsupported(match c {
                    Some(b'|') => "branch reset groups",
                    Some(b'>') => "atomic groups",
                    _ => "lookahead assertions",
                });
                self.group_body(*flags).map(Group::Node)
            }
            Some(b'<') => match self.peek_at(1) {
                Some(b'=' | b'!') => {
                    self.pos += 2;
                    self.unsupported("lookbehind assertions");
                    self.group_body(*flags).map(Group::Node)
                }
                Some(b) if is_word(b) => {
                    self.pos += 1;
                    self.named_group(b'>', *flags)
                }
                _ => Err(Error::Invalid("unrecognized character after (?<")),
            },
            Some(b'\'') => {
                self.pos += 1;
                self.named_group(b'\'', *flags)
            }
            Some(b'P') => match self.peek_at(1) {
                Some(b'<') => {
                    self.pos += 2;
                    self.named_group(b'>', *flags)
                }
                Some(b'=' | b'>') => Err(Error::Unsupported(
                    "named back references and subroutine calls".into(),
                )),
                _ => Err(Error::Invalid("unrecognized character after (?P")),
            },
            Some(b'(') => Err(Error::Unsupported("conditional groups".into())),
            Some(b'C') => Err(Error::Unsupported("callouts".into())),
            Some(b'R' | b'&' | b'+' | b'0'..=b'9') => {
                Err(Error::Unsupported("recursion and subroutine calls".into()))
            }
            Some(b'-') if self.peek_at(1).is_some_and(|b| b.is_ascii_digit()) => {
                Err(Error::Unsupported("recursion and subroutine calls".into()))
            }
            _ => {
                // Options, which apply to the rest of the group (and its next
                // branches), or to a group that follows a ':'.
                let mut new = *flags;
                let mut on = true;
                loop {
                    let Some(b) = self.peek() else {
                        return Err(Error::Invalid("unrecognized character after (? or (?-"));
                    };
                    self.pos += 1;
                    match b {
                        b')' => {
                            *flags = new;
                            return Ok(Group::Options);
                        }
                        b':' => return self.group_body(new).map(Group::Node),
                        b'-' => on = false,
                        b'i' => new.caseless = on,
                        b'm' => new.multiline = on,
                        b's' => new.dotall = on,
                        b'x' => new.extended = on,
                        b'J' => new.dupnames = on,
                        b'U' => new.ungreedy = on,
                        b'X' => new.extra = on,
                        _ => return Err(Error::Invalid("unrecognized character after (? or (?-")),
                    }
                }
            }
        }
    }

    /// The name of a named group, then its body.
    fn named_group(&mut self, terminator: u8, flags: Flags) -> Result<Group, Error> {
        if self.peek().is_some_and(|b| b.is_ascii_digit()) {
            return Err(Error::Invalid("group name must start with a non-digit"));
        }
        let start = self.pos;
        while self.peek().is_some_and(is_word) {
            self.pos += 1;
        }
        let name = &self.pattern[start..self.pos];
        if self.peek() != Some(terminator) {
            return Err(Error::Invalid(
                "syntax error in subpattern name (missing terminator)",
            ));
        }
        self.pos += 1;
        if name.len() > MAX_NAME_SIZE {
            return Err(Error::Invalid(
                "subpattern name is too long (maximum 32 characters)",
            ));
        }
        if !flags.dupnames && self.names.contains(&name) {
            return Err(Error::Invalid("two named subpatterns have the same name"));
        }
        self.names.push(name);
        self.groups += 1;
        self.group_body(flags).map(Group::Node)
    }

    /// The branches of a group, and its `)`.
    fn group_body(&mut self, mut flags: Flags) -> Result<Node, Error> {
        self.depth += 1;
        if self.depth > PARENS_NEST_LIMIT {
            return Err(Error::Invalid("parentheses are too deeply nested"));
        }
        let node = self.alternation(&mut flags)?;
        if self.peek() != Some(b')') {
            return Err(Error::Invalid("missing )"));
        }
        self.pos += 1;
        self.depth -= 1;
        Ok(node)
    }

    /// An escape sequence, after the backslash: `check_escape()` of PCRE and
    /// the handling of its result.
    fn escape(&mut self, flags: &Flags, in_class: bool) -> Result<Escape, Error> {
        let Some(c) = self.peek() else {
            return Err(Error::Invalid("\\ at end of pattern"));
        };
        self.pos += 1;
        // Escapes that mean a letter in a class; with (?X), PCRE rejects them
        // there.
        let class_letter = |flags: &Flags| {
            if flags.extra {
                Err(Error::Invalid("invalid escape sequence in character class"))
            } else {
                Ok(Escape::Byte(c))
            }
        };
        Ok(match c {
            b'a' => Escape::Byte(0x07),
            b'e' => Escape::Byte(0x1b),
            b'f' => Escape::Byte(0x0c),
            b'n' => Escape::Byte(b'\n'),
            b'r' => Escape::Byte(b'\r'),
            b't' => Escape::Byte(b'\t'),
            b'd' => Escape::Set(DIGIT),
            b'D' => Escape::Set(DIGIT.not()),
            b'w' => Escape::Set(WORD),
            b'W' => Escape::Set(WORD.not()),
            b's' => Escape::Set(SPACE),
            b'S' => Escape::Set(SPACE.not()),
            b'h' => Escape::Set(HSPACE),
            b'H' => Escape::Set(HSPACE.not()),
            b'v' => Escape::Set(VSPACE),
            b'V' => Escape::Set(VSPACE.not()),
            b'N' => {
                if self.peek() == Some(b'{') && !is_counted_repeat(&self.rest()[1..]) {
                    return Err(Error::Invalid(
                        "PCRE does not support \\L, \\l, \\N{name}, \\U, or \\u",
                    ));
                }
                if in_class {
                    return Err(Error::Invalid("\\N is not supported in a class"));
                }
                Escape::Set(NEWLINE.not())
            }
            b'L' | b'l' | b'U' | b'u' => {
                return Err(Error::Invalid(
                    "PCRE does not support \\L, \\l, \\N{name}, \\U, or \\u",
                ))
            }
            b'E' => Escape::QuoteEnd,
            b'Q' => Escape::QuoteStart,
            b'b' if in_class => Escape::Byte(0x08),
            b'A' | b'B' | b'C' | b'G' | b'K' | b'R' | b'X' | b'Z' | b'z' | b'k' if in_class => {
                return class_letter(flags)
            }
            b'A' | b'G' => Escape::Look(Look::Start),
            b'z' => Escape::Look(Look::End),
            b'Z' => Escape::Look(Look::EndOrFinalNewline),
            b'b' => Escape::Look(Look::WordBoundary),
            b'B' => Escape::Look(Look::NotWordBoundary),
            b'C' => Escape::Set(ANY),
            b'K' => Escape::Unsupported {
                what: "\\K",
                repeatable: false,
            },
            b'R' => Escape::Unsupported {
                what: "\\R",
                repeatable: true,
            },
            b'X' => Escape::Unsupported {
                what: "\\X",
                repeatable: true,
            },
            b'p' | b'P' => {
                // A Unicode property: \pL, \p{Lu} or \p{^Lu}.
                let mut negated = c == b'P';
                let name = match self.peek() {
                    None => return Err(Error::Invalid("malformed \\P or \\p sequence")),
                    Some(b'{') => {
                        let rest = &self.rest()[1..];
                        let Some(end) = rest.iter().position(|&b| b == b'}') else {
                            return Err(Error::Invalid("malformed \\P or \\p sequence"));
                        };
                        self.pos += end + 2;
                        match rest[..end].strip_prefix(b"^") {
                            Some(name) => {
                                negated = !negated;
                                name
                            }
                            None => &rest[..end],
                        }
                    }
                    Some(_) => {
                        self.pos += 1;
                        &self.pattern[self.pos - 1..self.pos]
                    }
                };
                match property(name) {
                    Some(set) => Escape::Set(if negated { set.not() } else { set }),
                    None => Escape::Unsupported {
                        what: "Unicode scripts other than Latin and Common",
                        repeatable: true,
                    },
                }
            }
            b'g' if in_class => Escape::Byte(b'g'),
            b'g' => return self.g_reference(),
            b'k' => {
                if !matches!(self.peek(), Some(b'<' | b'\'' | b'{')) {
                    return Err(Error::Invalid(
                        "\\k is not followed by a braced, angle-bracketed, or quoted name",
                    ));
                }
                return Err(Error::Unsupported("back references".into()));
            }
            b'c' => {
                let Some(b) = self.peek() else {
                    return Err(Error::Invalid("\\c at end of pattern"));
                };
                if !b.is_ascii() {
                    return Err(Error::Invalid("\\c must be followed by an ASCII character"));
                }
                self.pos += 1;
                Escape::Byte(b.to_ascii_uppercase() ^ 0x40)
            }
            b'x' => Escape::Byte(self.hex()?),
            b'o' => Escape::Byte(self.braced_octal()?),
            b'0' => Escape::Byte(self.octal(0)?),
            b'1'..=b'9' => {
                if !in_class {
                    // Digits are a back reference if the number is below 8,
                    // or if that many groups were opened before.
                    let start = self.pos;
                    let mut n = u64::from(c - b'0');
                    while let Some(d) = self.peek().filter(u8::is_ascii_digit) {
                        if n > (i32::MAX / 10 - 1) as u64 {
                            return Err(Error::Invalid("number is too big"));
                        }
                        self.pos += 1;
                        n = n * 10 + u64::from(d - b'0');
                    }
                    if n < 8 || n <= u64::from(self.groups) {
                        return Ok(Escape::BackReference(n as u32));
                    }
                    self.pos = start;
                }
                if c >= b'8' {
                    Escape::Byte(c)
                } else {
                    Escape::Byte(self.octal(u32::from(c - b'0'))?)
                }
            }
            c if c.is_ascii_alphanumeric() => {
                if flags.extra {
                    return Err(Error::Invalid("unrecognized character follows \\"));
                }
                Escape::Byte(c)
            }
            c => Escape::Byte(c),
        })
    }

    /// `\g` outside a class, after the `g`: a back reference by number
    /// (`\g1`, `\g{-1}`) or by name (`\g{name}`), or a subroutine call
    /// (`\g<name>`).
    fn g_reference(&mut self) -> Result<Escape, Error> {
        if matches!(self.peek(), Some(b'<' | b'\'')) {
            return Err(Error::Unsupported("subroutine calls".into()));
        }
        let braced = self.peek() == Some(b'{');
        if braced {
            let name = self.rest()[1..]
                .iter()
                .find(|&&b| b == b'}' || !(b == b'-' || b.is_ascii_digit()));
            if name.is_some_and(|&b| b != b'}') {
                return Err(Error::Unsupported("back references".into()));
            }
            self.pos += 1;
        }
        let negated = self.peek() == Some(b'-');
        if negated {
            self.pos += 1;
        }
        let mut n: u64 = 0;
        while let Some(d) = self.peek().filter(u8::is_ascii_digit) {
            if n > (i32::MAX / 10 - 1) as u64 {
                return Err(Error::Invalid("number is too big"));
            }
            self.pos += 1;
            n = n * 10 + u64::from(d - b'0');
        }
        if braced {
            if self.peek() != Some(b'}') {
                return Err(Error::Invalid(
                    "\\g is not followed by a braced, angle-bracketed, or quoted name/number or by a plain number",
                ));
            }
            self.pos += 1;
        }
        if n == 0 {
            return Err(Error::Invalid("a numbered reference must not be zero"));
        }
        if negated {
            if n > u64::from(self.groups) {
                return Err(Error::Invalid("reference to non-existent subpattern"));
            }
            n = u64::from(self.groups) - (n - 1);
        }
        Ok(Escape::BackReference(n as u32))
    }

    /// Up to two more octal digits after the first one, `first`.
    fn octal(&mut self, first: u32) -> Result<u8, Error> {
        let mut value = first;
        for _ in 0..2 {
            match self.peek() {
                Some(d @ b'0'..=b'7') => {
                    self.pos += 1;
                    value = value * 8 + u32::from(d - b'0');
                }
                _ => break,
            }
        }
        u8::try_from(value).map_err(|_| {
            Error::Invalid("octal value is greater than \\377 in 8-bit non-UTF-8 mode")
        })
    }

    /// `\xhh` or `\x{hh}`, after the `x`.
    fn hex(&mut self) -> Result<u8, Error> {
        if self.peek() != Some(b'{') {
            let mut value = 0;
            for _ in 0..2 {
                match self.peek().and_then(hex_value) {
                    Some(d) => {
                        self.pos += 1;
                        value = value * 16 + d;
                    }
                    None => break,
                }
            }
            return Ok(value as u8);
        }
        self.pos += 1;
        self.braced(16, "non-hex character in \\x{} (closing brace missing?)")
    }

    /// `\o{ooo}`, after the `o`.
    fn braced_octal(&mut self) -> Result<u8, Error> {
        if self.peek() != Some(b'{') {
            return Err(Error::Invalid("missing opening brace after \\o"));
        }
        self.pos += 1;
        self.braced(8, "non-octal character in \\o{} (closing brace missing?)")
    }

    /// The digits of `\x{...}` or `\o{...}`, after the brace.
    fn braced(&mut self, radix: u32, unterminated: &'static str) -> Result<u8, Error> {
        if self.peek() == Some(b'}') {
            return Err(Error::Invalid("digits missing in \\x{} or \\o{}"));
        }
        let digit = |b: Option<u8>| b.and_then(|b| char::from(b).to_digit(radix));
        let mut value: u32 = 0;
        while let Some(d) = digit(self.peek()) {
            self.pos += 1;
            value = value * radix + d;
            if value > 0xff {
                while digit(self.peek()).is_some() {
                    self.pos += 1;
                }
                return Err(Error::Invalid(
                    "character value in \\x{} or \\o{} is too large",
                ));
            }
        }
        if self.peek() != Some(b'}') {
            return Err(Error::Invalid(unterminated));
        }
        self.pos += 1;
        Ok(value as u8)
    }

    /// `check_posix_syntax()` of PCRE, at `[`: the position of the
    /// terminator in `[:name:]`, if this is such an item.
    fn posix_end(&self) -> Option<usize> {
        let p = self.pattern;
        let start = self.pos;
        let terminator = *p.get(start + 1)?;
        if !matches!(terminator, b':' | b'.' | b'=') {
            return None;
        }
        let mut i = start + 2;
        while i < p.len() {
            let b = p[i];
            if b == b'\\' && matches!(p.get(i + 1), Some(b']' | b'\\')) {
                i += 2;
                continue;
            }
            if (b == b'[' && p.get(i + 1) == Some(&terminator)) || b == b']' {
                return None;
            }
            if b == terminator && p.get(i + 1) == Some(&b']') {
                return Some(i);
            }
            i += 1;
        }
        None
    }

    /// A character class, at `[`.
    fn class(&mut self, flags: &Flags) -> Result<ByteSet, Error> {
        if self.posix_end().is_some() {
            return Err(Error::Invalid(if self.peek_at(1) == Some(b':') {
                "POSIX named classes are supported only within a class"
            } else {
                "POSIX collating elements are not supported"
            }));
        }
        self.pos += 1;
        let mut negated = false;
        loop {
            if self.rest().starts_with(b"\\E") {
                self.pos += 2;
            } else if self.rest().starts_with(b"\\Q\\E") {
                self.pos += 4;
            } else if !negated && self.peek() == Some(b'^') {
                negated = true;
                self.pos += 1;
            } else {
                break;
            }
        }
        // Single bytes and ranges, which a caseless class folds...
        let mut bytes = ByteSet::default();
        // ... and \d, [:alpha:] and the like, which it does not.
        let mut types = ByteSet::default();
        let mut quoting = false;
        let mut first = true;
        loop {
            let Some(c) = self.peek() else {
                return Err(Error::Invalid("missing terminating ] for character class"));
            };
            if c == b']' && !quoting && !first {
                self.pos += 1;
                break;
            }
            first = false;
            let lo = if quoting {
                if c == b'\\' && self.peek_at(1) == Some(b'E') {
                    quoting = false;
                    self.pos += 2;
                    continue;
                }
                self.pos += 1;
                c
            } else if c == b'[' && self.posix_end().is_some() {
                let end = self.posix_end().unwrap_or_default();
                if self.peek_at(1) != Some(b':') {
                    return Err(Error::Invalid("POSIX collating elements are not supported"));
                }
                let mut name = &self.pattern[self.pos + 2..end];
                let negate = name.first() == Some(&b'^');
                if negate {
                    name = &name[1..];
                }
                let mut set =
                    posix_class(name).ok_or(Error::Invalid("unknown POSIX class name"))?;
                if flags.caseless && (name == b"lower" || name == b"upper") {
                    set = ALPHA;
                }
                types = types.with(if negate { set.not() } else { set });
                self.pos = end + 2;
                continue;
            } else if c == b'\\' {
                self.pos += 1;
                match self.escape(flags, true)? {
                    Escape::Byte(b) => b,
                    Escape::Set(set) => {
                        types = types.with(set);
                        continue;
                    }
                    Escape::QuoteStart => {
                        if self.rest().starts_with(b"\\E") {
                            self.pos += 2;
                        } else {
                            quoting = true;
                        }
                        continue;
                    }
                    Escape::QuoteEnd => continue,
                    Escape::Look(_) | Escape::BackReference(_) => {
                        self.unsupported("this escape sequence in a class");
                        continue;
                    }
                    Escape::Unsupported { what, .. } => {
                        self.unsupported(what);
                        continue;
                    }
                }
            } else {
                self.pos += 1;
                c
            };

            // A range, unless the '-' ends the class.
            while self.rest().starts_with(b"\\E") {
                quoting = false;
                self.pos += 2;
            }
            if !quoting && self.peek() == Some(b'-') {
                let dash = self.pos;
                self.pos += 1;
                while self.rest().starts_with(b"\\E") {
                    self.pos += 2;
                }
                while self.rest().starts_with(b"\\Q") {
                    self.pos += 2;
                    if self.rest().starts_with(b"\\E") {
                        self.pos += 2;
                        continue;
                    }
                    quoting = true;
                    break;
                }
                match self.peek() {
                    None => self.pos = dash,
                    Some(b']') if !quoting => self.pos = dash,
                    Some(d) => {
                        let hi = if quoting {
                            self.pos += 1;
                            d
                        } else if d == b'\\' {
                            self.pos += 1;
                            match self.escape(flags, true)? {
                                Escape::Byte(b) => b,
                                _ => {
                                    return Err(Error::Invalid("invalid range in character class"))
                                }
                            }
                        } else if d == b'[' && self.posix_end().is_some() {
                            return Err(Error::Invalid("invalid range in character class"));
                        } else {
                            self.pos += 1;
                            d
                        };
                        if hi < lo {
                            return Err(Error::Invalid("range out of order in character class"));
                        }
                        bytes = bytes.with(ByteSet::range(lo, hi));
                        continue;
                    }
                }
            }
            bytes.insert(lo);
        }
        if flags.caseless {
            bytes = bytes.fold_case();
        }
        let set = bytes.with(types);
        Ok(if negated { set.not() } else { set })
    }
}

/// A literal byte, which matches either case when `caseless`.
fn literal(b: u8, flags: &Flags) -> Node {
    let set = ByteSet::byte(b);
    Node::Set(if flags.caseless { set.fold_case() } else { set })
}

/// The items of a branch, without empty items and nested sequences.
fn concat(items: Vec<Node>) -> Node {
    let mut nodes = Vec::with_capacity(items.len());
    for item in items {
        match item {
            Node::Empty => {}
            Node::Concat(inner) => nodes.extend(inner),
            node => nodes.push(node),
        }
    }
    match nodes.len() {
        0 => Node::Empty,
        1 => nodes.remove(0),
        _ => Node::Concat(nodes),
    }
}

/// The least number of bytes that `node` matches.
fn min_len(node: &Node) -> u64 {
    match node {
        Node::Empty | Node::Look(_) => 0,
        Node::Set(_) => 1,
        Node::Concat(nodes) => nodes.iter().map(min_len).fold(0, u64::saturating_add),
        Node::Alt(nodes) => nodes.iter().map(min_len).min().unwrap_or(0),
        Node::Repeat { node, min, .. } => min_len(node).saturating_mul(u64::from(*min)),
    }
}

/// Writes `node` as part of a sequence. `tail` is whether nothing can match
/// after it.
fn emit(node: &Node, tail: bool, out: &mut String) -> Result<(), Error> {
    match node {
        Node::Empty => {}
        Node::Set(set) => emit_set(*set, out),
        Node::Concat(nodes) => {
            for (i, node) in nodes.iter().enumerate() {
                if *node == Node::Look(Look::LineStart) {
                    // The multiline ^ of PCRE does not match after a newline
                    // at the end of the subject, unlike (?m:^). The two agree
                    // when what follows must match at least one byte.
                    if nodes[i + 1..]
                        .iter()
                        .map(min_len)
                        .fold(0, u64::saturating_add)
                        == 0
                    {
                        return Err(unsupported_line_start());
                    }
                    out.push_str("(?m:^)");
                } else {
                    emit(node, tail && i + 1 == nodes.len(), out)?;
                }
            }
        }
        Node::Alt(nodes) => {
            out.push_str("(?:");
            for (i, node) in nodes.iter().enumerate() {
                if i > 0 {
                    out.push('|');
                }
                emit(node, tail, out)?;
            }
            out.push(')');
        }
        Node::Repeat {
            node,
            min,
            max,
            greedy,
        } => {
            if **node == Node::Empty || *max == Some(0) {
                return Ok(());
            }
            // After an iteration that ends with a $ that consumed the final
            // newline, the repetition can stop only if one iteration is
            // enough: (\n$){2} matches "\n\n" in PCRE.
            emit_atom(node, tail && *min <= 1, out)?;
            match max {
                Some(max) if max == min => write!(out, "{{{min}}}"),
                Some(max) => write!(out, "{{{min},{max}}}"),
                None => write!(out, "{{{min},}}"),
            }
            .expect("writing to a String");
            if !greedy {
                out.push('?');
            }
        }
        Node::Look(look) => out.push_str(match look {
            Look::Start => "\\A",
            Look::End => "\\z",
            Look::LineEnd => "(?m:$)",
            Look::WordBoundary => "\\b",
            Look::NotWordBoundary => "\\B",
            // Without lookahead, "before a final newline" is written by
            // matching that newline, which is right only if nothing follows.
            Look::EndOrFinalNewline if tail => "(?:\\n?\\z)",
            Look::EndOrFinalNewline => {
                return Err(Error::Unsupported(
                    "$ or \\Z followed by more of the pattern".into(),
                ))
            }
            Look::LineStart => return Err(unsupported_line_start()),
        }),
    }
    Ok(())
}

fn unsupported_line_start() -> Error {
    Error::Unsupported("^ in multiline mode that can match at the end of the subject".into())
}

/// Writes `node` as one item that a quantifier can follow.
fn emit_atom(node: &Node, tail: bool, out: &mut String) -> Result<(), Error> {
    if matches!(node, Node::Set(_) | Node::Alt(_)) {
        return emit(node, tail, out);
    }
    out.push_str("(?:");
    emit(node, tail, out)?;
    out.push(')');
    Ok(())
}

fn emit_set(set: ByteSet, out: &mut String) {
    let byte = |b: u8, out: &mut String| {
        if is_word(b) {
            out.push(char::from(b));
        } else {
            write!(out, "\\x{b:02X}").expect("writing to a String");
        }
    };
    match set.len() {
        0 => out.push_str("[^\\x00-\\xFF]"),
        1 => {
            let b = (0..=255).find(|&b| set.contains(b)).unwrap_or_default();
            byte(b, out);
        }
        _ => {
            out.push('[');
            let mut b = 0usize;
            while b < 256 {
                if !set.contains(b as u8) {
                    b += 1;
                    continue;
                }
                let lo = b;
                while b + 1 < 256 && set.contains((b + 1) as u8) {
                    b += 1;
                }
                write!(out, "\\x{lo:02X}").expect("writing to a String");
                if b > lo {
                    write!(out, "-\\x{b:02X}").expect("writing to a String");
                }
                b += 1;
            }
            out.push(']');
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn translate(pattern: &str, caseless: bool) -> Result<String, Error> {
        let node = Parser::new(pattern.as_bytes()).parse(caseless)?;
        let mut out = String::new();
        emit(&node, true, &mut out)?;
        Ok(out)
    }

    fn is_match(pattern: &str, subject: &[u8]) -> bool {
        compile(pattern, false).unwrap().is_match(subject)
    }

    fn invalid(pattern: &str) -> bool {
        matches!(compile(pattern, false), Err(Error::Invalid(_)))
    }

    fn unsupported(pattern: &str) -> bool {
        matches!(compile(pattern, false), Err(Error::Unsupported(_)))
    }

    #[test]
    fn translation() {
        assert_eq!(translate("", false).unwrap(), "");
        assert_eq!(translate("abc", false).unwrap(), "abc");
        assert_eq!(
            translate("a.c", false).unwrap(),
            "a[\\x00-\\x09\\x0B-\\xFF]c"
        );
        assert_eq!(translate("^a$", false).unwrap(), "\\Aa(?:\\n?\\z)");
        assert_eq!(translate("a|b*", false).unwrap(), "(?:a|b{0,})");
        assert_eq!(translate("(ab)+?", false).unwrap(), "(?:ab){1,}?");
        assert_eq!(translate("a", true).unwrap(), "[\\x41\\x61]");
        assert_eq!(translate("\\d{2,3}", false).unwrap(), "[\\x30-\\x39]{2,3}");
        assert_eq!(
            translate("[^\\x00-\\xff]", false).unwrap(),
            "[^\\x00-\\xFF]"
        );
        assert_eq!(translate("(?m)^a$", false).unwrap(), "(?m:^)a(?m:$)");
    }

    #[test]
    fn empty_set_never_matches() {
        assert!(!is_match("[^\\x00-\\xff]", b"abc"));
        assert!(is_match("a|[^\\x00-\\xff]", b"a"));
    }

    // The behaviors below were observed with ngx.re.find() in
    // apisix-runtime 1.4.3, the runtime of APISIX 3.21.0.
    #[test]
    fn escapes() {
        assert!(is_match("^\\x$", b"\0"));
        assert!(is_match("^\\xg$", b"\0g"));
        assert!(is_match("^\\x414$", b"A4"));
        assert!(is_match("^\\x{0041}$", b"A"));
        assert!(is_match("^\\o{101}$", b"A"));
        assert!(is_match("^\\0123$", b"\n3"));
        assert!(is_match("^\\8$", b"8"));
        assert!(is_match("^\\81$", b"81"));
        assert!(is_match("^\\18$", b"\x018"));
        assert!(is_match("^\\10$", b"\x08"));
        assert!(is_match("^\\1234$", b"S4"));
        assert!(is_match("^\\377$", b"\xff"));
        assert!(is_match("^\\c?$", b"\x7f"));
        assert!(is_match("^\\ca$", b"\x01"));
        assert!(is_match("^\\c{$", b";"));
        assert!(is_match("^\\i\\j\\y\\F$", b"ijyF"));
        assert!(is_match("^a\\Eb$", b"ab"));
        assert!(!is_match("^\\Qa$", b"a"));
        assert!(is_match("^\\Qa$", b"a$"));
        assert!(is_match("^a\\Q", b"a"));
        assert!(is_match("^\\N{2}$", b"ab"));
        assert!(!is_match("(?s)^\\N$", b"\n"));
        for pattern in [
            "\\x{}",
            "\\x{100}",
            "\\x{41",
            "\\x{4g}",
            "\\o",
            "\\o{}",
            "\\o{8}",
            "\\o{400}",
            "\\400",
            "\\1",
            "\\7",
            "\\c",
            "\\c\u{80}",
            "\\N{name}",
            "\\N{2",
            "\\l",
            "\\u",
            "\\L",
            "\\U",
            "\\gx",
            "\\g",
            "\\g{",
            "\\g{1",
            "\\g-1",
            "\\kx",
            "\\",
            "(?X)\\i",
        ] {
            assert!(invalid(pattern), "{pattern:?}");
        }
    }

    #[test]
    fn classes() {
        let set = |pattern: &str| -> Vec<u8> {
            let re = compile(pattern, false).unwrap();
            (0..=255u8).filter(|&b| re.is_match(&[b])).collect()
        };
        assert_eq!(set("^[\\A\\B\\C\\G\\K\\R\\X\\Z\\z\\g\\k]$"), b"ABCGKRXZgkz");
        assert_eq!(set("^[\\b]$"), [8]);
        assert_eq!(set("^[\\1\\7\\8\\9]$"), [1, 7, b'8', b'9']);
        assert_eq!(set("^[]a]$"), b"]a");
        assert_eq!(set("^[\\d-z]$"), b"-0123456789z");
        assert_eq!(set("^[%--]$"), b"%&'()*+,-");
        assert_eq!(set("^[a-]$"), b"-a");
        assert_eq!(set("^[a-b-c]$"), b"-abc");
        assert_eq!(set("^[\\Q]\\E]$"), b"]");
        assert_eq!(set("^[a\\Q-\\Ez]$"), b"-az");
        assert_eq!(set("^[\\x00-\\b]$"), [0, 1, 2, 3, 4, 5, 6, 7, 8]);
        assert_eq!(set("^\\h$"), [0x09, 0x20, 0xa0]);
        assert_eq!(set("^\\v$"), [0x0a, 0x0b, 0x0c, 0x0d, 0x85]);
        assert_eq!(set("^\\s$"), [0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x20]);
        assert_eq!(set("^[[:blank:]]$"), [0x09, 0x20]);
        assert_eq!(set("^[[:^alpha:]]$").len(), 204);
        assert_eq!(set("(?i)^[[:upper:]]$").len(), 52);
        assert!(compile("[\\Q\\E]]", false).is_ok());
        for pattern in [
            "[]",
            "[a",
            "[\\E]",
            "[\\Q]",
            "[\\c]",
            "[\\N]",
            "[a-\\d]",
            "[a-\\b]",
            "[z-a]",
            "[a-[:digit:]]",
            "[[:foo:]]",
            "[[.a.]]",
            "[[=a=]]",
            "[:alpha:]",
            "[[:alpha:]",
            "[\\u]",
            "[\\L]",
        ] {
            assert!(invalid(pattern), "{pattern:?}");
        }
    }

    #[test]
    fn caseless() {
        let re = compile("^\\x41[^b][[:lower:]]$", true).unwrap();
        assert!(re.is_match(b"aCD"));
        assert!(!re.is_match(b"aBD"));
        assert!(!compile("^\\W$", true).unwrap().is_match(b"a"));
        assert!(!compile("^(?-i)a$", true).unwrap().is_match(b"A"));
        assert!(!compile("^\u{e9}$", true)
            .unwrap()
            .is_match("\u{c9}".as_bytes()));
        assert!(is_match("^(a(?i)b|c)$", b"C"));
        assert!(is_match("^a(?i)|b$", b"B"));
        assert!(is_match("^(?i:a)b$", b"Ab"));
        assert!(!is_match("^(?i:a)b$", b"AB"));
    }

    #[test]
    fn quantifiers() {
        assert!(is_match("^a(?#c)*$", b"aaa"));
        assert!(is_match("^a\\E*$", b"aaa"));
        assert!(is_match("^x{,3}$", b"x{,3}"));
        assert!(is_match("^x{1, 3}$", b"x{1, 3}"));
        assert!(is_match("^x{2}{$", b"xx{"));
        assert!(is_match("^a{$", b"a{"));
        assert!(is_match("^x{0}$", b""));
        assert!(compile("a??", false).is_ok());
        assert!(compile("x{65535}", false).is_ok());
        for pattern in [
            "a**", "a{2}{3}", "a*?+", "a+*", "(?i)*", "\\b*", "\\B+", "^*", "$?", "\\A+", "\\z*",
            "\\Z*", "\\G*", "(?#c)*", "\\Q\\E*", "a|*", "(*", "{2}", "x{2,1}", "x{65536}",
        ] {
            assert!(invalid(pattern), "{pattern:?}");
        }
    }

    #[test]
    fn extended() {
        assert!(is_match("(?x)^a b$", b"ab"));
        assert!(is_match("(?x)^a #c\nb$", b"ab"));
        assert!(is_match("(?x)^a +$", b"aaa"));
        assert!(is_match("(?x)^[ ]$", b" "));
        assert!(is_match("(?x)^\\ $", b" "));
        assert!(is_match("(?x)^a{2 }$", b"a{2}"));
        assert!(is_match("(?x)^a\\Q b\\E$", b"a b"));
        assert!(is_match("(?x)^\\x41\x0b$", b"A"));
        assert!(invalid("(?x)( ?i)"));
    }

    #[test]
    fn groups() {
        assert!(compile("(?)(?-)(?i-)(?--i)", false).is_ok());
        assert!(compile("(?''a)(?<n>c)(?'m'd)(?P<o>e)", false).is_ok());
        assert!(compile("(?P<>b)", false).is_ok());
        assert!(invalid("(?''a)(?P<>b)"));
        assert!(compile("(?J)(?<a>x)(?<a>y)", false).is_ok());
        assert!(compile(format!("(?<{}>x)", "a".repeat(32)), false).is_ok());
        assert!(compile(format!("{}a{}", "(".repeat(250), ")".repeat(250)), false).is_ok());
        assert!(compile(format!("{}a{}", "(?:".repeat(250), ")".repeat(250)), false).is_ok());
        for pattern in [
            "(?i",
            "(?q)",
            "(?<>a)",
            "(?<1a>x)",
            "(?<a>x)(?<a>y)",
            "(?<a-b>x)",
            "(?Px)",
            "(*)",
            ")",
            "(",
            "a)",
            "(?<a>x)\\1\\2",
        ] {
            assert!(invalid(pattern), "{pattern:?}");
        }
        assert!(invalid(&format!("(?<{}>x)", "a".repeat(33))));
        assert!(invalid(&format!("{}a{}", "(".repeat(251), ")".repeat(251))));
        assert!(invalid(&format!(
            "{}a{}",
            "(?:".repeat(251),
            ")".repeat(251)
        )));
    }

    #[test]
    fn unsupported_features() {
        for pattern in [
            "(a)\\1",
            "\\1(a)",
            "(a)(a)(a)(a)(a)(a)(a)(a)(a)(a)\\10",
            "(a)\\g{1}",
            "(?<a>x)\\k<a>",
            "(?<a>x)(?P=a)",
            "a(?=b)",
            "a(?!b)",
            "(?<=a)b",
            "(?<!a)b",
            "(?>a)",
            "(?|a)",
            "a*+",
            "(?(1)a|b)",
            "(a)(?1)",
            "(?R)",
            "(*FAIL)",
            "(*:a)",
            "(*UTF8)a",
            "a\\Kb",
            "\\R",
            "\\X",
            "\\p{Greek}",
            "(?C)",
            "a$b",
            "a$\n",
            "a\\Z\n",
            "(?m)^$",
            "(?m)a\n^",
        ] {
            assert!(unsupported(pattern), "{pattern:?}");
        }
    }

    /// The categories of the bytes, as PCRE 8.45 of apisix-runtime 2.0.0
    /// gives them: the category of each byte that `^\p{..}$` matches.
    const PCRE_CATEGORIES: &str = "\
        Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc \
        Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc \
        Zs Po Po Po Sc Po Po Po Ps Pe Po Sm Po Pd Po Po \
        Nd Nd Nd Nd Nd Nd Nd Nd Nd Nd Po Po Sm Sm Sm Po \
        Po Lu Lu Lu Lu Lu Lu Lu Lu Lu Lu Lu Lu Lu Lu Lu \
        Lu Lu Lu Lu Lu Lu Lu Lu Lu Lu Lu Ps Po Pe Sk Pc \
        Sk Ll Ll Ll Ll Ll Ll Ll Ll Ll Ll Ll Ll Ll Ll Ll \
        Ll Ll Ll Ll Ll Ll Ll Ll Ll Ll Ll Ps Sm Pe Sm Cc \
        Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc \
        Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc Cc \
        Zs Po Sc Sc Sc Sc So Po Sk So Lo Pi Sm Cf So Sk \
        So Sm No No Sk Ll Po Po Sk No Lo Pf No No No Po \
        Lu Lu Lu Lu Lu Lu Lu Lu Lu Lu Lu Lu Lu Lu Lu Lu \
        Lu Lu Lu Lu Lu Lu Lu Sm Lu Lu Lu Lu Lu Lu Lu Ll \
        Ll Ll Ll Ll Ll Ll Ll Ll Ll Ll Ll Ll Ll Ll Ll Ll \
        Ll Ll Ll Ll Ll Ll Ll Sm Ll Ll Ll Ll Ll Ll Ll Ll";

    fn bytes(set: ByteSet) -> Vec<u8> {
        (0..=255u8).filter(|&b| set.contains(b)).collect()
    }

    #[test]
    fn unicode_properties() {
        let pcre: Vec<&str> = PCRE_CATEGORIES.split_whitespace().collect();
        assert_eq!(pcre.len(), 256);
        for (b, name) in pcre.iter().enumerate() {
            assert_eq!(CATEGORIES[b].name(), name.as_bytes(), "{b:#04x}");
            let only = property(name.as_bytes()).unwrap();
            assert!(only.contains(b as u8), "{name} {b:#04x}");
        }
        // The number of bytes that PCRE 8.45 matches with each property.
        for (name, count) in [
            ("L", 117),
            ("L&", 115),
            ("N", 16),
            ("Latin", 116),
            ("Common", 140),
            ("Xan", 133),
            ("Xwd", 134),
            ("Xsp", 8),
            ("Xps", 8),
            ("Xuc", 99),
            ("Any", 256),
            ("Mn", 0),
            ("Cn", 0),
        ] {
            assert_eq!(
                bytes(property(name.as_bytes()).unwrap()).len(),
                count,
                "{name}"
            );
        }
        assert_eq!(
            bytes(property(b"Xsp").unwrap()),
            [0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x20, 0x85, 0xa0]
        );
        assert!(property(b"l").is_none() && property(b"Greek").is_none());

        assert!(is_match("^\\p{L}+$", b"Abc\xc3\xaa"));
        assert!(!is_match("^\\p{L}+$", b"caf\xc3\xa9"));
        assert!(is_match("^\\PL$", b"1"));
        assert!(is_match("^\\p{^L}$", b"1"));
        assert!(is_match("^\\P{^L}$", b"a"));
        assert!(is_match("^[\\p{Lu}\\d]+$", b"A1"));
        assert!(!is_match("^[^\\p{Lu}]$", b"A"));
        // Caseless matching does not change a property.
        assert!(!is_match("(?i)^\\p{Lu}$", b"a"));
        assert!(!is_match("(?i)^[\\p{Lu}]$", b"a"));
        assert!(invalid("\\p"));
        assert!(invalid("\\p{L"));
    }

    #[test]
    fn anchors() {
        assert!(is_match("a$", b"a\n"));
        assert!(is_match("a\\Z", b"a\n"));
        assert!(!is_match("a\\z", b"a\n"));
        assert!(!is_match("a$", b"a\nb"));
        assert!(is_match("^(a$)+", b"a\n"));
        assert!(!is_match("\\Gx", b"ax"));
        assert!(!is_match("x\\G", b"x"));
        assert!(!is_match("a^b", b"ab"));
        assert!(is_match("\\ba", b"\xe9a"));
        assert!(!is_match("\\Ba", b"\xe9a"));
        assert!(is_match("(?m)^b", b"a\nb"));
        assert!(!is_match("(?m)^b", b"a\n"));
        assert!(is_match("(?m)a$", b"a\nb"));
    }

    #[test]
    fn nul_ends_the_pattern() {
        assert!(is_match("^a\0b", b"a"));
        assert!(is_match("^a\0b$", b"ab"));
    }
}
