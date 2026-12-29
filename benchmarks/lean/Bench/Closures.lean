import Bench.Arg
/-! Functions as values: a table of closures, chains composed from it, and folds that call them. -/
namespace Closures

def table (k : UInt64) : List (UInt64 → UInt64) :=
  (List.range 16).map fun i =>
    let c := i.toUInt64 + k
    match i % 4 with
    | 0 => fun x => x + c
    | 1 => fun x => x * (2 * c + 1)
    | 2 => fun x => x ^^^ (c <<< 7)
    | _ => fun x => (x >>> 3) + c

def compose (fs : List (UInt64 → UInt64)) : UInt64 → UInt64 :=
  fs.foldl (fun f g => fun x => g (f x)) id

def loop : Nat → UInt64 → UInt64
  | 0, x => x
  | n + 1, x => loop n (compose (table n.toUInt64) x)

def run (n : Nat) : String := s!"{loop n 1}"

end Closures

def main (args : List String) : IO UInt32 := withSize args Closures.run
