import Bench.Arg
import Bench.Redblack
/-! A map whose every fifth version is kept: an insertion copies the path it changes. -/
namespace RbmapShared

def build : Nat → Tree → List Tree → List Tree
  | 0, t, kept => t :: kept
  | i + 1, t, kept =>
    let t := t.insert (scramble i) (i % 10 == 0)
    build i t (if i % 5 == 0 then t :: kept else kept)

def leftmost : Tree → Nat → Nat
  | .leaf, k => k
  | .node _ l k _ _, _ => leftmost l k

def run (n : Nat) : String :=
  let kept := build n .leaf []
  let last := match kept with
    | t :: _ => t.fold (fun k _ r => (r * 31 + k) % 1000000007) 0
    | [] => 0
  s!"{kept.length} {last} {kept.foldl (fun r t => (r * 31 + leftmost t 0) % 1000000007) 0}"

end RbmapShared

def main (args : List String) : IO UInt32 := withSize args RbmapShared.run
