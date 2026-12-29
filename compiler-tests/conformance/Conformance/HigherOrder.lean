/-! Closures, partial application, over-application, and functions of many arguments. -/

def compose (fs : List (Nat → Nat)) : Nat → Nat :=
  fs.foldr (· ∘ ·) id

def adder (n : Nat) : Nat → Nat := fun x => x + n

def curried (a b c d e f g h i j k l m n o p q r s : Nat) : Nat :=
  a + 2*b + 3*c + 4*d + 5*e + 6*f + 7*g + 8*h + 9*i + 10*j + 11*k + 12*l + 13*m + 14*n + 15*o +
  16*p + 17*q + 18*r + 19*s

def applyN (f : α → α) : Nat → α → α
  | 0, x => x
  | n + 1, x => applyN f n (f x)

def twice (f : α → α) : α → α := f ∘ f

def counter : StateM Nat Nat := do
  modify (· + 1)
  let s ← get
  set (s * 2)
  return s

def pipeline : List Int → List Int :=
  List.filter (· % 3 ≠ 0) ∘ List.map (· * 7 - 50) ∘ List.reverse

/-- Functions of 16 and of 17 parameters: Lean calls a closure of more than 16 with an array. -/
def join16 (a b c d e f g h i j k l m n o p : String) : String :=
  "-".intercalate [a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p]

def join17 (a b c d e f g h i j k l m n o p q : String) : String :=
  "-".intercalate [a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q]

/-- A function that chooses the function its further arguments go to. -/
def choose (first : String) : String → String → String :=
  if first.length % 2 = 0 then fun x y => first ++ x ++ y else fun x y => y ++ x ++ first

/-- Closures over strings, each called twice while it is shared and once more when it is not. -/
def sharedCaptures (words : List String) : List String :=
  words.flatMap fun w =>
    let f := join16 w (w ++ "1") (w ++ "2") "3" "4" "5" "6" "7" "8" "9" "10" "11" "12" "13"
    let g := join17 w (w ++ "1") (w ++ "2") "3" "4" "5" "6" "7" "8" "9" "10" "11" "12" "13" "14"
    let both := [f, g]
    both.map (· "y" w) ++ both.map (· w "z") ++ [g w w]

def main : IO Unit := do
  IO.println ((compose [adder 1, (· * 3), adder 10]) 5)
  let partials := (List.range 5).map adder
  IO.println (partials.map (· 100))
  let f := curried 1 2 3
  let g := f 4 5 6 7 8 9 10
  let h := g 11 12 13 14 15 16 17 18
  IO.println (h 19, curried 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1)
  let fs : List (Nat → Nat → Nat → Nat) := [fun a b c => a + b + c, fun a b c => a * b * c, fun a _ c => a - c]
  IO.println (fs.map (fun k => k 7 5 3))
  IO.println (applyN (twice (· + 3)) 10 0, applyN (fun s => s ++ "!") 3 "hi")
  IO.println (counter.run 20)
  IO.println (pipeline (List.range 12 |>.map Int.ofNat))
  let table := (List.range 4).map fun i => (List.range 4).map fun j => (fun (x y : Nat) => x * 10 + y) i j
  IO.println table
  let sorted := #[5, 2, 9, 1, 5, 6, 0, 3].qsort (· < ·)
  IO.println sorted
  IO.println ((List.range 10).filterMap (fun x => if x % 2 == 0 then some (x * x) else none))
  IO.println (List.zipWith (· + ·) [1, 2, 3] [10, 20, 30, 40])
  IO.println ((List.range 6).partition (· < 3), (List.range 6).span (· < 3))
  let fns := #[Nat.succ, (· * 2), Nat.pred, fun x => x ^ 2]
  IO.println (fns.map (· 7))
  let words := ["", "a", "bc", "déf"]
  for l in sharedCaptures words do IO.println l
  -- More arguments than the function called takes: the rest go to the function it returns.
  let choosers : List (String → String → String → String) := [choose, fun a => choose (a ++ a), fun a b c => a ++ b ++ c]
  IO.println (choosers.flatMap fun k => words.map fun w => k w "1" (w ++ "2"))
