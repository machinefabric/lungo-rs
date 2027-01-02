/-! Numbers of a fixed width where a value of any type is expected: in lists, arrays, closures,
references, tasks and constants, on both sides of every bound of their representation. -/

def words : List UInt64 :=
  [0, 1, 0x7fffffff, 0x80000000, 0xffffffff, 0x3fffffffffffffff, 0x4000000000000000,
   0x7fffffffffffffff, 0x8000000000000000, 0xfffffffffffffffe, 0xffffffffffffffff]

/-- Floats of every exponent that matters, with the last bits of the fraction set and not set. -/
def floatBits : List UInt64 := Id.run do
  let exponents : List UInt64 :=
    [0x000, 0x001, 0x1ff, 0x200, 0x201, 0x3fe, 0x3ff, 0x400, 0x5ff, 0x600, 0x601, 0x7fe, 0x7ff]
  let fractions : List UInt64 := [0, 1, 0xfffffffffffff]
  let mut out := #[]
  for e in exponents do
    for m in fractions do
      out := out.push (e <<< 52 ||| m) |>.push ((1 : UInt64) <<< 63 ||| e <<< 52 ||| m)
  return out.toList

def floats : List Float := floatBits.map Float.ofBits

def floats32 : List Float32 :=
  [0x00000000, 0x80000000, 0x00000001, 0x3f800000, 0xbf800001, 0x7f7fffff, 0x7f800000, 0xff800000, 0x7fc00000].map
    Float32.ofBits

/-- Passes every element through a polymorphic structure, a closure, an array and back. -/
@[noinline] def around {α β : Type} (f : α → β) (xs : List α) : List β := Id.run do
  let mut out := #[]
  for (x, i) in xs.zipIdx do
    out := out.push (some (x, i))
  out := out.map fun o => o.map fun (x, i) => (x, i + 1)
  return (out.toList.filterMap id).map fun (x, _) => f x

@[noinline] def choose {α : Type} (b : Bool) (x y : α) : α := if b then x else y

/-- Counts references to a number that two lists, a reference and a task hold at once. -/
def shared {α : Type} [Inhabited α] (show_ : α → String) (xs : List α) : IO Unit := do
  let ref ← IO.mkRef xs
  let t := Task.spawn fun _ => xs.map show_
  ref.modify fun ys => ys ++ xs.reverse
  let ys ← ref.get
  let last ← IO.mkRef (default : α)
  for y in ys do
    let _ ← last.swap y
  IO.println s!"{ys.length} {String.intercalate "," (ys.map show_)} {show_ (← last.get)} {t.get.length}"

structure Mixed (α : Type) where
  value : α
  word : UInt64
  size : USize
  real : Float
  single : Float32

def mixed : List (Mixed Float) :=
  floats.map fun x => { value := x, word := x.toBits, size := x.toBits.toUSize, real := x, single := x.toFloat32 }

def main : IO Unit := do
  IO.println s!"{around id words} {around (· + 1) words} {around (·.toUSize) words}"
  IO.println s!"{around (·.toInt64) words} {(around (·.toUSize) words).map (· * 3)}"
  IO.println s!"{(around id floats).map Float.toBits == floatBits.map fun b => (Float.ofBits b).toBits}"
  for x in around id floats do
    IO.println s!"{x.toBits} {x} {(choose (x < 1) x (-x)).toBits} {(choose (x < 1) x.toBits 7)}"
  IO.println s!"{(around id floats32).map Float32.toBits} {around (· * 2) floats32}"
  shared toString words
  shared (toString ∘ Float.toBits) floats
  shared (toString ∘ Float32.toBits) floats32
  for m in around id mixed do
    IO.println s!"{m.value.toBits} {m.word} {m.size} {m.real.toBits} {m.single.toBits}"
  let sum := (FloatArray.mk (floats.filter Float.isFinite).toArray).data.foldl (· + ·) 0
  IO.println s!"{sum} {(Array.replicate 3 (0 : Float)).map (·.toBits)} {(Thunk.mk fun _ => (1e300 : Float)).get}"
