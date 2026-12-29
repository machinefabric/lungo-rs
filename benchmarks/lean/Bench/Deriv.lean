import Bench.Arg
/-! The symbolic derivative of Counting Immutable Beans: pattern matching and sharing. -/
namespace Deriv

inductive Expr where
  | val (n : Int)
  | var (name : String)
  | add (a b : Expr)
  | mul (a b : Expr)
  | pow (a b : Expr)
  | ln (a : Expr)

open Expr

def pown : Nat → Int → Int → Int
  | 0, _, acc => acc
  | n + 1, a, acc => pown n a (acc * a)

partial def add' : Expr → Expr → Expr
  | val n, val m => val (n + m)
  | val 0, f => f
  | f, val 0 => f
  | f, val n => add' (val n) f
  | val n, add (val m) g => add' (val (n + m)) g
  | f, add (val n) g => add' (val n) (add' f g)
  | add f g, h => add' f (add' g h)
  | f, g => add f g

partial def mul' : Expr → Expr → Expr
  | val n, val m => val (n * m)
  | val 0, _ => val 0
  | _, val 0 => val 0
  | val 1, f => f
  | f, val 1 => f
  | f, val n => mul' (val n) f
  | val n, mul (val m) f => mul' (val (n * m)) f
  | f, mul (val n) g => mul' (val n) (mul' f g)
  | mul f g, h => mul' f (mul' g h)
  | f, g => mul f g

def pow' : Expr → Expr → Expr
  | val m, val n => val (pown n.toNat m 1)
  | _, val 0 => val 1
  | f, val 1 => f
  | val 0, _ => val 0
  | f, g => pow f g

def ln' : Expr → Expr
  | val 1 => val 0
  | f => ln f

def d (x : String) : Expr → Expr
  | val _ => val 0
  | var y => if x = y then val 1 else val 0
  | add f g => add' (d x f) (d x g)
  | mul f g => add' (mul' f (d x g)) (mul' g (d x f))
  | pow f g => mul' (pow' f g) (add' (mul' (mul' g (d x f)) (pow' f (val (-1)))) (mul' (ln' f) (d x g)))
  | ln f => mul' (d x f) (pow' f (val (-1)))

def count : Expr → Nat
  | val _ => 1
  | var _ => 1
  | add f g => count f + count g
  | mul f g => count f + count g
  | pow f g => count f + count g
  | ln f => count f

def nest : Nat → Expr → List Nat → List Nat
  | 0, _, sizes => sizes
  | n + 1, f, sizes =>
    let f' := d "x" f
    nest n f' (count f' :: sizes)

def run (n : Nat) : String :=
  let x := var "x"
  s!"{nest n (pow x x) []}"

end Deriv

def main (args : List String) : IO UInt32 := withSize args Deriv.run
