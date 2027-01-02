//! What calls of the runtime allocate and free: the bytes of small objects, which the runtime's
//! own memory counts, and the blocks of everything else, which this test program's global allocator
//! counts. So a count is of all a call allocates: the objects it returns and whatever it needs for
//! itself.

use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;

use lungo_runtime::string::externs::lean_string_push;
use lungo_runtime::*;

struct Counting;

thread_local! {
    static ALLOCATIONS: Cell<usize> = const { Cell::new(0) };
    static FREED: Cell<usize> = const { Cell::new(0) };
}

fn count() {
    ALLOCATIONS.with(|n| n.set(n.get() + 1));
}

unsafe impl GlobalAlloc for Counting {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        count();
        unsafe { System.alloc(layout) }
    }
    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        count();
        unsafe { System.alloc_zeroed(layout) }
    }
    unsafe fn realloc(&self, ptr: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        count();
        unsafe { System.realloc(ptr, layout, size) }
    }
    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        FREED.with(|n| n.set(n.get() + 1));
        unsafe { System.dealloc(ptr, layout) }
    }
}

#[global_allocator]
static ALLOCATOR: Counting = Counting;

/// What a call allocates or frees: bytes of small objects, and blocks of the global allocator.
#[derive(Debug, PartialEq, Clone, Copy)]
struct Memory {
    bytes: usize,
    blocks: usize,
}

const NOTHING: Memory = Memory { bytes: 0, blocks: 0 };

/// The memory of the object `o` itself.
unsafe fn memory_of(o: Obj) -> Memory {
    let bytes = unsafe { lean_object_byte_size(o) };
    if bytes <= heap::SMALL_MAX { Memory { bytes, blocks: 0 } } else { Memory { bytes: 0, blocks: 1 } }
}

/// What `f` allocates on this thread, and what it returns.
fn allocations<R>(f: impl FnOnce() -> R) -> (Memory, R) {
    let before = (heap::total().0, ALLOCATIONS.with(Cell::get));
    let r = f();
    let bytes = (heap::total().0 - before.0) as usize;
    (Memory { bytes, blocks: ALLOCATIONS.with(Cell::get) - before.1 }, r)
}

/// What `f` frees on this thread, and what it returns.
fn freed<R>(f: impl FnOnce() -> R) -> (Memory, R) {
    let before = (heap::total().1, FREED.with(Cell::get));
    let r = f();
    let bytes = (heap::total().1 - before.0) as usize;
    (Memory { bytes, blocks: FREED.with(Cell::get) - before.1 }, r)
}

/// Functions of 1 to 16 numbers, each returning them folded into a number that depends on each one's place.
macro_rules! digits {
    ($($name:ident($($a:ident),+);)+) => {
        $(
            #[allow(clippy::too_many_arguments)]
            extern "C" fn $name($($a: Obj),+) -> Obj {
                lean_box([$($a),+].iter().fold(0, |n, a| (n * 31 + lean_unbox(*a)) % 1_000_003))
            }
        )+
        const DIGITS: [*const (); 16] = [$($name as *const ()),+];
    };
}

digits! {
    f1(a1);
    f2(a1, a2);
    f3(a1, a2, a3);
    f4(a1, a2, a3, a4);
    f5(a1, a2, a3, a4, a5);
    f6(a1, a2, a3, a4, a5, a6);
    f7(a1, a2, a3, a4, a5, a6, a7);
    f8(a1, a2, a3, a4, a5, a6, a7, a8);
    f9(a1, a2, a3, a4, a5, a6, a7, a8, a9);
    f10(a1, a2, a3, a4, a5, a6, a7, a8, a9, a10);
    f11(a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11);
    f12(a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12);
    f13(a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13);
    f14(a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14);
    f15(a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15);
    f16(a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15, a16);
}

/// What a function of `DIGITS` answers for the numbers `1..=arity`.
fn expected(arity: usize) -> usize {
    (1..=arity).fold(0, |n, a| (n * 31 + a) % 1_000_003)
}

/// A closure of `arity` parameters over the numbers `1..=fixed`.
unsafe fn closure(arity: usize, fixed: usize) -> Obj {
    unsafe {
        let f = lean_alloc_closure(DIGITS[arity - 1], arity as u32, fixed as u32);
        for i in 0..fixed {
            lean_closure_set(f, i as u32, lean_box(i + 1));
        }
        f
    }
}

/// A closure over `next` whose call with one argument returns `next`.
extern "C" fn return_first(next: Obj, _: Obj) -> Obj {
    next
}

/// TEST0416: a call of a closure with up to 16 arguments allocates nothing of its own
#[test]
fn test0416_a_call_of_a_closure_with_up_to_16_arguments_allocates_nothing_of_its_own() {
    unsafe {
        for arity in 1..=16 {
            let args: Vec<Obj> = (1..=arity).map(lean_box).collect();
            for fixed in 0..arity {
                for shared in [false, true] {
                    let f = closure(arity, fixed);
                    if shared {
                        lean_inc(f);
                    }
                    let (n, r) = allocations(|| lean_apply_n(f, &args[fixed..]));
                    assert_eq!(lean_unbox(r), expected(arity), "arity {arity}, {fixed} fixed, shared: {shared}");
                    assert_eq!(n, NOTHING, "arity {arity}, {fixed} fixed, shared: {shared}");
                    if shared {
                        lean_dec(f);
                    }
                }
            }
            // More arguments than the function takes: the rest go to the closure it returns.
            let next = closure(arity, 0);
            let f = lean_alloc_closure(return_first as *const (), 2, 1);
            lean_closure_set(f, 0, next);
            let over: Vec<Obj> = std::iter::once(lean_box(0)).chain(args).collect();
            let (n, r) = allocations(|| lean_apply_n(f, &over));
            assert_eq!(lean_unbox(r), expected(arity), "{arity} arguments too many");
            assert_eq!(n, NOTHING, "{arity} arguments too many");
        }
    }
}

/// TEST0417: pushing a character allocates only the string it grows or copies into
#[test]
fn test0417_pushing_a_character_allocates_only_the_string_it_grows_or_copies_into() {
    unsafe {
        for c in ['a', 'é', '€', '𝄞'] {
            let mut s = lean_mk_string("");
            let mut grown = 0;
            for i in 0..1000 {
                let capacity = lean_string_capacity(s);
                let (n, r) = allocations(|| lean_string_push(s, c as u32));
                let moved = lean_string_capacity(r) != capacity;
                assert_eq!(n, if moved { memory_of(r) } else { NOTHING }, "{c:?} pushed to {i} of them");
                grown += moved as usize;
                s = r;
            }
            assert!((1..20).contains(&grown), "the string of {c:?} grew {grown} times");
            assert_eq!(lean_string_str(s), String::from(c).repeat(1000));

            lean_inc(s);
            let (n, copy) = allocations(|| lean_string_push(s, c as u32));
            assert_eq!(n, memory_of(copy), "{c:?} pushed to a shared string");
            assert_eq!(lean_string_str(copy), String::from(c).repeat(1001));
            assert_eq!(lean_string_str(s), String::from(c).repeat(1000));
            lean_dec(copy);
            lean_dec(s);
        }
    }
}

/// TEST0419: comparing a small number with a large one, or two large ones, allocates nothing
#[test]
fn test0419_comparing_large_numbers_allocates_nothing() {
    use lungo_runtime::int::{externs::*, lean_cstr_to_int};
    use lungo_runtime::nat::{externs::*, lean_cstr_to_nat};
    unsafe {
        let ordered = [
            lean_box(0),
            lean_box(7),
            lean_cstr_to_nat("18446744073709551616"),
            lean_cstr_to_nat("18446744073709551617"),
        ];
        for (i, a) in ordered.iter().enumerate() {
            for (j, b) in ordered.iter().enumerate() {
                let (n, r) =
                    allocations(|| (lean_nat_dec_lt(*a, *b), lean_nat_dec_le(*a, *b), lean_nat_dec_eq(*a, *b)));
                assert_eq!(r, ((i < j) as u8, (i <= j) as u8, (i == j) as u8), "Nat {i} and {j}");
                assert_eq!(n, NOTHING, "Nat {i} and {j}");
            }
        }
        let ordered = ["-18446744073709551616", "-2147483649", "-7", "0", "7", "2147483648", "18446744073709551616"]
            .map(lean_cstr_to_int);
        for (i, a) in ordered.iter().enumerate() {
            for (j, b) in ordered.iter().enumerate() {
                let (n, r) =
                    allocations(|| (lean_int_dec_lt(*a, *b), lean_int_dec_le(*a, *b), lean_int_dec_eq(*a, *b)));
                assert_eq!(r, ((i < j) as u8, (i <= j) as u8, (i == j) as u8), "Int {i} and {j}");
                assert_eq!(n, NOTHING, "Int {i} and {j}");
            }
        }
    }
}

/// A number that no pointer has room for: an object of 16 bytes.
unsafe fn number(i: usize) -> Obj {
    unsafe { lean_box_uint64(u64::MAX - i as u64) }
}

/// An object that holds `fields`.
unsafe fn node(fields: &[Obj]) -> Obj {
    unsafe {
        let o = lean_alloc_ctor(0, fields.len() as u32, 0);
        for (i, f) in fields.iter().enumerate() {
            lean_ctor_set(o, i as u32, *f);
        }
        o
    }
}

/// TEST0420: freeing an object of up to 16 others allocates nothing, and frees each of them once
#[test]
fn test0420_freeing_an_object_of_up_to_16_others_allocates_nothing() {
    unsafe {
        for n in 0..=16 {
            let fields: Vec<Obj> = (0..n).map(|i| number(i as usize)).collect();
            let o = node(&fields);
            let (allocated, (freed, ())) = allocations(|| freed(|| lean_dec(o)));
            // Each number takes 16 bytes.
            let whole = Memory { bytes: 8 + n * 8 + n * 16, blocks: 0 };
            assert_eq!((allocated, freed), (NOTHING, whole), "an object of {n} others");
        }
        // What something else still holds stays.
        let held = number(1);
        lean_inc(held);
        let o = node(&[number(0), held, lean_box(3)]);
        let (allocated, (freed, ())) = allocations(|| freed(|| lean_dec(o)));
        assert_eq!((allocated, freed), (NOTHING, Memory { bytes: 32 + 16, blocks: 0 }));
        assert!(lean_is_exclusive(held));
        assert_eq!(lean_unbox_uint64(held), u64::MAX - 1);
        lean_dec(held);
    }
}

/// TEST0437: an object whose number of fields the program knows is freed with each of them, and
/// only when nothing else holds it
#[test]
fn test0437_an_object_of_known_fields_is_freed_with_each_of_them() {
    unsafe {
        for n in 0..=6u32 {
            let held: Vec<Obj> = (0..n).map(|i| number(i as usize)).collect();
            held.iter().for_each(|f| lean_inc(*f));
            let o = node(&held);
            lean_inc(o);
            let (nothing, ()) = freed(|| lean_dec_ref_known(o, n));
            assert_eq!(nothing, NOTHING, "{n} fields, while something else holds the object");
            assert!(held.iter().all(|f| get_rc(*f) == 2));
            let own = memory_of(o);
            let (only_it, ()) = freed(|| lean_dec_ref_known(o, n));
            assert_eq!(only_it, own, "{n} fields, each held elsewhere");
            assert!(held.iter().all(|f| lean_is_exclusive(*f)), "{n} fields, each given up once");
            let o = node(&held);
            let (all, ()) = freed(|| lean_dec_ref_known(o, n));
            assert_eq!(all.bytes, own.bytes + 16 * n as usize, "{n} fields that end with it");
        }
    }
}

/// TEST0439: every number of a fixed width comes back from an object with each of its bits, and
/// takes no memory where a pointer has room for it
#[test]
fn test0439_every_boxed_number_comes_back_with_each_of_its_bits() {
    // Every exponent and sign, with fractions that set the lowest, the highest, no and every bit:
    // the zeros, the infinities and NaNs of both kinds with what they carry are among them.
    let fractions = [0, 1, 1 << 51, (1 << 51) + 1, (1 << 52) - 1, 0x5_5555_5555_5555];
    let floats = (0..1u64 << 12).flat_map(|high| fractions.map(|low| high << 52 | low));
    let near = (0..64).flat_map(|k| [(1u64 << k) - 1, 1 << k, (1 << k) + 1, !(1 << k)]);
    let words: Vec<u64> = floats.chain(near).chain([u64::MAX]).collect();
    let wide = usize::BITS == 64;
    for w in words {
        unsafe {
            let (memory, o) = allocations(|| lean_box_uint64(w));
            assert_eq!(memory == NOTHING, w <= LEAN_MAX_SMALL_NAT as u64, "UInt64 {w:#x}");
            assert_eq!((memory == NOTHING, lean_unbox_uint64(o)), (o.is_scalar(), w));
            lean_dec(o);

            let (memory, o) = allocations(|| lean_box_usize(w as usize));
            assert_eq!(memory == NOTHING, w as usize <= LEAN_MAX_SMALL_NAT, "USize {w:#x}");
            assert_eq!((memory == NOTHING, lean_unbox_usize(o)), (o.is_scalar(), w as usize));
            lean_dec(o);

            let (memory, o) = allocations(|| lean_box_float(f64::from_bits(w)));
            let exponent = w >> 52 & 0x7ff;
            let fits = wide && (0x200..0x600).contains(&exponent);
            assert_eq!(o.is_scalar(), fits, "Float {w:#x}");
            assert_eq!(memory == NOTHING, fits || w == 0, "Float {w:#x}");
            assert_eq!(lean_unbox_float(o).to_bits(), w, "Float {w:#x}");
            lean_dec(o);

            let single = (w >> 32) as u32 ^ w as u32;
            let (memory, o) = allocations(|| lean_box_float32(f32::from_bits(single)));
            assert_eq!((memory == NOTHING, o.is_scalar()), (wide, wide), "Float32 {single:#x}");
            assert_eq!(lean_unbox_float32(o).to_bits(), single, "Float32 {single:#x}");
            lean_dec(o);
        }
    }
}

/// TEST0421: a structure of any depth and width is freed whole, on a small stack
#[test]
fn test0421_a_structure_of_any_depth_and_width_is_freed_whole_on_a_small_stack() {
    // Each object of the chain also holds a number of its own. Where the next object is the last
    // field it is freed first, and the numbers wait, one for every object above; where it is the
    // first field, the numbers are freed on the way.
    unsafe fn chain(length: usize, next_is_last: bool) -> Obj {
        unsafe {
            (0..length).fold(lean_box(0), |next, i| {
                let number = number(i as usize);
                node(&if next_is_last { [number, next] } else { [next, number] })
            })
        }
    }
    let on_a_small_stack = std::thread::Builder::new().stack_size(64 * 1024).spawn(|| unsafe {
        for length in [1, 15, 16, 17, 18, 40, 200_000] {
            for next_is_last in [false, true] {
                let o = chain(length, next_is_last);
                let (allocated, (freed, ())) = allocations(|| freed(|| lean_dec(o)));
                // A list that grew beyond the stack is one more block, freed with the rest.
                let list = usize::from(next_is_last && length > 16);
                let whole = Memory { bytes: length * (24 + 16), blocks: list };
                assert_eq!(freed, whole, "a chain of {length}, next is last: {next_is_last}");
                assert_eq!(allocated.bytes, 0, "a chain of {length}, next is last: {next_is_last}");
                assert_eq!(allocated.blocks > 0, list == 1, "a chain of {length}, next is last: {next_is_last}");
            }
        }
        for width in [17, 18, 200] {
            let fields: Vec<Obj> = (0..width).map(|_| chain(20, true)).collect();
            let o = node(&fields);
            let own = memory_of(o);
            let (freed, ()) = freed(|| lean_dec(o));
            let whole = Memory { bytes: own.bytes + width * 20 * (24 + 16), blocks: own.blocks + 1 };
            assert_eq!(freed, whole, "{width} chains in one object");
        }
    });
    on_a_small_stack.expect("a thread starts").join().expect("everything was freed");
}
