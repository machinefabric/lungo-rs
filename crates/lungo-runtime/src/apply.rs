//! Closure application, ported from Lean's `runtime/apply.cpp`.
//!
//! A closure stores a function pointer, its arity, and the arguments fixed so far. Applying a
//! closure to `n` arguments either saturates it (calling the function), over-saturates it
//! (calling the function and applying the result to the remaining arguments), or produces a new
//! closure with more fixed arguments. Functions with more than [`LEAN_CLOSURE_MAX_ARGS`]
//! parameters take their arguments as an array.

#![allow(clippy::missing_safety_doc)]

use std::mem::MaybeUninit;

use crate::object::*;

type Fn1 = unsafe extern "C" fn(Obj) -> Obj;
type Fn2 = unsafe extern "C" fn(Obj, Obj) -> Obj;
type Fn3 = unsafe extern "C" fn(Obj, Obj, Obj) -> Obj;
type Fn4 = unsafe extern "C" fn(Obj, Obj, Obj, Obj) -> Obj;
type Fn5 = unsafe extern "C" fn(Obj, Obj, Obj, Obj, Obj) -> Obj;
type Fn6 = unsafe extern "C" fn(Obj, Obj, Obj, Obj, Obj, Obj) -> Obj;
type Fn7 = unsafe extern "C" fn(Obj, Obj, Obj, Obj, Obj, Obj, Obj) -> Obj;
type Fn8 = unsafe extern "C" fn(Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj) -> Obj;
type Fn9 = unsafe extern "C" fn(Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj) -> Obj;
type Fn10 = unsafe extern "C" fn(Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj) -> Obj;
type Fn11 = unsafe extern "C" fn(Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj) -> Obj;
type Fn12 = unsafe extern "C" fn(Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj) -> Obj;
type Fn13 = unsafe extern "C" fn(Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj) -> Obj;
type Fn14 = unsafe extern "C" fn(Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj) -> Obj;
type Fn15 = unsafe extern "C" fn(Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj) -> Obj;
type Fn16 = unsafe extern "C" fn(Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj, Obj) -> Obj;
type FnN = unsafe extern "C" fn(*mut Obj) -> Obj;

/// Calls the closure function `f` of arity `n` with exactly `n` arguments.
///
/// `f` must have been created from an `extern "C"` function of the matching type: `n` object
/// parameters for `n <= 16`, otherwise a pointer to an argument array. Closure functions use
/// the C calling convention, as in Lean's runtime.
pub unsafe fn curry(f: *const (), args: &mut [Obj]) -> Obj {
    let a = args;
    unsafe {
        match a.len() {
            0 => lean_internal_panic_unreachable(),
            1 => std::mem::transmute::<*const (), Fn1>(f)(a[0]),
            2 => std::mem::transmute::<*const (), Fn2>(f)(a[0], a[1]),
            3 => std::mem::transmute::<*const (), Fn3>(f)(a[0], a[1], a[2]),
            4 => std::mem::transmute::<*const (), Fn4>(f)(a[0], a[1], a[2], a[3]),
            5 => std::mem::transmute::<*const (), Fn5>(f)(a[0], a[1], a[2], a[3], a[4]),
            6 => std::mem::transmute::<*const (), Fn6>(f)(a[0], a[1], a[2], a[3], a[4], a[5]),
            7 => std::mem::transmute::<*const (), Fn7>(f)(a[0], a[1], a[2], a[3], a[4], a[5], a[6]),
            8 => std::mem::transmute::<*const (), Fn8>(f)(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7]),
            9 => std::mem::transmute::<*const (), Fn9>(f)(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8]),
            10 => std::mem::transmute::<*const (), Fn10>(f)(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9]),
            11 => std::mem::transmute::<*const (), Fn11>(f)(
                a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10],
            ),
            12 => std::mem::transmute::<*const (), Fn12>(f)(
                a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10], a[11],
            ),
            13 => std::mem::transmute::<*const (), Fn13>(f)(
                a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10], a[11], a[12],
            ),
            14 => std::mem::transmute::<*const (), Fn14>(f)(
                a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10], a[11], a[12], a[13],
            ),
            15 => std::mem::transmute::<*const (), Fn15>(f)(
                a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10], a[11], a[12], a[13], a[14],
            ),
            16 => std::mem::transmute::<*const (), Fn16>(f)(
                a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10], a[11], a[12], a[13], a[14], a[15],
            ),
            _ => std::mem::transmute::<*const (), FnN>(f)(a.as_mut_ptr()),
        }
    }
}

/// A new closure with the arguments of `f` followed by `args`, consuming `f`.
unsafe fn fix_args(f: Obj, args: &[Obj]) -> Obj {
    unsafe {
        let arity = lean_closure_arity(f);
        let fixed = lean_closure_num_fixed(f);
        let new_fixed = fixed + args.len() as u32;
        debug_assert!(new_fixed < arity);
        let r = lean_alloc_closure(lean_closure_fun(f), arity, new_fixed);
        let source = lean_closure_arg_cptr(f);
        let target = lean_closure_arg_cptr(r);
        if !lean_is_exclusive(f) {
            for i in 0..fixed as usize {
                let v = *source.add(i);
                lean_inc(v);
                *target.add(i) = v;
            }
            lean_dec_ref(f);
        } else {
            for i in 0..fixed as usize {
                *target.add(i) = *source.add(i);
            }
            lean_free_object(f);
        }
        for (i, a) in args.iter().enumerate() {
            *target.add(fixed as usize + i) = *a;
        }
        r
    }
}

/// Calls the function of `f` with its fixed arguments followed by `args`, which are all it lacks.
///
/// The call consumes `args`, and a reference of its own to each fixed argument with `share`, or
/// else the closure's: the caller then frees `f` without them. The arguments are put together on
/// the stack, and in memory of their own only for a function that takes them as an array.
#[inline]
unsafe fn call(f: Obj, args: &[Obj], share: bool) -> Obj {
    unsafe {
        let fixed = std::slice::from_raw_parts(lean_closure_arg_cptr(f), lean_closure_num_fixed(f) as usize);
        let arity = fixed.len() + args.len();
        debug_assert_eq!(arity, lean_closure_arity(f) as usize);
        if share {
            for v in fixed {
                lean_inc(*v);
            }
        }
        if arity <= LEAN_CLOSURE_MAX_ARGS {
            let mut all = [const { MaybeUninit::<Obj>::uninit() }; LEAN_CLOSURE_MAX_ARGS];
            for (slot, v) in all.iter_mut().zip(fixed.iter().chain(args)) {
                slot.write(*v);
            }
            curry(lean_closure_fun(f), std::slice::from_raw_parts_mut(all.as_mut_ptr().cast(), arity))
        } else {
            curry(lean_closure_fun(f), &mut [fixed, args].concat())
        }
    }
}

/// Applies the closure `f` to `args`, consuming `f` and the arguments.
pub unsafe fn lean_apply_n(f: Obj, args: &[Obj]) -> Obj {
    unsafe {
        if f.is_scalar() {
            // `f` is an erased proof.
            for a in args {
                lean_dec(*a);
            }
            return f;
        }
        let n = args.len() as u32;
        let arity = lean_closure_arity(f);
        let fixed = lean_closure_num_fixed(f);
        if arity == fixed + n {
            let exclusive = lean_is_exclusive(f) && arity as usize <= LEAN_CLOSURE_MAX_ARGS;
            let r = call(f, args, !exclusive);
            if exclusive {
                // The fixed arguments were moved into the call.
                lean_free_object(f);
            } else {
                lean_dec_ref(f);
            }
            r
        } else if arity < fixed + n {
            let (first, rest) = args.split_at((arity - fixed) as usize);
            let new_f = call(f, first, true);
            lean_dec_ref(f);
            lean_apply_n(new_f, rest)
        } else {
            fix_args(f, args)
        }
    }
}

/// Whether the closure `f` lacks exactly `n` arguments.
#[inline(always)]
unsafe fn lacks(f: Obj, n: u32) -> bool {
    unsafe { !f.is_scalar() && lean_closure_arity(f) == lean_closure_num_fixed(f) + n }
}

/// The function of the closure `f`, consumed, and its `N` fixed arguments, owned.
#[inline(always)]
unsafe fn open<const N: usize>(f: Obj) -> (*const (), [Obj; N]) {
    unsafe {
        let fun = lean_closure_fun(f);
        let fixed = std::array::from_fn(|i| *lean_closure_arg_cptr(f).add(i));
        if lean_is_exclusive(f) {
            lean_free_object(f);
        } else {
            fixed.iter().for_each(|v| lean_inc(*v));
            lean_dec_ref(f);
        }
        (fun, fixed)
    }
}

// Most calls of a closure give one or two arguments, the last it lacks, and few are fixed. They
// need neither a list of the arguments nor a choice among all arities.

/// Applies the closure `f` to `a`, consuming both.
#[inline]
pub unsafe fn lean_apply_1(f: Obj, a: Obj) -> Obj {
    unsafe {
        if lacks(f, 1) {
            match lean_closure_num_fixed(f) {
                0 => {
                    let (fun, []) = open(f);
                    return std::mem::transmute::<*const (), Fn1>(fun)(a);
                }
                1 => {
                    let (fun, [x]) = open(f);
                    return std::mem::transmute::<*const (), Fn2>(fun)(x, a);
                }
                2 => {
                    let (fun, [x, y]) = open(f);
                    return std::mem::transmute::<*const (), Fn3>(fun)(x, y, a);
                }
                3 => {
                    let (fun, [x, y, z]) = open(f);
                    return std::mem::transmute::<*const (), Fn4>(fun)(x, y, z, a);
                }
                _ => {}
            }
        }
        lean_apply_n(f, &[a])
    }
}

/// Applies the closure `f` to `a` and `b`, consuming all three.
#[inline]
pub unsafe fn lean_apply_2(f: Obj, a: Obj, b: Obj) -> Obj {
    unsafe {
        if lacks(f, 2) {
            match lean_closure_num_fixed(f) {
                0 => {
                    let (fun, []) = open(f);
                    return std::mem::transmute::<*const (), Fn2>(fun)(a, b);
                }
                1 => {
                    let (fun, [x]) = open(f);
                    return std::mem::transmute::<*const (), Fn3>(fun)(x, a, b);
                }
                2 => {
                    let (fun, [x, y]) = open(f);
                    return std::mem::transmute::<*const (), Fn4>(fun)(x, y, a, b);
                }
                _ => {}
            }
        }
        lean_apply_n(f, &[a, b])
    }
}

macro_rules! apply_k {
    ($name:ident, $($a:ident),+) => {
        // With the two above, the arities mirror `lean.h`'s `lean_apply_1` .. `lean_apply_16`.
        #[allow(clippy::too_many_arguments)]
        #[inline]
        pub unsafe fn $name(f: Obj, $($a: Obj),+) -> Obj {
            unsafe { lean_apply_n(f, &[$($a),+]) }
        }
    };
}

apply_k!(lean_apply_3, a1, a2, a3);
apply_k!(lean_apply_4, a1, a2, a3, a4);
apply_k!(lean_apply_5, a1, a2, a3, a4, a5);
apply_k!(lean_apply_6, a1, a2, a3, a4, a5, a6);
apply_k!(lean_apply_7, a1, a2, a3, a4, a5, a6, a7);
apply_k!(lean_apply_8, a1, a2, a3, a4, a5, a6, a7, a8);
apply_k!(lean_apply_9, a1, a2, a3, a4, a5, a6, a7, a8, a9);
apply_k!(lean_apply_10, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10);
apply_k!(lean_apply_11, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11);
apply_k!(lean_apply_12, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12);
apply_k!(lean_apply_13, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13);
apply_k!(lean_apply_14, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14);
apply_k!(lean_apply_15, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15);
apply_k!(lean_apply_16, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15, a16);

/// Applies `f` to more than 16 arguments.
pub unsafe fn lean_apply_m(f: Obj, args: &[Obj]) -> Obj {
    unsafe { lean_apply_n(f, args) }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Functions of 1 to 16 objects, each returning the array of them.
    macro_rules! arrays {
        ($($name:ident($($a:ident),+);)+) => {
            $(
                #[allow(clippy::too_many_arguments)]
                unsafe extern "C" fn $name($($a: Obj),+) -> Obj {
                    unsafe { array(&[$($a),+]) }
                }
            )+
            const FEW: [*const (); 16] = [$($name as *const ()),+];
        };
    }

    arrays! {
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

    /// The same for `N` objects passed as an array.
    unsafe extern "C" fn many<const N: usize>(args: *mut Obj) -> Obj {
        unsafe { array(std::slice::from_raw_parts(args, N)) }
    }

    unsafe fn array(items: &[Obj]) -> Obj {
        unsafe {
            let r = lean_alloc_array(items.len(), items.len());
            for (i, o) in items.iter().enumerate() {
                lean_array_set_core(r, i, *o);
            }
            r
        }
    }

    fn function(arity: usize) -> *const () {
        match arity {
            1..=16 => FEW[arity - 1],
            17 => many::<17> as *const (),
            18 => many::<18> as *const (),
            40 => many::<40> as *const (),
            _ => unreachable!(),
        }
    }

    /// Takes the closure `next` it captures and one argument, which it drops, and returns `next`.
    unsafe extern "C" fn then(next: Obj, arg: Obj) -> Obj {
        unsafe { lean_dec(arg) };
        next
    }

    /// A closure over `items`, whose references it takes.
    unsafe fn closure(fun: *const (), arity: usize, items: &[Obj]) -> Obj {
        unsafe {
            let f = lean_alloc_closure(fun, arity as u32, items.len() as u32);
            for (i, o) in items.iter().enumerate() {
                lean_closure_set(f, i as u32, *o);
            }
            f
        }
    }

    unsafe fn counts(objects: &[Obj]) -> Vec<i32> {
        objects.iter().map(|o| unsafe { get_rc(*o) }).collect()
    }

    unsafe fn apply(f: Obj, args: &[Obj]) -> Obj {
        unsafe {
            match *args {
                [a] => lean_apply_1(f, a),
                [a, b] => lean_apply_2(f, a, b),
                _ => lean_apply_n(f, args),
            }
        }
    }

    /// TEST0418: a call passes the captured and given arguments in order and leaves each owned once
    ///
    /// For each arity and split into captured and given arguments, called in one step and in two,
    /// with a closure nothing else holds and one that is held elsewhere. One and two arguments go
    /// through the functions of their own that programs call.
    #[test]
    fn test0418_a_call_passes_the_arguments_in_order_and_leaves_each_owned_once() {
        unsafe {
            for arity in (1..=18).chain([40]) {
                // One reference to each argument is the test's own.
                let objects: Vec<Obj> = (0..arity).map(|i| lean_mk_string(&i.to_string())).collect();
                let give = |items: &[Obj]| items.iter().for_each(|o| lean_inc(*o));
                let check = |r: Obj, f: Option<(Obj, usize)>, what: &str| {
                    assert_eq!(lean_array_size(r), arity, "{what}");
                    for (i, o) in objects.iter().enumerate() {
                        assert_eq!(lean_array_get_core(r, i), *o, "{what}: argument {i}");
                    }
                    let held = f.map_or(0, |(_, fixed)| fixed);
                    let owned: Vec<i32> = (0..arity).map(|i| 2 + (i < held) as i32).collect();
                    assert_eq!(counts(&objects), owned, "{what}: references while the result is held");
                    lean_dec(r);
                    if let Some((f, _)) = f {
                        assert_eq!(get_rc(f), 1, "{what}: references to the closure");
                        lean_dec(f);
                    }
                    assert_eq!(counts(&objects), vec![1; arity], "{what}: references at the end");
                };
                for fixed in 0..arity {
                    for shared in [false, true] {
                        let what = format!("arity {arity}, {fixed} captured, shared: {shared}");
                        let make = || {
                            give(&objects[..fixed]);
                            let f = closure(function(arity), arity, &objects[..fixed]);
                            if shared {
                                lean_inc(f);
                            }
                            f
                        };
                        let held = |f| shared.then_some((f, fixed));

                        let f = make();
                        give(&objects[fixed..]);
                        check(apply(f, &objects[fixed..]), held(f), &what);

                        // Too few arguments, then the rest.
                        for split in fixed + 1..arity {
                            let f = make();
                            give(&objects[fixed..]);
                            let partial = apply(f, &objects[fixed..split]);
                            assert_eq!(lean_closure_num_fixed(partial) as usize, split, "{what}");
                            check(apply(partial, &objects[split..]), held(f), &format!("{what}, {split} first"));
                        }

                        // One argument too many: the first function returns the closure of the rest.
                        let next = make();
                        let outer = closure(then as *const (), 2, &[next]);
                        if shared {
                            lean_inc(outer);
                        }
                        let first = lean_mk_string("first");
                        lean_inc(first);
                        give(&objects[fixed..]);
                        let mut args = vec![first];
                        args.extend_from_slice(&objects[fixed..]);
                        let r = apply(outer, &args);
                        assert_eq!(get_rc(first), 1, "{what}, one too many");
                        lean_dec(first);
                        if shared {
                            assert_eq!(get_rc(outer), 1, "{what}, one too many");
                            lean_dec(outer);
                        }
                        check(r, held(next), &format!("{what}, one too many"));
                    }
                }
                objects.iter().for_each(|o| lean_dec(*o));
            }
        }
    }
}
