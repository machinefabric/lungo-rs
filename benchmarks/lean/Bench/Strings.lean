import Bench.Arg
/-! Text: numbers written and joined, taken apart again, and read character by character. -/
namespace Strings

def write : Nat → String → String
  | 0, s => s
  | n + 1, s => write n (s ++ toString (n * 7919 % 100003) ++ (if n % 3 = 0 then " é" else " "))

def run (n : Nat) : String :=
  let text := write n ""
  let words := text.splitOn " "
  let sum := words.foldl (fun acc w => match w.toNat? with | some k => acc + k | none => acc + w.length) 0
  let hash := text.foldl (fun (h : UInt64) c => h * 31 + c.toNat.toUInt64) 7
  let joined := "-".intercalate words
  s!"{words.length} {sum} {hash} {joined.utf8ByteSize} {(joined.foldl (fun k c => if c = '-' then k + 1 else k) 0)}"

end Strings

def main (args : List String) : IO UInt32 := withSize args Strings.run
