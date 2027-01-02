//! `lungo` commands against the design example (`examples/session`), whose `lungo.toml`
//! mirrors its `build.rs`.

use std::path::{Path, PathBuf};
use std::process::Command;

fn package() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).ancestors().nth(2).unwrap().join("examples/session")
}

/// Runs `lungo <args>` in the example package; returns (success, stdout, stderr).
fn cli(args: &[&str]) -> (bool, String, String) {
    let out = Command::new(env!("CARGO_BIN_EXE_lungo")).args(args).current_dir(package()).output().unwrap();
    (out.status.success(), String::from_utf8(out.stdout).unwrap(), String::from_utf8(out.stderr).unwrap())
}

#[track_caller]
fn ok(args: &[&str]) -> String {
    let (success, stdout, stderr) = cli(args);
    assert!(success, "lungo {args:?} failed:\n{stdout}\n{stderr}");
    stdout
}

/// The Lean release the example pins.
fn pinned_release() -> &'static lungo_driver::releases::LeanRelease {
    let pin = lungo_driver::read_pin(&package().join("lean")).unwrap();
    lungo_driver::supported_release(&pin).unwrap()
}

/// TEST0091: prepare reports toolchain and worker
#[test]
fn test0091_prepare_reports_toolchain_and_worker() {
    let out = ok(&["prepare"]);
    let release = pinned_release();
    assert!(out.contains(&format!("Lean {} ({})", release.version, release.githash)), "{out}");
    assert!(out.contains("worker "), "{out}");
}

/// TEST0092: check summarizes the program
#[test]
fn test0092_check_summarizes_the_program() {
    let out = ok(&["check"]);
    assert!(out.contains(&format!("Lean {}", pinned_release().version)), "{out}");
    assert!(out.contains("modules,") && out.contains("compiled declarations"), "{out}");
    assert!(out.contains("generation succeeded"), "{out}");
}

/// TEST0093: generate writes rust then reuses it
#[test]
fn test0093_generate_writes_rust_then_reuses_it() {
    let out = Path::new(env!("CARGO_TARGET_TMPDIR")).join("cli-out");
    let flag = format!("--rust_out={}", out.display());
    let first = ok(&["generate", &flag]);
    assert!(first.starts_with("generated rust into ") || first.starts_with("up to date: rust "), "{first}");
    let second = ok(&["generate", &flag]);
    let module = out.join("formal");
    assert_eq!(second.trim_end(), format!("up to date: rust {}", module.display()));
    for f in [
        "formal.rs",
        "names.json",
        "externs.json",
        "sources.json",
        "manifest.json",
        "assurance.json",
        "build-info.json",
    ] {
        assert!(module.join(f).is_file(), "{f} is published");
    }
}

/// TEST0402: generate --report-writes appends a line for every file it writes into an output,
/// the build record among them, with the SHA-256 of what is on disk, and for every file it took
/// out of the output it replaced; an output that is up to date reports nothing more.
#[test]
fn test0402_generate_reports_every_file_it_writes_or_removes() {
    use sha2::{Digest, Sha256};
    let tmp = Path::new(env!("CARGO_TARGET_TMPDIR")).join("reported-out");
    let module = tmp.join("formal");
    if tmp.exists() {
        lungo_driver::remove_tree(&tmp).unwrap();
    }
    // An output lungo wrote earlier, holding a file this generation does not write.
    std::fs::create_dir_all(&module).unwrap();
    std::fs::write(module.join("build-info.json"), "{}\n").unwrap();
    std::fs::write(module.join("stale.rs"), "// generated once\n").unwrap();
    let report = tmp.join("writes.jsonl");
    let flags = [format!("--rust_out={}", tmp.display()), format!("--report-writes={}", report.display())];
    let run = || ok(&["generate", &flags[0], &flags[1]]);
    run();

    let lines: Vec<serde_json::Value> = std::fs::read_to_string(&report)
        .unwrap()
        .lines()
        .map(|line| serde_json::from_str(line).unwrap())
        .collect();
    let mut files = std::collections::BTreeMap::new();
    let mut removed = Vec::new();
    for line in &lines {
        let path = PathBuf::from(line["path"].as_str().unwrap());
        assert!(path.is_absolute(), "{line}");
        match (line.get("sha256"), line.get("removed")) {
            (Some(sha256), None) => {
                files.insert(path, sha256.as_str().unwrap().to_string());
            }
            (None, Some(serde_json::Value::Bool(true))) => removed.push(path),
            _ => panic!("not a report of one file: {line}"),
        }
    }
    fn on_disk(dir: &Path, into: &mut std::collections::BTreeMap<PathBuf, String>) {
        for entry in std::fs::read_dir(dir).unwrap() {
            let path = entry.unwrap().path();
            if path.is_dir() {
                on_disk(&path, into);
                continue;
            }
            let sha256: String = Sha256::digest(std::fs::read(&path).unwrap()).iter().map(|b| format!("{b:02x}")).collect();
            into.insert(path, sha256);
        }
    }
    let mut held = std::collections::BTreeMap::new();
    on_disk(&module, &mut held);
    assert_eq!(files, held, "every file of the output is reported with what it holds");
    assert!(files.contains_key(&module.join("build-info.json")), "{files:?}");
    assert_eq!(removed, vec![module.join("stale.rs")]);

    run();
    assert_eq!(std::fs::read_to_string(&report).unwrap().lines().count(), lines.len(), "an output up to date reports nothing");
}

/// A tree under the test's temporary directory holding a configuration in `formal/` whose Rust
/// output is `out_dir`, relative to it; returns the tree, as the file system names it, and the
/// configuration.
fn tree_with_output(name: &str, out_dir: &str) -> (PathBuf, PathBuf) {
    let tmp = Path::new(env!("CARGO_TARGET_TMPDIR")).join(name);
    if tmp.exists() {
        lungo_driver::remove_tree(&tmp).unwrap();
    }
    let tree = tmp.join("tree");
    std::fs::create_dir_all(tree.join("formal")).unwrap();
    let config = tree.join("formal/lungo.toml");
    let project = package().join("lean");
    std::fs::write(&config, format!("project = {:?}\n\n[rust]\nout-dir = {out_dir:?}\n", project.to_str().unwrap()))
        .unwrap();
    (lungo_driver::canonical_path(&tree).unwrap(), config)
}

/// TEST0406: a generation whose output directory climbs out of the configuration's folder
/// (`out-dir = "../generated"`) reports each file it writes as the tree's root followed by plain
/// names, with no `.` or `..` part, as a reader that takes back what was written into the tree
/// requires, and says where it generated by the same path.
#[test]
fn test0406_a_climbing_output_is_reported_by_its_normalized_path() {
    let (tree, config) = tree_with_output("climbing-out", "../generated");
    let report = tree.parent().unwrap().join("writes.jsonl");
    let stdout = ok(&[
        "generate",
        "--config",
        config.to_str().unwrap(),
        "--outputs-within",
        tree.to_str().unwrap(),
        "--report-writes",
        report.to_str().unwrap(),
    ]);
    let module = tree.join("generated/formal");
    assert_eq!(stdout.trim_end(), format!("generated rust into {}", module.display()));

    let lines: Vec<serde_json::Value> =
        std::fs::read_to_string(&report).unwrap().lines().map(|line| serde_json::from_str(line).unwrap()).collect();
    assert!(!lines.is_empty(), "the generation reported nothing");
    for line in &lines {
        let path = line["path"].as_str().unwrap();
        let under =
            Path::new(path).strip_prefix(&tree).unwrap_or_else(|_| panic!("{path} is not in {}", tree.display()));
        assert!(
            under.components().all(|c| matches!(c, std::path::Component::Normal(_))),
            "{path} is not the tree's root followed by plain names"
        );
        assert!(Path::new(path).starts_with(&module), "{path} is not in the output");
        assert!(Path::new(path).is_file(), "{path} names no file");
    }
    assert!(lines.iter().any(|line| line["path"] == module.join("build-info.json").to_str().unwrap()), "{lines:?}");
}

/// TEST0407: `--outputs-within` refuses, before anything is generated, an output directory that
/// is not inside the directory it names, naming the output by its normalized path; nothing is
/// written or reported.
#[test]
fn test0407_an_output_outside_the_tree_is_refused_naming_it() {
    let (tree, config) = tree_with_output("escaping-out", "../../outside");
    let report = tree.parent().unwrap().join("writes.jsonl");
    let outside = tree.parent().unwrap().join("outside");
    let (success, _, stderr) = cli(&[
        "generate",
        "--config",
        config.to_str().unwrap(),
        "--outputs-within",
        tree.to_str().unwrap(),
        "--report-writes",
        report.to_str().unwrap(),
    ]);
    assert!(!success);
    assert!(
        stderr.contains("error[LNG")
            && stderr.contains(&format!("{} is not inside {}", outside.display(), tree.display())),
        "{stderr}"
    );
    assert!(!outside.exists(), "nothing is written outside the tree");
    assert!(!report.exists(), "nothing is reported");

    // The tree itself is no output inside it: lungo replaces an output as a whole.
    let (tree, config) = tree_with_output("tree-as-out", "..");
    let (success, _, stderr) =
        cli(&["generate", "--config", config.to_str().unwrap(), "--outputs-within", tree.to_str().unwrap()]);
    assert!(!success);
    assert!(stderr.contains(&format!("{} is not inside {}", tree.display(), tree.display())), "{stderr}");
}

/// TEST0094: generate writes the outputs the configuration names
#[test]
fn test0094_generate_writes_the_outputs_the_configuration_names() {
    let tmp = Path::new(env!("CARGO_TARGET_TMPDIR"));
    let out = tmp.join("configured-out");
    let config = tmp.join("out-dir.toml");
    let project = package().join("lean");
    std::fs::write(
        &config,
        format!("project = {:?}\n\n[rust]\nout-dir = {:?}\n", project.to_str().unwrap(), out.to_str().unwrap()),
    )
    .unwrap();
    let stdout = ok(&["generate", "--config", config.to_str().unwrap()]);
    assert!(stdout.trim_end().ends_with(&*out.join("formal").to_string_lossy()), "{stdout}");
    assert!(out.join("formal").join("formal.rs").is_file());
}

/// TEST0095: generate refuses to replace a directory it did not create
#[test]
fn test0095_generate_refuses_to_replace_a_directory_it_did_not_create() {
    let tmp = Path::new(env!("CARGO_TARGET_TMPDIR")).join("foreign-out");
    let dir = tmp.join("formal");
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("mine.txt"), "user data").unwrap();
    let (success, _, stderr) = cli(&["generate", &format!("--rust_out={}", tmp.display())]);
    assert!(!success);
    assert!(stderr.contains("error[LNG0107]") && stderr.contains("not a directory lungo generated"), "{stderr}");
    assert_eq!(std::fs::read_to_string(dir.join("mine.txt")).unwrap(), "user data");
}

/// TEST0096: a development build requires a local distribution for bindings
#[test]
fn test0096_a_development_build_requires_a_local_distribution_for_bindings() {
    let out = Path::new(env!("CARGO_TARGET_TMPDIR")).join("no-runtime");
    let (success, _, stderr) = cli(&["generate", &format!("--c_out={}", out.display())]);
    assert!(!success);
    assert!(stderr.contains("error[LNG0108]") && stderr.contains("--runtime-dir"), "{stderr}");
}

/// TEST0097: unknown generators are plugins that must exist
#[test]
fn test0097_unknown_generators_are_plugins_that_must_exist() {
    let out = Path::new(env!("CARGO_TARGET_TMPDIR")).join("no-plugin");
    let (success, _, stderr) = cli(&["generate", &format!("--nonexistent_out={}", out.display())]);
    assert!(!success);
    assert!(stderr.contains("error[LNG0504]") && stderr.contains("lungo-gen-nonexistent"), "{stderr}");
}

/// TEST0098: inspect shows type source and trust
#[test]
fn test0098_inspect_shows_type_source_and_trust() {
    let out = ok(&["inspect", "Formal.apply"]);
    assert!(out.contains("Formal.apply : Formal.Op → Formal.Sess → Option Formal.Sess"), "{out}");
    assert!(out.contains("module: Formal.Session"), "{out}");
    assert!(out.contains("source: lean/Formal/Session.lean"), "{out}");
    assert!(out.contains("depends on sorry: false"), "{out}");
    assert!(out.contains("compiled: ("), "{out}");
    let (success, _, stderr) = cli(&["inspect", "Formal.nope"]);
    assert!(!success);
    assert!(
        stderr.contains("Formal.nope is neither exported, part of the compiled program, nor an assurance record"),
        "{stderr}"
    );
}

/// TEST0099: ir prints bridge ir
#[test]
fn test0099_ir_prints_bridge_ir() {
    let out = ok(&["ir", "Formal.run"]);
    assert!(out.contains("def Formal.run"), "{out}");
    assert!(out.contains("case[tobj] x_1 : tobj of"), "{out}");
    let out = ok(&["ir", "Int.repr"]);
    assert!(out.contains("def Int.repr "), "{out}");
    assert!(out.contains("def Int.repr._"), "compiler auxiliaries are included:\n{out}");
}

/// TEST0100: rust prints generated code
#[test]
fn test0100_rust_prints_generated_code() {
    let out = ok(&["rust", "Formal.run"]);
    assert!(out.contains("// Lean: Formal.run"), "{out}");
    assert!(out.contains("pub fn run("), "the facade function is shown:\n{out}");
}

/// TEST0101: rust finds facade functions without documentation
#[test]
fn test0101_rust_finds_facade_functions_without_documentation() {
    let config = Path::new(env!("CARGO_TARGET_TMPDIR")).join("no-comments.toml");
    std::fs::write(
        &config,
        format!(
            "project = {:?}\n\n[rust]\ndisable-comments = [\"Formal.run\"]\n",
            package().join("lean").to_str().unwrap()
        ),
    )
    .unwrap();
    let out = ok(&["rust", "Formal.run", "--config", config.to_str().unwrap()]);
    assert!(out.contains("pub fn run("), "the facade function is shown:\n{out}");
    assert!(!out.contains("/// Lean: `Formal.run"), "its documentation is disabled:\n{out}");
}

/// TEST0102: externs and mappings are machine readable
#[test]
fn test0102_externs_and_mappings_are_machine_readable() {
    let externs: serde_json::Value = serde_json::from_str(&ok(&["externs"])).unwrap();
    let nat_add =
        externs.as_array().unwrap().iter().find(|e| e["declaration"] == "Nat.add").expect("Formal.run reaches Nat.add");
    assert_eq!(nat_add["key"], "lean_nat_add");
    assert_eq!(nat_add["resolution"], "runtime");
    assert_eq!(nat_add["implementation"], "lungo::__runtime::intrinsics::lean_nat_add");
    let names = ok(&["mappings"]);
    let records: serde_json::Value = serde_json::from_str(&names).unwrap();
    let field = records.as_array().unwrap().iter().find(|r| r["lean_name"] == "Formal.Sess.isOpen").unwrap();
    assert_eq!(
        (&field["kind"], &field["rust_path"], &field["renamed"]),
        (&"field".into(), &"Sess.is_open".into(), &true.into())
    );
    for needle in [
        "\"Formal.apply\"",
        "\"Formal.run\"",
        "\"Formal.Sess\"",
        "\"Formal.Sess.isOpen\"",
        "\"Sess.is_open\"",
        "\"Formal.Op.open\"",
        "\"Op::Open\"",
    ] {
        assert!(names.contains(needle), "names.json maps {needle}:\n{names}");
    }
}

/// TEST0103: configuration errors are reported
#[test]
fn test0103_configuration_errors_are_reported() {
    let out = Command::new(env!("CARGO_BIN_EXE_lungo"))
        .arg("check")
        .current_dir(Path::new(env!("CARGO_TARGET_TMPDIR")))
        .output()
        .unwrap();
    assert!(!out.status.success());
    assert!(String::from_utf8_lossy(&out.stderr).contains("no lungo configuration"));
}

/// TEST0369: a lungo that is not a registry release has nothing to update from
#[test]
fn test0369_a_lungo_that_is_not_a_registry_release_has_nothing_to_update_from() {
    // This test's lungo is built here, with no release line: it knows no registry and no keys.
    let out = Command::new(env!("CARGO_BIN_EXE_lungo"))
        .args(["self", "update"])
        .current_dir(Path::new(env!("CARGO_TARGET_TMPDIR")))
        .output()
        .unwrap();
    let stderr = String::from_utf8_lossy(&out.stderr);
    assert!(!out.status.success(), "{stderr}");
    assert!(stderr.contains("error[LNG0111]") && stderr.contains("not a registry release"), "{stderr}");
    assert!(stderr.contains("cargo install lungo-cli"), "it says what does update it: {stderr}");
}

/// TEST0104: verify names every file that is not what the project generates
#[test]
fn test0104_verify_names_every_file_that_is_not_what_the_project_generates() {
    let out = Path::new(env!("CARGO_TARGET_TMPDIR")).join("verify-out");
    if out.exists() {
        lungo_driver::remove_tree(&out).unwrap();
    }
    let flag = format!("--rust_out={}", out.display());
    let verify = |label: &str| -> (bool, String, String) {
        let (success, stdout, stderr) = cli(&["generate", "--verify", &flag]);
        eprintln!("{label}: {stdout}{stderr}");
        (success, stdout, stderr)
    };
    // Nothing generated yet: every file is missing.
    let (success, _, stderr) = verify("empty");
    assert!(!success);
    assert!(stderr.contains("error[LNG0110]") && stderr.contains("missing: formal.rs"), "{stderr}");
    assert!(!out.join("formal").exists(), "--verify writes nothing");

    ok(&["generate", &flag]);
    let (success, stdout, _) = verify("generated");
    assert!(success, "freshly generated output verifies");
    assert!(stdout.contains("verified: rust "), "{stdout}");

    let module = out.join("formal");
    let rs = module.join("formal.rs");
    let original = std::fs::read_to_string(&rs).unwrap();
    std::fs::write(&rs, format!("{original}// edited by hand\n")).unwrap();
    std::fs::remove_file(module.join("names.json")).unwrap();
    std::fs::write(module.join("stray.rs"), "// not generated\n").unwrap();
    let (success, _, stderr) = verify("edited");
    assert!(!success);
    for line in ["changed: formal.rs", "missing: names.json", "extra:   stray.rs"] {
        assert!(stderr.contains(line), "`{line}` not reported:\n{stderr}");
    }
    assert_eq!(
        std::fs::read_to_string(&rs).unwrap(),
        format!("{original}// edited by hand\n"),
        "--verify changes nothing"
    );
}

/// TEST0415: verify refuses a build record that records another generation, naming it, and takes one another machine wrote
#[test]
fn test0415_verify_refuses_a_stale_build_record_by_name() {
    let out = Path::new(env!("CARGO_TARGET_TMPDIR")).join("verify-record-out");
    if out.exists() {
        lungo_driver::remove_tree(&out).unwrap();
    }
    let flag = format!("--rust_out={}", out.display());
    ok(&["generate", &flag]);
    let path = out.join("formal/build-info.json");
    let fresh: serde_json::Value = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
    let verify = |change: &dyn Fn(&mut serde_json::Value)| {
        let mut record = fresh.clone();
        change(&mut record);
        std::fs::write(&path, record.to_string()).unwrap();
        let (success, stdout, stderr) = cli(&["generate", "--verify", &flag]);
        (success, format!("{stdout}{stderr}"))
    };
    let (success, text) = verify(&|_| ());
    assert!(success, "{text}");
    let (success, text) = verify(&|record| {
        record["build_key"] = "another machine's".into();
        record["worker_identity"] = "another machine's".into();
    });
    assert!(success, "a record written on another machine is refused: {text}");
    let (success, text) = verify(&|record| {
        let inputs = record["input_digests"].as_object_mut().unwrap();
        *inputs.values_mut().next().unwrap() = "older".into();
    });
    assert!(!success && text.contains("LNG0110"), "{text}");
    assert!(text.contains("changed: build-info.json (input_digests)"), "{text}");
    std::fs::remove_file(&path).unwrap();
    let (success, _, stderr) = cli(&["generate", "--verify", &flag]);
    assert!(!success && stderr.contains("missing: build-info.json"), "{stderr}");
}
