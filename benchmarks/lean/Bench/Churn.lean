import Bench.Arg
/-! A map and lists changed at random places for a long time, then read through again and again. -/
namespace Churn
inductive T where
  | leaf
  | node (l : T) (k : UInt32) (v : List Nat) (r : T)
def ins (k : UInt32) (v : Nat) : T → T
  | .leaf => .node .leaf k [v] .leaf
  | .node l k' vs r => if k < k' then .node (ins k v l) k' vs r else if k' < k then .node l k' vs (ins k v r)
    else .node l k' (if vs.length > 3 then [v] else v :: vs) r
def min? : T → Option (UInt32 × List Nat)
  | .leaf => none
  | .node .leaf k v _ => some (k, v)
  | .node l _ _ _ => min? l
def del (k : UInt32) : T → T
  | .leaf => .leaf
  | .node l k' v r => if k < k' then .node (del k l) k' v r else if k' < k then .node l k' v (del k r)
    else match min? r with
      | none => l
      | some (k2, v2) => .node l k2 v2 (del k2 r)
def sum : T → Nat → Nat
  | .leaf, a => a
  | .node l _ v r, a => sum r ((v.foldl (· + ·) (sum l a)) % 1000000007)
def rnd (s : UInt32) : UInt32 := s * 1664525 + 1013904223
def churn : Nat → UInt32 → T → T
  | 0, _, t => t
  | n + 1, s, t =>
    let s := rnd s
    let t := ins (s >>> 12) n t
    let s := rnd s
    churn n s (if n % 2 == 0 then del (s >>> 12) t else t)
def reads : Nat → T → Nat → Nat
  | 0, _, a => a
  | n + 1, t, a => reads n t (sum t a)
def run (n : Nat) : String := let t := churn n 7 .leaf; s!"{reads 30 t 0}"
end Churn
def main (args : List String) : IO UInt32 := withSize args Churn.run
