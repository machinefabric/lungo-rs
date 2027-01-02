import Bench.Arg
/-! A loop with several mutable variables, as `do` writes it. -/
namespace Loopstate
def go (n : Nat) : UInt64 × UInt64 × UInt64 := Id.run do
  let mut a : UInt64 := 1
  let mut b : UInt64 := 2
  let mut lo : UInt64 := 0xffffffffffffffff
  for i in [0:n] do
    a := a * 6364136223846793005 + 1442695040888963407
    if a &&& 1 == 0 then b := b ^^^ (a >>> 7) else b := b + i.toUInt64
    if b < lo then lo := b
  return (a, b, lo)
def run (n : Nat) : String := s!"{go n}"
end Loopstate
def main (args : List String) : IO UInt32 := withSize args Loopstate.run
