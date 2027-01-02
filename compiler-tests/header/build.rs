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

    // Operations on floats, one after the other, for a processor that has a product and a sum in one
    // instruction: with the flag that lets the compiler use it, which is GCC's default, and with
    // the one that lets it do as it likes with floats.
    let mut c = String::from("#include \"lungo.h\"\n#define NAME2(a, b) a##_##b\n#define NAME1(a, b) NAME2(a, b)\n");
    let mut rust = String::new();
    for (w, c_type, ty) in [("float", "double", "f64"), ("float32", "float", "f32")] {
        let op = |name: &str| format!("lungo_inline_lean_{w}_{name}");
        let (add, sub, mul, negate, beq) = (op("add"), op("sub"), op("mul"), op("negate"), op("beq"));
        for (name, value) in [
            ("add", format!("{add}({mul}(a, b), c)")),
            ("add_to", format!("{add}(c, {mul}(a, b))")),
            ("sub", format!("{sub}({mul}(a, b), c)")),
            ("sub_from", format!("{sub}(c, {mul}(a, b))")),
            ("negate", format!("{add}({negate}({mul}(a, b)), c)")),
            ("negate_sub", format!("{sub}({negate}({mul}(a, b)), c)")),
            ("add_and_sub", format!("{sub}({add}(a, c), a)")),
            ("same", format!("{beq}(a, a)")),
        ] {
            writeln!(c, "{c_type} NAME1(MODE, {w}_{name})({c_type} a, {c_type} b, {c_type} c) {{ (void)b, (void)c; return {value}; }}")
                .unwrap();
            writeln!(rust, "        pub fn MODE_{w}_{name}(a: {ty}, b: {ty}, c: {ty}) -> {ty};").unwrap();
        }
    }
    let rust: String = ["fused", "fast"]
        .map(|mode| {
            let functions = rust.replace("pub fn MODE_", &format!("#[link_name = \"{mode}_@\"]\n        pub fn "));
            let functions: String = functions
                .split_inclusive(";\n")
                .map(|f| {
                    let name = f.split("pub fn ").nth(1).and_then(|f| f.split('(').next()).expect("a function");
                    f.replace('@', name)
                })
                .collect();
            format!("pub mod {mode} {{\n    unsafe extern \"C\" {{\n{functions}    }}\n}}\n")
        })
        .concat();
    std::fs::write(out.join("floats.rs"), rust).expect("writable OUT_DIR");
    let source = out.join("floats.c");
    std::fs::write(&source, c).expect("writable OUT_DIR");
    for (mode, flag, msvc_flag) in
        [("fused", "-ffp-contract=fast", "/fp:contract"), ("fast", "-ffast-math", "/fp:fast")]
    {
        let mut build = cc::Build::new();
        let msvc = build.get_compiler().is_like_msvc();
        build.include(&out).file(&source).define("MODE", mode).opt_level(2);
        build.flag_if_supported(if msvc { msvc_flag } else { flag });
        if std::env::var("CARGO_CFG_TARGET_ARCH").as_deref() == Ok("x86_64") {
            build.flag(if msvc { "/arch:AVX2" } else { "-mfma" });
        }
        build.compile(&format!("lungo_floats_{mode}"));
    }
}
