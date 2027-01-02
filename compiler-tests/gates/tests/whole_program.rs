//! The whole-program stage and its proof.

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
