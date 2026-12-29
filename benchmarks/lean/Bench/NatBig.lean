import Bench.Arg
/-! `Nat` beyond a machine word: products, sums, divisions and the decimal text. -/
namespace NatBig

def fact : Nat → Nat → Nat
  | 0, acc => acc
  | n + 1, acc => fact n (acc * (n + 1))

def fib : Nat → Nat → Nat → Nat
  | 0, a, _ => a
  | n + 1, a, b => fib n b (a + b)

partial def digitSum (n acc : Nat) : Nat :=
  if n = 0 then acc else digitSum (n / 1000000007) ((acc * 31 + n % 1000000007) % 998244353)

def run (n : Nat) : String :=
  let f := fact n 1
  let g := fib (20 * n) 0 1
  s!"{digitSum f 0} {digitSum g 0} {(toString (f * g)).length} {(f * f) % g % 1000000007}"

end NatBig

def main (args : List String) : IO UInt32 := withSize args NatBig.run
