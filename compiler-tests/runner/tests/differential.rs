//! Differential conformance: every program runs through Lean's official native backend and
//! through each of lungo's backends (Rust, and C on the runtime's C library), and each must
//! produce the same standard output, standard error, and exit status as the native build. Both
//! are built from the Lean release the runner was built for (`LUNGO_CONFORMANCE_RELEASE`, else
//! the project's pin), the native build by that release's own Lake.

use std::path::PathBuf;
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
/// test process: both tests need it, and two Lake builds of one project must not run at once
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

/// Runs the program `name` as compiled by lungo's `backend` (`rust` or `c`).
fn run_lungo(backend: &str, name: &str) -> Output {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_conformance"));
    cmd.args([backend, name]);
    configure(&mut cmd).output().unwrap()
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

/// TEST0064: c backend matches the native lean backend
#[test]
fn test0064_c_backend_matches_the_native_lean_backend() {
    backend_matches_the_native_lean_backend("c");
}
