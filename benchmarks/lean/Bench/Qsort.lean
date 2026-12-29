import Bench.Arg
/-! An array nobody else holds, sorted in place. -/
namespace Qsort

def fill : Nat → UInt32 → Array UInt32 → Array UInt32
  | 0, _, a => a
  | n + 1, s, a => fill n (s * 1664525 + 1013904223) (a.push s)

partial def partitionLoop (hi : Nat) (pivot : UInt32) (a : Array UInt32) (i j : Nat) : Nat × Array UInt32 :=
  if j < hi then
    if a[j]! < pivot then partitionLoop hi pivot (a.swapIfInBounds i j) (i + 1) (j + 1)
    else partitionLoop hi pivot a i (j + 1)
  else (i, a.swapIfInBounds i hi)

partial def sort (a : Array UInt32) (lo hi : Nat) : Array UInt32 :=
  if lo < hi then
    let mid := (lo + hi) / 2
    let a := if a[mid]! < a[lo]! then a.swapIfInBounds lo mid else a
    let a := if a[hi]! < a[lo]! then a.swapIfInBounds lo hi else a
    let a := if a[mid]! < a[hi]! then a.swapIfInBounds mid hi else a
    let pivot := a[hi]!
    let (m, a) := partitionLoop hi pivot a lo lo
    sort (sort a lo (m - 1)) (m + 1) hi
  else a

def run (n : Nat) : String :=
  let a := sort (fill n 42 (Array.mkEmpty n)) 0 (n - 1)
  let ordered := (List.range (n - 1)).all fun i => a[i]! ≤ a[i + 1]!
  s!"{ordered} {a.foldl (fun h x => h * 31 + x.toUInt64) 7}"

end Qsort

def main (args : List String) : IO UInt32 := withSize args Qsort.run
