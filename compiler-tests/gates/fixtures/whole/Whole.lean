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

inductive Color where
  | red | black

inductive Tree where
  | leaf
  | node (color : Color) (left : Tree) (key : Nat) (val : Bool) (right : Tree)

namespace Tree

def fold (f : Nat → Bool → σ → σ) : Tree → σ → σ
  | leaf, acc => acc
  | node _ l k v r, acc => fold f r (f k v (fold f l acc))

@[inline] def balance1 (kv : Nat) (vv : Bool) (t : Tree) (n : Tree) : Tree :=
  match n with
  | node _ (node .red l kx vx r₁) ky vy r₂ => node .red (node .black l kx vx r₁) ky vy (node .black r₂ kv vv t)
  | node _ l₁ ky vy (node .red l₂ kx vx r) => node .red (node .black l₁ ky vy l₂) kx vx (node .black r kv vv t)
  | node _ l ky vy r => node .black (node .red l ky vy r) kv vv t
  | leaf => leaf

@[inline] def balance2 (t : Tree) (kv : Nat) (vv : Bool) (n : Tree) : Tree :=
  match n with
  | node _ (node .red l kx₁ vx₁ r₁) ky vy r₂ => node .red (node .black t kv vv l) kx₁ vx₁ (node .black r₁ ky vy r₂)
  | node _ l₁ ky vy (node .red l₂ kx₂ vx₂ r₂) => node .red (node .black t kv vv l₁) ky vy (node .black l₂ kx₂ vx₂ r₂)
  | node _ l ky vy r => node .black t kv vv (node .red l ky vy r)
  | leaf => leaf

def isRed : Tree → Bool
  | node .red .. => true
  | _ => false

def ins : Tree → Nat → Bool → Tree
  | leaf, kx, vx => node .red leaf kx vx leaf
  | node .red a ky vy b, kx, vx =>
    if kx < ky then node .red (ins a kx vx) ky vy b
    else if ky < kx then node .red a ky vy (ins b kx vx)
    else node .red a kx vx b
  | node .black a ky vy b, kx, vx =>
    if kx < ky then
      if isRed a then balance1 ky vy b (ins a kx vx) else node .black (ins a kx vx) ky vy b
    else if ky < kx then
      if isRed b then balance2 a ky vy (ins b kx vx) else node .black a ky vy (ins b kx vx)
    else node .black a kx vx b

end Tree

inductive Refusal where
  | empty | late | closed | denied | busy | broken
  | tooLong (n : Nat)
  | unknown (name : String)
  | twice (name : String) (n : Nat)
  | both (a b : Nat)
  | other (why : String)
  deriving DecidableEq

/-- From ten constructors on, Lean derives a comparison that first compares which constructors the two are,
and then has no branch for two different ones. -/
def isEmpty (r : Refusal) : Bool := r = .empty

/-- Only reads its parameter, which whoever calls the symbol hands over all the same. -/
@[export whole_length] def length (xs : Array Nat) : Nat := xs.size

/-- Reads it too, and has no symbol. -/
def last (xs : Array Nat) (n : Nat) : Nat := (xs.getD (length xs - 1) 0) + n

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

/-- Only reads its arguments. -/
def main (args : List String) : IO UInt32 := return args.length.toUInt32
