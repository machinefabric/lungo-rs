//! What calls of the runtime allocate, counted by this test program's global allocator.
//!
//! The runtime allocates its objects through it as well, so a count is of every allocation a call
//! makes: the objects it returns and whatever it needs for itself.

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

/// How many allocations `f` makes on this thread, and what it returns.
fn allocations<R>(f: impl FnOnce() -> R) -> (usize, R) {
    let before = ALLOCATIONS.with(Cell::get);
    let r = f();
    (ALLOCATIONS.with(Cell::get) - before, r)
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
                    assert_eq!(n, 0, "arity {arity}, {fixed} fixed, shared: {shared}");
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
            assert_eq!(n, 0, "{arity} arguments too many");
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
                assert_eq!(n, moved as usize, "{c:?} pushed to {i} of them");
                grown += n;
                s = r;
            }
            assert!((1..20).contains(&grown), "the string of {c:?} grew {grown} times");
            assert_eq!(lean_string_str(s), String::from(c).repeat(1000));

            lean_inc(s);
            let (n, copy) = allocations(|| lean_string_push(s, c as u32));
            assert_eq!(n, 1, "{c:?} pushed to a shared string");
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
                assert_eq!(n, 0, "Nat {i} and {j}");
            }
        }
        let ordered = ["-18446744073709551616", "-2147483649", "-7", "0", "7", "2147483648", "18446744073709551616"]
            .map(lean_cstr_to_int);
        for (i, a) in ordered.iter().enumerate() {
            for (j, b) in ordered.iter().enumerate() {
                let (n, r) =
                    allocations(|| (lean_int_dec_lt(*a, *b), lean_int_dec_le(*a, *b), lean_int_dec_eq(*a, *b)));
                assert_eq!(r, ((i < j) as u8, (i <= j) as u8, (i == j) as u8), "Int {i} and {j}");
                assert_eq!(n, 0, "Int {i} and {j}");
            }
        }
    }
}

/// How many blocks of memory `f` frees on this thread, and what it returns.
fn freed<R>(f: impl FnOnce() -> R) -> (usize, R) {
    let before = FREED.with(Cell::get);
    let r = f();
    (FREED.with(Cell::get) - before, r)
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
            let fields: Vec<Obj> = (0..n).map(|i| lean_box_float(i as f64)).collect();
            let o = node(&fields);
            let (allocated, (blocks, ())) = allocations(|| freed(|| lean_dec(o)));
            assert_eq!((allocated, blocks), (0, n + 1), "an object of {n} others");
        }
        // What something else still holds stays.
        let held = lean_box_float(1.5);
        lean_inc(held);
        let o = node(&[lean_box_float(0.5), held, lean_box(3)]);
        let (allocated, (blocks, ())) = allocations(|| freed(|| lean_dec(o)));
        assert_eq!((allocated, blocks), (0, 2));
        assert!(lean_is_exclusive(held));
        assert_eq!(lean_unbox_float(held), 1.5);
        lean_dec(held);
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
                let number = lean_box_float(i as f64);
                node(&if next_is_last { [number, next] } else { [next, number] })
            })
        }
    }
    let on_a_small_stack = std::thread::Builder::new().stack_size(64 * 1024).spawn(|| unsafe {
        for length in [1, 15, 16, 17, 18, 40, 200_000] {
            for next_is_last in [false, true] {
                let o = chain(length, next_is_last);
                let (allocated, (blocks, ())) = allocations(|| freed(|| lean_dec(o)));
                // A list that grew beyond the stack is one more block, freed with the rest.
                let list = usize::from(next_is_last && length > 16);
                assert_eq!(blocks, 2 * length + list, "a chain of {length}, next is last: {next_is_last}");
                assert_eq!(allocated > 0, list == 1, "a chain of {length}, next is last: {next_is_last}");
            }
        }
        for width in [17, 18, 200] {
            let fields: Vec<Obj> = (0..width).map(|_| chain(20, true)).collect();
            let o = node(&fields);
            let (blocks, ()) = freed(|| lean_dec(o));
            assert_eq!(blocks, 1 + width * 40 + 1, "{width} chains in one object");
        }
    });
    on_a_small_stack.expect("a thread starts").join().expect("everything was freed");
}
