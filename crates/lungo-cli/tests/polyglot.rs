//! End-to-end tests of every language binding: the polyglot fixture
//! (`compiler-tests/polyglot`) is generated for each language with a local distribution built
//! from this repository, the generated package is built with the language's own toolchain, and
//! the language's test program makes the same assertions on it.
//!
//! Each test requires its language's toolchain (CMake and a C compiler, Go, Python, Swift,
//! Node.js) and fails when it is missing.

mod support;

use std::path::{Path, PathBuf};
use std::process::Command;
use support::{repo, run};

/// Where the tests work: the fixture's distribution, generated packages and builds.
fn root() -> PathBuf {
    repo().join("target").join("polyglot-e2e")
}

/// Every component this program's tests use, built once, before any test uses the distribution.
const COMPONENTS: &[&str] = &["runtime", "go", "python", "swift", "ts"];

fn distribution() -> PathBuf {
    support::distribution(&root(), COMPONENTS)
}

/// Generates the fixture for `language`.
fn generate(language: &str) -> PathBuf {
    let out = root().join(language);
    support::generate(&repo().join("compiler-tests/polyglot/lungo.toml"), language, &out, &distribution());
    out
}

fn fixture(language: &str) -> PathBuf {
    repo().join("compiler-tests/polyglot").join(language)
}

/// The variable through which each language's test learns the Lean release the program was
/// compiled from, which the package's assurance reports.
const LEAN_VERSION_VAR: &str = "POLYGLOT_LEAN_VERSION";

/// The Lean release the fixture pins.
fn lean_version() -> String {
    let pin = lungo_driver::read_pin(&fixture("lean")).unwrap();
    lungo_driver::supported_release(&pin).unwrap().version.to_string()
}

/// TEST0111: c binding
#[test]
fn test0111_c_binding() {
    let package = generate("c");
    let build = root().join("c-build");
    // A fresh build: a CMake cache records the absolute paths it was configured with.
    if build.exists() {
        lungo_driver::remove_tree(&build).unwrap();
    }
    run(Command::new("cmake")
        .arg("-S")
        .arg(fixture("c"))
        .arg("-B")
        .arg(&build)
        .arg(format!("-DPOLYGLOT_PACKAGE={}", package.display()))
        .arg("-DCMAKE_BUILD_TYPE=Debug"));
    run(Command::new("cmake").arg("--build").arg(&build).args(["--config", "Debug", "--parallel"]));
    let exe = ["polyglot_test", "Debug/polyglot_test.exe", "polyglot_test.exe"]
        .iter()
        .map(|p| build.join(p))
        .find(|p| p.is_file())
        .expect("the test program is built");
    let out = run(&mut Command::new(&exe));
    assert_eq!(out, "polyglot [one, two]\n20! = 2432902008176640000\nok\n");
    // TEST0297: without the scaler, the program's first call ends the process, naming it.
    let out = Command::new(&exe).arg("without-facilities").output().unwrap();
    let stderr = String::from_utf8_lossy(&out.stderr);
    assert!(
        !out.status.success()
            && stderr.contains("the host does not provide the facility polyglot.scaler: its operation hostScale")
            && !stderr.contains("the call returned"),
        "{}: {stderr}",
        out.status
    );
}

/// A generated package in a module of the language's test program (`lungo generate` owns the
/// package's directory).
fn generate_into(language: &str, module: &Path, package: &str) -> PathBuf {
    std::fs::create_dir_all(module).unwrap();
    let out = module.join(package);
    support::generate(&repo().join("compiler-tests/polyglot/lungo.toml"), language, &out, &distribution());
    out
}

/// TEST0112: go binding
#[test]
fn test0112_go_binding() {
    let module = root().join("go-module");
    let package = generate_into("go", &module, "polyglot");
    let dist = distribution();
    // A quoted go.mod path is a Go string literal, which a JSON string is too.
    let support = serde_json::to_string(&dist.join("go")).unwrap();
    std::fs::write(
        module.join("go.mod"),
        format!(
            "module example.com/polyglottest\n\ngo 1.22\n\nrequire github.com/machinefabric/lungo-go v{v}\n\nreplace github.com/machinefabric/lungo-go => {support}\n",
            v = env!("CARGO_PKG_VERSION")
        ),
    )
    .unwrap();
    std::fs::copy(fixture("go").join("polyglot_test.go"), module.join("polyglot_test.go")).unwrap();
    let unformatted = run(Command::new("gofmt").arg("-l").arg(&package));
    assert!(unformatted.is_empty(), "the generated Go is not gofmt-formatted: {unformatted}");
    run(Command::new("go").arg("vet").arg("./...").current_dir(&module));
    let out = run(Command::new("go")
        .args(["test", "-count=1", "-race", "./..."])
        .env(LEAN_VERSION_VAR, lean_version())
        .current_dir(&module));
    assert!(out.contains("ok  \texample.com/polyglottest"), "{out}");
}

/// TEST0113: python binding
#[test]
fn test0113_python_binding() {
    let dist = distribution();
    let package = generate("python");
    let venv = root().join("python-venv");
    if venv.exists() {
        lungo_driver::remove_tree(&venv).unwrap();
    }
    let python = std::env::var("PYTHON").unwrap_or_else(|_| if cfg!(windows) { "python" } else { "python3" }.into());
    run(Command::new(python).args(["-m", "venv"]).arg(&venv));
    let bin = venv.join(if cfg!(windows) { "Scripts" } else { "bin" });
    let py = bin.join(if cfg!(windows) { "python.exe" } else { "python" });
    run(Command::new(&py).args(["-m", "pip", "install", "--quiet"]).arg(dist.join("python")));
    run(Command::new(&py).args(["-m", "unittest", "test_wire"]).current_dir(dist.join("python/tests")));
    run(Command::new(&py).args(["-m", "pip", "install", "--quiet"]).arg(&package));
    let tests = root().join("python-tests");
    if tests.exists() {
        lungo_driver::remove_tree(&tests).unwrap();
    }
    std::fs::create_dir_all(&tests).unwrap();
    std::fs::copy(fixture("python").join("test_polyglot.py"), tests.join("test_polyglot.py")).unwrap();
    let unittest = |label: &str| {
        let out = Command::new(&py)
            .args(["-m", "unittest", "-v", "test_polyglot"])
            .env(LEAN_VERSION_VAR, lean_version())
            .current_dir(&tests)
            .output()
            .unwrap();
        let text = String::from_utf8_lossy(&out.stderr);
        assert!(out.status.success(), "{label}: {text}");
        assert!(text.contains("Ran 18 tests") && text.trim_end().ends_with("OK"), "{label}: {text}");
    };
    unittest("installed");
    // Installed editable, the sources are imported from the package's own directory
    // while the compiled program is installed in site-packages: the package finds its
    // program through its `__path__`, which names both.
    run(Command::new(&py).args(["-m", "pip", "uninstall", "--yes", "--quiet", "polyglot"]));
    run(Command::new(&py).args(["-m", "pip", "install", "--quiet", "--editable"]).arg(&package));
    unittest("editable");
}

/// TEST0114: swift binding
#[cfg(target_os = "macos")]
#[test]
fn test0114_swift_binding() {
    let dist = distribution();
    let package = generate("swift");
    let tests = root().join("swift-tests");
    if tests.exists() {
        lungo_driver::remove_tree(&tests).unwrap();
    }
    std::fs::create_dir_all(tests.join("Tests/PolyglotTests")).unwrap();
    std::fs::create_dir_all(tests.join("Tests/PolyglotCAPITests")).unwrap();
    std::fs::copy(fixture("swift").join("PolyglotTests.swift"), tests.join("Tests/PolyglotTests/PolyglotTests.swift"))
        .unwrap();
    std::fs::copy(fixture("swift").join("CAPITests.m"), tests.join("Tests/PolyglotCAPITests/CAPITests.m")).unwrap();
    std::fs::write(
        tests.join("Package.swift"),
        format!(
            r#"// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PolyglotE2E",
    platforms: [.macOS("12.0")],
    dependencies: [.package(path: {package:?}), .package(path: {support:?})],
    targets: [
        .testTarget(
            name: "PolyglotTests",
            dependencies: [.product(name: "Polyglot", package: "swift"), .product(name: "LungoKit", package: "lungo-swift")]
        ),
        .testTarget(
            name: "PolyglotCAPITests",
            dependencies: [.product(name: "PolyglotProgram", package: "swift")]
        ),
    ]
)
"#,
            package = package.display().to_string(),
            support = dist.join("lungo-swift").display().to_string(),
        ),
    )
    .unwrap();
    let swift_test = |args: &[&str], env: &[(&str, &str)]| {
        let out = Command::new("swift")
            .arg("test")
            .args(args)
            .envs(env.iter().copied())
            .env(LEAN_VERSION_VAR, lean_version())
            .current_dir(&tests)
            .output()
            .unwrap();
        let text = format!("{}{}", String::from_utf8_lossy(&out.stdout), String::from_utf8_lossy(&out.stderr));
        assert!(out.status.success(), "{text}");
        text
    };
    // The test of a missing facility runs alone: every other test installs the facilities.
    let text = swift_test(&["--skip", "MissingFacilityTests"], &[]);
    assert!(!text.contains("warning:"), "the generated package builds with warnings:\n{text}");
    assert!(text.contains("Executed 17 tests, with 0 failures"), "the Swift tests ran:\n{text}");
    assert!(text.contains("Executed 3 tests, with 0 failures"), "the Objective-C tests ran:\n{text}");
    let text = swift_test(&["--filter", "MissingFacilityTests"], &[("LUNGO_POLYGLOT_WITHOUT_FACILITIES", "1")]);
    assert!(text.contains("Executed 1 test, with 0 failures") && !text.contains("skipped"), "TEST0297 ran:\n{text}");
}

/// TEST0115: ts binding
#[test]
fn test0115_ts_binding() {
    let dist = distribution();
    let package = generate("ts");
    assert!(package.join("program.wasm").is_file(), "the WebAssembly module is linked");

    // `program.wasm` is a platform product: `--verify` holds it to the program it was
    // linked from, and takes an output without one, as a checkout is before `--link`.
    // `--link` links it again for this machine — the same bytes `generate` linked
    // here — into an output whose sources are current, and refuses one whose
    // sources are not, leaving the module as it is.
    let lungo = |mode: &[&str]| {
        let out = Command::new(env!("CARGO_BIN_EXE_lungo"))
            .arg("--config")
            .arg(repo().join("compiler-tests/polyglot/lungo.toml"))
            .arg("generate")
            .arg(format!("--ts_out={}", package.display()))
            .arg("--runtime-dir")
            .arg(&dist)
            .args(mode)
            .output()
            .unwrap();
        (
            out.status.success(),
            format!("{}{}", String::from_utf8_lossy(&out.stdout), String::from_utf8_lossy(&out.stderr)),
        )
    };
    let module = package.join("program.wasm");
    let linked = std::fs::read(&module).unwrap();
    let (ok, text) = lungo(&["--verify"]);
    assert!(ok && text.contains("verified: ts") && !text.contains("not checked"), "{text}");
    // A module linked from another program is stale: `--verify` names it, and `generate` does
    // not take the output for up to date.
    let other = root().join("ts-other-program");
    support::generate(&repo().join("examples/session/lungo.toml"), "ts", &other, &dist);
    let stale = std::fs::read(other.join("program.wasm")).unwrap();
    std::fs::write(&module, &stale).unwrap();
    let (ok, text) = lungo(&["--verify"]);
    assert!(!ok && text.contains("LNG0110") && text.contains("changed: program.wasm"), "{text}");
    assert!(!text.contains("build-info.json") && !text.contains("index.js"), "only the module is stale: {text}");
    assert!(std::fs::read(&module).unwrap() == stale, "--verify writes nothing");
    // So is one an older lungo linked, which ends without the section that names its program.
    let section = linked.windows(13).rposition(|name| name == b"lungo.program").unwrap() - 4;
    std::fs::write(&module, &linked[..section]).unwrap();
    let (ok, text) = lungo(&["--verify"]);
    assert!(!ok && text.contains("changed: program.wasm") && text.contains("`lungo generate --link`"), "{text}");
    std::fs::write(&module, &stale).unwrap();
    let (ok, text) = lungo(&[]);
    assert!(ok && text.contains("generated ts"), "{text}");
    assert!(std::fs::read(&module).unwrap() == linked, "generate left a stale module");
    std::fs::remove_file(&module).unwrap();
    let (ok, text) = lungo(&["--verify"]);
    assert!(ok && text.contains("(program.wasm is not there and was not checked"), "{text}");
    std::fs::write(&module, b"linked elsewhere").unwrap();
    let (ok, text) = lungo(&["--link"]);
    assert!(ok && text.contains("linked: ts"), "{text}");
    assert!(std::fs::read(&module).unwrap() == linked, "--link did not link the module generate linked");
    let index = package.join("index.js");
    let source = std::fs::read_to_string(&index).unwrap();
    std::fs::write(&index, format!("{source}// edited by hand\n")).unwrap();
    std::fs::write(&module, b"linked elsewhere").unwrap();
    let (ok, text) = lungo(&["--link"]);
    assert!(!ok && text.contains("LNG0110") && text.contains("changed: index.js"), "{text}");
    assert_eq!(std::fs::read(&module).unwrap(), b"linked elsewhere", "--link linked over stale sources");
    std::fs::write(&index, source).unwrap();
    std::fs::write(&module, &linked).unwrap();
    let project = root().join("ts-project");
    if project.exists() {
        lungo_driver::remove_tree(&project).unwrap();
    }
    std::fs::create_dir_all(&project).unwrap();
    for f in ["polyglot.test.js", "typecheck.ts"] {
        std::fs::copy(fixture("ts").join(f), project.join(f)).unwrap();
    }
    let manifest = serde_json::json!({
        "name": "polyglot-e2e",
        "private": true,
        "type": "module",
        "dependencies": {
            "polyglot": format!("file:{}", package.display()),
            "lungo-ts": format!("file:{}", dist.join("ts").display()),
        },
        "devDependencies": { "typescript": "5.9.3" },
    });
    std::fs::write(project.join("package.json"), manifest.to_string()).unwrap();
    std::fs::write(
        project.join("tsconfig.json"),
        r#"{"compilerOptions": {"target": "es2022", "module": "nodenext", "moduleResolution": "nodenext", "strict": true, "noEmit": true, "skipLibCheck": false}, "files": ["typecheck.ts"]}"#,
    )
    .unwrap();
    let npm = if cfg!(windows) { "npm.cmd" } else { "npm" };
    run(Command::new(npm).args(["install", "--no-audit", "--no-fund", "--install-links"]).current_dir(&project));
    run(Command::new("node").args(["node_modules/typescript/bin/tsc", "-p", "."]).current_dir(&project));
    // TAP is asked for by name: the assertions below read its "# pass"/"# fail" lines.
    let out = run(Command::new("node")
        .args(["--test", "--test-reporter=tap", "polyglot.test.js"])
        .env(LEAN_VERSION_VAR, lean_version())
        .current_dir(&project));
    assert!(out.contains("# pass 18") && out.contains("# fail 0"), "{out}");
}

/// TEST0404: the Lean program's docstrings reach the TypeScript declarations as their JSDoc: of a
/// type, a structure field, a constructor, a function and a host operation. A declaration
/// without one names the Lean declaration it stands for.
#[test]
fn test0404_lean_docstrings_reach_the_typescript_declarations() {
    let package = root().join("ts-docs");
    support::generate(&repo().join("compiler-tests/polyglot/lungo.toml"), "ts", &package, &distribution());
    let d_ts = std::fs::read_to_string(package.join("index.d.ts")).unwrap();
    for expected in [
        "/**\n * What looking a slot up answers. Named after the operation that returns it, as Lean code\n * is written: the type and the function are two names in every binding.\n */\nexport type Lookup =",
        "/** Lean's Polyglot.Point. */\nexport interface Point {",
        "  /**\n   * The distance from the left edge,\n   * in pixels.\n   */\n  readonly x: number;",
        "  /** Lean's Polyglot.Point.y. */\n  readonly y: number;",
        "  /** What the point is called. */\n  readonly label: string;",
        "      /** A disc around `center`. */\n      readonly kind: \"circle\";",
        "      /** Lean's Polyglot.Shape.rect. */\n      readonly kind: \"rect\";",
        "  /**\n   * Natural numbers of any size.\n   *\n   * Lean's Polyglot.factorial : Nat → Nat\n   */\n  factorial(",
        "  /** Lean's Polyglot.area : Polyglot.Shape → Float */\n  area(",
        "  /**\n   * Scales by the host's factor (pure).\n   *\n   * Lean's Polyglot.hostScale : Nat → Nat\n   */\n  hostScale(",
    ] {
        assert!(d_ts.contains(expected), "no\n{expected}\nin:\n{d_ts}");
    }
}

/// TEST0116: WebAssembly has no child processes: a program spawning one cannot be generated for it.
#[test]
fn test0116_webassembly_rejects_primitives_it_lacks() {
    let dist = distribution();
    let out = root().join("ts-process");
    let result = Command::new(env!("CARGO_BIN_EXE_lungo"))
        .current_dir(root())
        .arg("--project")
        .arg(repo().join("compiler-tests/conformance"))
        .args(["--root", "Conformance.Process", "--name", "process", "generate"])
        .arg(format!("--ts_out={}", out.display()))
        .arg("--runtime-dir")
        .arg(&dist)
        .output()
        .unwrap();
    let stderr = String::from_utf8_lossy(&result.stderr);
    assert!(!result.status.success());
    assert!(stderr.contains("error[LNG0408]") && stderr.contains("lean_io_process_spawn"), "{stderr}");
    assert!(stderr.contains("WebAssembly has no child processes"), "{stderr}");
    assert!(!out.exists(), "nothing is published");
}
