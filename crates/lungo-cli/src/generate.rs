//! `lungo generate`: every requested output from one analysis of the project per target.
//!
//! The Rust output is the crate module `build.rs` generates. Every other language is a
//! package generated from the program as C and its boundary: by a built-in generator, or by a
//! plugin. Each output directory belongs to lungo and is replaced as a whole, only when its
//! build key (the inputs, the toolchain, lungo, the generator and its options) changed.

use crate::runtime;
use lungo_build::codegen::c::{ProgramInput, generate_program};
use lungo_build::codegen::core::assurance;
use lungo_build::codegen::plugin::{ExternType, GenerateRequest, PROTOCOL_VERSION, ProgramInfo, RuntimeInfo, builtin};
use lungo_build::protocol::{Endian, Target};
use lungo_build::{Analysis, AssurancePolicy, Builder, Context, Environment, Error, LeanOptions, Result, RustOptions};
use lungo_driver::output;
use serde::Serialize;
use std::cell::OnceCell;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

/// One requested output.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Output {
    pub language: String,
    pub dir: PathBuf,
    pub options: BTreeMap<String, String>,
    /// Lean types other generated packages provide (the language's `extern-types`).
    pub extern_types: BTreeMap<String, ExternType>,
}

pub struct Settings<'a> {
    pub project: &'a Path,
    pub lean: &'a LeanOptions,
    pub rust: &'a RustOptions,
    pub assurance: &'a AssurancePolicy,
    pub env: &'a Environment,
    pub rust_out: Option<PathBuf>,
    pub outputs: Vec<Output>,
    pub runtime_dir: Option<PathBuf>,
    pub wasi_sdk: Option<PathBuf>,
    pub mode: Mode,
    /// The file each file the run writes into an output or removes from one is reported in, one
    /// JSON line each, as it is written ([`report_writes`]).
    pub report_writes: Option<PathBuf>,
}

/// What `lungo generate` does with each output.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    /// Write the generated sources and link this machine's platform products.
    Write,
    /// Compare every output with what the project generates now, writing nothing: its sources
    /// byte for byte, its build record by what was generated ([`output::record_difference`]), and
    /// a platform product by the program it was linked from, since each machine links its own.
    Verify,
    /// Check the generated sources as `Verify` does, then link this machine's platform
    /// products into outputs whose sources are current, leaving the sources and the build
    /// record as they are.
    Link,
}

/// The platform product of the TypeScript binding: the program and the lungo runtime linked
/// into one WebAssembly module, on and for the machine that links it. The runtime archive it
/// links is built by Cargo, which mixes the host into the identity of every crate with a build
/// script, so two machines link different bytes from the same sources.
pub const WASM_MODULE: &str = "program.wasm";

/// The WebAssembly target of the TypeScript binding.
pub const WASM_TARGET: &str = "wasm32-wasip1";

/// The analysis of the project for each target, made on first use.
struct Analyses<'a> {
    lean: &'a LeanOptions,
    assurance: &'a AssurancePolicy,
    host: OnceCell<Analysis>,
    wasm: OnceCell<Analysis>,
}

impl Analyses<'_> {
    fn get(&self, ctx: &Context, env: &Environment) -> Result<&Analysis> {
        let cell = if env.target.triple == WASM_TARGET { &self.wasm } else { &self.host };
        if let Some(a) = cell.get() {
            return Ok(a);
        }
        let a = self.lean.analyze_in(ctx, env)?;
        self.lean.check_trust(&a.success)?;
        self.assurance.check(&a.success)?;
        Ok(cell.get_or_init(|| a))
    }
}

fn wasm_env(env: &Environment) -> Environment {
    Environment {
        target: Target { triple: WASM_TARGET.to_owned(), pointer_width: 32, endian: Endian::Little },
        ..env.clone()
    }
}

/// What a binding output's build key covers besides the project: everything the generated
/// package depends on.
#[derive(Serialize)]
struct KeyConfig<'a> {
    language: &'a str,
    generator: &'a str,
    options: &'a BTreeMap<String, String>,
    extern_types: &'a BTreeMap<String, ExternType>,
    runtime: &'a RuntimeInfo,
    /// A local distribution's contents: it is rebuilt in place, and its path says nothing.
    distribution_digest: Option<&'a str>,
    /// What is compiled and exported, the trust policy, and the modules read for their records.
    lean: &'a LeanOptions,
    /// The assurance policy: a stricter one is checked again rather than an output reused.
    assurance: &'a AssurancePolicy,
    wasi_sdk: Option<&'a str>,
}

enum Generator {
    Builtin(&'static dyn lungo_build::codegen::plugin::Generator),
    /// A plugin program, identified by its digest in build keys.
    Plugin {
        program: PathBuf,
        digest: String,
    },
}

/// Whether `rel` is written by a language's runtime into a generated package it imports in
/// place — Python's bytecode caches — rather than by any generator. An editable install
/// imports the package from its output directory, so these appear beside generated code
/// that is exactly what the project generates.
fn runtime_cache(rel: &str) -> bool {
    rel.split(['/', '\\']).any(|component| component == "__pycache__")
}

/// How the output directory `dir` differs from what the project generates now: the sources
/// `expected`, besides the platform products named `products`, and `stale`, what was found
/// wrong with the files that are not compared byte for byte.
fn drift(
    dir: &Path,
    expected: &BTreeMap<String, Vec<u8>>,
    products: &[&str],
    actual: &BTreeMap<String, Vec<u8>>,
    stale: Vec<String>,
) -> Option<String> {
    let mut lines = Vec::new();
    for (rel, bytes) in expected {
        match actual.get(rel) {
            None => lines.push(format!("  missing: {rel}")),
            Some(b) if b != bytes => lines.push(format!("  changed: {rel}")),
            Some(_) => {}
        }
    }
    lines.extend(
        actual
            .keys()
            .filter(|rel| !expected.contains_key(*rel) && !products.contains(&rel.as_str()) && !runtime_cache(rel))
            .map(|rel| format!("  extra:   {rel}")),
    );
    lines.extend(stale);
    (!lines.is_empty())
        .then(|| format!("{} is not what the project generates now:\n{}", dir.display(), lines.join("\n")))
}

/// How the build record of the output directory `dir` differs from `expected`, as a line of
/// [`drift`].
fn record_drift(dir: &Path, expected: &[u8]) -> Result<Option<String>> {
    let path = dir.join(output::BUILD_INFO);
    if !path.exists() {
        return Ok(Some(format!("  missing: {}", output::BUILD_INFO)));
    }
    let actual = std::fs::read(&path).map_err(|e| Error::io(format!("cannot read {}", path.display()), e))?;
    Ok(output::record_difference(expected, &actual)
        .map(|fields| format!("  changed: {} ({fields})", output::BUILD_INFO)))
}

/// Whether the WebAssembly module of the output directory `dir` was linked from the program its
/// build record names; true of an output that links none.
fn module_is_current(dir: &Path, previous: &output::PreviousBuild) -> bool {
    previous.linked_program.as_ref().is_none_or(|program| {
        std::fs::read(dir.join(WASM_MODULE)).is_ok_and(|module| crate::wasm::is_linked_from(&module, program))
    })
}

/// Runs the generation, or with `verify` the comparison; one report line per output.
pub fn run(s: &Settings) -> Result<Vec<String>> {
    // An output is read where neither the configuration nor the Lake project is: every output
    // names the project's files relative to the project, wherever the configuration and the
    // output directory are.
    let project = std::path::absolute(s.env.manifest_dir.join(s.project))
        .map_err(|e| Error::io(format!("cannot resolve {}", s.project.display()), e))?;
    let base = Environment { manifest_dir: project.clone(), ..s.env.clone() };
    let analyses = Analyses { lean: s.lean, assurance: s.assurance, host: OnceCell::new(), wasm: OnceCell::new() };
    let mut report = Vec::new();
    let mut drifts = Vec::new();
    // The Rust output has no platform products: `--link` leaves it alone.
    if let Some(dir) = s.rust_out.as_ref().filter(|_| s.mode != Mode::Link) {
        let mut rust = s.rust.clone();
        rust.out_dir = None;
        let builder = Builder::from_options(s.lean.clone(), rust, s.assurance.clone());
        if s.mode == Mode::Verify {
            // Generated beside the output and compared: the Rust module is the build's output.
            let scratch = dir.with_file_name(format!(
                ".lungo-verify-{}-{}",
                dir.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default(),
                std::process::id()
            ));
            let env = Environment { out_dir: scratch.clone(), ..base.clone() };
            let outcome = builder.run_with(&project, &env, &|ctx| analyses.get(ctx, &env));
            let compared = outcome.and_then(|o| {
                let expected = output::output_files(&scratch.join(&o.name))?;
                let at = dir.join(&o.name);
                let actual = output::output_files(&at)?;
                let record = scratch.join(&o.name).join(output::BUILD_INFO);
                let record =
                    std::fs::read(&record).map_err(|e| Error::io(format!("cannot read {}", record.display()), e))?;
                let stale = record_drift(&at, &record)?;
                Ok((at, expected, actual, stale))
            });
            if scratch.exists() {
                lungo_driver::remove_tree(&scratch)
                    .map_err(|e| Error::io(format!("cannot remove {}", scratch.display()), e))?;
            }
            let (at, expected, actual, stale) = compared?;
            match drift(&at, &expected, &[], &actual, stale.into_iter().collect()) {
                Some(d) => drifts.push(d),
                None => report.push(format!("verified: rust {}", at.display())),
            }
        } else {
            let env = Environment { out_dir: dir.clone(), ..base.clone() };
            let outcome = builder.run_with(&project, &env, &|ctx| analyses.get(ctx, &env))?;
            report_writes(s.report_writes.as_deref(), &outcome.written)?;
            let at = dir.join(&outcome.name);
            report.push(if outcome.reused {
                format!("up to date: rust {}", at.display())
            } else {
                format!("generated rust into {}", at.display())
            });
        }
    }
    if s.outputs.is_empty() {
        return finish(report, drifts);
    }
    // Every generator is resolved before anything is generated.
    let mut generators = Vec::new();
    for o in &s.outputs {
        generators.push(match builtin(&o.language) {
            Some(g) => Generator::Builtin(g),
            None => {
                let program = crate::plugin::find(&o.language)?;
                let digest = runtime::file_sha256(&program)?;
                Generator::Plugin { program, digest }
            }
        });
    }
    let runtime = runtime::select(s.runtime_dir.as_deref())?;
    let distribution_digest = runtime::distribution_digest(&runtime)?;
    let ctx = s.lean.context(&project, &base)?;
    let wasm = wasm_env(&base);
    for (o, generator) in s.outputs.iter().zip(&generators) {
        let env = if o.language == "ts" { &wasm } else { &base };
        let identity = match generator {
            Generator::Builtin(_) => format!("builtin {}", lungo_build::codegen::GENERATOR_VERSION),
            Generator::Plugin { program, digest } => format!("plugin {} {digest}", program.display()),
        };
        let products: &[&str] = if o.language == "ts" { &[WASM_MODULE] } else { &[] };
        if s.mode == Mode::Link && products.is_empty() {
            continue;
        }
        // Linking needs the wasi-sdk; comparing sources does not.
        let sdk = if o.language == "ts" && s.mode != Mode::Verify {
            Some(crate::wasm::wasi_sdk(s.wasi_sdk.as_deref())?)
        } else {
            None
        };
        let sdk_text = sdk.as_ref().map(|p| p.to_string_lossy().into_owned());
        let config = serde_json::to_string(&KeyConfig {
            language: &o.language,
            generator: &identity,
            options: &o.options,
            extern_types: &o.extern_types,
            runtime: &runtime,
            distribution_digest: distribution_digest.as_deref(),
            lean: s.lean,
            assurance: s.assurance,
            wasi_sdk: sdk_text.as_deref(),
        })
        .expect("key configuration serializes");
        let key = lungo_driver::build_key(&ctx, env, &config)?;
        if s.mode == Mode::Write
            && let Some(previous) = output::read_build_info(&o.dir, &ctx.project)
            && previous.build_key == key.value
            && output::still_current(&o.dir, &previous)
            && module_is_current(&o.dir, &previous)
        {
            report.push(format!("up to date: {} {}", o.language, o.dir.display()));
            continue;
        }
        let analysis = analyses.get(&ctx, env)?;
        let dir =
            std::path::absolute(&o.dir).map_err(|e| Error::io(format!("cannot resolve {}", o.dir.display()), e))?;
        let program = generate_program(&ProgramInput {
            success: &analysis.success,
            toolchain: &analysis.toolchain,
            name: &ctx.name,
            local_prefix: &ctx.local_prefix,
            target: &env.target.triple,
        })
        .map_err(|errors| codegen_error(analysis, errors))?;
        let request = GenerateRequest {
            protocol_version: PROTOCOL_VERSION,
            program: ProgramInfo {
                name: ctx.name.clone(),
                lean_version: analysis.toolchain.lean_version.clone(),
                lean_githash: analysis.toolchain.lean_githash.clone(),
                bir_version: analysis.success.bir.bir_version,
                root_modules: analysis.success.root_modules.clone(),
            },
            boundary: program.boundary.clone(),
            program_files: program.files.clone(),
            runtime: runtime.clone(),
            options: o.options.clone(),
            extern_types: o.extern_types.clone(),
            assurance: assurance::document(&analysis.success, &analysis.toolchain, &ctx.name)
                .map_err(|e| codegen_error(analysis, vec![e]))?,
        };
        let mut files = match generator {
            Generator::Builtin(g) => g.generate(&request).map_err(|errors| codegen_error(analysis, errors))?,
            Generator::Plugin { program, .. } => crate::plugin::run(program, &request)?,
        };
        // The assurance document is lungo's to write, the same in every output.
        if files.contains_key(assurance::FILE_NAME) {
            return Err(Error::Plugin(format!(
                "the {} generator wrote {}, which lungo writes into every output itself",
                o.language,
                assurance::FILE_NAME
            )));
        }
        files.insert(assurance::FILE_NAME.to_owned(), request.assurance.to_json());
        let work = dir.parent().expect("an absolute path has a parent").join(format!(
            ".lungo-work-{}",
            dir.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()
        ));
        let mut info = output::BuildInfo::new(&key, &ctx, analysis, &analysis.success.input_files, &[])?;
        if o.language == "ts" {
            info.linked_program = Some(crate::wasm::program_digest(&program.files, &program.boundary));
        }
        if s.mode != Mode::Write {
            let actual = output::output_files(&dir)?;
            // A checkout has no platform product until one is linked there: said, not refused.
            let unlinked: Vec<&str> = products.iter().copied().filter(|rel| !actual.contains_key(*rel)).collect();
            let mut stale = Vec::new();
            if s.mode == Mode::Verify {
                stale.extend(record_drift(&dir, info.record(&files, products.iter().copied()).as_bytes())?);
                if let (Some(program), Some(module)) = (&info.linked_program, actual.get(WASM_MODULE))
                    && !crate::wasm::is_linked_from(module, program)
                {
                    stale.push(format!(
                        "  changed: {WASM_MODULE} (it does not name the program generated now as what it was linked from: `lungo generate --link` links it again)"
                    ));
                }
            }
            let expected: BTreeMap<String, Vec<u8>> =
                files.iter().map(|(k, v)| (k.clone(), v.as_bytes().to_vec())).collect();
            if let Some(d) = drift(&o.dir, &expected, products, &actual, stale) {
                drifts.push(d);
                continue;
            }
            if s.mode == Mode::Verify {
                let mut line = format!("verified: {} {}", o.language, o.dir.display());
                if !unlinked.is_empty() {
                    line.push_str(&format!(
                        " ({} is not there and was not checked: `lungo generate --link` links it)",
                        unlinked.join(", ")
                    ));
                }
                report.push(line);
                continue;
            }
        }
        let mut binary = BTreeMap::new();
        if let Some(sdk) = &sdk {
            let runtime_package = runtime::runtime_package(&runtime, WASM_TARGET)?;
            let module = crate::wasm::link(&program.files, &program.boundary, &runtime_package, sdk, &work)?;
            binary.insert(WASM_MODULE.to_owned(), module);
        }
        if s.mode == Mode::Link {
            let written = output::replace_products(&dir, &binary)?;
            report_writes(s.report_writes.as_deref(), &written)?;
            if work.exists() {
                lungo_driver::remove_tree(&work)
                    .map_err(|e| Error::io(format!("cannot remove {}", work.display()), e))?;
            }
            report.push(format!("linked: {} {} for this machine", o.language, o.dir.display()));
            continue;
        }
        let written = output::publish(&dir, &files, &binary, &info)?;
        report_writes(s.report_writes.as_deref(), &written)?;
        if work.exists() {
            lungo_driver::remove_tree(&work).map_err(|e| Error::io(format!("cannot remove {}", work.display()), e))?;
        }
        report.push(format!("generated {} into {}", o.language, o.dir.display()));
    }
    finish(report, drifts)
}

/// Append one JSON line to `file` for each of `written`, as soon as it is written, so a run that
/// fails later has still reported what it wrote: `{"path": …, "sha256": …}` for a file, with the
/// SHA-256 of its bytes in lowercase hex, and `{"path": …, "removed": true}` for a file it took
/// out of an output. Each path is absolute, with no `.` or `..` part
/// ([`lungo_driver::normalized_path`]). Nothing when no file is given.
pub fn report_writes(file: Option<&Path>, written: &[output::Written]) -> Result<()> {
    let Some(file) = file else {
        return Ok(());
    };
    let mut lines = String::new();
    for one in written {
        let line = match one {
            output::Written::File { path, sha256 } => {
                serde_json::json!({"path": absolute(path)?, "sha256": sha256})
            }
            output::Written::Removed { path } => serde_json::json!({"path": absolute(path)?, "removed": true}),
        };
        lines.push_str(&line.to_string());
        lines.push('\n');
    }
    use std::io::Write;
    std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(file)
        .and_then(|mut f| f.write_all(lines.as_bytes()))
        .map_err(|e| Error::io(format!("cannot report what was written in {}", file.display()), e))
}

fn absolute(path: &Path) -> Result<String> {
    let path = lungo_driver::normalized_path(path)?;
    path.to_str()
        .map(str::to_owned)
        .ok_or_else(|| Error::Environment(format!("{} is not UTF-8, so it cannot be reported", path.display())))
}

/// The report, or every output that is not what the project generates now.
fn finish(report: Vec<String>, drifts: Vec<String>) -> Result<Vec<String>> {
    if drifts.is_empty() {
        Ok(report)
    } else {
        Err(Error::OutputDrift(format!("{}\nRun `lungo generate` and commit what it writes.", drifts.join("\n"))))
    }
}

pub(crate) fn codegen_error(analysis: &Analysis, errors: Vec<lungo_build::CodegenError>) -> Error {
    Error::Codegen {
        toolchain: format!("v{}", analysis.toolchain.lean_version),
        bir_version: analysis.success.bir.bir_version,
        errors,
    }
}

#[cfg(test)]
mod drift_tests {
    use super::*;

    /// TEST0084: A bytecode cache Python wrote into a generated package is not drift; a file
    /// nobody generated is, even one whose name looks compiled.
    #[test]
    fn test0084_a_runtime_cache_is_not_drift_and_a_stray_file_is() {
        let expected: BTreeMap<String, Vec<u8>> = [("__init__.py".to_string(), b"x".to_vec())].into();
        let mut actual = expected.clone();
        actual.insert("__pycache__/__init__.cpython-311.pyc".into(), b"c".to_vec());
        actual.insert("sub/__pycache__/m.cpython-312.pyc".into(), b"c".to_vec());
        assert_eq!(drift(Path::new("out"), &expected, &[], &actual, Vec::new()), None);

        actual.insert("stray.pyc".into(), b"c".to_vec());
        let report = drift(Path::new("out"), &expected, &[], &actual, Vec::new()).expect("a stray file is drift");
        assert!(report.contains("extra:   stray.pyc") && !report.contains("__pycache__"), "{report}");
    }

    /// TEST0085: A platform product's bytes are neither compared nor extra: another machine linked the
    /// one in the directory, from the same sources. A source that differs still is drift beside it.
    #[test]
    fn test0085_a_platform_product_is_not_compared_and_a_changed_source_is() {
        let expected: BTreeMap<String, Vec<u8>> = [("index.js".to_string(), b"js".to_vec())].into();
        let mut actual = expected.clone();
        actual.insert(WASM_MODULE.into(), b"linked elsewhere".to_vec());
        assert_eq!(drift(Path::new("out"), &expected, &[WASM_MODULE], &actual, Vec::new()), None);

        let report = drift(Path::new("out"), &expected, &[], &actual, Vec::new()).expect("unnamed, it is a stray file");
        assert!(report.contains("extra:   program.wasm"), "{report}");

        actual.insert("index.js".into(), b"edited".to_vec());
        let report = drift(Path::new("out"), &expected, &[WASM_MODULE], &actual, Vec::new()).expect("a changed source");
        assert!(report.contains("changed: index.js") && !report.contains("program.wasm"), "{report}");
    }
}
