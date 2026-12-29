import Bench.Arg
/-! Allocation and release: many short-lived complete trees beside one that lives throughout. -/
namespace Binarytrees

inductive Tree where
  | leaf (value : UInt64)
  | node (left right : Tree)

def make (seed : UInt64) : Nat → Tree
  | 0 => .leaf seed
  | d + 1 => .node (make (2 * seed) d) (make (2 * seed + 1) d)

def check : Tree → UInt64
  | .leaf v => v
  | .node l r => (check l * 31) ^^^ (check r + 0x9E3779B97F4A7C15)

def rounds (depth : Nat) : Nat → UInt64 → UInt64
  | 0, acc => acc
  | k + 1, acc => rounds depth k (acc * 17 + check (make k.toUInt64 depth))

def run (n : Nat) : String :=
  let long := make 1 n
  let totals := (List.range (n / 4 + 1)).map fun i =>
    let depth := 4 * i
    rounds depth (2 ^ (n - depth + 3)) 0
  s!"{totals} {check long}"

end Binarytrees

def main (args : List String) : IO UInt32 := withSize args Binarytrees.run
