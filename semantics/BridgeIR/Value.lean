import Std.Data.HashMap
import Std.Data.TreeMap
import BridgeIR.Syntax

/-!
# Values, objects and the heap

The semantics runs Bridge IR on an explicit heap of reference-counted objects, laid out as
Lean's runtime (`lean.h`) lays them out on a 64-bit platform:

* a variable holds a pointer, a tagged scalar `box(n)`, or an unboxed scalar of its type;
* a constructor object has a tag, its object fields, and a scalar area of `8 * usize + ssize`
  bytes, addressed as `lean.h` addresses it: `uproj`/`uset` count words and `sproj`/`sset`
  count bytes from the start of the fields, so the scalar area starts at `8 * size`;
* every object has a reference count; `0` means persistent, never counted and never freed.

Freeing an object is not recursive: `decRef` frees one object and returns the decrements its
fields are owed, which the thread performs one per step before its next instruction, as
`lean_del` does with its explicit stack. A freed address is never allocated again, so an access
through a dangling pointer is detected instead of reading another object.
-/

namespace BridgeIR

/-- Why execution went wrong: the semantics has no rule for the state. -/
abbrev Fault := String

abbrev Addr := Nat

/-- What a variable holds. -/
inductive Val where
  /-- A pointer to a heap object. -/
  | ref (a : Addr)
  /-- A tagged scalar, `lean_box(n)`. -/
  | box (n : Nat)
  | u8 (v : UInt8)
  | u16 (v : UInt16)
  | u32 (v : UInt32)
  | u64 (v : UInt64)
  /-- A machine word; the semantics is that of a 64-bit platform. -/
  | usize (v : UInt64)
  | float (v : Float)
  | float32 (v : Float32)
  deriving Inhabited

namespace Val

/-- The value of an erased argument and of the `IO` world token. -/
def erased : Val := .box 0

def describe : Val → String
  | .ref a => s!"@{a}" | .box n => s!"box({n})" | .u8 v => s!"{v}:u8" | .u16 v => s!"{v}:u16"
  | .u32 v => s!"{v}:u32" | .u64 v => s!"{v}:u64" | .usize v => s!"{v}:usize"
  | .float v => s!"{v}:float" | .float32 v => s!"{v}:float32"

/-- Whether `v` is a value of the representation `ty`: an object type holds a pointer or a
tagged scalar, a scalar type its own scalars. -/
def hasType : Val → IrType → Bool
  | .ref _, t | .box _, t => t.isObject
  | .u8 _, .uint8 | .u16 _, .uint16 | .u32 _, .uint32 | .u64 _, .uint64 | .usize _, .usize
  | .float _, .float | .float32 _, .float32 => true
  | _, _ => false

end Val

/-- The largest natural number represented as a tagged scalar (`LEAN_MAX_SMALL_NAT`). -/
def maxSmallNat : Nat := 2 ^ 63 - 1

/-- The state of a thunk. -/
inductive ThunkState where
  | value (v : Val)
  /-- Not yet forced: the closure computing it. -/
  | closure (c : Val)
  /-- Being forced by some thread. -/
  | forcing
  deriving Inhabited

/-- The state of a task: computed, or not yet. -/
inductive TaskState where
  | done (v : Val)
  | pending
  deriving Inhabited

/-- The standard streams a handle can denote. -/
inductive StdStream where
  | stdin | stdout | stderr
  deriving DecidableEq, Inhabited

/-- A child process together with the standard-stream configuration it was spawned with. -/
structure ChildProcess where
  cfg : IO.Process.StdioConfig
  child : IO.Process.Child cfg

/-- Objects whose contents live outside the heap: the host resources of `IO`. -/
inductive External where
  | std (s : StdStream)
  | file (h : IO.FS.Handle)
  | child (c : ChildProcess)

instance : Inhabited External := ⟨.std .stdin⟩

/-- A heap object. -/
inductive Obj where
  | ctor (tag : Nat) (objs : Array Val) (scalars : ByteArray)
  /-- A closure of the declaration `fn` taking `arity` arguments, `fixed` of them given. -/
  | closure (fn : String) (arity : Nat) (fixed : Array Val)
  | array (elems : Array Val)
  | byteArray (data : ByteArray)
  | floatArray (data : FloatArray)
  | string (s : String)
  /-- A big number: a `Nat` above `maxSmallNat`, or an `Int` outside the 32-bit range. -/
  | mpz (i : Int)
  | thunk (st : ThunkState)
  | task (st : TaskState)
  /-- A promise and the task it resolves. -/
  | promise (task : Addr)
  /-- An `ST.Ref`; `none` while a thread has taken its value. -/
  | ref (v : Option Val)
  | external (e : External)
  deriving Inhabited

namespace Obj

def kind : Obj → String
  | .ctor .. => "constructor" | .closure .. => "closure" | .array _ => "array"
  | .byteArray _ => "byte array" | .floatArray _ => "float array" | .string _ => "string"
  | .mpz _ => "big number" | .thunk _ => "thunk" | .task _ => "task" | .promise _ => "promise"
  | .ref _ => "reference" | .external _ => "external object"

/-- The values an object owns a reference to. -/
def children : Obj → List Val
  | .ctor _ objs _ => objs.toList
  | .closure _ _ fixed => fixed.toList
  | .array es => es.toList
  | .thunk (.value v) | .thunk (.closure v) => [v]
  | .task (.done v) => [v]
  | .ref (some v) => [v]
  | .promise t => [.ref t]
  | _ => []

end Obj

/-- What a thread still owes the heap before its next instruction. -/
inductive Work where
  /-- Decrement the reference count of a value (a no-op on tagged scalars). -/
  | dec (v : Val)
  /-- Mark a value and everything it reaches persistent (`lean_mark_persistent`). -/
  | persist (v : Val)
  /-- A promise was freed: resolve its task with `none` if it is unresolved, then release it. -/
  | dropPromise (task : Addr)
  deriving Inhabited

/-- What freeing an object owes its fields. -/
def freeWork : Obj → List Work
  | .promise t => [.dropPromise t]
  | o => o.children.map .dec

structure Cell where
  obj : Obj
  /-- The reference count; `0` means persistent. -/
  rc : Nat
  deriving Inhabited

/-- The heap: a persistent map, so that a machine state is cheap to keep while its successor is
computed. -/
structure Heap where
  cells : Std.TreeMap Addr Cell := {}
  /-- The next address to allocate; addresses are never reused. -/
  next : Addr := 1
  deriving Inhabited

namespace Heap

def get (h : Heap) (a : Addr) : Except Fault Cell :=
  match h.cells[a]? with
  | some c => .ok c
  | none => .error s!"access to @{a}, which is freed or was never allocated"

def obj (h : Heap) (a : Addr) : Except Fault Obj := return (← h.get a).obj

/-- Allocates `o` with reference count one. -/
def alloc (h : Heap) (o : Obj) : Heap × Addr :=
  ({ h with cells := h.cells.insert h.next ⟨o, 1⟩, next := h.next + 1 }, h.next)

/-- Removes `a`'s cell from the heap, for updating its object in place. -/
def take (h : Heap) (a : Addr) : Except Fault (Cell × Heap) := do
  let c ← h.get a
  return (c, { h with cells := h.cells.erase a })

/-- Puts a cell back at `a`. -/
def put (h : Heap) (a : Addr) (c : Cell) : Heap := { h with cells := h.cells.insert a c }

/-- Replaces the object at `a`, keeping its reference count. -/
def setObj (h : Heap) (a : Addr) (o : Obj) : Except Fault Heap := do
  let (c, h) ← h.take a
  return h.put a { c with obj := o }

/-- Frees `a` without touching its fields (`lean_free_object`). -/
def free (h : Heap) (a : Addr) : Except Fault Heap := do
  let (_, h) ← h.take a
  return h

/-- `lean_inc_ref_n`: persistent objects are not counted. -/
def incRef (h : Heap) (a : Addr) (n : Nat) : Except Fault Heap := do
  let c ← h.get a
  if c.rc == 0 then return h
  return h.put a { c with rc := c.rc + n }

/-- `lean_dec_ref`: decrements the count of `a`; when it reaches zero the object is freed and
the decrements its fields are owed are returned. Persistent objects are not counted. -/
def decRef (h : Heap) (a : Addr) : Except Fault (Heap × List Work) := do
  let c ← h.get a
  if c.rc == 0 then return (h, [])
  if c.rc == 1 then
    return ({ h with cells := h.cells.erase a }, freeWork c.obj)
  return (h.put a { c with rc := c.rc - 1 }, [])

/-- `lean_is_exclusive`: counted, and referenced once. -/
def isExclusive (h : Heap) (a : Addr) : Except Fault Bool := do
  return (← h.get a).rc == 1

end Heap

/-! ## Scalars in the constructor scalar area, little-endian -/

def readLE (b : ByteArray) (off n : Nat) : Except Fault Nat := do
  if off + n > b.size then
    throw s!"read of {n} bytes at scalar offset {off} outside a scalar area of {b.size} bytes"
  let mut v := 0
  for i in [0:n] do
    v := v + (b.get! (off + i)).toNat * 256 ^ i
  return v

def writeLE (b : ByteArray) (off n v : Nat) : Except Fault ByteArray := do
  if off + n > b.size then
    throw s!"write of {n} bytes at scalar offset {off} outside a scalar area of {b.size} bytes"
  let mut b := b
  for i in [0:n] do
    b := b.set! (off + i) (UInt8.ofNat (v / 256 ^ i % 256))
  return b

/-- The width in bytes of a scalar type stored in a constructor's scalar area. -/
def scalarWidth : IrType → Option Nat
  | .uint8 => some 1 | .uint16 => some 2 | .uint32 => some 4 | .float32 => some 4
  | .uint64 | .usize | .float => some 8
  | _ => none

/-- The bits of a scalar value of type `ty`. -/
def scalarBits : Val → IrType → Except Fault Nat
  | .u8 v, .uint8 => pure v.toNat
  | .u16 v, .uint16 => pure v.toNat
  | .u32 v, .uint32 => pure v.toNat
  | .u64 v, .uint64 => pure v.toNat
  | .usize v, .usize => pure v.toNat
  | .float v, .float => pure v.toBits.toNat
  | .float32 v, .float32 => pure v.toBits.toNat
  | v, ty => throw s!"{v.describe} is not a value of type {ty.name}"

/-- The scalar value of type `ty` with the given bits. -/
def ofScalarBits (ty : IrType) (bits : Nat) : Except Fault Val :=
  match ty with
  | .uint8 => pure (.u8 (UInt8.ofNat bits))
  | .uint16 => pure (.u16 (UInt16.ofNat bits))
  | .uint32 => pure (.u32 (UInt32.ofNat bits))
  | .uint64 => pure (.u64 (UInt64.ofNat bits))
  | .usize => pure (.usize (UInt64.ofNat bits))
  | .float => pure (.float (Float.ofBits (UInt64.ofNat bits)))
  | .float32 => pure (.float32 (Float32.ofBits (UInt32.ofNat bits)))
  | ty => throw s!"{ty.name} is not a scalar type"

end BridgeIR
