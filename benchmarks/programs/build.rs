//! Compiles every executable of the benchmark Lake project through lungo's Rust backend and
//! through its C backend. The C is compiled as Lean compiles its own: clang, `-O3 -DNDEBUG`.

use std::fmt::Write;
use std::path::PathBuf;

fn main() -> lungo_build::Result<()> {
    let manifest = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").expect("set by Cargo"));
    let out = PathBuf::from(std::env::var("OUT_DIR").expect("set by Cargo"));
    let project = manifest.join("../lean");
    println!("cargo::rerun-if-changed={}", project.join("Bench").display());
    println!("cargo::rerun-if-changed={}", project.join("lakefile.toml").display());
    let text = std::fs::read_to_string(project.join("lakefile.toml")).expect("the benchmark lakefile exists");
    let config: toml::Table = toml::from_str(&text).expect("the benchmark lakefile is valid TOML");
    let env = lungo_build::Environment::native(manifest.clone(), out.join("c-analysis"), out.join("c-work"));
    // `LUNGO_BENCH_BY_FUNCTION=1` measures the programs as Lean compiled each function.
    println!("cargo::rerun-if-env-changed=LUNGO_BENCH_BY_FUNCTION");
    let whole = std::env::var_os("LUNGO_BENCH_BY_FUNCTION").is_none();
    let (mut modules, mut rust, mut c) = (String::new(), String::new(), String::new());
    for exe in config["lean_exe"].as_array().expect("the benchmark project declares executables") {
        let name = exe["name"].as_str().expect("executable name");
        let root = exe["root"].as_str().expect("executable root module");
        let cfg = lungo_build::configure().root_module(root).name(name).whole_program(whole);
        cfg.clone().compile_lean(&project)?;
        writeln!(modules, "#[allow(dead_code)]\nmod p_{name} {{ lungo::include_lean!({name:?}); }}").unwrap();
        writeln!(rust, "        {name:?} => Some(p_{name}::__lean_main_with(args)),").unwrap();

        let analysis = cfg.analyze(&project, &env)?;
        let program = lungo_build::codegen::c::generate_program(&lungo_build::codegen::c::ProgramInput {
            success: &analysis.success,
            toolchain: &analysis.toolchain,
            name,
            local_prefix: "bench",
            target: &std::env::var("TARGET").expect("Cargo sets TARGET"),
        })
        .unwrap_or_else(|errors| {
            let text: Vec<String> = errors.iter().map(|e| e.to_string()).collect();
            panic!("the C backend rejected {name}:\n{}", text.join("\n"))
        });
        let dir = out.join("c").join(name);
        let mut build = cc::Build::new();
        build.compiler("clang").opt_level(3).define("NDEBUG", None).warnings(false);
        build.include(dir.join(lungo_build::codegen::c::PROGRAM_DIR));
        for (path, text) in &program.files {
            let file = dir.join(path);
            std::fs::create_dir_all(file.parent().unwrap()).expect("writable OUT_DIR");
            std::fs::write(&file, text).expect("writable OUT_DIR");
            if path.ends_with(".c") {
                build.file(&file);
            }
        }
        build.compile(&format!("bench_c_{name}"));
        let run_main = program.run_main.as_deref().expect("benchmark programs define `main`");
        writeln!(
            modules,
            "unsafe extern \"C\" {{ fn {run_main}(argc: usize, argv: *const *const ::std::ffi::c_char) -> i32; }}"
        )
        .unwrap();
        writeln!(c, "        {name:?} => Some(unsafe {{ {run_main}(argv.len(), argv.as_ptr()) }}),").unwrap();
    }
    writeln!(modules, "fn run_rust(name: &str, args: Vec<String>) -> Option<i32> {{\n    match name {{\n{rust}        _ => None,\n    }}\n}}").unwrap();
    writeln!(modules, "fn run_c(name: &str, argv: &[*const ::std::ffi::c_char]) -> Option<i32> {{\n    match name {{\n{c}        _ => None,\n    }}\n}}").unwrap();
    std::fs::write(out.join("programs.rs"), modules).expect("writable OUT_DIR");
    Ok(())
}
