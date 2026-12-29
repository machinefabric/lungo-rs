//! The programs as one would write them in Rust with nothing to prove.

use std::collections::BTreeMap;
use std::fmt::Write;
use std::sync::Arc;

use num_bigint::BigUint;

/// The Lean program's own algorithm needs no other form in Rust, only the data structure of the
/// standard library: the map is a B-tree. The hash is taken in the order of the keys, as there.
pub fn rbmap(n: u64) -> (u64, u64) {
    let mut map = BTreeMap::new();
    for i in (0..n).rev() {
        map.insert((i * 7919 + 13) % 1000003, i % 10 == 0);
    }
    (map.values().filter(|v| **v).count() as u64, map.keys().fold(0, |r, k| (r * 31 + k) % 1000000007))
}

pub fn qsort(n: usize) -> (bool, u64) {
    let mut a: Vec<u32> =
        std::iter::successors(Some(42u32), |s| Some(s.wrapping_mul(1664525).wrapping_add(1013904223)))
            .take(n)
            .collect();
    a.sort_unstable();
    (a.is_sorted(), a.iter().fold(7u64, |h, x| h.wrapping_mul(31).wrapping_add(u64::from(*x))))
}

pub fn nat_big(n: u32) -> (u64, u64, usize, u64) {
    let digit_sum = |v: &BigUint| {
        let base = BigUint::from(1000000007u64);
        let (mut v, mut acc) = (v.clone(), 0u64);
        while v != BigUint::ZERO {
            let digit = u64::try_from(&v % &base).expect("below the base");
            v /= &base;
            acc = (acc * 31 + digit) % 998244353;
        }
        acc
    };
    let f = (1..=n).rev().fold(BigUint::from(1u32), |acc, k| acc * k);
    let (mut g, mut next) = (BigUint::ZERO, BigUint::from(1u32));
    for _ in 0..20 * n {
        g += &next;
        std::mem::swap(&mut g, &mut next);
    }
    let last = u64::try_from(&f * &f % &g % 1000000007u64).expect("below the modulus");
    (digit_sum(&f), digit_sum(&g), (&f * &g).to_string().len(), last)
}

pub fn array_shared(n: usize) -> u64 {
    let base: Arc<Vec<u64>> = Arc::new((0..1000).collect());
    (0..n).rev().fold(1, |acc, left| {
        let i = left % 1000;
        let mut changed = base.clone();
        Arc::make_mut(&mut changed)[i] = acc % 1000;
        (acc * 31 + changed[i] + changed[(i + 1) % 1000] + base[i]) % 1000000007
    })
}

pub fn strings(n: u64) -> (usize, u64, u64, usize, u64) {
    let mut text = String::new();
    for i in (0..n).rev() {
        write!(text, "{}{}", i * 7919 % 100003, if i % 3 == 0 { " é" } else { " " }).expect("a String takes all");
    }
    let words: Vec<&str> = text.split(' ').collect();
    let sum = words.iter().map(|w| w.parse().unwrap_or_else(|_| w.chars().count() as u64)).sum();
    let hash = text.chars().fold(7u64, |h, c| h.wrapping_mul(31).wrapping_add(u64::from(c)));
    let joined = words.join("-");
    (words.len(), sum, hash, joined.len(), joined.chars().filter(|c| *c == '-').count() as u64)
}

pub fn bytearray(n: usize) -> (usize, u64) {
    let mut s = 1u64;
    let mut b: Vec<u8> = Vec::with_capacity(n);
    b.extend((0..n).map(|_| {
        let byte = (s >> 56) as u8;
        s = s.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        byte
    }));
    for (i, x) in b.iter_mut().enumerate().rev() {
        *x ^= i as u8;
    }
    (b.len(), b.iter().fold(14695981039346656037, |h, x| (h ^ u64::from(*x)).wrapping_mul(1099511628211)))
}

/// serde_json's own value, writer and parser.
pub fn json(n: u64) -> (usize, usize, bool, u64) {
    let document: Vec<serde_json::Value> = (0..n)
        .map(|n| {
            serde_json::json!({
                "id": n, "delta": 500 - (n * 7919 % 1000) as i64, "name": format!("record \"{n}\"\n"),
                "live": n % 2 == 0, "tags": ["alpha", null, n * n],
            })
        })
        .collect();
    let text = serde_json::to_string(&document).expect("a value is written");
    let parsed: serde_json::Value = serde_json::from_str(&text).expect("what was written is read");
    let again = serde_json::to_string(&parsed).expect("a value is written");
    (
        text.len(),
        text.len(),
        again == text,
        again.chars().fold(7u64, |h, c| h.wrapping_mul(31).wrapping_add(u64::from(c))),
    )
}
