//! Runs one benchmark program as lungo's Rust or C backend compiled it.

// The programs generated in C link against the runtime's C library.
use lungo_runtime as _;

#[cfg(feature = "mimalloc")]
#[global_allocator]
static ALLOCATOR: mimalloc::MiMalloc = mimalloc::MiMalloc;

include!(concat!(env!("OUT_DIR"), "/programs.rs"));

fn main() {
    let mut args = std::env::args().skip(1);
    let (Some(backend), Some(name)) = (args.next(), args.next()) else {
        eprintln!("usage: bench-programs rust|c PROGRAM SIZE");
        std::process::exit(2);
    };
    let code = match backend.as_str() {
        "rust" => run_rust(&name, args.collect()),
        "c" => {
            let args: Vec<_> = args.map(|a| std::ffi::CString::new(a).expect("arguments hold no NUL")).collect();
            let argv: Vec<_> = args.iter().map(|a| a.as_ptr()).collect();
            run_c(&name, &argv)
        }
        _ => None,
    };
    let Some(code) = code else {
        eprintln!("no program {name:?} of the backend {backend:?}");
        std::process::exit(2);
    };
    std::process::exit(code)
}
