//! Generates every executable of the conformance Lake project through lungo's Rust backend and
//! through its C backend, whose C is compiled and linked against the runtime's C library.
//!
//! The project is compiled from the Lean release `LUNGO_CONFORMANCE_RELEASE` names (`4.33.1`),
//! one lungo supports, or else from the release the project pins: a copy of it pinned to that
//! release is made in `OUT_DIR`, and the tests build the same copy with that release's own Lake
//! (`LUNGO_CONFORMANCE_PROJECT`, `LUNGO_CONFORMANCE_PIN`).
//!
//! Each program's Bridge IR is written to `bir/<name>.json` for the reference interpreter of
//! Bridge IR's semantics (`lungo-rs/semantics`), and a copy of that Lake project pinned to the same
//! release is made in `OUT_DIR` (`LUNGO_SEMANTICS_PROJECT`), for the tests to build the interpreter
//! with the release whose runtime the programs were compiled against.

use std::fmt::Write;
use std::path::{Path, PathBuf};

/// The environment variable naming the Lean release to compile the project from.
const RELEASE_VAR: &str = "LUNGO_CONFORMANCE_RELEASE";

fn main() -> lungo_build::Result<()> {
    let manifest = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").expect("set by Cargo"));
    let out = PathBuf::from(std::env::var("OUT_DIR").expect("set by Cargo"));
    let source = manifest.join("../conformance");
    println!("cargo::rerun-if-changed={}", source.display());
    println!("cargo::rerun-if-env-changed={RELEASE_VAR}");
    let pin = match std::env::var(RELEASE_VAR) {
        Ok(version) => format!("leanprover/lean4:v{version}"),
        Err(std::env::VarError::NotPresent) => lungo_build::read_pin(&source)?,
        Err(e) => panic!("{RELEASE_VAR} is not a release number: {e}"),
    };
    let release = lungo_build::supported_release(&pin)?;
    let copy = out.join("conformance");
    mirror(&source, &copy);
    write_if_changed(&copy.join("lean-toolchain"), format!("{}\n", release.pin()).as_bytes());
    println!("cargo::rustc-env=LUNGO_CONFORMANCE_PROJECT={}", copy.display());
    println!("cargo::rustc-env=LUNGO_CONFORMANCE_PIN={}", release.pin());
    let semantics = manifest.join("../../semantics");
    println!("cargo::rerun-if-changed={}", semantics.display());
    let semantics_copy = out.join("semantics");
    mirror(&semantics, &semantics_copy);
    write_if_changed(&semantics_copy.join("lean-toolchain"), format!("{}\n", release.pin()).as_bytes());
    println!("cargo::rustc-env=LUNGO_SEMANTICS_PROJECT={}", semantics_copy.display());
    let project = copy.as_path();
    let lakefile = project.join("lakefile.toml");
    let text = std::fs::read_to_string(&lakefile).expect("the conformance lakefile exists");
    let config: toml::Table = toml::from_str(&text).expect("the conformance lakefile is valid TOML");
    let exes = config["lean_exe"].as_array().expect("the conformance project declares executables");
    let env = lungo_build::Environment::native(manifest.clone(), out.join("c-analysis"), out.join("c-work"));
    let mut dispatch = String::new();
    let mut rust_arms = String::new();
    let mut c_arms = String::new();
    for exe in exes {
        let name = exe["name"].as_str().expect("executable name");
        let root = exe["root"].as_str().expect("executable root module");
        let cfg = lungo_build::configure().root_module(root).name(name);
        // As one program, which is how lungo compiles by default, and function by function.
        for (suffix, whole) in [("", true), ("_by_function", false)] {
            let name = format!("{name}{suffix}");
            cfg.clone().name(&name).whole_program(whole).compile_lean(project)?;
            writeln!(dispatch, "#[allow(dead_code)]\nmod p_{name} {{ lungo::include_lean!({name:?}); }}").unwrap();
            writeln!(rust_arms, "        {name:?} => Some(p_{name}::__lean_main_with(args)),").unwrap();
        }

        let analysis = cfg.analyze(project, &env)?;
        write_bridge_ir(&out, name, &analysis);
        let program = lungo_build::codegen::c::generate_program(&lungo_build::codegen::c::ProgramInput {
            success: &analysis.success,
            toolchain: &analysis.toolchain,
            name,
            local_prefix: "conformance",
            target: &std::env::var("TARGET").expect("Cargo sets TARGET"),
        })
        .unwrap_or_else(|errors| {
            let text: Vec<String> = errors.iter().map(|e| e.to_string()).collect();
            panic!("the C backend rejected {name}:\n{}", text.join("\n"))
        });
        let dir = out.join("c").join(name);
        if dir.exists() {
            lungo_driver::remove_tree(&dir).expect("removable generated C");
        }
        let mut build = cc::Build::new();
        build.include(dir.join(lungo_build::codegen::c::PROGRAM_DIR));
        for (path, text) in &program.files {
            let file = dir.join(path);
            std::fs::create_dir_all(file.parent().unwrap()).expect("writable OUT_DIR");
            std::fs::write(&file, text).expect("writable OUT_DIR");
            if path.ends_with(".c") {
                build.file(&file);
            }
        }
        build.compile(&format!("conformance_c_{name}"));
        let run_main = program.run_main.as_deref().expect("conformance programs define `main`");
        writeln!(
            dispatch,
            "unsafe extern \"C\" {{ fn {run_main}(argc: usize, argv: *const *const ::std::ffi::c_char) -> i32; }}"
        )
        .unwrap();
        writeln!(c_arms, "        {name:?} => Some(unsafe {{ {run_main}(argv.len(), argv.as_ptr()) }}),").unwrap();
    }
    writeln!(
        dispatch,
        "/// Runs the conformance program `name` compiled by the Rust backend.\npub fn run_rust(name: &str, args: Vec<String>) -> Option<i32> {{\n    match name {{\n{rust_arms}        _ => None,\n    }}\n}}"
    )
    .unwrap();
    writeln!(
        dispatch,
        "/// Runs the conformance program `name` compiled by the C backend.\npub fn run_c(name: &str, args: Vec<String>) -> Option<i32> {{\n    let args: Vec<::std::ffi::CString> = args.into_iter().map(|a| ::std::ffi::CString::new(a).expect(\"arguments contain no NUL\")).collect();\n    let argv: Vec<*const ::std::ffi::c_char> = args.iter().map(|a| a.as_ptr()).collect();\n    match name {{\n{c_arms}        _ => None,\n    }}\n}}"
    )
    .unwrap();
    std::fs::write(out.join("programs.rs"), dispatch).expect("writable OUT_DIR");
    Ok(())
}

/// Writes `bir/<name>.json`: the program's Bridge IR with what running it needs besides its
/// declarations (its `main`, the Lean definitions the runtime calls, and the Lean release it was
/// compiled by), read by the reference interpreter of Bridge IR's semantics.
fn write_bridge_ir(out: &Path, name: &str, analysis: &lungo_driver::Analysis) {
    let success = &analysis.success;
    let document = serde_json::json!({
        "lean_version": analysis.toolchain.lean_version,
        "entry_point": success.entry_point,
        "runtime_exports": success.runtime_exports,
        "program": success.bir,
    });
    let dir = out.join("bir");
    std::fs::create_dir_all(&dir).expect("writable OUT_DIR");
    let text = serde_json::to_string(&document).expect("Bridge IR serializes as JSON");
    std::fs::write(dir.join(format!("{name}.json")), text).expect("writable OUT_DIR");
}

/// Makes `copy` hold the files of the Lake project `source` (its build directory and pin left
/// out) with their modification times, writing only what differs, so that Cargo sees the copy
/// change only when the project does; what the project no longer has is removed.
fn mirror(source: &Path, copy: &Path) {
    std::fs::create_dir_all(copy).expect("writable OUT_DIR");
    for entry in std::fs::read_dir(copy).expect("writable OUT_DIR") {
        let entry = entry.expect("writable OUT_DIR");
        let name = entry.file_name();
        if name == ".lake" || name == "lean-toolchain" || source.join(&name).exists() {
            continue;
        }
        if entry.file_type().expect("writable OUT_DIR").is_dir() {
            lungo_driver::remove_tree(&entry.path()).expect("writable OUT_DIR");
        } else {
            std::fs::remove_file(entry.path()).expect("writable OUT_DIR");
        }
    }
    for entry in std::fs::read_dir(source).expect("the conformance project exists") {
        let entry = entry.expect("a readable conformance project");
        let name = entry.file_name();
        if name == ".lake" || name == "lean-toolchain" {
            continue;
        }
        let from = entry.path();
        let to = copy.join(&name);
        if entry.file_type().expect("a readable conformance project").is_dir() {
            mirror(&from, &to);
        } else {
            let bytes = std::fs::read(&from).expect("a readable conformance project");
            if write_if_changed(&to, &bytes) {
                let modified = std::fs::metadata(&from).and_then(|m| m.modified()).expect("a modification time");
                std::fs::File::options()
                    .write(true)
                    .open(&to)
                    .and_then(|f| f.set_modified(modified))
                    .expect("writable OUT_DIR");
            }
        }
    }
}

/// Writes `bytes` to `path` unless it holds them already; whether it wrote them.
fn write_if_changed(path: &Path, bytes: &[u8]) -> bool {
    if std::fs::read(path).is_ok_and(|current| current == bytes) {
        return false;
    }
    std::fs::write(path, bytes).expect("writable OUT_DIR");
    true
}
