import Bench.Arg
/-! The constant folding of Counting Immutable Beans: rebuilding a tree in place. -/
namespace ConstFold

inductive Expr where
  | var (i : Nat)
  | val (n : Nat)
  | add (a b : Expr)
  | mul (a b : Expr)

open Expr

def mk : Nat → Nat → Expr
  | 0, v => if v = 0 then var 1 else val v
  | n + 1, v => add (mk n (v + 1)) (mk n (v - 1))

def appendAdd : Expr → Expr → Expr
  | add a b, c => add a (appendAdd b c)
  | a, c => add a c

def appendMul : Expr → Expr → Expr
  | mul a b, c => mul a (appendMul b c)
  | a, c => mul a c

def reassoc : Expr → Expr
  | add a b => appendAdd (reassoc a) (reassoc b)
  | mul a b => appendMul (reassoc a) (reassoc b)
  | e => e

def fold : Expr → Expr
  | add a b =>
    match fold a, fold b with
    | val x, val y => val (x + y)
    | val x, add e (val y) => add (val (x + y)) e
    | val x, add (val y) e => add (val (x + y)) e
    | x, y => add x y
  | mul a b =>
    match fold a, fold b with
    | val x, val y => val (x * y)
    | val x, mul e (val y) => mul (val (x * y)) e
    | val x, mul (val y) e => mul (val (x * y)) e
    | x, y => mul x y
  | e => e

def eval : Expr → Nat
  | var _ => 0
  | val v => v
  | add a b => eval a + eval b
  | mul a b => eval a * eval b

def run (n : Nat) : String :=
  let e := mk n 1
  let before := eval e
  let after := eval (fold (reassoc e))
  s!"{before} {after}"

end ConstFold

def main (args : List String) : IO UInt32 := withSize args ConstFold.run
