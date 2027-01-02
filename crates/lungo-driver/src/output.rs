//! Publication of generated artifacts and the build record.

use crate::error::{Error, Result};
use crate::fingerprint::hash_bytes;
use crate::{Analysis, BuildKey, Context, lake, relative_path};
use lungo_protocol::{PackageOrigin, Success};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

/// The record of one generation (`build-info.json`): the build key and everything it covers.
/// Paths are relative, so the record carries no machine-specific absolute paths.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BuildInfo {
    pub build_key: String,
    pub lean_version: String,
    pub lean_githash: String,
    pub bir_version: u32,
    pub adapter_version: u32,
    pub lungo_version: String,
    pub runtime_abi: u32,
    pub worker_identity: String,
    /// Whether the program was compiled as a whole, or each function as Lean compiled it.
    pub whole_program: bool,
    /// Input files with their content digests: the project's relative to the Lean project
    /// directory, a Lake dependency's as `<package:NAME>/…`, relative to that package's directory.
    pub input_digests: BTreeMap<String, String>,
    /// The Lean project directory, relative to the Cargo package (`.` when it is the package), or
    /// `<package:NAME>` when it is outside the package.
    pub project: String,
    pub link_directives: Vec<String>,
    /// The generated sources, relative to the output directory, with their content digests: an
    /// output is reused only while it still holds exactly these.
    pub output_digests: BTreeMap<String, String>,
    /// The output's platform build products, relative to the output directory: files linked
    /// for the machine that wrote them (the TypeScript binding's `program.wasm`), which differ
    /// between machines building the same sources. Named, not digested — each machine links
    /// its own, and an output is reused while it holds them.
    pub platform_products: Vec<String>,
    /// The digest of the program the platform products are linked from, the same on every
    /// machine, which each product carries too: a product linked from another program is
    /// stale. `None` when the output has no product that carries one.
    pub linked_program: Option<String>,
}

/// The fields of the build record that say where and by which build of lungo an output was
/// generated, not what was generated: two machines generating the same output from the same
/// project record different values. `build_key` covers the host, the toolchain's files and the
/// running lungo executable; `worker_identity` the worker built for the host;
/// `link_directives` the output's and the toolchain's absolute paths.
pub const MACHINE_FIELDS: &[&str] = &["build_key", "link_directives", "worker_identity"];

/// How the build record `actual` of an output differs from `expected`, the one the project
/// generates now: `None` when both record the same generation, else the fields that differ.
/// The value of a field in [`MACHINE_FIELDS`] is not compared; each must be there.
pub fn record_difference(expected: &[u8], actual: &[u8]) -> Option<String> {
    type Record = serde_json::Map<String, serde_json::Value>;
    let expected: Record = serde_json::from_slice(expected).expect("a build record is a JSON object");
    let Ok(actual) = serde_json::from_slice::<Record>(actual) else {
        return Some("not a build record".to_owned());
    };
    let differing: std::collections::BTreeSet<&str> = expected
        .iter()
        .filter(|(field, value)| match actual.get(*field) {
            Some(found) => found != *value && !MACHINE_FIELDS.contains(&field.as_str()),
            None => true,
        })
        .map(|(field, _)| field.as_str())
        .chain(actual.keys().filter(|field| !expected.contains_key(*field)).map(String::as_str))
        .collect();
    (!differing.is_empty()).then(|| differing.into_iter().collect::<Vec<_>>().join(", "))
}

impl BuildInfo {
    pub fn new(
        key: &BuildKey,
        ctx: &Context,
        analysis: &Analysis,
        input_files: &[String],
        link_directives: &[String],
    ) -> Result<Self> {
        let packages = lake::packages(&ctx.project)?;
        let mut input_digests = BTreeMap::new();
        for rel in input_files {
            let p = ctx.project.join(rel);
            let bytes = fs::read(&p).map_err(|e| Error::io(format!("cannot read input {}", p.display()), e))?;
            input_digests.insert(input_key(&ctx.project, &packages, rel)?, hash_bytes(&bytes));
        }
        let project = if ctx.local_prefix.is_empty() {
            ".".to_owned()
        } else if leaves_base(&ctx.local_prefix) {
            format!("<package:{}>", lake::validate_project(&ctx.project)?.name)
        } else {
            ctx.local_prefix.clone()
        };
        Ok(BuildInfo {
            build_key: key.value.clone(),
            lean_version: analysis.toolchain.lean_version.clone(),
            lean_githash: analysis.toolchain.lean_githash.clone(),
            bir_version: analysis.success.bir.bir_version,
            adapter_version: analysis.toolchain.adapter_version,
            lungo_version: env!("CARGO_PKG_VERSION").into(),
            runtime_abi: lungo_runtime::ABI_VERSION,
            worker_identity: ctx.worker_identity.clone(),
            whole_program: analysis.whole_program,
            input_digests,
            project,
            link_directives: link_directives.to_vec(),
            output_digests: BTreeMap::new(),
            platform_products: Vec::new(),
            linked_program: None,
        })
    }

    /// The text of `build-info.json` for an output of the sources `files` and the platform
    /// products named `products`.
    pub fn record<'a>(&self, files: &BTreeMap<String, String>, products: impl IntoIterator<Item = &'a str>) -> String {
        let info = BuildInfo {
            output_digests: files.iter().map(|(rel, text)| (rel.clone(), hash_bytes(text.as_bytes()))).collect(),
            platform_products: products.into_iter().map(str::to_owned).collect(),
            ..self.clone()
        };
        let mut record = serde_json::to_string_pretty(&info).expect("build info serializes");
        record.push('\n');
        record
    }
}

/// A previous build record, with input paths resolved against the project directory.
pub struct PreviousBuild {
    pub build_key: String,
    pub inputs: Vec<String>,
    pub digests: Vec<(PathBuf, String)>,
    pub link_directives: Vec<String>,
    pub output_digests: BTreeMap<String, String>,
    pub platform_products: Vec<String>,
    pub linked_program: Option<String>,
}

/// The record of how an output directory was generated.
pub const BUILD_INFO: &str = "build-info.json";

/// The name `build-info.json` records an input by, given its path relative to the Lean project:
/// relative to the project when the project holds it, `<package:NAME>/…` when a Lake dependency
/// does. Recording a path that climbs out of the project would write where the dependencies sit
/// on this machine into the output.
fn input_key(project: &Path, packages: &[(String, PathBuf)], rel: &str) -> Result<String> {
    let path = crate::lexical(&project.join(rel));
    let owner = std::iter::once((None, crate::lexical(project)))
        .chain(packages.iter().map(|(name, dir)| (Some(name.as_str()), crate::lexical(dir))))
        .filter(|(_, dir)| path.starts_with(dir))
        .max_by_key(|(_, dir)| dir.components().count());
    match owner {
        Some((None, _)) => Ok(rel.to_owned()),
        Some((Some(name), dir)) => Ok(format!("<package:{name}>/{}", relative_path(&dir, &path))),
        None => Err(Error::Project(format!(
            "the input {rel} is neither in the Lean project nor in a package its manifest locks"
        ))),
    }
}

/// The file `build-info.json` names `key` (see [`input_key`]), or `None` when it names a
/// package the manifest no longer locks.
fn resolve_input(project: &Path, packages: &[(String, PathBuf)], key: &str) -> Option<PathBuf> {
    match key.strip_prefix("<package:").and_then(|k| k.split_once(">/")) {
        Some((name, rel)) => packages.iter().find(|(n, _)| n == name).map(|(_, dir)| dir.join(rel)),
        None => Some(project.join(key)),
    }
}

/// Whether the relative path `rel` climbs out of the directory it is relative to.
fn leaves_base(rel: &str) -> bool {
    rel.split(['/', '\\']).next() == Some("..")
}

/// Reads the build record of the output in `out_dir`, if it exists and is intact, resolving its
/// input paths against the Lean project directory `project` and the packages its manifest locks.
pub fn read_build_info(out_dir: &Path, project: &Path) -> Option<PreviousBuild> {
    let info: BuildInfo = serde_json::from_slice(&fs::read(out_dir.join(BUILD_INFO)).ok()?).ok()?;
    let by_package = info.input_digests.keys().any(|k| k.starts_with("<package:"));
    let packages = if by_package { lake::packages(project).ok()? } else { Vec::new() };
    let digests: Vec<(PathBuf, String)> = info
        .input_digests
        .iter()
        .map(|(key, d)| resolve_input(project, &packages, key).map(|p| (p, d.clone())))
        .collect::<Option<_>>()?;
    Some(PreviousBuild {
        build_key: info.build_key,
        inputs: digests.iter().map(|(p, _)| p.to_string_lossy().into_owned()).collect(),
        digests,
        link_directives: info.link_directives,
        output_digests: info.output_digests,
        platform_products: info.platform_products,
        linked_program: info.linked_program,
    })
}

/// Whether the previous build in `out_dir` is still current: every input has the recorded
/// contents, the directory holds exactly the sources that build generated, and each of its
/// platform products is there. A generated file edited, removed or added by hand makes it
/// stale, so it is generated again.
pub fn still_current(out_dir: &Path, previous: &PreviousBuild) -> bool {
    let inputs = previous.digests.iter().all(|(p, d)| fs::read(p).map(|b| hash_bytes(&b) == *d).unwrap_or(false));
    inputs
        && match output_files(out_dir) {
            Ok(mut files) => {
                previous.platform_products.iter().all(|rel| files.remove(rel).is_some())
                    && files.len() == previous.output_digests.len()
                    && files.iter().all(|(rel, bytes)| previous.output_digests.get(rel) == Some(&hash_bytes(bytes)))
            }
            Err(_) => false,
        }
}

/// The files of the output directory `dir` (none if it does not exist), by `/`-separated path,
/// without the build record, which is compared by its fields ([`record_difference`]).
pub fn output_files(dir: &Path) -> Result<BTreeMap<String, Vec<u8>>> {
    fn walk(root: &Path, dir: &Path, out: &mut BTreeMap<String, Vec<u8>>) -> Result<()> {
        let entries = fs::read_dir(dir).map_err(|e| Error::io(format!("cannot read {}", dir.display()), e))?;
        for entry in entries {
            let path = entry.map_err(|e| Error::io(format!("cannot read {}", dir.display()), e))?.path();
            if path.is_dir() {
                walk(root, &path, out)?;
                continue;
            }
            let rel = path.strip_prefix(root).expect("under the root");
            let rel: Vec<String> = rel.components().map(|c| c.as_os_str().to_string_lossy().into_owned()).collect();
            let rel = rel.join("/");
            if rel == BUILD_INFO {
                continue;
            }
            let bytes = fs::read(&path).map_err(|e| Error::io(format!("cannot read {}", path.display()), e))?;
            out.insert(rel, bytes);
        }
        Ok(())
    }
    let mut out = BTreeMap::new();
    if dir.exists() {
        walk(dir, dir, &mut out)?;
    }
    Ok(out)
}

/// One file a publication left in an output directory, or took out of it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Written {
    /// A file it wrote, holding bytes with this SHA-256 (lowercase hex).
    File { path: PathBuf, sha256: String },
    /// A file the output held before and does not now.
    Removed { path: PathBuf },
}

fn sha256(bytes: &[u8]) -> String {
    use sha2::{Digest, Sha256};
    Sha256::digest(bytes).iter().map(|b| format!("{b:02x}")).collect()
}

/// Every file under `dir` (none if it does not exist), by `/`-separated path, the build record
/// among them. A symbolic link is a file here: it is not followed.
fn file_paths(dir: &Path) -> Result<Vec<String>> {
    fn walk(root: &Path, dir: &Path, out: &mut Vec<String>) -> Result<()> {
        let entries = fs::read_dir(dir).map_err(|e| Error::io(format!("cannot read {}", dir.display()), e))?;
        for entry in entries {
            let entry = entry.map_err(|e| Error::io(format!("cannot read {}", dir.display()), e))?;
            let path = entry.path();
            let kind = entry.file_type().map_err(|e| Error::io(format!("cannot read {}", path.display()), e))?;
            if kind.is_dir() {
                walk(root, &path, out)?;
                continue;
            }
            let rel = path.strip_prefix(root).expect("under the root");
            let rel: Vec<String> = rel.components().map(|c| c.as_os_str().to_string_lossy().into_owned()).collect();
            out.push(rel.join("/"));
        }
        Ok(())
    }
    let mut out = Vec::new();
    if dir.exists() {
        walk(dir, dir, &mut out)?;
    }
    out.sort();
    Ok(out)
}

/// Publishes the generated sources `files` and the platform products `products` into `out_dir`
/// atomically: the complete set is staged and validated beside `out_dir`, then swapped into
/// place, so a failed generation never leaves a partially updated output behind. Staging beside
/// the output keeps the swap a rename within one file system, wherever the output is.
///
/// Returns every file the output holds now, the build record among them, and every file the
/// output it replaced held that it does not.
pub fn publish(
    out_dir: &Path,
    files: &BTreeMap<String, String>,
    products: &BTreeMap<String, Vec<u8>>,
    info: &BuildInfo,
) -> Result<Vec<Written>> {
    let parent = out_dir.parent().expect("the output directory has a parent");
    fs::create_dir_all(parent).map_err(|e| Error::io(format!("cannot create {}", parent.display()), e))?;
    let name = out_dir.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let staging = parent.join(format!(".{name}.lungo-staging-{}", std::process::id()));
    if staging.exists() {
        crate::remove_tree(&staging).map_err(|e| Error::io(format!("cannot clear {}", staging.display()), e))?;
    }
    let entries = files.iter().map(|(k, v)| (k, v.as_bytes())).chain(products.iter().map(|(k, v)| (k, v.as_slice())));
    let mut written = BTreeMap::new();
    for (rel, bytes) in entries {
        if rel.starts_with('/') || rel.split('/').any(|c| c == ".." || c == "." || c.is_empty()) {
            return Err(Error::Environment(format!(
                "refusing to write generated file outside the output directory: {rel}"
            )));
        }
        if bytes.is_empty() {
            return Err(Error::Environment(format!("generated file {rel} is empty")));
        }
        let dest = staging.join(rel);
        fs::create_dir_all(dest.parent().expect("files have a parent"))
            .map_err(|e| Error::io(format!("cannot create {}", staging.display()), e))?;
        fs::write(&dest, bytes).map_err(|e| Error::io(format!("cannot write {}", dest.display()), e))?;
        written.insert(rel.clone(), sha256(bytes));
    }
    let record = info.record(files, products.keys().map(String::as_str));
    fs::write(staging.join(BUILD_INFO), &record).map_err(|e| Error::io("cannot write build-info.json", e))?;
    written.insert(BUILD_INFO.to_owned(), sha256(record.as_bytes()));
    let previous = parent.join(format!(".{name}.lungo-previous-{}", std::process::id()));
    if previous.exists() {
        crate::remove_tree(&previous).map_err(|e| Error::io(format!("cannot clear {}", previous.display()), e))?;
    }
    // The output directory belongs to lungo: it is replaced as a whole. A directory lungo did
    // not create is never replaced.
    if out_dir.exists() && !out_dir.join(BUILD_INFO).is_file() {
        let empty = fs::read_dir(out_dir)
            .map_err(|e| Error::io(format!("cannot read {}", out_dir.display()), e))?
            .next()
            .is_none();
        if !empty {
            crate::remove_tree(&staging).map_err(|e| Error::io(format!("cannot remove {}", staging.display()), e))?;
            return Err(Error::Configuration(format!(
                "refusing to replace {}: it is not a directory lungo generated (it has no {BUILD_INFO}); choose an empty or new output directory",
                out_dir.display()
            )));
        }
    }
    let had_previous = out_dir.exists();
    let replaced = file_paths(out_dir)?;
    if had_previous {
        fs::rename(out_dir, &previous).map_err(|e| Error::io(format!("cannot move aside {}", out_dir.display()), e))?;
    }
    if let Err(e) = fs::rename(&staging, out_dir) {
        if had_previous {
            let _ = fs::rename(&previous, out_dir);
        }
        return Err(Error::io(format!("cannot publish {}", out_dir.display()), e));
    }
    if had_previous {
        crate::remove_tree(&previous).map_err(|e| Error::io(format!("cannot remove {}", previous.display()), e))?;
    }
    let removed: Vec<Written> = replaced
        .into_iter()
        .filter(|rel| !written.contains_key(rel))
        .map(|rel| Written::Removed { path: out_dir.join(rel) })
        .collect();
    Ok(written
        .into_iter()
        .map(|(rel, sha256)| Written::File { path: out_dir.join(rel), sha256 })
        .chain(removed)
        .collect())
}

/// Replaces the platform products of the generated output `out_dir` with `products`, linked on
/// this machine, leaving its sources and build record as they are. Each file is written beside
/// its destination and renamed over it, so a failure never leaves a partial file. Returns each
/// file it wrote.
pub fn replace_products(out_dir: &Path, products: &BTreeMap<String, Vec<u8>>) -> Result<Vec<Written>> {
    if !out_dir.join(BUILD_INFO).is_file() {
        return Err(Error::Configuration(format!(
            "{} is not a directory lungo generated (it has no {BUILD_INFO}); run `lungo generate` first",
            out_dir.display()
        )));
    }
    let mut written = Vec::new();
    for (rel, bytes) in products {
        if rel.starts_with('/') || rel.split('/').any(|c| c == ".." || c == "." || c.is_empty()) {
            return Err(Error::Environment(format!("refusing to write a product outside the output directory: {rel}")));
        }
        if bytes.is_empty() {
            return Err(Error::Environment(format!("linked product {rel} is empty")));
        }
        let dest = out_dir.join(rel);
        let temp = out_dir.join(format!(".{rel}.linking-{}", std::process::id()));
        fs::write(&temp, bytes).map_err(|e| Error::io(format!("cannot write {}", temp.display()), e))?;
        fs::rename(&temp, &dest).map_err(|e| Error::io(format!("cannot replace {}", dest.display()), e))?;
        written.push(Written::File { path: dest, sha256: sha256(bytes) });
    }
    Ok(written)
}

/// Source text of the project's own modules, keyed by module name.
pub fn local_sources(project: &Path, success: &Success) -> Result<BTreeMap<String, String>> {
    let mut out = BTreeMap::new();
    for m in &success.module_graph {
        if let Some(src) = &m.source
            && src.origin == PackageOrigin::Root
        {
            let path = project.join(&src.path);
            let text =
                fs::read_to_string(&path).map_err(|e| Error::io(format!("cannot read {}", path.display()), e))?;
            out.insert(m.name.clone(), text);
        }
    }
    Ok(out)
}

#[cfg(test)]
mod platform_product_tests {
    use super::*;

    fn record() -> BuildInfo {
        BuildInfo {
            build_key: "k".into(),
            lean_version: "4".into(),
            lean_githash: "g".into(),
            bir_version: 1,
            adapter_version: 1,
            whole_program: true,
            lungo_version: "1".into(),
            runtime_abi: 1,
            worker_identity: "w".into(),
            input_digests: BTreeMap::new(),
            project: "formal".into(),
            link_directives: Vec::new(),
            output_digests: BTreeMap::new(),
            platform_products: Vec::new(),
            linked_program: None,
        }
    }

    /// TEST0413: A build record is stale when a field of what was generated differs, is missing or
    /// is unknown, each named; one written on another machine, whose machine fields alone differ,
    /// is not.
    #[test]
    fn test0413_a_record_is_compared_by_what_was_generated() {
        let files: BTreeMap<String, String> = [("index.js".to_string(), "js".to_string())].into();
        let expected = record().record(&files, ["program.wasm"]);
        let difference = |change: &dyn Fn(&mut BuildInfo)| {
            let mut info = record();
            change(&mut info);
            record_difference(expected.as_bytes(), info.record(&files, ["program.wasm"]).as_bytes())
        };
        assert_eq!(difference(&|_| ()), None);
        let elsewhere = difference(&|info| {
            info.build_key = "another".into();
            info.worker_identity = "another".into();
            info.link_directives = vec!["cargo::rustc-link-search=native=/elsewhere".into()];
        });
        assert_eq!(elsewhere, None);
        let stale = difference(&|info| {
            info.input_digests.insert("Formal.lean".into(), "older".into());
            info.linked_program = Some("older".into());
        });
        assert_eq!(stale.as_deref(), Some("input_digests, linked_program"));

        let edited = expected.replace("\"build_key\"", "\"key\"");
        assert_eq!(record_difference(expected.as_bytes(), edited.as_bytes()).as_deref(), Some("build_key, key"));
        assert!(record_difference(expected.as_bytes(), b"{}").is_some());
        assert_eq!(record_difference(expected.as_bytes(), b"").as_deref(), Some("not a build record"));
    }

    /// An empty directory of the test's own, removed when it ends.
    struct Scratch(PathBuf);

    impl Scratch {
        fn new(name: &str) -> Self {
            let dir = std::env::temp_dir().join(format!("lungo-{name}-{}", std::process::id()));
            if dir.exists() {
                crate::remove_tree(&dir).expect("clear the scratch directory");
            }
            fs::create_dir_all(&dir).expect("create the scratch directory");
            Scratch(dir)
        }

        fn path(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for Scratch {
        fn drop(&mut self) {
            let _ = crate::remove_tree(&self.0);
        }
    }

    fn previous(out: &Path) -> PreviousBuild {
        read_build_info(out, out).expect("the record just written")
    }

    /// TEST0138: The record names a platform product and digests only the sources, so a product linked
    /// again on this machine leaves the output current, while one that is missing, or a source
    /// edited, makes it stale.
    #[test]
    fn test0138_a_product_is_recorded_by_name_and_must_be_present() {
        let root = Scratch::new("product-recorded");
        let out = root.path().join("out");
        let files: BTreeMap<String, String> = [("index.js".to_string(), "js".to_string())].into();
        let products: BTreeMap<String, Vec<u8>> = [("program.wasm".to_string(), b"one".to_vec())].into();
        publish(&out, &files, &products, &record()).expect("published");

        let info: BuildInfo = serde_json::from_slice(&fs::read(out.join(BUILD_INFO)).unwrap()).unwrap();
        assert_eq!(info.platform_products, vec!["program.wasm".to_string()]);
        assert_eq!(info.output_digests.keys().collect::<Vec<_>>(), vec!["index.js"]);
        assert!(still_current(&out, &previous(&out)));

        let relinked: BTreeMap<String, Vec<u8>> = [("program.wasm".to_string(), b"two".to_vec())].into();
        replace_products(&out, &relinked).expect("relinked");
        assert_eq!(fs::read(out.join("program.wasm")).unwrap(), b"two");
        assert!(still_current(&out, &previous(&out)), "a relinked product made the output stale");

        fs::remove_file(out.join("program.wasm")).unwrap();
        assert!(!still_current(&out, &previous(&out)), "an output without its product is current");

        replace_products(&out, &relinked).unwrap();
        fs::write(out.join("index.js"), "edited").unwrap();
        assert!(!still_current(&out, &previous(&out)), "an edited source is current");
    }

    /// TEST0139: Linking into a directory lungo did not generate is refused, not done.
    #[test]
    fn test0139_products_are_linked_only_into_a_generated_output() {
        let root = Scratch::new("product-refused");
        let products: BTreeMap<String, Vec<u8>> = [("program.wasm".to_string(), b"x".to_vec())].into();
        assert!(replace_products(root.path(), &products).is_err());
        assert!(!root.path().join("program.wasm").exists());
    }

    /// TEST0409: A generated file or product named with a `.`, `..` or empty part, or from the
    /// root, is refused, naming it, and nothing is published: every file an output holds is the
    /// output's path followed by plain names.
    #[test]
    fn test0409_a_generated_name_with_a_dot_part_is_refused() {
        let root = Scratch::new("dot-names");
        let out = root.path().join("out");
        for name in ["a/./b.js", "./b.js", "a/../b.js", "../b.js", "a//b.js", "/b.js"] {
            let files: BTreeMap<String, String> = [(name.to_string(), "js".to_string())].into();
            let refused = publish(&out, &files, &BTreeMap::new(), &record()).unwrap_err().to_string();
            assert!(refused.contains(&format!("outside the output directory: {name}")), "{refused}");
            assert!(!out.exists(), "{name} published an output");
        }
        publish(&out, &[("index.js".to_string(), "js".to_string())].into(), &BTreeMap::new(), &record()).unwrap();
        for name in ["./program.wasm", "a/./program.wasm", "../program.wasm"] {
            let products: BTreeMap<String, Vec<u8>> = [(name.to_string(), b"x".to_vec())].into();
            let refused = replace_products(&out, &products).unwrap_err().to_string();
            assert!(refused.contains(&format!("outside the output directory: {name}")), "{refused}");
        }
        assert_eq!(file_paths(&out).unwrap(), vec![BUILD_INFO.to_string(), "index.js".to_string()]);
    }

    /// Every file under `dir` with the SHA-256 of what it holds, as read back from the disk.
    fn on_disk(dir: &Path) -> BTreeMap<PathBuf, String> {
        file_paths(dir)
            .unwrap()
            .into_iter()
            .map(|rel| (dir.join(&rel), sha256(&fs::read(dir.join(rel)).unwrap())))
            .collect()
    }

    /// TEST0401: A publication returns every file the output holds after it, the build record
    /// among them, each with the SHA-256 of what is on disk, and every file the output it replaced
    /// held that it does not; relinking returns each product it wrote. A caller that reports
    /// these has reported everything the generation changed in the output.
    #[test]
    fn test0401_a_publication_returns_every_file_it_wrote_or_removed() {
        let root = Scratch::new("written");
        let out = root.path().join("out");
        let files: BTreeMap<String, String> =
            [("index.js".to_string(), "js".to_string()), ("lib/a.js".to_string(), "a".to_string())].into();
        let products: BTreeMap<String, Vec<u8>> = [("program.wasm".to_string(), b"one".to_vec())].into();
        let first = publish(&out, &files, &products, &record()).expect("published");
        let wrote: BTreeMap<PathBuf, String> = first
            .iter()
            .map(|w| match w {
                Written::File { path, sha256 } => (path.clone(), sha256.clone()),
                Written::Removed { path } => panic!("a fresh output removed {}", path.display()),
            })
            .collect();
        assert_eq!(wrote, on_disk(&out), "the first publication returns exactly what is on disk");
        assert!(wrote.contains_key(&out.join(BUILD_INFO)), "the build record is a file it wrote");

        let fewer: BTreeMap<String, String> = [("index.js".to_string(), "js, again".to_string())].into();
        let second = publish(&out, &fewer, &BTreeMap::new(), &record()).expect("published again");
        let removed: Vec<&PathBuf> = second
            .iter()
            .filter_map(|w| match w {
                Written::Removed { path } => Some(path),
                Written::File { .. } => None,
            })
            .collect();
        assert_eq!(removed, vec![&out.join("lib/a.js"), &out.join("program.wasm")]);
        let wrote: BTreeMap<PathBuf, String> = second
            .iter()
            .filter_map(|w| match w {
                Written::File { path, sha256 } => Some((path.clone(), sha256.clone())),
                Written::Removed { .. } => None,
            })
            .collect();
        assert_eq!(wrote, on_disk(&out), "the second publication returns exactly what is on disk");

        let relinked: BTreeMap<String, Vec<u8>> = [("program.wasm".to_string(), b"two".to_vec())].into();
        assert_eq!(
            replace_products(&out, &relinked).expect("relinked"),
            vec![Written::File { path: out.join("program.wasm"), sha256: sha256(b"two") }]
        );
    }

    /// TEST0405: An output is replaced while other readers list it. A directory of the output it
    /// replaces is listed over and over (as an indexer or a build reading the sources lists one)
    /// while it is removed, and every replacement still succeeds, leaving nothing of the old
    /// output behind. APFS loses its place in a listing whose entries are removed under it once
    /// 32 other listings of the directory have begun, so a removal that removes entries as it
    /// reads them leaves the rest and fails with "Directory not empty".
    #[test]
    fn test0405_an_output_is_replaced_while_other_readers_list_it() {
        use std::sync::Arc;
        use std::sync::atomic::{AtomicBool, Ordering};

        let root = Scratch::new("listed");
        let out = root.path().join("out");
        // Enough entries that one directory takes several batches of a listing.
        let files: BTreeMap<String, String> = (0..300)
            .map(|i| {
                (format!("Sources/Program/modules/Init-Data-Float-Model-Unpacked-{i:04}.c"), format!("module {i}"))
            })
            .collect();
        publish(&out, &files, &BTreeMap::new(), &record()).expect("published");
        let listed =
            root.path().join(format!(".out.lungo-previous-{}", std::process::id())).join("Sources/Program/modules");
        let stop = Arc::new(AtomicBool::new(false));
        let readers: Vec<_> = (0..2)
            .map(|_| {
                let (listed, stop) = (listed.clone(), stop.clone());
                std::thread::spawn(move || {
                    while !stop.load(Ordering::Relaxed) {
                        if let Ok(mut entries) = fs::read_dir(&listed) {
                            entries.next();
                        }
                    }
                })
            })
            .collect();
        let replaced: Vec<_> = (0..20).map(|_| publish(&out, &files, &BTreeMap::new(), &record())).collect();
        stop.store(true, Ordering::Relaxed);
        for reader in readers {
            reader.join().expect("the reader ends");
        }
        for (round, result) in replaced.iter().enumerate() {
            assert!(result.is_ok(), "replacement {round} failed: {}", result.as_ref().unwrap_err());
        }
        assert!(!listed.exists(), "the replaced output is left behind");
        assert_eq!(output_files(&out).unwrap().len(), files.len());
    }
}

#[cfg(test)]
mod input_path_tests {
    use super::*;

    /// A project whose manifest locks one package beside it, by a `path` requirement, and one
    /// fetched into `.lake/packages`, as capdag's model requires tagged-urn's and lungo's.
    fn layout() -> (PathBuf, Vec<(String, PathBuf)>) {
        let project = PathBuf::from("/w/capdag/formal");
        let packages = vec![
            ("tagged_urn_formal".to_string(), project.join("../../tagged-urn/formal")),
            ("lungo".to_string(), project.join(".lake/packages/lungo")),
        ];
        (project, packages)
    }

    /// TEST0370: build-info.json records a dependency's input by its package, never by a path
    /// that climbs out of the project, and reads every key back to the file it was made from.
    #[test]
    fn test0370_inputs_are_recorded_by_package_not_by_where_it_sits() {
        let (project, packages) = layout();
        let cases = [
            ("CapDAG/Cap.lean", "CapDAG/Cap.lean"),
            ("lakefile.lean", "lakefile.lean"),
            ("../../tagged-urn/formal/TaggedUrn/Urn.lean", "<package:tagged_urn_formal>/TaggedUrn/Urn.lean"),
            ("../../tagged-urn/formal/./lakefile.toml", "<package:tagged_urn_formal>/lakefile.toml"),
            (".lake/packages/lungo/Lungo/Attr.lean", "<package:lungo>/Lungo/Attr.lean"),
        ];
        for (rel, key) in cases {
            assert_eq!(input_key(&project, &packages, rel).unwrap(), key, "{rel}");
            let back = resolve_input(&project, &packages, key).expect("the package is locked");
            assert_eq!(crate::lexical(&back), crate::lexical(&project.join(rel)), "{key} does not name {rel}");
        }
        let outside = input_key(&project, &packages, "../../elsewhere/Other.lean");
        assert!(outside.is_err(), "an input outside the project and its packages was recorded: {outside:?}");
        assert_eq!(resolve_input(&project, &packages, "<package:gone>/X.lean"), None);
    }
}
