/-!
Every `Nat` and `Int` primitive at the edge of the range the runtime keeps in a machine word, and
beyond it.

A `Nat` up to 2^63 - 1 and an `Int` from -2^31 to 2^31 - 1 are kept in the word itself and
anything else in a big-number object (up to 2^31 - 1 and from -2^30 to 2^30 - 1 where a word has 32
bits). Each primitive decides which of the two its operands and its result are. The edges are
compared by pairs, so that every primitive meets two small operands with a small result, two small
operands with a big one, one operand of each kind in either place, and two big ones.

A value has one representation, and comparisons rely on it: a result in the small range left in a
big-number object equals no small number. So each result is also looked up among the edges, which
are literals: `@k` after a result says that it equals the edge `k`.
-/

def natEdges : List Nat :=
  [0, 1, 2, 7,
   1073741824, 2147483647, 2147483648, 4294967295, 4294967296,
   -- The greatest number whose square is small, and the least whose square is not.
   3037000499, 3037000500,
   4611686018427387903, 4611686018427387904,
   9223372036854775806, 9223372036854775807, 9223372036854775808, 9223372036854775809,
   18446744073709551615, 18446744073709551616, 18446744073709551617,
   340282366920938463463374607431768211456]

def intEdges : List Int :=
  [0, 1, -1, 2, -2, 7, -7,
   46340, 46341, -46341,
   1073741823, 1073741824, -1073741824, -1073741825,
   2147483646, 2147483647, 2147483648, -2147483647, -2147483648, -2147483649,
   4294967295, 4294967296, -4294967296,
   9223372036854775807, 9223372036854775808, -9223372036854775808, -9223372036854775809,
   18446744073709551616, -18446744073709551616]

def showNat (r : Nat) : String :=
  match natEdges.findIdx? (· == r) with
  | some k => s!"{r}@{k}"
  | none => toString r

def showInt (r : Int) : String :=
  match intEdges.findIdx? (· == r) with
  | some k => s!"{r}@{k}"
  | none => toString r

def natOne (a : Nat) : String :=
  s!"{a}: succ {showNat (Nat.succ a)} pred {showNat (Nat.pred a)} log2 {showNat (Nat.log2 a)} " ++
  s!"toInt {showInt (Int.ofNat a)} negSucc {showInt (Int.negSucc a)} " ++
  s!"u8 {a.toUInt8} u16 {a.toUInt16} u32 {a.toUInt32} u64 {a.toUInt64} usize {a.toUSize} " ++
  s!"i8 {a.toInt8} i16 {a.toInt16} i32 {a.toInt32} i64 {a.toInt64} isize {a.toISize} " ++
  s!"back {showNat a.toUInt32.toNat} {showNat a.toUInt64.toNat} {showNat a.toUSize.toNat} " ++
  s!"shl {[0, 1, 31, 32, 62, 63, 64].map fun k => showNat (a <<< k)} " ++
  s!"pow {[0, 1, 2, 3].map fun k => showNat (a ^ k)}"

def natTwo (a b : Nat) : String :=
  let exact := if h : b ∣ a then showNat (a.divExact b h) else "-"
  s!"{a} {b}: + {showNat (a + b)} - {showNat (a - b)} * {showNat (a * b)} / {showNat (a / b)} " ++
  s!"% {showNat (a % b)} exact {exact} gcd {showNat (Nat.gcd a b)} land {showNat (a &&& b)} " ++
  s!"lor {showNat (a ||| b)} xor {showNat (a ^^^ b)} shr {showNat (a >>> b)} " ++
  s!"eq {decide (a = b)} lt {decide (a < b)} le {decide (a ≤ b)}"

def intOne (a : Int) : String :=
  s!"{a}: neg {showInt (-a)} natAbs {showNat a.natAbs} toNat {showNat a.toNat} " ++
  s!"nonneg {a.decNonneg.decide} " ++
  s!"i8 {a.toInt8} i16 {a.toInt16} i32 {a.toInt32} i64 {a.toInt64} isize {a.toISize} " ++
  s!"back {showInt a.toInt32.toInt} {showInt a.toInt64.toInt} {showInt a.toISize.toInt}"

def intTwo (a b : Int) : String :=
  let exact := if h : b ∣ a then showInt (a.divExact b h) else "-"
  s!"{a} {b}: + {showInt (a + b)} - {showInt (a - b)} * {showInt (a * b)} / {showInt (a / b)} " ++
  s!"% {showInt (a % b)} tdiv {showInt (a.tdiv b)} tmod {showInt (a.tmod b)} exact {exact} " ++
  s!"eq {decide (a = b)} lt {decide (a < b)} le {decide (a ≤ b)}"

def main : IO Unit := do
  for a in natEdges do IO.println (natOne a)
  for a in natEdges do
    for b in natEdges do IO.println (natTwo a b)
  for a in intEdges do IO.println (intOne a)
  for a in intEdges do
    for b in intEdges do IO.println (intTwo a b)
