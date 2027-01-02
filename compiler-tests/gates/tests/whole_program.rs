//! The whole-program stage and its proof.

use lungo_bir::{Block, Body, Declaration, Expr, ExternEntry, IrType, Stmt, Terminator};
use lungo_build::{Environment, configure};
use lungo_protocol::Success;
use std::collections::BTreeSet;
use std::path::Path;
use std::process::Command;

/// TEST0449: the proof that the whole-program stage changes nothing a program computes holds of the
/// definitions the worker runs, and rests on no axiom but Lean's own
#[test]
fn test0449_the_whole_program_stage_is_proved() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    // It is built from the worker's own source of the stage, and fails on `sorry` and on any axiom
    // that WholeProgram.lean does not name.
    let out = Command::new("lake").arg("build").current_dir(root.join("whole-program")).output().unwrap();
    let text = format!("{}{}", String::from_utf8_lossy(&out.stdout), String::from_utf8_lossy(&out.stderr));
    assert!(out.status.success() && !text.contains("sorry"), "{text}");
}

/// The `whole` fixture, compiled as a whole or function by function.
fn compile(test: &str, whole: bool) -> Success {
    let package = Path::new(env!("CARGO_TARGET_TMPDIR")).join("gates").join(format!("{test}-{whole}"));
    if package.exists() {
        lungo_driver::remove_tree(&package).unwrap();
    }
    let project = package.join("lean");
    std::fs::create_dir_all(&project).unwrap();
    let fixture = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/whole");
    for file in ["lakefile.toml", "lake-manifest.json", "lean-toolchain", "Whole.lean"] {
        std::fs::copy(fixture.join(file), project.join(file)).unwrap();
    }
    let env = Environment::native(package.clone(), package.join("out"), package.join("work"));
    configure().whole_program(whole).analyze(&project, &env).unwrap().success
}

/// The functions of the `whole` fixture's program.
fn program(test: &str, whole: bool) -> Vec<Declaration> {
    compile(test, whole).bir.declarations
}

fn named<'a>(program: &'a [Declaration], name: &str) -> &'a Declaration {
    program.iter().find(|d| d.name == name).unwrap_or_else(|| panic!("{name} is not in the program"))
}

/// The functions that `d` calls or makes values of.
fn calls(d: &Declaration) -> BTreeSet<&str> {
    fn walk<'a>(b: &'a Block, out: &mut BTreeSet<&'a str>) {
        for s in &b.stmts {
            match s {
                Stmt::Let { expr: Expr::Fap { function, .. } | Expr::Pap { function, .. }, .. } => {
                    out.insert(function);
                }
                Stmt::Join { body, .. } => walk(body, out),
                _ => {}
            }
        }
        if let Terminator::Case { alts, .. } = &b.terminator {
            alts.iter().for_each(|a| walk(a.body(), out));
        }
    }
    let mut out = BTreeSet::new();
    if let Body::Function { block } = &d.body {
        walk(block, &mut out);
    }
    out
}

/// TEST0451: the whole-program stage passes a loop's object as its fields and puts a function in place of
/// its call, and without the stage every function is as Lean compiled it
#[test]
fn test0451_a_loop_carries_the_fields_of_its_object() {
    let whole = program("test0451", true);
    let run = named(&whole, "Whole.run");
    let form = calls(run).into_iter().find(|f| f.starts_with("Whole.loop")).expect("run calls the loop").to_owned();
    let form = named(&whole, &form);
    let numbers = form.params.iter().filter(|p| p.ty == IrType::Uint64).count();
    assert_eq!(numbers, 2, "{}", form.name);
    assert!(!calls(form).contains("Whole.step"), "{:?}", calls(form));

    let lean = program("test0451", false);
    assert!(calls(named(&lean, "Whole.run")).contains("Whole.loop"));
    assert!(calls(named(&lean, "Whole.loop")).contains("Whole.step"));
    assert!(lean.iter().all(|d| !d.name.contains("._w")), "the stage left a function in a program compiled without it");
}

/// TEST0452: what is used from outside keeps its name and the types of its parameters in the whole-program
/// stage, an exported symbol and `main` also own them, and marked functions and constants stay apart
#[test]
fn test0452_exports_marked_functions_and_constants_stay() {
    let (whole, lean) = (program("test0452", true), program("test0452", false));
    for name in ["Whole.step", "Whole.loop", "Whole.run", "Whole.last", "Whole.apart", "Whole.again", "Whole.constant"]
    {
        let types = |p: &[Declaration]| {
            let d = named(p, name);
            (d.params.iter().map(|p| p.ty).collect::<Vec<_>>(), d.result)
        };
        assert_eq!(types(&whole), types(&lean), "{name}");
    }
    // Each only reads its parameter, which would be borrowed if the function were called from Lean alone.
    for name in ["Whole.length", "main"] {
        assert_eq!(named(&whole, name).params, named(&lean, name).params, "{name}");
        assert!(named(&whole, name).params.iter().all(|p| !p.borrow), "{name}");
    }
    assert!(named(&whole, "Whole.last").params[0].borrow, "a function that only reads its parameter borrows it");
    let used = calls(named(&whole, "Whole.useAll"));
    for name in ["Whole.apart", "Whole.again", "Whole.constant"] {
        assert!(used.contains(name), "{name} was put in place of its use: {used:?}");
    }
    assert!(named(&whole, "Whole.constant").params.is_empty());
}

/// TEST0453: a loop that hands back or stores an object it was given keeps it as it is: to pass its fields
/// would make another object of it in every call
#[test]
fn test0453_an_object_that_others_keep_is_passed_whole() {
    let whole = program("test0453", true);
    for name in ["Whole.settle", "Whole.record"] {
        let forms: Vec<_> = whole.iter().filter(|d| d.name.starts_with(name)).collect();
        assert!(!forms.is_empty(), "{name}");
        for d in forms {
            let numbers = d.params.iter().filter(|p| p.ty == IrType::Uint64).count();
            assert!(numbers <= 1, "{} takes the fields of its object", d.name);
        }
    }
}

/// TEST0454: what an export rests on is told of the program as it is written, so a definition that the
/// whole-program stage merged into its caller is still named, and refused where the policy says so
#[test]
fn test0454_merged_definitions_are_still_named_in_the_trust_report() {
    let facts = |whole| {
        let exports = compile("test0454", whole).interface.exports;
        exports.into_iter().find(|e| e.name == "Whole.rests").expect("exported").trust
    };
    let whole = facts(true);
    assert_eq!(whole.unsafe_dependencies, ["Whole.fastImpl"]);
    assert_eq!(whole.partial_dependencies, ["Whole.halve"]);
    assert!(whole.extern_dependencies.iter().any(|e| e == "whole_outside"), "{:?}", whole.extern_dependencies);
    assert_eq!(whole, facts(false));
}

/// TEST0455: the whole-program stage leaves every place where a program changes an object that nobody else
/// has in place of making another
#[test]
fn test0455_objects_are_still_changed_in_place() {
    fn in_place(b: &Block) -> usize {
        let here = b.stmts.iter().map(|s| match s {
            Stmt::Let { expr: Expr::IsShared { .. }, .. } => 1,
            Stmt::Join { body, .. } => in_place(body),
            _ => 0,
        });
        let after = match &b.terminator {
            Terminator::Case { alts, .. } => alts.iter().map(|a| in_place(a.body())).sum(),
            _ => 0,
        };
        here.sum::<usize>() + after
    }
    let places = |whole| match &named(&program("test0455", whole), "Whole.Tree.ins").body {
        Body::Function { block } => in_place(block),
        Body::Extern { .. } => unreachable!("it is written in Lean"),
    };
    let (whole, lean) = (places(true), places(false));
    assert!(lean > 0 && whole >= lean, "{whole} places with the stage, {lean} without it");
}

/// TEST0456: a derived comparison merged where one side is known, whose branches for other constructors can
/// not be reached, is compiled
#[test]
fn test0456_branches_that_cannot_be_reached_are_kept_as_such() {
    let whole = program("test0456", true);
    let used = calls(named(&whole, "Whole.isEmpty"));
    assert!(!used.iter().any(|f| f.contains("instDecidableEqRefusal")), "the comparison was not merged: {used:?}");
}

/// TEST0459: a program compiled as a whole has the digits of its numbers from the runtime, and one compiled
/// function by function from Lean's library
#[test]
fn test0459_the_runtime_computes_the_digits_of_numbers() {
    let digits = |whole| named(&program("test0459", whole), "Nat.toDigits").body.clone();
    let whole = digits(true);
    let Body::Extern { selected: ExternEntry::Standard { symbol, .. }, .. } = &whole else { panic!("{whole:?}") };
    assert_eq!(symbol, "lungo_nat_to_digits");
    assert!(matches!(digits(false), Body::Function { .. }));
}
