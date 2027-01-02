import Bench.Arg
/-! Arrays of floats: a matrix product as one writes it, with `for` and indices. -/
namespace Matmul
def gen (n : Nat) (s : Float) : Array Float := Id.run do
  let mut a := Array.mkEmpty (n * n)
  for i in [0:n] do
    for j in [0:n] do
      a := a.push (s * (i.toFloat - j.toFloat) + 1.0)
  return a
def mul (n : Nat) (a b : Array Float) : Array Float := Id.run do
  let mut c := Array.replicate (n * n) 0.0
  for i in [0:n] do
    for k in [0:n] do
      let x := a[i * n + k]!
      for j in [0:n] do
        c := c.modify (i * n + j) (· + x * b[k * n + j]!)
  return c
def run (n : Nat) : String := s!"{(mul n (gen n 0.5) (gen n 0.25)).foldl (· + ·) 0.0 |>.toBits}"
end Matmul
def main (args : List String) : IO UInt32 := withSize args Matmul.run
