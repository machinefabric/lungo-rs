//! Support for constants, module initialization, and program entry used by generated code.
//!
//! Nullary compiler declarations are constants. They are evaluated on first use and the value
//! is marked persistent (never reference counted or freed), which is how Lean treats closed
//! terms and how its interpreter treats every constant. Declarations with `[init]` attributes
//! run during module initialization, in module order, exactly once.
//!
//! Strings, small numbers and functions as values need no evaluation: they are laid out when the
//! program is compiled ([`StaticString`], [`StaticClosure`], [`StaticUint32`]), and reading one
//! takes no check.

use crate::object::*;
use std::sync::OnceLock;

/// A lazily evaluated, persistent object constant.
pub struct LazyObj {
    cell: OnceLock<SendObj>,
}

impl LazyObj {
    pub const fn new() -> Self {
        LazyObj { cell: OnceLock::new() }
    }

    /// The constant's value, computing it with `init` on first use. The result is persistent:
    /// callers may use it without reference counting.
    #[inline]
    pub fn get(&self, init: unsafe fn() -> Obj) -> Obj {
        self.cell
            .get_or_init(|| unsafe {
                let v = init();
                lean_mark_persistent(v);
                SendObj(v)
            })
            .0
    }
}

impl Default for LazyObj {
    fn default() -> Self {
        Self::new()
    }
}

/// A lazily evaluated scalar constant.
pub struct LazyScalar<T: Copy + Send + Sync + 'static> {
    cell: OnceLock<T>,
}

impl<T: Copy + Send + Sync + 'static> LazyScalar<T> {
    pub const fn new() -> Self {
        LazyScalar { cell: OnceLock::new() }
    }

    #[inline]
    pub fn get(&self, init: unsafe fn() -> T) -> T {
        *self.cell.get_or_init(|| unsafe { init() })
    }
}

impl<T: Copy + Send + Sync + 'static> Default for LazyScalar<T> {
    fn default() -> Self {
        Self::new()
    }
}

/// The size of an object laid out in the program, [`PREFIX`] bytes before it.
#[repr(C, align(8))]
struct Size(usize);

const _: () = assert!(size_of::<Size>() == PREFIX);

/// A string constant: its `N` bytes end in a NUL.
#[repr(C)]
pub struct StaticString<const N: usize> {
    size: Size,
    object: StringObject,
    bytes: [u8; N],
}

// SAFETY: a persistent object is never written to.
unsafe impl<const N: usize> Sync for StaticString<N> {}

impl<const N: usize> StaticString<N> {
    /// The string of `bytes`, which are UTF-8 and a NUL, with `length` characters.
    pub const fn new(bytes: &[u8; N], length: usize) -> Self {
        let size = Size(size_of::<StringObject>() + N);
        StaticString { size, object: StringObject::persistent(N, length), bytes: *bytes }
    }

    #[inline(always)]
    pub const fn get(&'static self) -> Obj {
        Obj::from_raw(unsafe { (&raw const *self).byte_add(PREFIX) as *mut Object })
    }
}

/// A function as a value.
#[repr(C)]
pub struct StaticClosure {
    size: Size,
    object: ClosureObject,
}

// SAFETY: a persistent object is never written to.
unsafe impl Sync for StaticClosure {}

impl StaticClosure {
    /// The closure of `fun`, which takes `arity` objects as [`lean_alloc_closure`] says.
    pub const fn new(fun: *const (), arity: u16) -> Self {
        StaticClosure { size: Size(size_of::<ClosureObject>()), object: ClosureObject::persistent(fun, arity) }
    }

    #[inline(always)]
    pub const fn get(&'static self) -> Obj {
        Obj::from_raw(unsafe { (&raw const *self).byte_add(PREFIX) as *mut Object })
    }
}

/// A `UInt32` where an object is expected: a scalar if that has room for it, as
/// [`lean_box_uint32`] makes it, or else an object.
#[repr(C)]
pub struct StaticUint32 {
    size: Size,
    object: Object,
    value: u32,
}

impl StaticUint32 {
    pub const fn new(value: u32) -> Self {
        StaticUint32 { size: Size(size_of::<Object>() + 4), object: Object::persistent(0), value }
    }

    #[inline(always)]
    pub const fn get(&'static self) -> Obj {
        if usize::BITS == 32 {
            Obj::from_raw(unsafe { (&raw const *self).byte_add(PREFIX) as *mut Object })
        } else {
            lean_box(self.value as usize)
        }
    }
}

/// A float as an object.
#[repr(C)]
pub struct StaticFloat {
    size: Size,
    object: Object,
    value: f64,
}

/// The zero that every boxed `0.0` is.
pub(crate) static ZERO: StaticFloat =
    StaticFloat { size: Size(size_of::<Object>() + 8), object: Object::persistent(0), value: 0.0 };

impl StaticFloat {
    #[inline(always)]
    pub const fn get(&'static self) -> Obj {
        Obj::from_raw(unsafe { (&raw const *self).byte_add(PREFIX) as *mut Object })
    }
}

/// The value of an `initialize x : T ← act` declaration, set once during module initialization.
pub struct InitCell<T: Copy + Send + Sync + 'static> {
    name: &'static str,
    cell: OnceLock<T>,
}

impl<T: Copy + Send + Sync + 'static> InitCell<T> {
    pub const fn new(name: &'static str) -> Self {
        InitCell { name, cell: OnceLock::new() }
    }

    pub fn set(&self, value: T) {
        if self.cell.set(value).is_err() {
            lean_internal_panic(&format!("initializer of '{}' ran twice", self.name));
        }
    }

    #[inline]
    pub fn get(&self) -> T {
        match self.cell.get() {
            Some(v) => *v,
            None => lean_internal_panic(&format!("'{}' was used before its module was initialized", self.name)),
        }
    }
}

/// Object-valued [`InitCell`].
pub type InitObj = InitCell<SendObj>;

impl InitCell<SendObj> {
    pub fn set_obj(&self, value: Obj) {
        unsafe { lean_mark_persistent(value) };
        self.set(SendObj(value));
    }

    #[inline]
    pub fn get_obj(&self) -> Obj {
        self.get().0
    }
}

/// Renders the `IO.Error` value `err` (borrowed) with the compiled `IO.Error.toString`
/// (`lean_io_error_to_string`), as Lean's runtime does.
pub unsafe fn io_error_to_string(err: Obj) -> String {
    unsafe {
        lean_inc(err);
        let s = crate::exports::call1(crate::exports::Export::IoErrorToString, err);
        let out = lean_string_str(s).to_owned();
        lean_dec(s);
        out
    }
}

/// Prints `uncaught exception: <error>` for the failed `IO` result `r` (borrowed), as Lean's
/// `lean_io_result_show_error` does.
pub unsafe fn lean_io_result_show_error(r: Obj) {
    unsafe {
        let msg = io_error_to_string(lean_io_result_get_error(r));
        use std::io::Write;
        crate::io::flush_stdio();
        let _ = writeln!(std::io::stderr(), "uncaught exception: {msg}");
    }
}

/// Handles the result of an `IO` initializer: failures abort initialization.
pub unsafe fn check_initializer(decl: &str, r: Obj) -> Obj {
    unsafe {
        if lean_io_result_is_error(r) {
            let msg = io_error_to_string(lean_io_result_get_error(r));
            lean_dec(r);
            panic!("initialization of Lean declaration '{decl}' failed: uncaught exception: {msg}");
        }
        lean_io_result_take_value(r)
    }
}

/// Ends module initialization: `IO.initializing` becomes false and the task manager starts, as
/// Lean's generated `main` does once the module initializers have run. Programs call it at the
/// end of their initialization, whether they run a `main` or are used as a library; it is
/// idempotent.
pub fn end_initialization() {
    crate::io::mark_end_initialization();
    crate::task::ensure_task_manager();
}

/// How a Lean `main` receives its arguments and reports its exit code.
pub enum MainFn {
    /// `main : IO Unit` or `main : IO UInt32`.
    NoArgs(unsafe extern "C" fn() -> Obj),
    /// `main : List String → IO Unit` or `… → IO UInt32`.
    WithArgs(unsafe extern "C" fn(Obj) -> Obj),
}

/// Runs a Lean program's `main`, mirroring the entry point Lean's C backend emits: module
/// initialization on the calling thread (`initialize` ends it with [`end_initialization`]), then
/// `main` on a thread with Lean's default stack size (`LEAN_STACK_SIZE_KB` and
/// `LEAN_MAIN_USE_THREAD` are honoured). Returns the process exit code.
pub fn run_main(initialize: impl FnOnce(), main: MainFn, returns_exit_code: bool, args: Vec<String>) -> i32 {
    #[cfg(windows)]
    unsafe {
        // As Lean's generated `main` does on Windows: no error dialogs, UTF-8 console output.
        windows_sys::Win32::System::Diagnostics::Debug::SetErrorMode(
            windows_sys::Win32::System::Diagnostics::Debug::SEM_FAILCRITICALERRORS,
        );
        windows_sys::Win32::System::Console::SetConsoleOutputCP(windows_sys::Win32::Globalization::CP_UTF8);
    }
    initialize();
    end_initialization();
    let run = move || -> i32 {
        crate::heap::leave_blocks_to_the_next_thread();
        unsafe {
            let res = match main {
                MainFn::NoArgs(f) => f(),
                MainFn::WithArgs(f) => {
                    let mut list = lean_box(0);
                    for a in args.iter().rev() {
                        let cell = lean_alloc_ctor(1, 2, 0);
                        lean_ctor_set(cell, 0, lean_mk_string(a));
                        lean_ctor_set(cell, 1, list);
                        list = cell;
                    }
                    f(list)
                }
            };
            let code = if lean_io_result_is_ok(res) {
                if returns_exit_code { lean_unbox_uint32(lean_io_result_get_value(res)) as i32 } else { 0 }
            } else {
                lean_io_result_show_error(res);
                1
            };
            lean_dec(res);
            code
        }
    };
    // WebAssembly has no threads: `main` runs on the calling thread.
    let code = if cfg!(target_os = "wasi") || std::env::var("LEAN_MAIN_USE_THREAD").as_deref() == Ok("0") {
        run()
    } else {
        std::thread::Builder::new()
            .name("lean-main".into())
            .stack_size(crate::task::thread_stack_size())
            .spawn(run)
            .unwrap_or_else(|e| lean_internal_panic(&format!("cannot start the main thread: {e}")))
            .join()
            .unwrap_or_else(|_| lean_internal_panic("the Lean main thread panicked"))
    };
    crate::task::finalize_task_manager();
    crate::io::flush_stdio();
    code
}

#[cfg(test)]
mod tests {
    use super::*;

    unsafe extern "C" fn second(a: Obj, b: Obj) -> Obj {
        unsafe { lean_dec(a) };
        b
    }

    /// TEST0435: a constant laid out in the program is the value the runtime would make, and
    /// nothing changes or frees it
    #[test]
    fn test0435_a_constant_laid_out_in_the_program_is_the_value_the_runtime_would_make() {
        static TEXT: StaticString<8> = StaticString::new(b"na\xc3\xafve!\0", 6);
        static EMPTY: StaticString<1> = StaticString::new(b"\0", 0);
        static LARGE: StaticString<70001> = StaticString::new(
            &{
                let mut b = [b'a'; 70001];
                b[70000] = 0;
                b
            },
            70000,
        );
        static SECOND: StaticClosure = StaticClosure::new(second as *const (), 2);
        static NUMBER: StaticUint32 = StaticUint32::new(u32::MAX);
        unsafe {
            for (laid, text) in [(TEXT.get(), "na\u{ef}ve!"), (EMPTY.get(), ""), (LARGE.get(), &"a".repeat(70000))] {
                let made = lean_mk_string(text);
                assert_eq!(lean_string_str(laid), text);
                assert_eq!(*lean_string_cstr(laid).add(text.len()), 0, "it ends in a NUL");
                assert_eq!(lean_string_len(laid), lean_string_len(made));
                assert!(crate::string::lean_string_eq(laid, made) && crate::sharecommon::sharecommon_eq(laid, made));
                assert_eq!(crate::sharecommon::sharecommon_hash(laid), crate::sharecommon::sharecommon_hash(made));
                lean_inc(laid);
                lean_mark_persistent(laid);
                lean_mark_mt(laid);
                for _ in 0..3 {
                    lean_dec(laid);
                }
                assert!(lean_is_persistent(laid));
                // Changing it makes another string.
                let longer = crate::string::externs::lean_string_push(laid, 'x' as u32);
                assert_eq!((lean_string_str(laid), lean_string_str(longer)), (text, &*format!("{text}x")));
                lean_dec(longer);
                lean_dec(made);
            }
            for _ in 0..3 {
                let partial = crate::apply::lean_apply_1(SECOND.get(), lean_mk_string("dropped"));
                assert_eq!(crate::apply::lean_apply_1(partial, lean_box(5)), lean_box(5));
                assert_eq!(crate::apply::lean_apply_2(SECOND.get(), lean_box(1), lean_box(2)), lean_box(2));
            }
            assert!(lean_is_persistent(SECOND.get()));
            assert_eq!(lean_unbox_uint32(NUMBER.get()), u32::MAX);
            lean_dec(NUMBER.get());
        }
    }
}
