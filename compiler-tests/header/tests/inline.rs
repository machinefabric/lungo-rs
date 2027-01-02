//! What `lungo.h` does inline gives what the runtime gives, and the same object where the runtime
//! would change it in place.

use ::header::*;
use lungo_runtime::int::{int_to_bigint, lean_cstr_to_int};
use lungo_runtime::intrinsics as rt;
use lungo_runtime::nat::{lean_cstr_to_nat, nat_to_biguint};
use lungo_runtime::object::*;
use lungo_runtime::registry::Ty;

/// Numbers around every power of two up to the 130th.
fn naturals() -> Vec<Obj> {
    let powers = (0..=130u32).filter(|k| *k < 5 || [7, 8, 15, 16, 30, 31, 32, 61, 62, 63, 64, 128].contains(k));
    let near = powers.flat_map(|k| {
        let p = 1u128.checked_shl(k).unwrap_or(u128::MAX);
        [p - 1, p, p.saturating_add(1)]
    });
    let mut all: Vec<u128> = near.chain([12345, 99_999_999_999]).collect();
    all.sort();
    all.dedup();
    all.iter().map(|n| lean_cstr_to_nat(&n.to_string())).collect()
}

fn integers() -> Vec<Obj> {
    let magnitudes: Vec<String> = naturals().iter().map(|n| unsafe { nat_to_biguint(*n) }.to_string()).collect();
    magnitudes.iter().flat_map(|m| [lean_cstr_to_int(m), lean_cstr_to_int(&format!("-{m}"))]).collect()
}

fn words() -> Vec<u64> {
    let mut all: Vec<u64> = (0..64).flat_map(|k| [(1u64 << k) - 1, 1 << k, (1 << k) + 1, !(1 << k)]).collect();
    all.extend([u64::MAX, 0xffff_ffff_ffff_ff80, 0x1234_5678_9abc_def0]);
    all
}

fn floats() -> Vec<u64> {
    let some = [0.0, 1.0, 1.5, 0.1, 1e-310, 5e-324, 1e16, 3e9, 1e200, f64::MAX, f64::INFINITY, f64::NAN];
    some.iter().flat_map(|x| [x.to_bits(), (-x).to_bits()]).collect()
}

fn singles() -> Vec<u64> {
    let some = [0.0, 1.0, 1.5, 0.1, 1e-40, 1e10, 3e30, f32::MAX, f32::INFINITY, f32::NAN];
    some.iter().flat_map(|x| [x.to_bits() as u64, (-x).to_bits() as u64]).collect()
}

/// TEST0441: every operation on numbers that lungo.h does inline gives what the runtime gives, at
/// the limits of every representation
#[test]
fn test0441_inline_operations_on_numbers_give_what_the_runtime_gives() {
    let naturals: Vec<u64> = naturals().into_iter().map(Bits::bits).collect();
    let integers: Vec<u64> = integers().into_iter().map(Bits::bits).collect();
    let (words, floats, singles) = (words(), floats(), singles());
    let bytes: Vec<u64> = (0..256).collect();
    assert!(NUMBERS.len() > 200);
    for check in NUMBERS {
        let on_integers = check.name.starts_with("lean_int_") || check.name.ends_with("_of_int");
        let samples = |ty: &Ty| -> &[u64] {
            match ty {
                Ty::obj | Ty::b_obj if on_integers => &integers,
                Ty::obj | Ty::b_obj => &naturals,
                // A `Bool` is 0 or 1.
                Ty::u8 if check.name.starts_with("lean_bool_") => &bytes[..2],
                Ty::u8 => &bytes,
                Ty::f64 => &floats,
                Ty::f32 => &singles,
                _ => &words,
            }
        };
        let compare = |args: &[u64]| {
            let (ours, runtimes) = ((check.inline)(args), (check.runtime)(args));
            let same = match check.result {
                Ty::obj => unsafe {
                    let (a, b): (Obj, Obj) = (Bits::of(ours), Bits::of(runtimes));
                    let natural = check.name.starts_with("lean_nat_") || check.name.ends_with("_to_nat");
                    a.is_scalar() == b.is_scalar()
                        && if natural {
                            nat_to_biguint(a) == nat_to_biguint(b)
                        } else {
                            int_to_bigint(a) == int_to_bigint(b)
                        }
                },
                Ty::f64 if f64::from_bits(runtimes).is_nan() => f64::from_bits(ours).is_nan(),
                Ty::f32 if f32::from_bits(runtimes as u32).is_nan() => f32::from_bits(ours as u32).is_nan(),
                _ => ours == runtimes,
            };
            assert!(same, "{} of {args:x?}: {ours:#x}, and the runtime's is {runtimes:#x}", check.name);
        };
        match check.params {
            [a] => samples(a).iter().for_each(|x| compare(&[*x])),
            [a, b] => samples(a).iter().for_each(|x| samples(b).iter().for_each(|y| compare(&[*x, *y]))),
            other => panic!("{} takes {other:?}", check.name),
        }
    }
}

/// How an operation finds the object it is to change.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Found {
    WithRoom,
    Full,
    Shared,
}
const FOUND: [Found; 3] = [Found::WithRoom, Found::Full, Found::Shared];

/// A value that no pointer has room for, so that its references are counted.
fn counted(n: u64) -> Obj {
    unsafe { lean_box_uint64(u64::MAX - n) }
}

fn array(found: Found) -> Obj {
    unsafe {
        let a = lean_alloc_array(3, if found == Found::Full { 3 } else { 8 });
        (0..3).for_each(|i| *lean_array_cptr(a).add(i) = counted(i as u64));
        if found == Found::Shared {
            lean_inc(a);
        }
        a
    }
}

fn scalars(element: u32, found: Found) -> Obj {
    unsafe {
        let a = lean_alloc_sarray(element, 3, if found == Found::Full { 3 } else { 8 });
        (0..3 * element as usize).for_each(|i| *lean_sarray_cptr(a).add(i) = 11 + i as u8);
        if found == Found::Shared {
            lean_inc(a);
        }
        a
    }
}

fn string(text: &str, found: Found) -> Obj {
    unsafe {
        let s = lean_mk_string(text);
        let s = match found {
            // Growing it once leaves room.
            Found::WithRoom => rt::lean_string_push(s, 'z' as u32),
            Found::Full | Found::Shared => s,
        };
        if found == Found::Shared {
            lean_inc(s);
        }
        s
    }
}

/// Whether the object was changed in place, its contents, how often it is referred to, and the same
/// of each element that is an object.
type Seen = (bool, Vec<u8>, i32, Vec<(u64, i32)>);

unsafe fn seen(before: Obj, o: Obj) -> Seen {
    unsafe {
        let (bytes, elements) = match lean_ptr_tag(o) {
            LEAN_ARRAY => {
                let elements = (0..lean_array_size(o)).map(|i| *lean_array_cptr(o).add(i));
                let of = |v: Obj| (lean_unbox_uint64(v), if v.is_scalar() { 0 } else { get_rc(v) });
                (vec![], elements.map(of).collect())
            }
            LEAN_SCALAR_ARRAY => {
                let n = lean_sarray_size(o) * lean_sarray_elem_size(o) as usize;
                (std::slice::from_raw_parts(lean_sarray_cptr(o), n).to_vec(), vec![])
            }
            LEAN_STRING => {
                let text = std::slice::from_raw_parts(lean_string_cstr(o), lean_string_size(o));
                assert_eq!(text.last(), Some(&0));
                assert_eq!(std::str::from_utf8(text).unwrap().chars().count() - 1, lean_string_len(o));
                (text.to_vec(), vec![])
            }
            tag => panic!("an object of tag {tag}"),
        };
        (o == before, bytes, get_rc(o), elements)
    }
}

/// Runs both on an object of its own made by `make`, and compares what is there afterwards.
unsafe fn same_change(what: &str, make: &dyn Fn() -> Obj, inline: &dyn Fn(Obj) -> Obj, runtime: &dyn Fn(Obj) -> Obj) {
    unsafe {
        let (a, b) = (make(), make());
        let shared = !lean_is_exclusive(a);
        let (ours, runtimes) = (inline(a), runtime(b));
        assert_eq!(seen(a, ours), seen(b, runtimes), "{what}");
        if shared {
            assert_eq!(seen(a, a), seen(b, b), "{what}: what was shared");
        }
    }
}

/// Each index that a list of three has or has not, as a natural number.
fn indices() -> Vec<Obj> {
    [0, 1, 2, 3, 4, 1 << 40, u128::from(u64::MAX)].iter().map(|n| lean_cstr_to_nat(&n.to_string())).collect()
}

/// TEST0442: every operation on arrays and strings that lungo.h does inline gives what the runtime
/// gives, and changes in place what the runtime changes in place
#[test]
fn test0442_inline_operations_on_arrays_and_strings_give_what_the_runtime_gives() {
    // An index out of range is a panic of the program's, whose message no test reads.
    lungo_runtime::panic::set_panic_messages(false);
    let mut compared = Vec::new();
    macro_rules! reads {
        ($($what:ident($($a:expr),*)),* $(,)?) => {$({
            compared.push(stringify!($what));
            paste(&format!("{} at {:?}", stringify!($what), stringify!($($a),*)), inline::$what($($a),*), rt::$what($($a),*));
        })*};
    }
    fn paste<T: PartialEq + std::fmt::Debug>(what: &str, ours: T, runtimes: T) {
        assert_eq!(ours, runtimes, "{what}");
    }
    macro_rules! changes {
        ($make:expr, $found:expr, $($what:ident(o $(, $a:expr)*)),* $(,)?) => {$({
            compared.push(stringify!($what));
            same_change(
                &format!("{} {:?}", stringify!($what), $found),
                &|| $make,
                &|o| inline::$what(o $(, $a)*),
                &|o| rt::$what(o $(, $a)*),
            );
        })*};
    }
    unsafe {
        for found in FOUND {
            let (a, b, f) = (array(found), scalars(1, found), scalars(8, found));
            reads!(lean_array_get_size(a), lean_array_size(a), lean_byte_array_size(b), lean_float_array_size(f),);
            for i in 0..3 {
                let at = lean_box(i);
                reads!(
                    lean_array_uget(a, i),
                    lean_array_uget_borrowed(a, i),
                    lean_array_fget(a, at),
                    lean_array_fget_borrowed(a, at),
                    lean_byte_array_uget(b, i),
                    lean_byte_array_fget(b, at),
                    lean_float_array_uget(f, i),
                    lean_float_array_fget(f, at),
                );
                changes!(array(found), found, lean_array_uset(o, i, counted(9)), lean_array_fset(o, at, counted(9)));
                changes!(scalars(1, found), found, lean_byte_array_uset(o, i, 200), lean_byte_array_fset(o, at, 200));
                changes!(
                    scalars(8, found),
                    found,
                    lean_float_array_uset(o, i, -0.0),
                    lean_float_array_fset(o, at, 2.5)
                );
                for j in 0..3 {
                    changes!(array(found), found, lean_array_fswap(o, at, lean_box(j)));
                }
            }
            // `get` and `get!` took what each read returned, borrowed or not.
            assert!((0..3).all(|i| get_rc(*lean_array_cptr(a).add(i)) == 5), "{found:?}");
            let default = counted(7);
            for i in indices() {
                reads!(
                    lean_array_get(default, a, i),
                    lean_array_get_borrowed(default, a, i),
                    lean_byte_array_get(b, i),
                    lean_float_array_get(f, i),
                );
                changes!(array(found), found, lean_array_set(o, i, counted(9)));
                changes!(scalars(1, found), found, lean_byte_array_set(o, i, 200));
                changes!(scalars(8, found), found, lean_float_array_set(o, i, 1e300));
                for j in indices() {
                    changes!(array(found), found, lean_array_swap(o, i, j));
                }
            }
            changes!(array(found), found, lean_array_push(o, counted(9)), lean_array_push(o, lean_box(4)));
            changes!(scalars(1, found), found, lean_byte_array_push(o, 200));
            changes!(scalars(8, found), found, lean_float_array_push(o, -1.5));
            for text in ["", "a", "abc", "é", "aé日🦀b"] {
                let s = string(text, found);
                reads!(lean_string_utf8_byte_size(s), lean_string_length(s));
                let size = lean_string_size(s) - 1;
                for i in (0..size + 3).map(lean_box).chain([lean_cstr_to_nat(&u64::MAX.to_string())]) {
                    reads!(lean_string_utf8_at_end(s, i), lean_string_utf8_get(s, i));
                    let (next, runtimes) = (inline::lean_string_utf8_next(s, i), rt::lean_string_utf8_next(s, i));
                    assert_eq!(nat_to_biguint(next), nat_to_biguint(runtimes), "{text:?}");
                    compared.push("lean_string_utf8_next");
                    if i.is_scalar() && lean_unbox(i) < size && rt::lean_string_is_valid_pos(s, i) == 1 {
                        reads!(lean_string_utf8_get_fast(s, i), lean_string_utf8_next_fast(s, i));
                    }
                }
                for c in ['\0', 'x', '\x7f', '\u{80}', '日', '🦀'] {
                    changes!(string(text, found), found, lean_string_push(o, c as u32));
                }
            }
        }
    }
    compared.sort();
    compared.dedup();
    assert_eq!(compared, OTHERS, "every other operation of the header is compared here");
}

/// TEST0443: a number boxed in C or by the runtime is the same object, and comes back from both
/// with each of its bits
#[test]
fn test0443_boxed_numbers_are_the_same_in_c_and_in_the_runtime() {
    // Every exponent and sign of a float, with fractions that set no, the lowest, the highest and
    // every bit.
    let fractions = [0, 1, 1 << 51, (1 << 52) - 1];
    let patterns = (0..1u64 << 12).flat_map(|high| fractions.map(|low| high << 52 | low));
    macro_rules! both {
        ($t:ty, $word:expr, $c_box:ident, $c_unbox:ident, $box:ident, $unbox:ident) => {
            let bits = <$t as Bits>::of($word).bits();
            let (ours, runtimes) = ($c_box(Bits::of(bits)), $box(Bits::of(bits)));
            assert_eq!(ours.is_scalar(), runtimes.is_scalar(), "{} {bits:#x}", stringify!($t));
            assert!(!ours.is_scalar() || ours == runtimes, "{} {bits:#x}", stringify!($t));
            for o in [ours, runtimes] {
                assert_eq!(($c_unbox(o).bits(), $unbox(o).bits()), (bits, bits), "{} {bits:#x}", stringify!($t));
                lean_dec(o);
            }
        };
    }
    for word in patterns.chain(words()) {
        unsafe {
            both!(u32, word, c_box_uint32, c_unbox_uint32, lean_box_uint32, lean_unbox_uint32);
            both!(u64, word, c_box_uint64, c_unbox_uint64, lean_box_uint64, lean_unbox_uint64);
            both!(usize, word, c_box_usize, c_unbox_usize, lean_box_usize, lean_unbox_usize);
            both!(f64, word, c_box_float, c_unbox_float, lean_box_float, lean_unbox_float);
            both!(f32, word ^ word >> 32, c_box_float32, c_unbox_float32, lean_box_float32, lean_unbox_float32);
        }
    }
}

/// TEST0446: a constructor object allocated in C is the one the runtime allocates, for every number
/// of fields and every size of what follows them
#[test]
fn test0446_a_constructor_object_is_the_same_in_c_and_in_the_runtime() {
    unsafe {
        for objects in [0, 1, 2, 3, 7, 30, 60, 62, 63, 64, 100, 255] {
            for scalars in (0..=17).chain([100, 480, 503, 504, 505, 512, 1000, 1023]) {
                // What the last owner of the memory left must not show in the bytes that fill a word.
                let size = size_of::<Object>() + objects as usize * size_of::<Obj>() + scalars;
                let bytes = |o: Obj| std::slice::from_raw_parts(o.ptr() as *const u8, size.next_multiple_of(8));
                let stale = lean_alloc_ctor(0, objects, scalars);
                (size_of::<Object>()..size.next_multiple_of(8)).for_each(|i| *(stale.ptr() as *mut u8).add(i) = 0xff);
                lean_free_object(stale);
                let (ours, runtimes) = (c_alloc_ctor(243, objects, scalars), lean_alloc_ctor(243, objects, scalars));
                let header = size_of::<Object>();
                assert_eq!(bytes(ours)[..header], bytes(runtimes)[..header], "{objects} objects, {scalars} bytes");
                // Sharing compares this many bytes of the two.
                let compared = lean_object_byte_size(runtimes);
                assert_eq!(lean_object_byte_size(ours), compared, "{objects} objects, {scalars} bytes");
                for o in [ours, runtimes] {
                    assert!(bytes(o)[size..compared].iter().all(|b| *b == 0), "{objects} objects, {scalars} bytes");
                }
                assert_eq!(get_rc(ours), 1);
                lean_free_object(ours);
                lean_free_object(runtimes);
            }
        }
    }
}

/// TEST0448: operations on floats are each rounded by themselves, as Lean's are, also where the
/// processor has an instruction that does two with one rounding and the C compiler is free to use
/// it, and where the program is compiled with the flag for fast and inexact floats
#[test]
fn test0448_operations_on_floats_are_each_rounded_by_themselves() {
    #[cfg(target_arch = "x86_64")]
    if !std::arch::is_x86_feature_detected!("fma") {
        return;
    }
    macro_rules! exact {
        ($flags:ident, $t:ident, $unit:expr, $($name:ident)*) => {
            let mut told_apart = 0;
            let near_one = (1..200).flat_map(|i| (1..50).map(move |j| (1.0 + i as $t * $unit, 1.0 - j as $t * $unit)));
            for (a, b) in near_one.chain([($t::NAN, 1.0), ($t::INFINITY, 0.0), (1e30, 1e-30), (-0.0, 0.0)]) {
                for c in [-(a * b), a * b, 1.0 / 3.0, -1.0, -0.0] {
                    told_apart += i32::from(a.mul_add(b, c) != a * b + c);
                    let product = a * b;
                    let lean = [
                        product + c, c + product, product - c, c - product, -product + c, -product - c, a + c - a,
                        f32::from(u8::from(a == a)) as $t,
                    ];
                    let ours = unsafe { [$($flags::$name(a, b, c)),*] };
                    for (ours, lean) in ours.into_iter().zip(lean) {
                        let same = if lean.is_nan() { ours.is_nan() } else { ours.to_bits() == lean.to_bits() };
                        assert!(same, "{} {a:?} {b:?} {c:?}: {ours:?}, and Lean's {lean:?}", stringify!($flags));
                    }
                }
            }
            assert!(told_apart > 1000, "the numbers tell one rounding from two only {told_apart} times");
        };
    }
    macro_rules! both_widths {
        ($flags:ident) => {
            exact!(
                $flags, f64, f64::EPSILON * 1024.0, float_add float_add_to float_sub float_sub_from float_negate
                float_negate_sub float_add_and_sub float_same
            );
            exact!(
                $flags, f32, f32::EPSILON * 64.0, float32_add float32_add_to float32_sub float32_sub_from
                float32_negate float32_negate_sub float32_add_and_sub float32_same
            );
        };
    }
    both_widths!(fused);
    both_widths!(fast);
}
