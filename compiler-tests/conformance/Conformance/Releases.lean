import Std.Time.Zoned.Database.Windows

/-!
Behaviour that differs between the Lean releases lungo supports, each run against the native
build of the release the project is pinned to:

- how an operating-system error becomes an `IO.Error`: up to 4.33.1 a C-runtime error is
  classified by its `errno` and described by the C library's `strerror`, and a libuv error keeps
  its negative libuv code; from 4.34.0 both are classified and described as libuv errors and
  keep the `errno` (`lean_decode_io_error`, `lean_decode_uv_error`);
- `String.Pos.Raw.extract` at a position beyond a machine word: up to 4.33.1 the whole string,
  from 4.34.0 out of bounds like any other position;
- on Windows, the next time-zone transition, as Windows' ICU gives it: in whole seconds it is the
  same in every release, and elsewhere every release refuses it alike. Up to 4.32.2 Lean truncates
  ICU's milliseconds and from 4.33.0 rounds them up (`lean_windows_get_next_transition`), which
  differs only where ICU gives a transition at midnight as the last millisecond of the day before;
  the ICU 72.1 of Windows 11 gives these zones' transitions in whole seconds, so that boundary is
  checked by lungo-runtime's TEST0412;
- `Nat.pow` of zero to an exponent beyond a machine word: up to 4.34.1 an internal panic that
  ends the program, from 4.35.0 zero.

The paths are relative to the working directory, the conformance project, so that both runs
report the same names.
-/

def firstLine (e : IO.Error) : String := (toString e).splitOn "\n" |>.head!

def report (what : String) (act : IO Unit) : IO Unit := do
  try
    act
    IO.println s!"{what}: ok"
  catch e =>
    IO.println s!"{what}: {firstLine e}"

/-- Zones whose next transition after 1 January 2023 is at local midnight, and Berlin's, at 02:00. -/
def zones : List String :=
  ["America/Santiago", "America/Asuncion", "America/Havana", "Asia/Beirut", "Africa/Cairo",
   "Europe/Berlin"]

def nextTransition (zone : String) : IO Unit := do
  try
    match ← Std.Time.Database.Windows.getNextTransition zone 1672531200 false with
    | some (time, _) => IO.println s!"next transition in {zone}: {time}"
    | none => IO.println s!"next transition in {zone}: none"
  catch e =>
    IO.println s!"next transition in {zone}: {firstLine e}"

def main (args : List String) : IO Unit := do
  let missing : System.FilePath := "lungo-conformance-missing"
  let existing : System.FilePath := "Conformance"
  -- Errors of C-runtime calls (`lean_decode_io_error`).
  report "open a missing file" (discard <| IO.FS.Handle.mk missing .read)
  report "create an existing directory" (IO.FS.createDir existing)
  report "remove a directory that is not empty" (IO.FS.removeDir existing)
  report "read a directory" (discard <| IO.FS.readFile existing)
  report "change to a missing directory" (IO.Process.setCurrentDir missing)
  -- Errors of libuv calls (`lean_decode_uv_error`).
  report "remove a missing file" (IO.FS.removeFile missing)
  report "metadata of a missing file" (discard <| missing.metadata)
  report "link a missing file" (IO.FS.hardLink missing (missing.addExtension "link"))
  for zone in zones do
    nextTransition zone
  -- A word is 64 bits; the exponent depends on the arguments so that nothing is folded.
  let beyond := 2 ^ (64 + args.length)
  IO.println (String.Pos.Raw.extract "hello" ⟨2⟩ ⟨beyond⟩)
  IO.println (String.Pos.Raw.extract "hello" ⟨beyond⟩ ⟨4⟩)
  IO.println (String.Pos.Raw.extract "hello" ⟨1⟩ ⟨3⟩)
  IO.println ((1 : Nat) ^ 5, (0 : Nat) ^ (args.length + 2))
  IO.println ((0 : Nat) ^ beyond)
  IO.println "after the power"
