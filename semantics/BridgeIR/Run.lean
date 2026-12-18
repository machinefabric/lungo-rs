import BridgeIR.Prims

/-!
# Running a program

The reference interpreter: it starts a machine whose only thread initializes the program's
modules and then runs `main`, and steps its threads until none can step.

Threads are scheduled round-robin, each running up to `quantum` steps before the next one runs,
so a thread that waits for another by polling still lets it run. The semantics allows every
interleaving of thread steps; this is one of them, deterministic. When `main` has finished, the
remaining threads run until each has finished or waits for something that will never come, as
Lean's runtime finishes its tasks before the process exits.
-/

namespace BridgeIR

/-- Steps a thread takes before the next one runs. -/
def quantum : Nat := 256

/-- How a run ended. -/
inductive Ending where
  | exit (code : UInt32)
  | fault (thread : Nat) (msg : Fault)

/-- The machine that runs `P` with command-line arguments `args`. -/
def initial (P : Program) (args : List String) : Machine :=
  let inits := P.modules.foldr (fun mod acc => mod.initializers ++ acc) []
  { threads := #[{ stack := [.init inits, .main] }], args }

/-- Runs thread `i` for up to `n` steps. Returns the machine and whether the thread progressed.
The loop passes the machine on without keeping it, so that each step updates it in place. -/
def runThread (P : Program) (m : Machine) (i : Nat) (n : Nat) (progressed : Bool := false) :
    IO (Except (Nat × Fault) (Machine × Bool)) := do
  match n with
  | 0 => return .ok (m, progressed)
  | n + 1 =>
    -- The declaration the thread runs, named when the semantics has no step for it.
    let decl := match m.threads[i]? with
      | some { stack := .ir f :: _, .. } => f.decl
      | _ => "the runtime"
    match step P m i with
    | .error e => return .error (i, s!"in {decl}: {e}")
    | .ok (.step m') => runThread P m' i n true
    | .ok (.extern call m') =>
      match ← answer P m' call with
      | .error e => return .error (i, s!"in {decl}: {e}")
      | .ok (some out, m'') =>
        match resume m'' call out with
        | .error e => return .error (i, e)
        | .ok m''' => runThread P m''' i n true
      | .ok (none, m'') =>
        if !call.retryable then
          return .error (i, s!"the primitive {call.symbol} must wait, but was not called from an instruction")
        return .ok (m'', progressed)
    | .ok (.blocked m') => return .ok (m', progressed)
    | .ok (.finished m') => return .ok (m', progressed)

/-- Gives each thread from `i` on its turn, then runs the machine again if any progressed;
when none can, the run ends. -/
partial def runMachine (P : Program) (m : Machine) (i : Nat := 0) (progressed : Bool := false) : IO Ending := do
  if i < m.threads.size then
    match ← runThread P m i quantum with
    | .error (k, e) => return .fault k e
    | .ok (m, p) => runMachine P m (i + 1) (progressed || p)
  else if progressed then
    runMachine P m 0 false
  else
    match m.exitCode with
    | some code => return .exit code
    | none =>
      let waiting := (m.threads.toList.zipIdx).filter (fun (t, _) => !t.stack.isEmpty) |>.map (·.2)
      return .fault 0 s!"deadlock: main has not finished and threads {waiting} all wait"

/-- The name of the declaration thread `i` runs, for a fault's report. -/
def where? (m : Machine) (i : Nat) : String :=
  match m.threads[i]? with
  | some { stack := .ir f :: _, .. } => f.decl
  | _ => "the runtime"

/-- Runs `P`'s `main` with `args`, returning the process's exit code. -/
def runProgram (P : Program) (args : List String) : IO UInt32 := do
  let ending ← runMachine P (initial P args)
  (← IO.getStdout).flush
  (← IO.getStderr).flush
  match ending with
  | .exit code => return code
  | .fault i msg =>
    IO.eprintln s!"bir-run: the semantics has no step for thread {i}: {msg}"
    return 70

end BridgeIR
