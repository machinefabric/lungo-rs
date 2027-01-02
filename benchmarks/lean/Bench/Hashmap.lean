import Bench.Arg
import Std.Data.HashMap
/-! Lean's own hash map. -/
namespace Hashmap
def run (n : Nat) : String := Id.run do
  let mut m : Std.HashMap Nat Nat := {}
  for i in [0:n] do
    m := m.alter (i * 7919 % 100003) fun | some v => some (v + i) | none => some i
  let mut s := 0
  for i in [0:n] do
    if let some v := m[i]? then s := (s + v) % 1000000007
  return s!"{m.size} {s}"
end Hashmap
def main (args : List String) : IO UInt32 := withSize args Hashmap.run
