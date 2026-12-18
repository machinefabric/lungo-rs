import BridgeIR.Value

/-!
# The abstract machine

A machine is a heap shared by threads. A thread is a stack of frames, a value in flight
(returned by the frame it popped and not yet received by the frame below), and the heap work it
owes before its next instruction.

An IR frame runs one declaration's body: an environment from variables to values, the join
points defined so far, and the rest of the current block. While it waits for a call it made,
the statement at the head of its block is that call's `let`; the result it receives is bound
there. The other frames are the runtime's own continuations: closure application, thunks,
constants, tasks, module initialization and `main`.
-/

namespace BridgeIR

/-- A frame's variables. Variable identifiers are unique within a declaration, so one flat map
serves every block of the frame. -/
abbrev Env := Array (Option Val)

namespace Env

def get? (e : Env) (x : Nat) : Option Val := (e[x]?).join

def set (e : Env) (x : Nat) (v : Val) : Env :=
  if x < e.size then e.set! x (some v)
  else (e ++ Array.replicate (max (x + 1) (2 * e.size) - e.size) none).set! x (some v)

end Env

/-- A join point: its parameters and body. -/
abbrev JoinPoint := List Param × Block

structure IRFrame where
  decl : String
  env : Env
  joins : List (Nat × JoinPoint)
  stmts : List Stmt
  term : Terminator
  deriving Inhabited

inductive Frame where
  | ir (f : IRFrame)
  /-- Apply the closure returned to these arguments (over-application, and runtime calls of
  closures). -/
  | apply (args : List Val)
  /-- Apply this closure to the value returned. -/
  | applyFn (f : Val)
  /-- Pass the returned value through, after releasing these values: an implementation that
  borrows an argument its caller passed owned. -/
  | release (vals : List Val)
  /-- Store the returned value in this thunk, then return it. -/
  | thunk (a : Addr)
  /-- The returned value is this constant's value: it becomes persistent and is recorded. -/
  | constant (name : String)
  /-- Wait for a constant another thread is computing. -/
  | awaitConst (name : String)
  /-- Wait for a thunk another thread is forcing, then return its value. -/
  | awaitThunk (a : Addr)
  /-- Wait until every other thread has finished. -/
  | quiesce
  /-- Wait for a task, then return its value, after releasing these values. -/
  | await (task : Addr) (release : List Val)
  /-- Wait until one of these tasks is computed, then return the first computed one's value. -/
  | awaitAny (tasks : List Addr)
  /-- `Task.bind`: the returned value is the task to wait for. -/
  | bindTask
  /-- The root of a task's thread: resolve the task with the returned value, then release it. -/
  | resolve (task : Addr)
  /-- Run these module initializers, in order. -/
  | init (rest : List Initializer)
  /-- Receive the `IO` result of this initializer. -/
  | initResult (i : Initializer)
  /-- Start `main`. -/
  | main
  /-- Receive `main`'s `IO` result. -/
  | mainResult
  /-- Receive the rendered uncaught error of `main`, print it, and exit with code 1. -/
  | uncaught
  /-- Release the returned value and return this one instead. -/
  | replace (v : Val)
  /-- Wrap the returned `IO.Error` into an `IO` error result. -/
  | ioError
  /-- The returned value is a standard stream: record it as that stream, persistent. -/
  | stream (s : StdStream)
  deriving Inhabited

structure Thread where
  stack : List Frame
  /-- A value returned by a frame and not yet received by the one below. -/
  ret : Option Val := none
  /-- Reference-count work owed before the next instruction. -/
  work : List Work := []
  deriving Inhabited

inductive ConstState where
  | computing
  | value (v : Val)
  deriving Inhabited

structure Machine where
  heap : Heap := {}
  consts : Std.HashMap String ConstState := {}
  /-- The standard streams, once created. -/
  streams : Std.HashMap Nat Val := {}
  threads : Array Thread := #[]
  /-- Whether module initialization is still running (`IO.initializing`). -/
  initializing : Bool := true
  /-- The process's exit code, once `main` has finished. -/
  exitCode : Option UInt32 := none
  /-- The program's command-line arguments, for `main`. -/
  args : List String := []
  deriving Inhabited

def StdStream.index : StdStream → Nat
  | .stdin => 0 | .stdout => 1 | .stderr => 2

/-- A primitive's answer: frames to push on the calling thread and the value it returns, if it
returns one now; and which of the owned arguments it took over (the others are released). -/
structure Outcome where
  frames : List Frame := []
  ret : Option Val := none
  consumed : List Nat := []

/-- A call of a runtime primitive, by its symbol. -/
structure ExtCall where
  thread : Nat
  symbol : String
  args : List Val
  /-- For each argument, whether the call passes it owned. -/
  owned : List Bool
  /-- The representation of the result Lean's compiler expects. -/
  result : IrType
  /-- Whether nothing has changed since the thread's last instruction, so that a primitive that
  must wait can be called again later. -/
  retryable : Bool := false

namespace Machine

def thread (m : Machine) (i : Nat) : Except Fault Thread :=
  match m.threads[i]? with
  | some t => .ok t
  | none => .error s!"no thread {i}"

def setThread (m : Machine) (i : Nat) (t : Thread) : Machine :=
  { m with threads := m.threads.set! i t }

/-- The machine with heap `h` and thread `i` set to `t`. -/
def put (m : Machine) (h : Heap) (i : Nat) (t : Thread) : Machine :=
  { m with heap := h, threads := m.threads.set! i t }

end Machine

/-- `lean_unsigned_to_nat`: a natural number as a value. -/
def natVal (h : Heap) (n : Nat) : Heap × Val :=
  if n ≤ maxSmallNat then (h, .box n)
  else let (h, a) := h.alloc (.mpz n); (h, .ref a)

/-- A natural number argument. -/
def natOf (h : Heap) : Val → Except Fault Nat
  | .box n => pure n
  | .ref a => do
    match ← h.obj a with
    | .mpz i => if 0 ≤ i then pure i.toNat else throw s!"@{a} is a negative big number, not a Nat"
    | o => throw s!"@{a} is a {o.kind}, not a Nat"
  | v => throw s!"{v.describe} is not a Nat"

/-- The smallest and largest `Int` represented as a tagged scalar on a 64-bit platform. -/
def minSmallInt : Int := -2147483648
def maxSmallInt : Int := 2147483647

/-- `lean_int64_to_int` / `lean_big_int_to_int`: an integer as a value. A small integer is the
tagged scalar of its 32-bit two's complement. -/
def intVal (h : Heap) (i : Int) : Heap × Val :=
  if minSmallInt ≤ i ∧ i ≤ maxSmallInt then
    (h, .box (if 0 ≤ i then i.toNat else (i + 4294967296).toNat))
  else let (h, a) := h.alloc (.mpz i); (h, .ref a)

/-- An integer argument. -/
def intOf (h : Heap) : Val → Except Fault Int
  | .box n =>
    if n < 4294967296 then pure (if n < 2147483648 then (n : Int) else (n : Int) - 4294967296)
    else throw s!"box({n}) is not a small Int"
  | .ref a => do
    match ← h.obj a with
    | .mpz i => pure i
    | o => throw s!"@{a} is a {o.kind}, not an Int"
  | v => throw s!"{v.describe} is not an Int"

end BridgeIR
