//! The registry of runtime primitives that implement Lean `@[extern]` symbols.
//!
//! Every primitive is declared with the crate's `lean_externs!` macro, which defines the Rust function and
//! records its C-level signature: parameter representations and whether each object parameter
//! is borrowed (`b_obj`) or owned (`obj`). The code generator resolves each extern symbol
//! reached by a program against this registry and rejects any mismatch between the signature
//! Lean's compiler expects and the one implemented here, so ownership conventions cannot drift.
//!
//! Symbols that exist in the Lean toolchain but that the PureRust runtime deliberately does not
//! implement are listed with the reason (see [`unsupported_symbols`]); reaching one is a build
//! error.
//!
//! A primitive serves the Lean releases its declaration names (`since(…)`, `until(…)`; every
//! release when it names none). A symbol whose behaviour a release changed has one primitive per
//! behaviour, each a function of its own declared `as` the symbol, and [`lookup`] finds the one
//! serving a program's release.

#![allow(non_camel_case_types)]

use crate::object::Obj;
pub use crate::releases::{ErrorDecoding, LeanVersion, Releases};

/// An owned object argument or result.
pub type obj = Obj;
/// A borrowed object argument: the callee does not consume the reference.
pub type b_obj = Obj;
// Scalar representations, named so that `lean_externs!` can map each parameter type token to
// both a Rust type and a registry entry.
pub type u8 = ::core::primitive::u8;
pub type u16 = ::core::primitive::u16;
pub type u32 = ::core::primitive::u32;
pub type u64 = ::core::primitive::u64;
pub type usize = ::core::primitive::usize;
pub type f64 = ::core::primitive::f64;
pub type f32 = ::core::primitive::f32;

/// The representation of one parameter or result of a primitive.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Ty {
    obj,
    b_obj,
    u8,
    u16,
    u32,
    u64,
    usize,
    f64,
    f32,
}

impl Ty {
    pub fn name(self) -> &'static str {
        match self {
            Ty::obj => "obj",
            Ty::b_obj => "@& obj",
            Ty::u8 => "u8",
            Ty::u16 => "u16",
            Ty::u32 => "u32",
            Ty::u64 => "u64",
            Ty::usize => "usize",
            Ty::f64 => "f64",
            Ty::f32 => "f32",
        }
    }
}

#[derive(Debug)]
pub struct Intrinsic {
    /// The C symbol Lean's `@[extern]` attribute names.
    pub symbol: &'static str,
    /// The function implementing it: `intrinsics::<function>` in Rust, and in C the symbol
    /// [`crate::header::primitive_symbol`] names (`lungo_<function>`, or for `<instance>::<name>`
    /// `lungo_<name>_<instance>`).
    pub function: &'static str,
    /// The Lean releases whose programs it serves.
    pub releases: Releases,
    pub params: &'static [Ty],
    pub result: Ty,
}

#[derive(Debug)]
pub struct Unsupported {
    pub symbol: &'static str,
    pub reason: &'static str,
}

/// Defines runtime primitives and their registry entries.
///
/// ```ignore
/// lean_externs! {
///     fn lean_nat_add(a: b_obj, b: b_obj) -> obj { ... }
///     // The behaviour of releases up to 4.34.1, for the symbol `lean_nat_pow`.
///     fn lean_nat_pow_v4_34_1(a: b_obj, b: b_obj) -> obj as lean_nat_pow until(4, 34, 1) { ... }
///     fn lean_nat_powmod(b: b_obj, e: b_obj, m: b_obj) -> obj since(4, 35, 0) { ... }
///     // One primitive per `IO.Error` decoding (`errors` names it in the body).
///     fn lean_io_remove_file(fname: b_obj) -> obj io_errors(errors) { ... }
/// }
/// ```
///
/// A primitive marked `io_errors(<binding>)` can fail with an `IO.Error` decoded from an
/// operating-system error, which Lean's runtime decodes differently before and after 4.34.0
/// ([`ErrorDecoding`]). It is defined once and implemented twice, `<binding>` being the
/// [`ErrorDecoding`] of each implementation: `<name>` serves the releases of its bounds from
/// 4.34.0, and `until_4_33_1::<name>` (C symbol `lungo_<name>_until_4_33_1`) those up to 4.33.1.
macro_rules! lean_externs {
    ($(
        $(#[$meta:meta])*
        fn $name:ident($($arg:ident : $ty:ident),* $(,)?) -> $ret:ident
            $(as $symbol:ident)?
            $(since($sa:literal, $sb:literal, $sc:literal))?
            $(until($ua:literal, $ub:literal, $uc:literal))?
            $(io_errors($errors:ident))?
            $body:block
    )*) => {
        $(
            $(#[$meta])*
            #[allow(non_snake_case, clippy::missing_safety_doc, unused_unsafe)]
            #[inline]
            pub unsafe fn $name($($arg: $crate::registry::$ty),*) -> $crate::registry::$ret {
                $(let $errors = $crate::releases::ErrorDecoding::Libuv;)?
                unsafe { $body }
            }
        )*
        /// The implementations, for the releases up to 4.33.1, of the primitives whose
        /// `IO.Error` decoding differs there.
        #[allow(unused_imports)]
        pub mod until_4_33_1 {
            use super::*;
            $(
                $crate::registry::errno_errors_instance! {
                    ($($errors)?) $(#[$meta])* fn $name($($arg: $ty),*) -> $ret $body
                }
            )*
        }
        /// The primitives under their C symbols (`lungo_<symbol>`), for generated C programs.
        /// Exported symbols are part of the library's interface whatever the module's visibility.
        #[cfg(feature = "capi")]
        mod capi {
            $(
                #[allow(non_snake_case, clippy::missing_safety_doc, clippy::too_many_arguments)]
                #[unsafe(export_name = concat!("lungo_", stringify!($name)))]
                pub unsafe extern "C" fn $name($($arg: $crate::registry::$ty),*) -> $crate::registry::$ret {
                    unsafe { super::$name($($arg),*) }
                }
            )*
            pub mod until_4_33_1 {
                $(
                    $crate::registry::errno_errors_export! {
                        ($($errors)?) fn $name($($arg: $ty),*) -> $ret
                    }
                )*
            }
        }
        /// Each primitive's implementations, one per range of releases.
        #[allow(dead_code)]
        pub(crate) const INTRINSICS: &[&[$crate::registry::Intrinsic]] = &[
            $(
                $crate::registry::intrinsic_entries! {
                    ($($errors)?) $name
                    $crate::registry::Intrinsic {
                        symbol: $crate::registry::intrinsic_symbol!($name $($symbol)?),
                        function: stringify!($name),
                        releases: $crate::registry::Releases {
                            since: $crate::registry::release_bound!($($sa, $sb, $sc)?),
                            until: $crate::registry::release_bound!($($ua, $ub, $uc)?),
                        },
                        params: &[$($crate::registry::Ty::$ty),*],
                        result: $crate::registry::Ty::$ret,
                    }
                }
            ),*
        ];
    };
}

/// The implementation of an `io_errors` primitive for the releases up to 4.33.1; nothing for any
/// other primitive.
macro_rules! errno_errors_instance {
    (() $($rest:tt)*) => {};
    (($errors:ident) $(#[$meta:meta])* fn $name:ident($($arg:ident : $ty:ident),*) -> $ret:ident $body:block) => {
        $(#[$meta])*
        #[allow(non_snake_case, clippy::missing_safety_doc, unused_unsafe)]
        #[inline]
        pub unsafe fn $name($($arg: $crate::registry::$ty),*) -> $crate::registry::$ret {
            let $errors = $crate::releases::ErrorDecoding::Errno;
            unsafe { $body }
        }
    };
}

/// The C symbol of an `io_errors` primitive's implementation for the releases up to 4.33.1.
#[cfg(feature = "capi")]
macro_rules! errno_errors_export {
    (() $($rest:tt)*) => {};
    (($errors:ident) fn $name:ident($($arg:ident : $ty:ident),*) -> $ret:ident) => {
        #[allow(non_snake_case, clippy::missing_safety_doc, clippy::too_many_arguments)]
        #[unsafe(export_name = concat!("lungo_", stringify!($name), "_until_4_33_1"))]
        pub unsafe extern "C" fn $name($($arg: $crate::registry::$ty),*) -> $crate::registry::$ret {
            unsafe { super::super::until_4_33_1::$name($($arg),*) }
        }
    };
}

/// A primitive's registry entries: the one declared, or for an `io_errors` primitive one per
/// [`ErrorDecoding`], each serving the declared releases that decode errors that way.
macro_rules! intrinsic_entries {
    (() $name:ident $entry:expr) => {
        &[$entry]
    };
    (($errors:ident) $name:ident $entry:expr) => {
        &[
            $crate::registry::Intrinsic {
                releases: $entry.releases.from($crate::releases::ErrorDecoding::LIBUV_SINCE),
                ..$entry
            },
            $crate::registry::Intrinsic {
                function: concat!("until_4_33_1::", stringify!($name)),
                releases: $entry.releases.through($crate::releases::ErrorDecoding::ERRNO_UNTIL),
                ..$entry
            },
        ]
    };
}

/// The symbol a primitive implements: the one named with `as`, else its function's name.
macro_rules! intrinsic_symbol {
    ($name:ident) => {
        stringify!($name)
    };
    ($name:ident $symbol:ident) => {
        stringify!($symbol)
    };
}

macro_rules! release_bound {
    () => {
        None
    };
    ($major:literal, $minor:literal, $patch:literal) => {
        Some($crate::releases::LeanVersion::new($major, $minor, $patch))
    };
}

#[cfg(feature = "capi")]
pub(crate) use errno_errors_export;
pub(crate) use {errno_errors_instance, intrinsic_entries, intrinsic_symbol, lean_externs, release_bound};

/// Every primitive the runtime implements.
pub fn intrinsics() -> impl Iterator<Item = &'static Intrinsic> {
    crate::intrinsics::TABLES.iter().flat_map(|t| t.iter()).flat_map(|p| p.iter())
}

/// Looks up the primitive implementing `symbol` for programs compiled from the Lean release
/// `version`.
pub fn lookup(symbol: &str, version: LeanVersion) -> Option<&'static Intrinsic> {
    intrinsics().find(|i| i.symbol == symbol && i.releases.contains(version))
}

/// Toolchain symbols deliberately not provided by the PureRust runtime, with the reason.
pub fn unsupported_symbols() -> impl Iterator<Item = &'static Unsupported> {
    crate::intrinsics::UNSUPPORTED_TABLES.iter().flat_map(|t| t.iter())
}

/// Looks up whether `symbol` is a known toolchain symbol the PureRust runtime does not provide.
pub fn unsupported(symbol: &str) -> Option<&'static Unsupported> {
    unsupported_symbols().find(|u| u.symbol == symbol)
}

/// Why the primitive `symbol` is unavailable on the target `target` (a target triple), if it is.
/// Known to the code generator, which never runs on WebAssembly.
/// WebAssembly (`wasm32-wasip1`) runs a program on one thread, without child processes, sockets
/// or an event loop; every other target has every primitive.
#[cfg(not(target_os = "wasi"))]
pub fn unavailable_on(symbol: &str, target: &str) -> Option<&'static str> {
    if !target.starts_with("wasm32-") {
        return None;
    }
    crate::intrinsics::wasi_unavailable(symbol)
}
