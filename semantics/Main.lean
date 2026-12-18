import BridgeIR

/-!
`bir-run DOCUMENT [ARGS...]` runs the Bridge IR program in `DOCUMENT` (as the conformance runner
writes it) with the reference interpreter, passing `ARGS` to its `main`, and exits with the
program's exit code. A program compiled by another Lean release than the one this interpreter
is built with is refused: the primitives it answers calls with are that release's.
-/

open BridgeIR

def main (args : List String) : IO UInt32 := do
  match args with
  | doc :: rest =>
    let text ← IO.FS.readFile doc
    match Json.parse text with
    | .error e =>
      IO.eprintln s!"bir-run: {doc}: {e}"
      return 2
    | .ok P =>
      if P.leanVersion != Lean.versionString then
        IO.eprintln s!"bir-run: {doc} was compiled by Lean {P.leanVersion}; this interpreter answers primitives as Lean {Lean.versionString} does"
        return 2
      runProgram P rest
  | [] =>
    IO.eprintln "usage: bir-run DOCUMENT [ARGS...]"
    return 2
