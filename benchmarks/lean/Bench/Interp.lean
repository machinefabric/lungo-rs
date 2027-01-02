import Bench.Arg
/-! A small stack machine, in a monad of state and errors. -/
namespace Interp
inductive Op where
  | push (n : Nat) | add | mul | dup | swap | pop | jnz (back : Nat) | dec
structure State where
  stack : List Nat
  pc : Nat
  steps : Nat
abbrev M := ExceptT String (StateM State)
def pop : M Nat := do
  match (← get).stack with
  | [] => throw "empty"
  | x :: r => modify fun s => { s with stack := r }; return x
def push (x : Nat) : M Unit := modify fun s => { s with stack := x :: s.stack }
def step (prog : Array Op) : M Bool := do
  let s ← get
  let some op := prog[s.pc]? | return false
  set { s with pc := s.pc + 1, steps := s.steps + 1 }
  match op with
  | .push n => push n
  | .add => push ((← pop) + (← pop))
  | .mul => push ((← pop) * (← pop) % 1000003)
  | .dup => let x ← pop; push x; push x
  | .swap => let x ← pop; let y ← pop; push x; push y
  | .pop => discard pop
  | .dec => push ((← pop) - 1)
  | .jnz b => let x ← pop; if x != 0 then push x; modify fun s => { s with pc := s.pc - b }
  return true
partial def exec (prog : Array Op) : M Unit := do if ← step prog then exec prog
def prog (n : Nat) : Array Op := #[.push 1, .push n, .swap, .push 3, .mul, .push 7, .add, .swap, .dec, .jnz 8, .push 5]
def run (n : Nat) : String :=
  let (r, s) := (exec (prog n)).run { stack := [], pc := 0, steps := 0 }
  s!"{match r with | .ok _ => "ok" | .error e => e} {s.steps} {s.stack}"
end Interp
def main (args : List String) : IO UInt32 := withSize args Interp.run
