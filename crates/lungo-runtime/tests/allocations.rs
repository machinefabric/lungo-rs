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
