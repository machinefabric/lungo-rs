import Bench.Arg
/-! An array of booleans changed in place. -/
namespace Sieve
def run (n : Nat) : String := Id.run do
  let mut p := Array.replicate (n + 1) true
  let mut count := 0
  for i in [2:n + 1] do
    if p[i]! then
      count := count + 1
      let mut j := i * i
      while j ≤ n do
        p := p.set! j false
        j := j + i
  return s!"{count}"
end Sieve
def main (args : List String) : IO UInt32 := withSize args Sieve.run
