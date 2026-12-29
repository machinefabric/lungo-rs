import Bench.Arg
/-! An array somebody else still holds: every first write to a version copies it. -/
namespace ArrayShared

def step (base : Array Nat) : Nat → Nat → Nat
  | 0, acc => acc
  | n + 1, acc =>
    let i := n % 1000
    let changed := base.set! i (acc % 1000)
    step base n ((acc * 31 + changed[i]! + changed[(i + 1) % 1000]! + base[i]!) % 1000000007)

def run (n : Nat) : String := s!"{step (Array.range 1000) n 1}"

end ArrayShared

def main (args : List String) : IO UInt32 := withSize args ArrayShared.run
