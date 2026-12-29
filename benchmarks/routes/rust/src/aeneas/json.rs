//! JSON made, printed, parsed from its bytes and printed again.

pub enum Value {
    Null,
    Bool(bool),
    Num(i64),
    Str(Vec<u8>),
    Arr(Vec<Value>),
    Obj(Vec<(Vec<u8>, Value)>),
}

use Value::{Arr, Bool, Null, Num, Obj, Str};

fn push_all(out: &mut Vec<u8>, bytes: &[u8]) {
    let mut i = 0;
    while i < bytes.len() {
        out.push(bytes[i]);
        i += 1;
    }
}

fn bytes(text: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    push_all(&mut out, text);
    out
}

fn push_number(out: &mut Vec<u8>, n: u64) {
    if n >= 10 {
        push_number(out, n / 10);
    }
    out.push(48u8 + (n % 10) as u8);
}

fn record(n: u64) -> Value {
    let mut name = bytes(b"record \"");
    push_number(&mut name, n);
    push_all(&mut name, b"\"\n");
    let mut tags = Vec::new();
    tags.push(Str(bytes(b"alpha")));
    tags.push(Null);
    tags.push(Num((n * n) as i64));
    let mut fields = Vec::new();
    fields.push((bytes(b"id"), Num(n as i64)));
    fields.push((bytes(b"delta"), Num(500 - (n * 7919 % 1000) as i64)));
    fields.push((bytes(b"name"), Str(name)));
    fields.push((bytes(b"live"), Bool(n % 2 == 0)));
    fields.push((bytes(b"tags"), Arr(tags)));
    Obj(fields)
}

fn document(n: u64) -> Value {
    let mut records = Vec::new();
    let mut i = 0;
    while i < n {
        records.push(record(i));
        i += 1;
    }
    Arr(records)
}

fn escape(s: &Vec<u8>, out: &mut Vec<u8>) {
    out.push(34);
    let mut i = 0;
    while i < s.len() {
        let c = s[i];
        if c == 34 {
            out.push(92);
            out.push(34);
        } else if c == 92 {
            out.push(92);
            out.push(92);
        } else if c == 10 {
            out.push(92);
            out.push(110);
        } else {
            out.push(c);
        }
        i += 1;
    }
    out.push(34);
}

fn print(v: &Value, out: &mut Vec<u8>) {
    match v {
        Null => push_all(out, b"null"),
        Bool(b) => {
            if *b {
                push_all(out, b"true")
            } else {
                push_all(out, b"false")
            }
        }
        Num(n) => {
            if *n < 0 {
                out.push(45);
                push_number(out, (0 - *n) as u64);
            } else {
                push_number(out, *n as u64);
            }
        }
        Str(s) => escape(s, out),
        Arr(items) => {
            out.push(91);
            print_items(items, out);
            out.push(93);
        }
        Obj(fields) => {
            out.push(123);
            print_fields(fields, out);
            out.push(125);
        }
    }
}

fn print_items(items: &Vec<Value>, out: &mut Vec<u8>) {
    let mut i = 0;
    while i < items.len() {
        if i > 0 {
            out.push(44);
        }
        print(&items[i], out);
        i += 1;
    }
}

fn print_fields(fields: &Vec<(Vec<u8>, Value)>, out: &mut Vec<u8>) {
    let mut i = 0;
    while i < fields.len() {
        if i > 0 {
            out.push(44);
        }
        let (key, value) = &fields[i];
        escape(key, out);
        out.push(58);
        print(value, out);
        i += 1;
    }
}

fn at(b: &Vec<u8>, i: usize) -> u8 {
    if i < b.len() { b[i] } else { 0 }
}

fn number(b: &Vec<u8>, start: usize) -> (i64, usize) {
    let mut i = start;
    let mut acc = 0i64;
    while at(b, i) >= 48 && at(b, i) <= 57 {
        acc = acc * 10 + (at(b, i) - 48) as i64;
        i += 1;
    }
    (acc, i)
}

fn continues(s: &Vec<u8>, i: usize) -> bool {
    at(s, i) >= 128 && at(s, i) < 192
}

fn valid_utf8(s: &Vec<u8>) -> bool {
    let mut i = 0;
    let mut valid = true;
    while valid && i < s.len() {
        let a = s[i];
        let b = at(s, i + 1);
        if a < 128 {
            i += 1;
        } else if a >= 194 && a < 224 {
            valid = continues(s, i + 1);
            i += 2;
        } else if a >= 224 && a < 240 {
            valid = continues(s, i + 1) && continues(s, i + 2) && (a != 224 || b >= 160) && (a != 237 || b < 160);
            i += 3;
        } else if a >= 240 && a < 245 {
            let rest = continues(s, i + 1) && continues(s, i + 2) && continues(s, i + 3);
            valid = rest && (a != 240 || b >= 144) && (a != 244 || b < 144);
            i += 4;
        } else {
            valid = false;
        }
    }
    valid
}

/// The string that begins at `start`, after its quote, and where it ends; or where it goes wrong.
fn string(b: &Vec<u8>, start: usize) -> Result<(Vec<u8>, usize), usize> {
    let mut s = Vec::new();
    let mut i = start;
    let mut good = true;
    while good && i < b.len() && b[i] != 34 {
        if b[i] == 92 {
            let e = at(b, i + 1);
            if e == 110 {
                s.push(10);
            } else if e == 34 || e == 92 {
                s.push(e);
            } else {
                good = false;
            }
            i += 2;
        } else {
            s.push(b[i]);
            i += 1;
        }
    }
    if good && i < b.len() && valid_utf8(&s) { Ok((s, i + 1)) } else { Err(i) }
}

fn word(b: &Vec<u8>, i: usize, w: &[u8]) -> bool {
    let mut k = 0;
    while k < w.len() && at(b, i + k) == w[k] {
        k += 1;
    }
    k == w.len()
}

fn value(b: &Vec<u8>, i: usize) -> Result<(Value, usize), usize> {
    let c = at(b, i);
    if c == 34 {
        match string(b, i + 1) {
            Ok((s, i)) => Ok((Str(s), i)),
            Err(i) => Err(i),
        }
    } else if c == 91 {
        if at(b, i + 1) == 93 { Ok((Arr(Vec::new()), i + 2)) } else { items(b, i + 1, Vec::new()) }
    } else if c == 123 {
        if at(b, i + 1) == 125 { Ok((Obj(Vec::new()), i + 2)) } else { fields(b, i + 1, Vec::new()) }
    } else if c == 45 {
        let (n, j) = number(b, i + 1);
        Ok((Num(0 - n), j))
    } else if c >= 48 && c <= 57 {
        let (n, j) = number(b, i);
        Ok((Num(n), j))
    } else if c == 110 {
        if word(b, i, b"null") { Ok((Null, i + 4)) } else { Err(i) }
    } else if c == 116 {
        if word(b, i, b"true") { Ok((Bool(true), i + 4)) } else { Err(i) }
    } else if word(b, i, b"false") {
        Ok((Bool(false), i + 5))
    } else {
        Err(i)
    }
}

fn items(b: &Vec<u8>, start: usize, acc: Vec<Value>) -> Result<(Value, usize), usize> {
    let mut acc = acc;
    let mut i = start;
    loop {
        match value(b, i) {
            Err(i) => return Err(i),
            Ok((v, j)) => {
                acc.push(v);
                if at(b, j) == 44 {
                    i = j + 1;
                } else if at(b, j) == 93 {
                    return Ok((Arr(acc), j + 1));
                } else {
                    return Err(j);
                }
            }
        }
    }
}

fn fields(b: &Vec<u8>, start: usize, acc: Vec<(Vec<u8>, Value)>) -> Result<(Value, usize), usize> {
    let mut acc = acc;
    let mut i = start;
    loop {
        if at(b, i) != 34 {
            return Err(i);
        }
        match string(b, i + 1) {
            Err(i) => return Err(i),
            Ok((key, j)) => {
                if at(b, j) != 58 {
                    return Err(j);
                }
                match value(b, j + 1) {
                    Err(i) => return Err(i),
                    Ok((v, j)) => {
                        acc.push((key, v));
                        if at(b, j) == 44 {
                            i = j + 1;
                        } else if at(b, j) == 125 {
                            return Ok((Obj(acc), j + 1));
                        } else {
                            return Err(j);
                        }
                    }
                }
            }
        }
    }
}

fn same(a: &Vec<u8>, b: &Vec<u8>) -> bool {
    let mut i = 0;
    while i < a.len() && i < b.len() && a[i] == b[i] {
        i += 1;
    }
    i == a.len() && i == b.len()
}

/// The length of the text, where the parser stopped, whether printing again gave the same text,
/// and a hash of it (the document is ASCII, so its bytes are its characters).
pub fn run(n: u64) -> Result<(usize, usize, bool, u64), usize> {
    let mut text = Vec::new();
    print(&document(n), &mut text);
    match value(&text, 0) {
        Err(i) => Err(i),
        Ok((v, stop)) => {
            let mut again = Vec::new();
            print(&v, &mut again);
            let mut hash = 7u64;
            let mut i = 0;
            while i < again.len() {
                hash = hash.wrapping_mul(31).wrapping_add(again[i] as u64);
                i += 1;
            }
            Ok((text.len(), stop, same(&again, &text), hash))
        }
    }
}
