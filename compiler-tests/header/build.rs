//! Compiles one C function around each `lungo_inline_<name>` of `lungo.h`, and writes what calls
//! it beside the runtime's `<name>`. What is inline is read from the header, and the types from the
//! runtime's registry, so that an operation added to the header is compared without being named
//! here.

use lungo_runtime::header::{HEADER, c_type, inline_symbol};
use lungo_runtime::registry::{Ty, intrinsics};
use std::fmt::Write;

fn rust_type(ty: Ty) -> &'static str {
    match ty {
        Ty::obj | Ty::b_obj => "Obj",
        scalar => scalar.name(),
    }
}

/// Whether every object the primitive takes is a number, which the tests then choose by themselves.
fn on_numbers(name: &str, params: &[Ty]) -> bool {
    let objects = params.iter().any(|t| matches!(t, Ty::obj | Ty::b_obj));
    !objects
        || name.starts_with("lean_nat_")
        || name.starts_with("lean_int_")
        || name.ends_with("_of_nat")
        || name.ends_with("_of_int")
}

fn main() {
    let out = std::path::PathBuf::from(std::env::var("OUT_DIR").expect("set by Cargo"));
    let mut c = String::from("#include \"lungo.h\"\n");
    let [mut shims, mut externs, mut numbers, mut others] = [const { String::new() }; 4];
    let mut inline: Vec<_> = intrinsics().filter(|p| inline_symbol(p.function).is_some()).collect();
    inline.sort_by_key(|p| p.function);
    for p in &inline {
        let (name, symbol) = (p.function, inline_symbol(p.function).expect("it is inline"));
        let typed: Vec<String> = p.params.iter().enumerate().map(|(i, t)| format!("{} a{i}", c_type(*t))).collect();
        let names: Vec<String> = (0..p.params.len()).map(|i| format!("a{i}")).collect();
        let (typed, names) = (typed.join(", "), names.join(", "));
        writeln!(c, "{} inline_{name}({typed}) {{ return {symbol}({names}); }}", c_type(p.result)).unwrap();
        let typed: Vec<String> = p.params.iter().enumerate().map(|(i, t)| format!("a{i}: {}", rust_type(*t))).collect();
        writeln!(
            shims,
            "        #[link_name = \"inline_{name}\"]\n        pub fn {name}({}) -> {};",
            typed.join(", "),
            rust_type(p.result)
        )
        .unwrap();
        if on_numbers(name, p.params) {
            let args: Vec<String> = (0..p.params.len()).map(|i| format!("Bits::of(a[{i}])")).collect();
            let args = args.join(", ");
            writeln!(
                numbers,
                "    Check {{ name: {name:?}, params: &[{}], result: Ty::{:?}, \
                 inline: |a| unsafe {{ inline::{name}({args}) }}.bits(), \
                 runtime: |a| unsafe {{ rt::{name}({args}) }}.bits() }},",
                p.params.iter().map(|t| format!("Ty::{t:?}")).collect::<Vec<_>>().join(", "),
                p.result
            )
            .unwrap();
        } else {
            writeln!(others, "    {name:?},").unwrap();
        }
    }
    for (boxed, c_type, ty) in [
        ("uint32", "uint32_t", "u32"),
        ("uint64", "uint64_t", "u64"),
        ("usize", "size_t", "usize"),
        ("float", "double", "f64"),
        ("float32", "float", "f32"),
    ] {
        writeln!(externs, "    pub fn c_box_{boxed}(v: {ty}) -> Obj;").unwrap();
        writeln!(externs, "    pub fn c_unbox_{boxed}(o: Obj) -> {ty};").unwrap();
        writeln!(c, "lungo_obj c_box_{boxed}({c_type} v) {{ return lungo_box_{boxed}(v); }}").unwrap();
        writeln!(c, "{c_type} c_unbox_{boxed}(lungo_obj o) {{ return lungo_unbox_{boxed}(o); }}").unwrap();
    }
    externs.push_str("    pub fn c_alloc_ctor(tag: u32, objects: u32, scalars: usize) -> Obj;\n");
    c.push_str("lungo_obj c_alloc_ctor(uint32_t t, uint32_t n, size_t s) { return lungo_alloc_ctor(t, n, s); }\n");
    let rust = format!(
        "pub mod inline {{\n    use super::Obj;\n    unsafe extern \"C\" {{\n{shims}    }}\n}}\n\n\
         unsafe extern \"C\" {{\n{externs}}}\n\n/// The operations on numbers alone.\npub static NUMBERS: &[Check] = &[\n{numbers}];\n\n\
         /// The others, which a test names.\npub static OTHERS: &[&str] = &[\n{others}];\n"
    );
    std::fs::write(out.join("inline.rs"), rust).expect("writable OUT_DIR");
    let source = out.join("inline.c");
    std::fs::write(&source, c).expect("writable OUT_DIR");
    std::fs::write(out.join("lungo.h"), HEADER).expect("writable OUT_DIR");
    cc::Build::new().include(&out).file(&source).compile("lungo_inline");
}
