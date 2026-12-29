import Bench.Arg
import Bench.Redblack
/-! A map nobody else holds: every insertion reuses the nodes it takes apart. -/
namespace Rbmap

def build : Nat → Tree → Tree
  | 0, t => t
  | i + 1, t => build i (t.insert (scramble i) (i % 10 == 0))

def run (n : Nat) : String :=
  let t := build n .leaf
  s!"{t.fold (fun _ v r => if v then r + 1 else r) 0} {t.fold (fun k _ r => (r * 31 + k) % 1000000007) 0}"

end Rbmap

def main (args : List String) : IO UInt32 := withSize args Rbmap.run
