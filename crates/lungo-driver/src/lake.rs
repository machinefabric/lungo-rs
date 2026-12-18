//! Driving Lake: the project's own build system elaborates, checks, and compiles the Lean
//! modules. lungo never parses Lean source or rewrites project files.

use crate::error::{Error, Result};
use crate::fingerprint::hash_bytes;
use crate::toolchain::Toolchain;
use lungo_protocol::Roots;
use serde::Deserialize;
use std::path::{Path, PathBuf};
use std::process::Command;

/// Files that describe the project and must not change during a build.
pub fn configuration_files(project: &Path) -> Vec<PathBuf> {
    ["lean-toolchain", "lakefile.lean", "lakefile.toml", "lake-manifest.json"]
        .iter()
        .map(|f| project.join(f))
        .filter(|p| p.is_file())
        .collect()
}

/// A snapshot of the configuration files' contents.
pub fn snapshot(project: &Path) -> Result<Vec<(PathBuf, String)>> {
    configuration_files(project)
        .into_iter()
        .map(|p| {
            let bytes = std::fs::read(&p).map_err(|e| Error::io(format!("cannot read {}", p.display()), e))?;
            Ok((p, hash_bytes(&bytes)))
        })
        .collect()
}

#[derive(Deserialize)]
struct Manifest {
    /// The root package's name.
    #[serde(deserialize_with = "lean_name")]
    name: String,
    #[serde(rename = "packagesDir", default)]
    packages_dir: Option<String>,
    #[serde(default)]
    packages: Vec<ManifestPackage>,
}

#[derive(Deserialize)]
struct ManifestPackage {
    #[serde(deserialize_with = "lean_name")]
    name: String,
    #[serde(rename = "type")]
    kind: String,
    #[serde(default)]
    dir: Option<String>,
    /// A path dependency Lake copies into the packages directory (`copy = true`).
    #[serde(default)]
    copy: bool,
}

/// A package name of the manifest: Lake writes a name as Lean writes every name (`toJson`),
/// escaping a component that is not an identifier (`«wg-lifecycle»`), and names the package, and
/// its directory under the packages directory, by the name without escapes.
fn lean_name<'de, D: serde::Deserializer<'de>>(d: D) -> std::result::Result<String, D::Error> {
    let escaped = String::deserialize(d)?;
    unescape_name(&escaped).map_err(serde::de::Error::custom)
}

/// The Lean name `escaped`, written as `Name.toString` writes it, without its components'
/// escapes (`Name.toString (escape := false)`): `Lake.«my pkg»` is `Lake.my pkg`.
fn unescape_name(escaped: &str) -> std::result::Result<String, String> {
    let mut out = String::with_capacity(escaped.len());
    let mut chars = escaped.chars();
    while let Some(c) = chars.next() {
        match c {
            '«' => loop {
                match chars.next() {
                    Some('»') => break,
                    Some(c) => out.push(c),
                    None => return Err(format!("the name {escaped:?} opens « without closing it")),
                }
            },
            '»' => return Err(format!("the name {escaped:?} closes » without opening it")),
            c => out.push(c),
        }
    }
    Ok(out)
}

/// What the build needs to know about a Lake project before Lake runs.
pub struct LakeProject {
    /// The root package's name, as the committed manifest records it.
    pub name: String,
}

/// Checks that the project is a complete Lake project whose locked dependencies are all
/// materialized, so that building it requires no network access and no manifest changes.
pub fn validate_project(project: &Path) -> Result<LakeProject> {
    if !project.join("lakefile.toml").is_file() && !project.join("lakefile.lean").is_file() {
        return Err(Error::Project(format!("{} has neither lakefile.toml nor lakefile.lean", project.display())));
    }
    let manifest_path = project.join("lake-manifest.json");
    let bytes = std::fs::read(&manifest_path).map_err(|_| {
        Error::Project(format!(
            "{} is missing; run `lake update` once and commit the manifest",
            manifest_path.display()
        ))
    })?;
    let manifest: Manifest = serde_json::from_slice(&bytes)
        .map_err(|e| Error::Project(format!("{} is not a valid Lake manifest: {e}", manifest_path.display())))?;
    for (name, dir) in package_dirs(project, &manifest)? {
        if !dir.is_dir() {
            return Err(Error::Project(format!(
                "dependency {name} is not materialized at {}; fetch it explicitly with `lake update` or `lungo setup` — builds never fetch dependencies",
                dir.display()
            )));
        }
    }
    Ok(LakeProject { name: manifest.name })
}

/// The directory of each package the project's committed manifest locks, by name: every package
/// of its Lake workspace but the project itself.
pub fn packages(project: &Path) -> Result<Vec<(String, PathBuf)>> {
    let manifest_path = project.join("lake-manifest.json");
    let bytes =
        std::fs::read(&manifest_path).map_err(|e| Error::io(format!("cannot read {}", manifest_path.display()), e))?;
    let manifest: Manifest = serde_json::from_slice(&bytes)
        .map_err(|e| Error::Project(format!("{} is not a valid Lake manifest: {e}", manifest_path.display())))?;
    package_dirs(project, &manifest)
}

/// The directory of each package the manifest locks, by name.
fn package_dirs(project: &Path, manifest: &Manifest) -> Result<Vec<(String, PathBuf)>> {
    let packages_dir = project.join(manifest.packages_dir.as_deref().unwrap_or(".lake/packages"));
    manifest
        .packages
        .iter()
        .map(|p| {
            let dir = match p.kind.as_str() {
                // Loaded from Lake's copy, as a Git dependency is.
                "git" => packages_dir.join(&p.name),
                "path" if p.copy => packages_dir.join(&p.name),
                "path" => project.join(p.dir.as_deref().ok_or_else(|| {
                    Error::Project(format!("path dependency {} has no directory in the manifest", p.name))
                })?),
                other => return Err(Error::Project(format!("unknown Lake package type {other:?} for {}", p.name))),
            };
            Ok((p.name.clone(), dir))
        })
        .collect()
}

/// Exclusive locks on the project and every package it depends on, held while Lake builds them:
/// Lake does not coordinate processes, and two builds sharing a package (projects requiring one
/// library by path, as Cargo runs their build scripts at once) would write its outputs together.
/// Taken in one order (by canonical path), so builds waiting for each other cannot deadlock.
fn lock_packages(project: &Path) -> Result<Vec<std::fs::File>> {
    let mut dirs = vec![project.to_path_buf()];
    dirs.extend(packages(project)?.into_iter().map(|(_, dir)| dir));
    let mut dirs: Vec<PathBuf> = dirs
        .into_iter()
        .map(|d| d.canonicalize().map_err(|e| Error::io(format!("cannot resolve {}", d.display()), e)))
        .collect::<Result<_>>()?;
    dirs.sort();
    dirs.dedup();
    dirs.into_iter()
        .map(|dir| {
            let lake = dir.join(".lake");
            std::fs::create_dir_all(&lake).map_err(|e| Error::io(format!("cannot create {}", lake.display()), e))?;
            let path = lake.join("lungo-build.lock");
            let file =
                std::fs::File::create(&path).map_err(|e| Error::io(format!("cannot create {}", path.display()), e))?;
            file.lock().map_err(|e| Error::io(format!("cannot lock {}", path.display()), e))?;
            Ok(file)
        })
        .collect()
}

/// Builds the root modules (and everything they import) with Lake: the given modules, or the
/// package's default targets.
pub fn build(
    toolchain: &Toolchain,
    project: &Path,
    roots: &Roots,
    assurance_modules: &[String],
    offline: bool,
) -> Result<()> {
    let _locks = lock_packages(project)?;
    // Naming modules replaces the default targets, so the default targets are one build and the
    // assurance modules another.
    match roots {
        Roots::Modules(modules) => {
            let all: Vec<String> = modules.iter().chain(assurance_modules).cloned().collect();
            build_targets(toolchain, project, &all, offline)
        }
        Roots::DefaultTargets => {
            build_targets(toolchain, project, &[], offline)?;
            if assurance_modules.is_empty() {
                Ok(())
            } else {
                build_targets(toolchain, project, assurance_modules, offline)
            }
        }
    }
}

/// `lake build` of `modules`, or of the default targets when there are none.
fn build_targets(toolchain: &Toolchain, project: &Path, modules: &[String], offline: bool) -> Result<()> {
    let before = snapshot(project)?;
    let mut cmd = Command::new(&toolchain.lake);
    cmd.arg("build");
    if offline {
        cmd.arg("--no-cache");
    }
    for r in modules {
        cmd.arg(format!("+{r}"));
    }
    cmd.current_dir(project);
    for var in ["LEAN_PATH", "LEAN_SRC_PATH", "LEAN_SYSROOT", "LAKE", "LAKE_HOME", "ELAN_TOOLCHAIN"] {
        cmd.env_remove(var);
    }
    let out = cmd.output().map_err(|e| Error::io("cannot run lake", e))?;
    let output = format!("{}{}", String::from_utf8_lossy(&out.stdout), String::from_utf8_lossy(&out.stderr));
    let after = snapshot(project)?;
    if before != after {
        return Err(Error::Project(format!(
            "Lake modified the project configuration during the build ({}); lungo builds must not change project files",
            after
                .iter()
                .filter(|a| !before.contains(a))
                .map(|(p, _)| p.display().to_string())
                .collect::<Vec<_>>()
                .join(", ")
        )));
    }
    if !out.status.success() {
        return Err(Error::LeanElaboration { output });
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// TEST0410: a Lake manifest's package names are read as Lake writes them, escaped like any
    /// Lean name: `«wg-lifecycle»` names the package `wg-lifecycle`, and a dependency so named
    /// is materialized under its unescaped name
    #[test]
    fn test0410_escaped_package_names_are_read_as_the_names_lake_gives_them() {
        let dir = std::env::temp_dir().join(format!("lng-escaped-names-{}", std::process::id()));
        let _ = crate::remove_tree(&dir);
        std::fs::create_dir_all(dir.join(".lake/packages/my-dep")).unwrap();
        std::fs::write(dir.join("lakefile.toml"), "name = \"wg-lifecycle\"\n").unwrap();
        std::fs::write(
            dir.join("lake-manifest.json"),
            r#"{"version": "1.2.0", "packagesDir": ".lake/packages", "name": "«wg-lifecycle»", "lakeDir": ".lake",
                "packages": [{"type": "git", "name": "«my-dep»", "url": "https://example.invalid/my-dep", "rev": "0",
                              "inherited": false, "scope": "", "manifestFile": "lake-manifest.json"}]}"#,
        )
        .unwrap();
        assert_eq!(validate_project(&dir).unwrap().name, "wg-lifecycle");
        assert_eq!(packages(&dir).unwrap(), vec![("my-dep".to_owned(), dir.join(".lake/packages/my-dep"))]);
        assert_eq!(unescape_name("Lake.«my pkg».sub").unwrap(), "Lake.my pkg.sub");
        assert_eq!(unescape_name("plain").unwrap(), "plain");
        for bad in ["«open", "closed»", "a.«b"] {
            assert!(unescape_name(bad).is_err(), "{bad}");
        }
        crate::remove_tree(&dir).unwrap();
    }
}
