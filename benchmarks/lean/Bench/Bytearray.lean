import Bench.Arg
/-! Bytes: a buffer filled byte by byte, changed in place, and hashed. -/
namespace Bytearray

def fill : Nat → UInt64 → ByteArray → ByteArray
  | 0, _, b => b
  | n + 1, s, b => fill n (s * 6364136223846793005 + 1442695040888963407) (b.push (s >>> 56).toUInt8)

def mask : Nat → ByteArray → ByteArray
  | 0, b => b
  | i + 1, b => mask i (b.set! i (b.get! i ^^^ i.toUInt8))

def hash (b : ByteArray) (i : Nat) (h : UInt64) : UInt64 :=
  if _ : i < b.size then hash b (i + 1) ((h ^^^ b[i].toUInt64) * 1099511628211) else h
termination_by b.size - i

def run (n : Nat) : String :=
  let b := mask n (fill n 1 (ByteArray.emptyWithCapacity n))
  s!"{b.size} {hash b 0 14695981039346656037}"

end Bytearray

def main (args : List String) : IO UInt32 := withSize args Bytearray.run
