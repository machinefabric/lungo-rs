import Bench.Arg
/-! `Nat` within a machine word: the Collatz steps of every number up to a bound. -/
namespace NatSmall

partial def steps (n acc : Nat) : Nat :=
  if n ≤ 1 then acc
  else if n % 2 = 0 then steps (n / 2) (acc + 1)
  else steps (3 * n + 1) (acc + 1)

def total : Nat → Nat → Nat
  | 0, acc => acc
  | n + 1, acc => total n (acc + steps (n + 1) 0)

def run (n : Nat) : String := s!"{total n 0}"

end NatSmall

def main (args : List String) : IO UInt32 := withSize args NatSmall.run
