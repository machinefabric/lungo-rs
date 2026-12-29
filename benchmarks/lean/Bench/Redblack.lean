/-! The red-black map of the paper Counting Immutable Beans (arXiv 1908.05647). -/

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

def setBlack : Tree → Tree
  | node _ l k v r => node .black l k v r
  | leaf => leaf

def insert (t : Tree) (k : Nat) (v : Bool) : Tree :=
  if isRed t then setBlack (ins t k v) else ins t k v

end Tree

/-- Keys that come in no order: a multiplicative step through the residues of a prime. -/
@[inline] def scramble (i : Nat) : Nat := (i * 7919 + 13) % 1000003
