//! Runs one benchmark program: `bench-rust aeneas|idiomatic PROGRAM SIZE`.

#[cfg(feature = "mimalloc")]
#[global_allocator]
static ALLOCATOR: mimalloc::MiMalloc = mimalloc::MiMalloc;

mod aeneas {
    pub mod array_shared;
    pub mod binarytrees;
    pub mod bytearray;
    pub mod closures;
    pub mod const_fold;
    pub mod deriv;
    pub mod json;
    pub mod nat_small;
    pub mod nbody;
    pub mod qsort;
    pub mod rbmap;
    pub mod rbmap_shared;
    pub mod strings;
    pub mod uint64_loop;
}
mod idiomatic;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [style, program, size] = args.as_slice() else {
        eprintln!("usage: bench-rust aeneas|idiomatic PROGRAM SIZE");
        std::process::exit(2);
    };
    let n: u64 = size.parse().expect("the size is a number");
    // Lean prints a pair of an answer without its brackets here, and lists with them.
    let line = match (style.as_str(), program.as_str()) {
        ("aeneas" | "idiomatic", "empty") => n.to_string(),
        ("aeneas", "binarytrees") => {
            let (totals, long) = aeneas::binarytrees::run(n as u32);
            format!("{totals:?} {long}")
        }
        ("aeneas", "rbmap") => two(aeneas::rbmap::run(n)),
        ("aeneas", "rbmap_shared") => {
            let (a, b, c) = aeneas::rbmap_shared::run(n);
            format!("{a} {b} {c}")
        }
        ("aeneas", "deriv") => {
            let mut sizes = aeneas::deriv::run(n as u32);
            sizes.reverse();
            format!("{sizes:?}")
        }
        ("aeneas", "const_fold") => two(aeneas::const_fold::run(n as u32)),
        ("aeneas", "qsort") => two(aeneas::qsort::run(n as usize)),
        ("aeneas", "array_shared") => aeneas::array_shared::run(n as usize).to_string(),
        ("aeneas", "nat_small") => aeneas::nat_small::run(n).to_string(),
        ("aeneas", "uint64_loop") => aeneas::uint64_loop::run(n).to_string(),
        ("aeneas", "nbody") => {
            let (energy, xs) = aeneas::nbody::run(n);
            format!("{energy} {xs:?}")
        }
        ("aeneas", "strings") => {
            let (a, b, c, d, e) = aeneas::strings::run(n);
            format!("{a} {b} {c} {d} {e}")
        }
        ("aeneas", "bytearray") => two(aeneas::bytearray::run(n as usize)),
        ("aeneas", "closures") => aeneas::closures::run(n).to_string(),
        ("aeneas", "json") => match aeneas::json::run(n) {
            Ok((a, b, c, d)) => format!("{a} {b} {c} {d}"),
            Err(at) => format!("error at {at}"),
        },
        ("idiomatic", "rbmap") => two(idiomatic::rbmap(n)),
        ("idiomatic", "qsort") => two(idiomatic::qsort(n as usize)),
        ("idiomatic", "array_shared") => idiomatic::array_shared(n as usize).to_string(),
        ("idiomatic", "nat_big") => {
            let (a, b, c, d) = idiomatic::nat_big(n as u32);
            format!("{a} {b} {c} {d}")
        }
        ("idiomatic", "strings") => {
            let (a, b, c, d, e) = idiomatic::strings(n);
            format!("{a} {b} {c} {d} {e}")
        }
        ("idiomatic", "bytearray") => two(idiomatic::bytearray(n as usize)),
        ("idiomatic", "json") => {
            let (a, b, c, d) = idiomatic::json(n);
            format!("{a} {b} {c} {d}")
        }
        _ => {
            eprintln!("no program {program:?} in the style {style:?}");
            std::process::exit(2);
        }
    };
    println!("{line}");
}

fn two(answer: (impl std::fmt::Display, impl std::fmt::Display)) -> String {
    format!("{} {}", answer.0, answer.1)
}
