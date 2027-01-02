//! Differential conformance: every program runs through Lean's official native backend, through
//! each of lungo's backends (Rust, as one program and function by function, and C on the runtime's C
//! library), and through the reference
//! interpreter of Bridge IR's semantics (`lungo-rs/semantics`), and each must produce the same
//! standard output, standard error, and exit status as the native build. All are built from the
//! Lean release the runner was built for (`LUNGO_CONFORMANCE_RELEASE`, else the project's pin),
//! the native build and the interpreter by that release's own Lake.

use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::sync::OnceLock;

/// The copy of the conformance project the runner's programs were compiled from, pinned to the
/// Lean release they were compiled from (see `build.rs`).
fn conformance_project() -> PathBuf {
    PathBuf::from(env!("LUNGO_CONFORMANCE_PROJECT"))
}

/// The Lake of that Lean release, as elan installs it.
fn lake() -> PathBuf {
    let home = std::env::var_os("ELAN_HOME").map(PathBuf::from).unwrap_or_else(|| {
        PathBuf::from(std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" }).unwrap()).join(".elan")
    });
    let toolchain = env!("LUNGO_CONFORMANCE_PIN").replace('/', "--").replace(':', "---");
    let lake =
        home.join("toolchains").join(toolchain).join("bin").join(format!("lake{}", std::env::consts::EXE_SUFFIX));
    assert!(lake.is_file(), "{} is not installed: {} is missing", env!("LUNGO_CONFORMANCE_PIN"), lake.display());
    lake
}

fn programs() -> Vec<String> {
    let text = std::fs::read_to_string(conformance_project().join("lakefile.toml")).unwrap();
    let config: toml::Table = toml::from_str(&text).unwrap();
    config["lean_exe"].as_array().unwrap().iter().map(|exe| exe["name"].as_str().unwrap().to_owned()).collect()
}

/// Builds every executable of the conformance project with Lean's native backend, once per
/// test process: every test needs it, and two Lake builds of one project must not run at once
/// (they write the same files).
fn build_native(programs: &[String]) {
    static BUILT: OnceLock<bool> = OnceLock::new();
    let built = BUILT.get_or_init(|| {
        Command::new(lake()).arg("build").args(programs).current_dir(conformance_project()).status().unwrap().success()
    });
    assert!(*built, "the native conformance build failed");
}

fn native_exe(name: &str) -> PathBuf {
    conformance_project().join(".lake/build/bin").join(format!("{name}{}", std::env::consts::EXE_SUFFIX))
}

/// Arguments, environment and working directory shared by both runs of a program. The
/// `process` program spawns the natively built `child` helper in both runs.
fn configure(cmd: &mut Command) -> &mut Command {
    cmd.args(["first", "second arg", "ünïcode"])
        .current_dir(conformance_project())
        .env("LEAN_BACKTRACE", "0")
        .env("LUNGO_CONFORMANCE_VAR", "present")
        .env("LUNGO_CONFORMANCE_CHILD", native_exe("child"))
        .env_remove("LEAN_ABORT_ON_PANIC")
}

fn run_native(name: &str) -> Output {
    let exe = native_exe(name);
    configure(&mut Command::new(&exe)).output().unwrap_or_else(|e| panic!("cannot run {}: {e}", exe.display()))
}

/// Runs the program `name` as compiled by lungo's `backend` (`rust`, `rust-by-function` or `c`), or, for
/// `semantics`, its Bridge IR (as the build script wrote it) with the reference interpreter.
fn run_lungo(backend: &str, name: &str) -> Output {
    let mut cmd = if backend == "semantics" {
        let mut cmd = Command::new(interpreter());
        cmd.arg(Path::new(env!("OUT_DIR")).join("bir").join(format!("{name}.json")));
        cmd
    } else {
        let mut cmd = Command::new(env!("CARGO_BIN_EXE_conformance"));
        cmd.args([backend, name]);
        cmd
    };
    configure(&mut cmd).output().unwrap()
}

/// The reference interpreter `bir-run`, built once per test process by the Lean release the
/// programs were compiled from, in the copy of its Lake project pinned to it (see `build.rs`):
/// its runtime primitives are that release's own.
fn interpreter() -> PathBuf {
    let project = PathBuf::from(env!("LUNGO_SEMANTICS_PROJECT"));
    static BUILT: OnceLock<bool> = OnceLock::new();
    let built = BUILT.get_or_init(|| {
        Command::new(lake()).args(["build", "bir-run"]).current_dir(&project).status().unwrap().success()
    });
    assert!(*built, "the reference interpreter's build failed");
    project.join(".lake/build/bin").join(format!("bir-run{}", std::env::consts::EXE_SUFFIX))
}

/// Every program compiled by `backend` produces exactly the standard output, standard error
/// and exit status of Lean's native build.
fn backend_matches_the_native_lean_backend(backend: &str) {
    let programs = programs();
    build_native(&programs);
    let mut failures = Vec::new();
    for name in programs {
        let native = run_native(&name);
        let ours = run_lungo(backend, &name);
        let same =
            native.stdout == ours.stdout && native.stderr == ours.stderr && native.status.code() == ours.status.code();
        if !same {
            failures.push(format!(
                "== {name}\n-- native (status {:?})\n{}\n-- stderr\n{}\n-- {backend} (status {:?})\n{}\n-- stderr\n{}",
                native.status.code(),
                String::from_utf8_lossy(&native.stdout),
                String::from_utf8_lossy(&native.stderr),
                ours.status.code(),
                String::from_utf8_lossy(&ours.stdout),
                String::from_utf8_lossy(&ours.stderr),
            ));
        }
    }
    assert!(failures.is_empty(), "{} programs differ:\n{}", failures.len(), failures.join("\n"));
}

/// TEST0063: rust backend matches the native lean backend
#[test]
fn test0063_rust_backend_matches_the_native_lean_backend() {
    backend_matches_the_native_lean_backend("rust");
}

/// TEST0450: every program compiled function by function, without the whole-program stage, matches the
/// native lean backend
#[test]
fn test0450_programs_compiled_by_function_match_the_native_lean_backend() {
    backend_matches_the_native_lean_backend("rust-by-function");
}

/// TEST0064: c backend matches the native lean backend
#[test]
fn test0064_c_backend_matches_the_native_lean_backend() {
    backend_matches_the_native_lean_backend("c");
}

/// TEST0411: bridge ir semantics matches the native lean backend
#[test]
fn test0411_bridge_ir_semantics_matches_the_native_lean_backend() {
    backend_matches_the_native_lean_backend("semantics");
}
