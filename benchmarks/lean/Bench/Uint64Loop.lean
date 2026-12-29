import Bench.Arg
/-! Fixed-width integers in a tight loop: xorshift64* and a rotate-multiply mix. -/
namespace Uint64Loop

def loop : Nat → UInt64 → UInt64 → UInt64
  | 0, _, h => h
  | n + 1, s, h =>
    let s := s ^^^ (s >>> 12)
    let s := s ^^^ (s <<< 25)
    let s := s ^^^ (s >>> 27)
    let h := (h ^^^ (s * 2685821657736338717)) * 1099511628211
    loop n s ((h <<< 23) ||| (h >>> 41))

def run (n : Nat) : String := s!"{loop n 88172645463325252 14695981039346656037}"

end Uint64Loop

def main (args : List String) : IO UInt32 := withSize args Uint64Loop.run
