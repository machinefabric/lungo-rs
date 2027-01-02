import Bench.Arg
/-! Objects that somebody keeps: short loops get an object that already exists, and hand it back or store
it. A compiler that passes the fields in its place has to make the object again on every call. -/
namespace Kept

structure Config where
  low : UInt64
  high : UInt64
  step : UInt64
  deriving Inhabited

/-- Two rounds at most, and then the object that was given. -/
def settle (c : Config) (x : UInt64) : Nat → Config × UInt64
  | 0 => (c, x)
  | n + 1 => if x < c.low then settle c (x + c.step) n else (c, x % c.high)

/-- Every round stores the object it was given. -/
def record (c : Config) (x : UInt64) (seen : Array Config) : Nat → Array Config
  | 0 => seen
  | n + 1 =>
    if x % 2 == 0 then record c (x + c.low) (seen.set! (x % 8).toNat c) n
    else record c (x + c.high) seen n

def run (n : Nat) : String := Id.run do
  let configs := #[{ low := 5, high := 1000003, step := 7 : Config }, { low := 11, high := 999983, step := 3 }]
  let mut seen : Array Config := .replicate 8 configs[0]!
  let mut x : UInt64 := 1
  for i in [0:n] do
    let c := configs[i % 2]!
    let (d, y) := settle c (x % 16) 2
    seen := record d y seen 2
    x := x * 31 + y + seen[i % 8]!.step
  return s!"{x} {seen.foldl (fun a c => a + c.low) 0}"

end Kept

def main (args : List String) : IO UInt32 := withSize args Kept.run
