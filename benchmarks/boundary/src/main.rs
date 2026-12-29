//! Measures one call across the boundary, both ways, on lungo's runtime (`pure`) and through the
//! same generated interface on Lean's own (`oracle`). Prints one line of JSON for each
//! measurement: the nanoseconds of one call in every repetition.

use std::hint::black_box;
use std::time::Instant;

use lungo::{ByteArray, Nat};

#[allow(dead_code)]
mod pure {
    lungo::include_lean!("pure");
}
// The interface generated for Lean's own runtime is not written for the 2024 edition's lint.
#[allow(unsafe_op_in_unsafe_fn, dead_code)]
mod oracle {
    lungo::include_lean!("oracle");
}

pub mod host {
    use lungo::ByteArray;

    #[inline(never)]
    pub fn scalar(x: u64) -> u64 {
        x.wrapping_mul(3).wrapping_add(1)
    }
    #[inline(never)]
    pub fn pure_structure(mut r: crate::pure::Record) -> crate::pure::Record {
        r.id = scalar(r.id);
        r
    }
    #[inline(never)]
    pub fn oracle_structure(mut r: crate::oracle::Record) -> crate::oracle::Record {
        r.id = scalar(r.id);
        r
    }
    #[inline(never)]
    pub fn array(a: Vec<u64>, i: u64) -> u64 {
        a[i as usize].wrapping_add(i)
    }
    #[inline(never)]
    pub fn bytes(a: ByteArray, i: u64) -> u64 {
        u64::from(a[i as usize]).wrapping_add(i)
    }
}

const LARGE: usize = 1_000_000;

/// Times `calls` calls by `f`, which answers a number that depends on each of them.
fn time(repetitions: usize, calls: u64, mut f: impl FnMut(u64) -> u64) -> (Vec<f64>, u64) {
    f(calls / 10 + 1);
    let mut answer = 0;
    let nanoseconds = (0..repetitions)
        .map(|_| {
            let start = Instant::now();
            answer = black_box(f(black_box(calls)));
            start.elapsed().as_nanos() as f64 / calls as f64
        })
        .collect();
    (nanoseconds, answer)
}

macro_rules! side {
    ($name:ident, $side:ident, $repetitions:expr) => {{
        let record = || $side::Record { id: 1, weight: 0.5, name: "a record's name".into() };
        let array: Vec<u64> = (0..LARGE as u64).collect();
        let bytes: ByteArray = (0..LARGE).map(|i| i as u8).collect::<Vec<u8>>().into();
        let n = $repetitions;
        vec![
            ("rust to lean, scalar", time(n, 5_000_000, |c| (0..c).fold(1, |x, _| $side::scalar(black_box(x))))),
            (
                "rust to lean, structure",
                time(n, 500_000, |c| (0..c).fold(record(), |r, _| $side::record(black_box(r))).id),
            ),
            (
                "rust to lean, array of 1000000 UInt64 in",
                time(n, 40, |c| (0..c).fold(1, |x, _| $side::array_in(array.clone(), x % 1000))),
            ),
            (
                "rust to lean, array of 1000000 UInt64 in and out",
                time(n, 40, |c| (0..c).fold(array.clone(), |a, i| $side::array_in_out(a, i))[7]),
            ),
            (
                "rust to lean, 1000000 bytes in",
                time(n, 400, |c| (0..c).fold(1, |x, _| $side::bytes_in(bytes.clone(), x % 1000))),
            ),
            (
                "rust alone, copying the array of 1000000 UInt64",
                time(n, 40, |c| (0..c).fold(1, |x, _| host::array(black_box(array.clone()), x % 1000))),
            ),
            (
                "rust alone, copying the 1000000 bytes",
                time(n, 400, |c| (0..c).fold(1, |x, _| host::bytes(black_box(bytes.clone()), x % 1000))),
            ),
            ("lean to lean, scalar", time(n, 5_000_000, |c| $side::scalar_local(Nat::from(c), 1))),
            ("lean to rust, scalar", time(n, 5_000_000, |c| $side::scalar_host(Nat::from(c), 1))),
            ("lean to lean, structure", time(n, 500_000, |c| $side::structure_local(Nat::from(c), 1))),
            ("lean to rust, structure", time(n, 500_000, |c| $side::structure_host(Nat::from(c), 1))),
            (
                "lean to rust, array of 1000000 UInt64 in",
                time(n, 40, |c| $side::array_host(Nat::from(LARGE as u64), Nat::from(c))),
            ),
            (
                "lean to rust, 1000000 bytes in",
                time(n, 400, |c| $side::bytes_host(Nat::from(LARGE as u64), Nat::from(c))),
            ),
        ]
    }};
}

fn main() {
    let repetitions = std::env::args().nth(1).map_or(11, |n| n.parse().expect("the repetitions are a number"));
    let lungo = side!(lungo, pure, repetitions);
    let native = side!(native, oracle, repetitions);
    for ((what, (lungo, a)), (_, (native, b))) in lungo.into_iter().zip(native) {
        assert_eq!(a, b, "{what}: lungo's runtime and Lean's answer differently");
        println!("{}", serde_json::json!({"what": what, "lungo_ns": lungo, "native_ns": native, "answer": a}));
    }
}
