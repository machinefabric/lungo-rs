module

-- Only the attributes are needed, while compiling: `LeanOracle` cannot link lungo's Lean library.
public meta import Lungo
/-! Functions that do next to nothing, so that a call of one costs what the call costs. -/
public section
namespace Boundary

/-- What Rust provides to these loops. -/
@[lungo_facility "bench.host"]
structure Host

structure Record where
  id : UInt64
  weight : Float
  name : String

instance : Inhabited Record := ⟨⟨0, 0, ""⟩⟩

@[extern "bench_host_scalar", lungo_operation Host]
opaque hostScalar (x : UInt64) : UInt64
@[extern "bench_host_structure", lungo_operation Host]
opaque hostStructure (r : Record) : Record
@[extern "bench_host_array", lungo_operation Host]
opaque hostArray (a : @& Array UInt64) (i : UInt64) : UInt64
@[extern "bench_host_bytes", lungo_operation Host]
opaque hostBytes (a : @& ByteArray) (i : UInt64) : UInt64

/-! Rust calls these. -/

@[noinline] def scalar (x : UInt64) : UInt64 := x * 3 + 1
@[noinline] def record (r : Record) : Record := { r with id := r.id * 3 + 1 }
/-- The array goes in only. -/
@[noinline] def arrayIn (a : Array UInt64) (i : UInt64) : UInt64 := a[i.toNat]! + i
/-- The array goes in and comes out. -/
@[noinline] def arrayInOut (a : Array UInt64) (i : UInt64) : Array UInt64 := a.set! i.toNat i
@[noinline] def bytesIn (a : ByteArray) (i : UInt64) : UInt64 := (a.get! i.toNat).toUInt64 + i

/-! Lean calls Rust `n` times from these, and Lean's own function in the first and third, which
is what the others' times hold besides the crossing. -/

def scalarLocal : Nat → UInt64 → UInt64
  | 0, x => x
  | n + 1, x => scalarLocal n (scalar x)
def scalarHost : Nat → UInt64 → UInt64
  | 0, x => x
  | n + 1, x => scalarHost n (hostScalar x)
def structureLocalLoop : Nat → Record → Record
  | 0, r => r
  | n + 1, r => structureLocalLoop n (record r)
def structureHostLoop : Nat → Record → Record
  | 0, r => r
  | n + 1, r => structureHostLoop n (hostStructure r)
def structureLocal (n : Nat) (x : UInt64) : UInt64 := (structureLocalLoop n ⟨x, 0.5, "a record's name"⟩).id
def structureHost (n : Nat) (x : UInt64) : UInt64 := (structureHostLoop n ⟨x, 0.5, "a record's name"⟩).id
def arrayHostLoop (a : Array UInt64) : Nat → UInt64 → UInt64
  | 0, x => x
  | n + 1, x => arrayHostLoop a n (hostArray a (x % 1000))
def arrayHost (size n : Nat) : UInt64 := arrayHostLoop ((Array.range size).map (·.toUInt64)) n 1
def bytesHostLoop (a : ByteArray) : Nat → UInt64 → UInt64
  | 0, x => x
  | n + 1, x => bytesHostLoop a n (hostBytes a (x % 1000))
def bytesHost (size n : Nat) : UInt64 := bytesHostLoop ⟨(Array.range size).map (·.toUInt8)⟩ n 1

end Boundary
