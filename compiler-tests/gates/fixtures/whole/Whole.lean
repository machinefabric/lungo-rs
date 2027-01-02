/-! What the whole-program stage may change of a program, and what it must leave. -/
namespace Whole

structure Pair where
  a : UInt64
  b : UInt64

def step (p : Pair) (n : Nat) : Pair := { a := p.a * 3 + n.toUInt64, b := p.b ^^^ p.a }

def loop (p : Pair) : Nat → Pair
  | 0 => p
  | n + 1 => loop (step p n) n

/-- A loop that carries an object, and calls a function of its own in every round. -/
def run (n : Nat) : UInt64 :=
  let p := loop { a := 1, b := 2 } n
  p.a + p.b

/-- Hands back the object it was given, which its caller has from somebody else. -/
def settle (p : Pair) (x : UInt64) : Nat → Pair × UInt64
  | 0 => (p, x)
  | n + 1 => if x < p.a then settle p (x + p.b) n else (p, x)

/-- Stores the object it was given in every other round. -/
def record (p : Pair) (x : UInt64) (seen : Array Pair) : Nat → Array Pair
  | 0 => seen
  | n + 1 => record p (x + p.a) (if x % 2 == p.b then seen.push p else seen) n

def keep (ps : Array Pair) (h : 0 < ps.size) (n : Nat) : Nat :=
  let (p, x) := settle ps[0] 3 n
  (record p x #[] n).size

@[noinline] def apart (n : Nat) : Nat := n + 1
@[never_extract] def again (n : Nat) : Nat := n + 2
def constant : Nat := (List.range 10).foldl (· + ·) 0

def useAll (n : Nat) : Nat := apart n * again 5 + constant

unsafe def fastImpl (n : Nat) : Nat := n * 2
@[implemented_by fastImpl] def fast (n : Nat) : Nat := n + n
partial def halve (n : Nat) : Nat := if n % 2 == 0 && n != 0 then halve (n / 2) else n
@[extern "whole_outside"] opaque outside (n : UInt64) : UInt64

/-- Rests on an `unsafe`, a `partial` and an external definition, each small enough to be merged. -/
def rests (n : Nat) : Nat := fast n + halve n + (outside n.toUInt64).toNat

end Whole
