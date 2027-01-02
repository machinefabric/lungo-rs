//! Natural numbers, ported from `lean.h` and the `Nat` section of `runtime/object.cpp`.
//!
//! A `Nat` is a tagged scalar when it is at most [`LEAN_MAX_SMALL_NAT`] and a big-number (MPZ)
//! object otherwise. Every function returns canonical values: results that fit the small range
//! are always scalars.
//!
//! A primitive's own body holds only the case of small operands with a small result, a few
//! instructions that a program's code takes in at every use. Everything else is a function of
//! its own that is never inlined (`big_paths!`): with it in the body the compiler keeps the whole
//! primitive as a call.

use crate::object::*;
use num_bigint::{BigInt, BigUint, Sign};
use num_integer::Integer;
use num_traits::{ToPrimitive, Zero};
use std::borrow::Cow;

/// Defines what a primitive does outside the small range, as functions that stay calls.
macro_rules! big_paths {
    ($(
        $(#[$meta:meta])*
        fn $name:ident($($arg:ident : $ty:ty),*) -> $ret:ty $body:block
    )*) => {
        $(
            $(#[$meta])*
            #[cold]
            #[inline(never)]
            unsafe fn $name($($arg: $ty),*) -> $ret {
                #[allow(unused_unsafe)]
                unsafe { $body }
            }
        )*
    };
}
pub(crate) use big_paths;

/// Converts a non-negative big integer to a canonical `Nat`.
pub fn nat_from_bigint(v: BigInt) -> Obj {
    if v.sign() == Sign::Minus {
        lean_internal_panic("negative value converted to Nat");
    }
    match v.to_usize() {
        Some(n) if n <= LEAN_MAX_SMALL_NAT => lean_box(n),
        _ => alloc_mpz(v),
    }
}

/// Converts an arbitrary-precision natural number to a canonical `Nat`.
pub fn nat_from_biguint(v: BigUint) -> Obj {
    nat_from_bigint(BigInt::from(v))
}

/// The value of the `Nat` `o` (borrowed).
pub unsafe fn nat_to_bigint(o: Obj) -> BigInt {
    if o.is_scalar() { BigInt::from(lean_unbox(o)) } else { unsafe { mpz_value(o).clone() } }
}

/// The value of the `Nat` `o` (borrowed).
pub unsafe fn nat_to_biguint(o: Obj) -> BigUint {
    unsafe { nat_to_bigint(o).to_biguint().unwrap_or_else(|| lean_internal_panic("Nat object holds a negative value")) }
}

/// The big-number object of a machine word outside the small range of the type it is made for.
#[cold]
#[inline(never)]
pub(crate) fn big_word(n: u64) -> Obj {
    alloc_mpz(BigInt::from(n))
}

#[inline(always)]
pub fn lean_usize_to_nat(n: usize) -> Obj {
    if n <= LEAN_MAX_SMALL_NAT { lean_box(n) } else { big_word(n as u64) }
}

#[inline(always)]
pub fn lean_unsigned_to_nat(n: u32) -> Obj {
    lean_usize_to_nat(n as usize)
}

#[inline(always)]
pub fn lean_uint64_to_nat(n: u64) -> Obj {
    if n <= LEAN_MAX_SMALL_NAT as u64 { lean_box(n as usize) } else { big_word(n) }
}

/// Parses a decimal numeral (as produced for Lean `Nat` literals) into a canonical `Nat`.
pub fn lean_cstr_to_nat(s: &str) -> Obj {
    let v: BigUint = s.parse().unwrap_or_else(|_| lean_internal_panic(&format!("invalid Nat literal {s:?}")));
    nat_from_biguint(v)
}

/// `n + 1` for a borrowed `Nat`.
#[inline]
pub unsafe fn lean_nat_succ(a: Obj) -> Obj {
    if a.is_scalar() { lean_usize_to_nat(lean_unbox(a) + 1) } else { unsafe { big_succ(a) } }
}

/// The value of a `Nat`: read where it is, when it is a big number.
#[inline]
unsafe fn big<'a>(o: Obj) -> Cow<'a, BigInt> {
    if o.is_scalar() { Cow::Owned(BigInt::from(lean_unbox(o))) } else { Cow::Borrowed(unsafe { mpz_value(o) }) }
}

/// Converts a borrowed `Nat` to an exponent that must fit in 32 bits, as the C runtime does.
unsafe fn small_exponent(a: Obj, what: &str) -> u32 {
    if !a.is_scalar() || lean_unbox(a) > u32::MAX as usize {
        lean_internal_panic(&format!("{what} exponent is too big"));
    }
    lean_unbox(a) as u32
}

/// `⌊log₂ v⌋`, or zero when `v` is zero, as GMP's `mpz_sizeinbase(v, 2) - 1`.
fn big_log2(v: &BigInt) -> u64 {
    if v.sign() != Sign::Plus { 0 } else { v.bits() - 1 }
}

big_paths! {
    fn big_succ(a: Obj) -> Obj {
        nat_from_bigint(mpz_value(a) + 1u32)
    }

    fn big_add(a1: Obj, a2: Obj) -> Obj {
        match (a1.is_scalar(), a2.is_scalar()) {
            (false, false) => nat_from_bigint(mpz_value(a1) + mpz_value(a2)),
            (false, true) => nat_from_bigint(mpz_value(a1) + lean_unbox(a2)),
            (true, false) => nat_from_bigint(mpz_value(a2) + lean_unbox(a1)),
            (true, true) => lean_usize_to_nat(lean_unbox(a1) + lean_unbox(a2)),
        }
    }

    fn big_sub(a1: Obj, a2: Obj) -> Obj {
        let (b1, b2) = (big(a1), big(a2));
        if b1 < b2 { lean_box(0) } else { nat_from_bigint(&*b1 - &*b2) }
    }

    /// Also the product of two small numbers that is not small.
    fn big_mul(a1: Obj, a2: Obj) -> Obj {
        match (a1.is_scalar(), a2.is_scalar()) {
            (false, false) => nat_from_bigint(mpz_value(a1) * mpz_value(a2)),
            (false, true) => nat_from_bigint(mpz_value(a1) * lean_unbox(a2)),
            (true, false) => nat_from_bigint(mpz_value(a2) * lean_unbox(a1)),
            (true, true) => nat_from_bigint(BigInt::from(lean_unbox(a1) as u128 * lean_unbox(a2) as u128)),
        }
    }

    fn big_div(a1: Obj, a2: Obj) -> Obj {
        let b2 = big(a2);
        if b2.is_zero() { lean_box(0) } else { nat_from_bigint(&*big(a1) / &*b2) }
    }

    fn big_mod(a1: Obj, a2: Obj) -> Obj {
        if a2.is_scalar() {
            // So `a1` is big.
            match lean_unbox(a2) {
                0 => {
                    lean_inc(a1);
                    a1
                }
                n => match u32::try_from(n) {
                    Ok(n) => nat_from_biguint(mpz_value(a1).magnitude() % n),
                    Err(_) => nat_from_bigint(mpz_value(a1) % n),
                },
            }
        } else if a1.is_scalar() {
            // Every big number is greater than every small one.
            a1
        } else {
            nat_from_bigint(mpz_value(a1) % mpz_value(a2))
        }
    }

    fn big_eq(a1: Obj, a2: Obj) -> bool {
        // Canonical representation: a scalar never equals a big number.
        !a1.is_scalar() && !a2.is_scalar() && mpz_value(a1) == mpz_value(a2)
    }

    fn big_le(a1: Obj, a2: Obj) -> bool {
        // At least one is big, and it is greater than every small number.
        a1.is_scalar() || (!a2.is_scalar() && mpz_value(a1) <= mpz_value(a2))
    }

    fn big_lt(a1: Obj, a2: Obj) -> bool {
        // At least one is big, and it is greater than every small number.
        a1.is_scalar() || (!a2.is_scalar() && mpz_value(a1) < mpz_value(a2))
    }

    fn big_land(a1: Obj, a2: Obj) -> Obj {
        nat_from_bigint(&*big(a1) & &*big(a2))
    }

    fn big_lor(a1: Obj, a2: Obj) -> Obj {
        nat_from_bigint(&*big(a1) | &*big(a2))
    }

    fn big_lxor(a1: Obj, a2: Obj) -> Obj {
        nat_from_bigint(&*big(a1) ^ &*big(a2))
    }

    /// Also of small numbers other than zero.
    fn big_shiftl(a1: Obj, a2: Obj) -> Obj {
        let k = small_exponent(a2, "Nat.shiftl");
        nat_from_bigint(&*big(a1) << k)
    }

    fn big_shiftr(a1: Obj, a2: Obj) -> Obj {
        if !a2.is_scalar() {
            // Such a large shift clears every bit.
            return lean_box(0);
        }
        let a = big(a1);
        let s = lean_unbox(a2);
        if s > u32::MAX as usize {
            if big_log2(&a) >= s as u64 {
                lean_internal_panic("Nat.shiftr exponent is too big");
            }
            return lean_box(0);
        }
        nat_from_bigint(&*a >> s)
    }

    fn big_gcd(a1: Obj, a2: Obj) -> Obj {
        nat_from_bigint(big(a1).gcd(&big(a2)))
    }
}

pub mod externs {
    use super::*;

    crate::lean_externs! {
        fn lean_nat_add(a1: b_obj, a2: b_obj) -> obj {
            if a1.is_scalar() && a2.is_scalar() {
                lean_usize_to_nat(lean_unbox(a1) + lean_unbox(a2))
            } else {
                big_add(a1, a2)
            }
        }

        fn lean_nat_sub(a1: b_obj, a2: b_obj) -> obj {
            if a1.is_scalar() && a2.is_scalar() {
                let (n1, n2) = (lean_unbox(a1), lean_unbox(a2));
                lean_box(n1.saturating_sub(n2))
            } else {
                big_sub(a1, a2)
            }
        }

        fn lean_nat_mul(a1: b_obj, a2: b_obj) -> obj {
            if a1.is_scalar() && a2.is_scalar() {
                let n1 = lean_unbox(a1);
                if n1 == 0 {
                    return a1;
                }
                let n2 = lean_unbox(a2);
                match n1.checked_mul(n2) {
                    Some(r) if r <= LEAN_MAX_SMALL_NAT => lean_box(r),
                    _ => big_mul(a1, a2),
                }
            } else {
                big_mul(a1, a2)
            }
        }

        fn lean_nat_div(a1: b_obj, a2: b_obj) -> obj {
            if a1.is_scalar() && a2.is_scalar() {
                let n2 = lean_unbox(a2);
                lean_box(lean_unbox(a1).checked_div(n2).unwrap_or(0))
            } else {
                big_div(a1, a2)
            }
        }

        fn lean_nat_div_exact(a1: b_obj, a2: b_obj) -> obj {
            // `Nat.divExact` assumes `a2 ∣ a1`; truncating division computes the exact quotient.
            lean_nat_div(a1, a2)
        }

        fn lean_nat_mod(a1: b_obj, a2: b_obj) -> obj {
            if a1.is_scalar() && a2.is_scalar() {
                let (n1, n2) = (lean_unbox(a1), lean_unbox(a2));
                if n2 == 0 { lean_box(n1) } else { lean_box(n1 % n2) }
            } else {
                big_mod(a1, a2)
            }
        }

        fn lean_nat_dec_eq(a1: b_obj, a2: b_obj) -> u8 {
            if a1.is_scalar() && a2.is_scalar() {
                (a1 == a2) as u8
            } else {
                big_eq(a1, a2) as u8
            }
        }

        fn lean_nat_dec_le(a1: b_obj, a2: b_obj) -> u8 {
            if a1.is_scalar() && a2.is_scalar() {
                (lean_unbox(a1) <= lean_unbox(a2)) as u8
            } else {
                big_le(a1, a2) as u8
            }
        }

        fn lean_nat_dec_lt(a1: b_obj, a2: b_obj) -> u8 {
            if a1.is_scalar() && a2.is_scalar() {
                (lean_unbox(a1) < lean_unbox(a2)) as u8
            } else {
                big_lt(a1, a2) as u8
            }
        }

        fn lean_nat_land(a1: b_obj, a2: b_obj) -> obj {
            if a1.is_scalar() && a2.is_scalar() {
                lean_box(lean_unbox(a1) & lean_unbox(a2))
            } else {
                big_land(a1, a2)
            }
        }

        fn lean_nat_lor(a1: b_obj, a2: b_obj) -> obj {
            if a1.is_scalar() && a2.is_scalar() {
                lean_box(lean_unbox(a1) | lean_unbox(a2))
            } else {
                big_lor(a1, a2)
            }
        }

        fn lean_nat_lxor(a1: b_obj, a2: b_obj) -> obj {
            if a1.is_scalar() && a2.is_scalar() {
                lean_box(lean_unbox(a1) ^ lean_unbox(a2))
            } else {
                big_lxor(a1, a2)
            }
        }

        fn lean_nat_shiftl(a1: b_obj, a2: b_obj) -> obj {
            if a1.is_scalar() && lean_unbox(a1) == 0 {
                lean_box(0)
            } else {
                big_shiftl(a1, a2)
            }
        }

        fn lean_nat_shiftr(a1: b_obj, a2: b_obj) -> obj {
            if a1.is_scalar() && a2.is_scalar() {
                let (s1, s2) = (lean_unbox(a1), lean_unbox(a2));
                lean_box(if s2 < usize::BITS as usize { s1 >> s2 } else { 0 })
            } else {
                big_shiftr(a1, a2)
            }
        }

        fn lean_nat_pow(a1: b_obj, a2: b_obj) -> obj since(4, 35, 0) {
            // An exponent beyond a machine word would overflow memory for any base ≥ 2; for 0
            // and 1 the result is cheap and total (the exponent is positive here).
            if (!a2.is_scalar() || lean_unbox(a2) > u32::MAX as usize) && a1.is_scalar() && lean_unbox(a1) <= 1 {
                return lean_box(lean_unbox(a1));
            }
            let k = small_exponent(a2, "Nat.pow");
            nat_from_bigint(num_traits::pow::Pow::pow(&*big(a1), k))
        }

        /// Up to Lean 4.34.1, an exponent beyond a machine word panics whatever the base.
        fn lean_nat_pow_v4_34_1(a1: b_obj, a2: b_obj) -> obj as lean_nat_pow until(4, 34, 1) {
            let k = small_exponent(a2, "Nat.pow");
            nat_from_bigint(num_traits::pow::Pow::pow(&*big(a1), k))
        }

        /// `Nat.powMod b e m`: `b ^ e % m`, computed by modular exponentiation; with `m = 0`,
        /// `b ^ e` (Lean's `_ % 0 = _`), which panics on an exponent beyond a machine word as
        /// `Nat.pow` does.
        fn lean_nat_powmod(b: b_obj, e: b_obj, m: b_obj) -> obj since(4, 35, 0) {
            if m.is_scalar() && lean_unbox(m) == 0 {
                return lean_nat_pow(b, e);
            }
            nat_from_bigint(big(b).modpow(&big(e), &big(m)))
        }

        fn lean_nat_gcd(a1: b_obj, a2: b_obj) -> obj {
            if a1.is_scalar() && a2.is_scalar() {
                lean_box(lean_unbox(a1).gcd(&lean_unbox(a2)))
            } else {
                big_gcd(a1, a2)
            }
        }

        fn lean_nat_log2(a: b_obj) -> obj {
            if a.is_scalar() {
                let n = lean_unbox(a);
                lean_box(if n == 0 { 0 } else { (usize::BITS - 1 - n.leading_zeros()) as usize })
            } else {
                lean_box(big_log2(mpz_value(a)) as usize)
            }
        }

        fn lean_nat_pred(a: b_obj) -> obj {
            lean_nat_sub(a, lean_box(1))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::externs::*;
    use super::*;

    fn nat(s: &str) -> Obj {
        lean_cstr_to_nat(s)
    }

    fn show(o: Obj) -> String {
        unsafe { nat_to_biguint(o).to_string() }
    }

    const MAX_SMALL: &str = "9223372036854775807";
    const MAX_SMALL_PLUS_1: &str = "9223372036854775808";

    /// TEST0457: operations on a large and a small natural, in either order, give what the same numbers
    /// give when both are taken as large ones, and leave their operands as they were
    #[test]
    fn test0457_small_operands_beside_large_ones() {
        let words = [0, 1, 2, 10, 0xffff_ffff, 0x1_0000_0000, LEAN_MAX_SMALL_NAT - 1, LEAN_MAX_SMALL_NAT];
        let words = words.map(|n| n.min(LEAN_MAX_SMALL_NAT));
        let large = [
            BigUint::from(LEAN_MAX_SMALL_NAT) + 1u32,
            BigUint::from(u64::MAX),
            BigUint::from(1u32) << 64,
            (BigUint::from(1u32) << 200) - 1u32,
            (BigUint::from(1u32) << 128) * 10u32,
        ];
        type Op = (&'static str, unsafe fn(Obj, Obj) -> Obj, fn(&BigUint, &BigUint) -> BigUint);
        let zero = BigUint::ZERO;
        let ops: [Op; 9] = [
            ("add", lean_nat_add, |a, b| a + b),
            ("sub", lean_nat_sub, |a, b| if a < b { BigUint::ZERO } else { a - b }),
            ("mul", lean_nat_mul, |a, b| a * b),
            ("div", lean_nat_div, |a, b| if b.is_zero() { BigUint::ZERO } else { a / b }),
            ("mod", lean_nat_mod, |a, b| if b.is_zero() { a.clone() } else { a % b }),
            ("land", lean_nat_land, |a, b| a & b),
            ("lor", lean_nat_lor, |a, b| a | b),
            ("lxor", lean_nat_lxor, |a, b| a ^ b),
            ("gcd", lean_nat_gcd, |a, b| a.gcd(b)),
        ];
        let small: Vec<BigUint> = words.iter().map(|n| BigUint::from(*n)).collect();
        assert!(small.contains(&zero));
        for a in small.iter().chain(&large) {
            for b in small.iter().chain(&large) {
                for (name, op, expected) in &ops {
                    unsafe {
                        let (x, y) = (nat_from_biguint(a.clone()), nat_from_biguint(b.clone()));
                        let r = op(x, y);
                        assert_eq!(nat_to_biguint(r), expected(a, b), "{name} {a} {b}");
                        assert_eq!(
                            r.is_scalar(),
                            expected(a, b) <= BigUint::from(LEAN_MAX_SMALL_NAT),
                            "{name} {a} {b}"
                        );
                        lean_dec(r);
                        assert_eq!((nat_to_biguint(x), nat_to_biguint(y)), (a.clone(), b.clone()), "{name}");
                        lean_dec(x);
                        lean_dec(y);
                    }
                }
            }
        }
    }

    /// TEST0192: small big boundary is canonical
    #[test]
    fn test0192_small_big_boundary_is_canonical() {
        assert!(nat(MAX_SMALL).is_scalar());
        assert!(!nat(MAX_SMALL_PLUS_1).is_scalar());
        unsafe {
            let s = lean_nat_add(nat(MAX_SMALL), lean_box(1));
            assert!(!s.is_scalar());
            assert_eq!(show(s), MAX_SMALL_PLUS_1);
            let d = lean_nat_sub(s, lean_box(1));
            assert!(d.is_scalar(), "a big result in the small range must become a scalar");
            assert_eq!(show(d), MAX_SMALL);
            assert_eq!(lean_nat_dec_eq(s, nat(MAX_SMALL_PLUS_1)), 1);
            assert_eq!(lean_nat_dec_lt(nat(MAX_SMALL), s), 1);
        }
    }

    /// TEST0193: arithmetic matches lean
    #[test]
    fn test0193_arithmetic_matches_lean() {
        // Expected values computed with Lean 4.34.1 (`#eval`).
        unsafe {
            assert_eq!(show(lean_nat_sub(lean_box(3), lean_box(5))), "0");
            assert_eq!(show(lean_nat_div(lean_box(7), lean_box(0))), "0");
            assert_eq!(show(lean_nat_mod(lean_box(7), lean_box(0))), "7");
            assert_eq!(show(lean_nat_mod(nat("100000000000000000000"), lean_box(0))), "100000000000000000000");
            assert_eq!(show(lean_nat_div(nat("100000000000000000000"), lean_box(0))), "0");
            assert_eq!(show(lean_nat_mul(nat("4294967296"), nat("4294967296"))), "18446744073709551616");
            assert_eq!(show(lean_nat_pow(lean_box(2), lean_box(100))), "1267650600228229401496703205376");
            assert_eq!(show(lean_nat_shiftl(lean_box(1), lean_box(70))), "1180591620717411303424");
            assert_eq!(show(lean_nat_shiftr(nat("1180591620717411303424"), lean_box(69))), "2");
            assert_eq!(show(lean_nat_shiftr(lean_box(5), lean_box(200))), "0");
            assert_eq!(show(lean_nat_log2(lean_box(0))), "0");
            assert_eq!(show(lean_nat_log2(nat("1180591620717411303424"))), "70");
            assert_eq!(show(lean_nat_gcd(nat("18446744073709551616"), lean_box(12))), "4");
            assert_eq!(show(lean_nat_lxor(nat("18446744073709551615"), lean_box(1))), "18446744073709551614");
            assert_eq!(show(lean_nat_land(nat("18446744073709551617"), lean_box(3))), "1");
            assert_eq!(show(lean_nat_pred(lean_box(0))), "0");
        }
    }

    const TEST0382: &str = "nat::tests::test0382_pow_of_zero_and_one_to_a_huge_exponent_follows_the_release";
    const CHILD_CASE: &str = "LUNGO_RUNTIME_TEST_CASE";

    /// Runs `case` of the test `test` in a child process (this test binary, running that test
    /// alone): an internal panic ends the process.
    fn in_child(test: &str, case: &str) -> std::process::Output {
        std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact", test, "--nocapture", "--test-threads=1"])
            .env(CHILD_CASE, case)
            .env_remove("LEAN_ABORT_ON_PANIC")
            .output()
            .unwrap()
    }

    /// TEST0382: since Lean 4.35.0, zero and one raised to an exponent beyond a machine word are
    /// zero and one; up to 4.34.1 that exponent panics whatever the base
    #[test]
    fn test0382_pow_of_zero_and_one_to_a_huge_exponent_follows_the_release() {
        // Expected outcomes from `lean --run` with Lean 4.35.0 and 4.34.1.
        let huge = || nat("100000000000000000000");
        if let Ok(case) = std::env::var(CHILD_CASE) {
            unsafe {
                match case.as_str() {
                    "4.34.1 base 0" => lean_nat_pow_v4_34_1(lean_box(0), huge()),
                    "4.34.1 base 1" => lean_nat_pow_v4_34_1(lean_box(1), huge()),
                    "4.35.0 base 2" => lean_nat_pow(lean_box(2), huge()),
                    other => panic!("unknown case {other}"),
                };
            }
            std::process::exit(0);
        }
        unsafe {
            assert_eq!(show(lean_nat_pow(lean_box(0), huge())), "0");
            assert_eq!(show(lean_nat_pow(lean_box(1), huge())), "1");
            assert_eq!(show(lean_nat_pow(lean_box(1), lean_box(u32::MAX as usize + 1))), "1");
            assert_eq!(show(lean_nat_pow_v4_34_1(lean_box(3), lean_box(4))), "81");
        }
        for case in ["4.34.1 base 0", "4.34.1 base 1", "4.35.0 base 2"] {
            let out = in_child(TEST0382, case);
            assert!(!out.status.success(), "{case}: the program continued");
            let stderr = String::from_utf8_lossy(&out.stderr);
            assert!(stderr.contains("INTERNAL PANIC: Nat.pow exponent is too big"), "{case}: {stderr}");
        }
    }

    /// TEST0383: `Nat.powMod` reduces by modular exponentiation; modulo zero it is `Nat.pow`
    #[test]
    fn test0383_powmod_reduces_by_modular_exponentiation_and_modulo_zero_is_pow() {
        // Expected values from `lean --run` with Lean 4.35.0.
        unsafe {
            assert_eq!(show(lean_nat_powmod(lean_box(3), lean_box(4), lean_box(5))), "1");
            assert_eq!(show(lean_nat_powmod(lean_box(2), lean_box(10), lean_box(1000))), "24");
            assert_eq!(show(lean_nat_powmod(lean_box(3), lean_box(4), lean_box(0))), "81");
            assert_eq!(show(lean_nat_powmod(lean_box(7), nat("100000000000000000000"), lean_box(1))), "0");
            assert_eq!(
                show(lean_nat_powmod(lean_box(2), nat("100000000000000000000"), nat("1000000007"))),
                "855473248"
            );
        }
    }
}
