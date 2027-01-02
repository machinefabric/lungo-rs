import BridgeIR.Step
import Std.Time.Zoned.Database.Windows

/-!
# The runtime primitives

The semantics of an `@[extern]` call is that of the primitive implementing its symbol in Lean's
runtime. The interpreter answers each call by running the very Lean function that declares the
symbol: `lean_nat_add` is answered by `Nat.add`, `lean_float_to_string` by `Float.toString`,
`lean_io_prim_handle_put_str` by `IO.FS.Handle.putStr`. Compiled by Lean, those run Lean's own
runtime, so the primitives the semantics uses are Lean's, not a second implementation of them.

What the primitives do to the heap is modelled here: reading their arguments out of it,
allocating their results in it, and keeping reference counts as `lean.h` keeps them (an array
updated in place when exclusive and copied otherwise; borrowed elements read without a count).
Primitives over tasks, thunks and closures push frames on the calling thread instead of calling
back into the interpreter. A primitive that must wait — for a task, a thunk another thread is
forcing, or a reference another thread has taken — answers `none`, and the thread calls it again
once others have run.

The table covers the primitives the conformance programs reach; a call of any other symbol is an
error naming it.
-/

namespace BridgeIR

structure PrimCtx where
  P : Program
  call : ExtCall

abbrev PrimM := ReaderT PrimCtx (StateT Machine (ExceptT Fault IO))

/-- A primitive's answer, or `none` to be called again later. -/
abbrev Prim := List Val → PrimM (Option Outcome)

namespace PrimM

def lift (x : Except Fault α) : PrimM α :=
  match x with
  | .ok a => pure a
  | .error e => throw e

def fail (msg : String) : PrimM α := do throw s!"{(← read).call.symbol}: {msg}"

def heap : PrimM Heap := return (← get).heap

def setHeap (h : Heap) : PrimM Unit := modify fun m => { m with heap := h }

/-- Updates the heap with `f`, the machine letting go of the heap meanwhile, so that `f` updates
it in place. -/
def withHeap (f : Heap → Except Fault (α × Heap)) : PrimM α := do
  let h ← modifyGet fun m => (m.heap, { m with heap := {} })
  match f h with
  | .ok (a, h) => setHeap h; return a
  | .error e => throw e

def alloc (o : Obj) : PrimM Val := do
  let a ← withHeap fun h => let (h, a) := h.alloc o; .ok (a, h)
  return .ref a

def obj (v : Val) : PrimM (Addr × Obj) := do
  let .ref a := v | fail s!"{v.describe} is not an object"
  return (a, ← lift ((← heap).obj a))

def inc (v : Val) : PrimM Unit := withHeap fun h => return ((), ← incVal h v)

/-- Releases `v` before the calling thread's next instruction. -/
def dec (v : Val) : PrimM Unit := do
  let i := (← read).call.thread
  let m ← get
  let t ← lift (m.thread i)
  set (m.setThread i { t with work := .dec v :: t.work })

def nat (v : Val) : PrimM Nat := do lift (natOf (← heap) v)
def int (v : Val) : PrimM Int := do lift (intOf (← heap) v)

def mkNat (n : Nat) : PrimM Val := do
  let v ← withHeap fun h => let (h, v) := natVal h n; .ok (v, h)
  return v

def mkInt (i : Int) : PrimM Val := do
  let v ← withHeap fun h => let (h, v) := intVal h i; .ok (v, h)
  return v

def str (v : Val) : PrimM String := do
  match ← obj v with
  | (_, .string s) => return s
  | (a, o) => fail s!"@{a} is a {o.kind}, not a string"

def mkStr (s : String) : PrimM Val := alloc (.string s)

def bytes (v : Val) : PrimM ByteArray := do
  match ← obj v with
  | (_, .byteArray b) => return b
  | (a, o) => fail s!"@{a} is a {o.kind}, not a byte array"

def floats (v : Val) : PrimM FloatArray := do
  match ← obj v with
  | (_, .floatArray b) => return b
  | (a, o) => fail s!"@{a} is a {o.kind}, not a float array"

def elems (v : Val) : PrimM (Array Val) := do
  match ← obj v with
  | (_, .array es) => return es
  | (a, o) => fail s!"@{a} is a {o.kind}, not an array"

def ctor (v : Val) : PrimM (Nat × Array Val × ByteArray) := do
  match v with
  | .box n => return (n, #[], .empty)
  | _ =>
    match ← obj v with
    | (_, .ctor tag objs sc) => return (tag, objs, sc)
    | (a, o) => fail s!"@{a} is a {o.kind}, not a constructor object"

def mkObj (tag : Nat) (objs : Array Val) (sc : ByteArray := .empty) : PrimM Val :=
  alloc (.ctor tag objs sc)

/-- A `Float` where a value of any type is expected: an object that holds its bits. -/
def mkBoxedFloat (x : Float) : PrimM Val := do
  mkObj 0 #[] (← lift (writeLE (ByteArray.mk (Array.replicate 8 0)) 0 8 x.toBits.toNat))

def u8 : Val → PrimM UInt8 | .u8 v => pure v | v => fail s!"{v.describe} is not a u8"
def u16 : Val → PrimM UInt16 | .u16 v => pure v | v => fail s!"{v.describe} is not a u16"
def u32 : Val → PrimM UInt32 | .u32 v => pure v | v => fail s!"{v.describe} is not a u32"
def u64 : Val → PrimM UInt64 | .u64 v => pure v | v => fail s!"{v.describe} is not a u64"
def usize : Val → PrimM UInt64 | .usize v => pure v | v => fail s!"{v.describe} is not a usize"
def float : Val → PrimM Float | .float v => pure v | v => fail s!"{v.describe} is not a float"
def float32 : Val → PrimM Float32 | .float32 v => pure v | v => fail s!"{v.describe} is not a float32"

def bool (b : Bool) : Val := .u8 (if b then 1 else 0)

def char (v : Val) : PrimM Char := do
  let c ← u32 v
  if h : c.toNat.isValidChar then return ⟨c, by simpa [UInt32.isValidChar] using h⟩
  fail s!"{c} is not a Unicode scalar value"

def ret (v : Val) : PrimM (Option Outcome) := pure (some { ret := some v })

/-- An `IO` success result. -/
def ok (v : Val) : PrimM (Option Outcome) := do ret (← mkObj 0 #[v])

/-- `Option`. -/
def none' : Val := .box 0
def some' (v : Val) : PrimM Val := mkObj 1 #[v]

/-- The elements of a Lean list. -/
partial def listVals (v : Val) : PrimM (List Val) := do
  match v with
  | .box 0 => return []
  | _ =>
    let (tag, objs, _) ← ctor v
    match tag, objs.toList with
    | 1, [hd, tl] => return hd :: (← listVals tl)
    | _, _ => fail s!"{v.describe} is not a list"

/-- A Lean list of `vs`. -/
def mkList (vs : List Val) : PrimM Val :=
  vs.foldrM (fun v tl => mkObj 1 #[v, tl]) (.box 0)

/-- The object of `v` to update in place: when `v` is exclusive, its own object, taken out of
the heap until `store` puts it back at `v`'s address; otherwise a copy, its fields retained and
`v` released, which `store` allocates. -/
def exclusive (v : Val) : PrimM (Option Addr × Obj) := do
  let .ref a := v | fail s!"{v.describe} is not an object"
  let c ← lift ((← heap).get a)
  if c.rc == 1 then
    let c ← withHeap fun h => h.take a
    return (some a, c.obj)
  for child in c.obj.children do inc child
  dec v
  return (none, c.obj)

/-- Replaces the object at `a`, keeping its reference count. -/
def replaceObj (a : Addr) (o : Obj) : PrimM Unit := withHeap fun h => return ((), ← h.setObj a o)

def store (a : Option Addr) (o : Obj) : PrimM Val := do
  match a with
  | some a =>
    withHeap fun h => .ok ((), h.put a ⟨o, 1⟩)
    return .ref a
  | none => alloc o

/-- Runs a host `IO` action, returning its error as a value. -/
def host (act : IO α) : PrimM (Except IO.Error α) := liftM (m := IO) act.toBaseIO

/-- Frames building the program's `IO.Error` for the host error `e` with the constructors Lean
exports for its runtime, then wrapping it into an `IO` error result: the error a primitive
returns. -/
def ioError (e : IO.Error) : PrimM (Option Outcome) := do
  let opt (f : Option String) : PrimM (Option Val) := f.mapM mkStr
  let (sym, args) ← match e with
    | .userError msg => pure ("lean_mk_io_user_error", [← mkStr msg])
    | .unexpectedEof => pure ("lean_mk_io_error_eof", [.box 0])
    | .alreadyExists f c d => fileOrNot "already_exists" (← opt f) c d
    | .otherError c d => code "other_error" c d
    | .resourceBusy c d => code "resource_busy" c d
    | .resourceVanished c d => code "resource_vanished" c d
    | .unsupportedOperation c d => code "unsupported_operation" c d
    | .hardwareFault c d => code "hardware_fault" c d
    | .unsatisfiedConstraints c d => code "unsatisfied_constraints" c d
    | .illegalOperation c d => code "illegal_operation" c d
    | .protocolError c d => code "protocol_error" c d
    | .timeExpired c d => code "time_expired" c d
    | .interrupted f c d => pure ("lean_mk_io_error_interrupted", [← mkStr f, .u32 c, ← mkStr d])
    | .noFileOrDirectory f c d => pure ("lean_mk_io_error_no_file_or_directory", [← mkStr f, .u32 c, ← mkStr d])
    | .invalidArgument f c d => fileOrNot "invalid_argument" (← opt f) c d
    | .permissionDenied f c d => fileOrNot "permission_denied" (← opt f) c d
    | .resourceExhausted f c d => fileOrNot "resource_exhausted" (← opt f) c d
    | .inappropriateType f c d => fileOrNot "inappropriate_type" (← opt f) c d
    | .noSuchThing f c d => fileOrNot "no_such_thing" (← opt f) c d
  let fs ← lift (callExport (← read).P sym args)
  return some { frames := fs ++ [.ioError] }
where
  code (kind : String) (c : UInt32) (d : String) : PrimM (String × List Val) := do
    return (s!"lean_mk_io_error_{kind}", [.u32 c, ← mkStr d])
  fileOrNot (kind : String) (f : Option Val) (c : UInt32) (d : String) : PrimM (String × List Val) := do
    match f with
    | some f => return (s!"lean_mk_io_error_{kind}_file", [f, .u32 c, ← mkStr d])
    | none => return (s!"lean_mk_io_error_{kind}", [.u32 c, ← mkStr d])

/-- Runs a host `IO` action and returns its result as an `IO` result, through `k`. -/
def io (act : IO α) (k : α → PrimM Val) : PrimM (Option Outcome) := do
  match ← host act with
  | .ok a => ok (← k a)
  | .error e => ioError e

/-- The thread the call runs on, which a new task's thread follows. -/
def spawnThread (stack : List Frame) (ret : Option Val) : PrimM Unit :=
  modify fun m => { m with threads := m.threads.push { stack, ret } }

def newTask : PrimM Addr := do
  let .ref a ← alloc (.task .pending) | unreachable!
  -- One reference for the caller, one for the thread computing it.
  withHeap fun h => return ((), ← h.incRef a 1)
  return a

end PrimM

open PrimM

def arity (n : Nat) : Prim := fun args => fail s!"expects {n} arguments, given {args.length}"

def natBin (f : Nat → Nat → Nat) : Prim
  | [a, b] => do ret (← mkNat (f (← nat a) (← nat b)))
  | as => arity 2 as

def natPred (f : Nat → Nat → Bool) : Prim
  | [a, b] => do ret (bool (f (← nat a) (← nat b)))
  | as => arity 2 as

def intBin (f : Int → Int → Int) : Prim
  | [a, b] => do ret (← mkInt (f (← int a) (← int b)))
  | as => arity 2 as

def intPred (f : Int → Int → Bool) : Prim
  | [a, b] => do ret (bool (f (← int a) (← int b)))
  | as => arity 2 as

def unary (f : Val → PrimM Val) : Prim
  | [a] => do ret (← f a)
  | as => arity 1 as

def binary (f : Val → Val → PrimM Val) : Prim
  | [a, b] => do ret (← f a b)
  | as => arity 2 as

def floatUn (f : Float → Float) : Prim := unary fun a => return .float (f (← float a))
def floatBin (f : Float → Float → Float) : Prim := binary fun a b => return .float (f (← float a) (← float b))

def i8 (v : Val) : PrimM Int8 := return Int8.ofUInt8 (← u8 v)
def i16 (v : Val) : PrimM Int16 := return Int16.ofUInt16 (← u16 v)
def i32 (v : Val) : PrimM Int32 := return Int32.ofUInt32 (← u32 v)
def i64 (v : Val) : PrimM Int64 := return Int64.ofUInt64 (← u64 v)

/-- `lean_ptr_addr`: an address, as the word a pointer or tagged scalar is. -/
def ptrAddr : Val → UInt64
  | .ref a => UInt64.ofNat (8 * a)
  | .box n => UInt64.ofNat (2 * n + 1)
  | _ => 0

/-- Structural equality of two `Lean.Name`s (`lean_name_eq`). -/
partial def nameEq (a b : Val) : PrimM Bool := do
  match a, b with
  | .box x, .box y => return x == y
  | .box _, _ | _, .box _ => return false
  | _, _ =>
    let (ta, fa, _) ← ctor a
    let (tb, fb, _) ← ctor b
    if ta != tb then return false
    match fa.toList, fb.toList with
    | [pa, xa], [pb, xb] =>
      let same ← if ta == 1 then pure ((← str xa) == (← str xb)) else pure ((← nat xa) == (← nat xb))
      if !same then return false
      nameEq pa pb
    | _, _ => fail "malformed name"

/-! ## Arrays -/

def arrayPrims : List (String × Prim) := [
  ("lean_mk_empty_array_with_capacity", unary fun _ => alloc (.array #[])),
  ("lean_array_mk", fun
    | [l] => do
      let vs ← listVals l
      for v in vs do inc v
      ret (← alloc (.array vs.toArray))
    | as => arity 1 as),
  ("lean_array_to_list", fun
    | [a] => do
      let es ← elems a
      for v in es do inc v
      ret (← mkList es.toList)
    | as => arity 1 as),
  ("lean_array_get_size", unary fun a => do mkNat (← elems a).size),
  ("lean_array_size", unary fun a => do return .usize (UInt64.ofNat (← elems a).size)),
  ("lean_array_fget", binary fun a i => do
    let some v := (← elems a)[← nat i]? | fail "index out of bounds"
    inc v; return v),
  ("lean_array_fget_borrowed", binary fun a i => do
    let some v := (← elems a)[← nat i]? | fail "index out of bounds"
    return v),
  ("lean_array_uget", binary fun a i => do
    let some v := (← elems a)[(← usize i).toNat]? | fail "index out of bounds"
    inc v; return v),
  ("lean_array_uget_borrowed", binary fun a i => do
    let some v := (← elems a)[(← usize i).toNat]? | fail "index out of bounds"
    return v),
  ("lean_array_get", get (borrowed := false)),
  ("lean_array_get_borrowed", get (borrowed := true)),
  ("lean_array_fset", fun
    | [a, i, v] => do update a (← nat i) v false
    | as => arity 3 as),
  ("lean_array_set", fun
    | [a, i, v] => do update a (← nat i) v true
    | as => arity 3 as),
  ("lean_array_uset", fun
    | [a, i, v] => do update a (← usize i).toNat v false
    | as => arity 3 as),
  ("lean_array_push", fun
    | [a, v] => do
      let (addr, o) ← exclusive a
      let .array es := o | fail "not an array"
      return some { ret := some (← store addr (.array (es.push v))), consumed := [0, 1] }
    | as => arity 2 as),
  ("lean_array_pop", fun
    | [a] => do
      let (addr, o) ← exclusive a
      let .array es := o | fail "not an array"
      if let some last := es.back? then dec last
      return some { ret := some (← store addr (.array es.pop)), consumed := [0] }
    | as => arity 1 as),
  ("lean_array_fswap", fun
    | [a, i, j] => do swap a (← nat i) (← nat j) false
    | as => arity 3 as),
  ("lean_array_swap", fun
    | [a, i, j] => do swap a (← nat i) (← nat j) true
    | as => arity 3 as),
  ("lean_mk_array", fun
    | [n, v] => do
      let n ← nat n
      -- The array holds `n` references to `v`, one of them the argument's.
      if n == 0 then dec v else for _ in [1:n] do inc v
      return some { ret := some (← alloc (.array (Array.replicate n v))), consumed := [1] }
    | as => arity 2 as),
  ("lean_array_propagate_mark", fun
    | [_, b] => return some { ret := some b, consumed := [1] }
    | as => arity 2 as)
]
where
  get (borrowed : Bool) : Prim
    | [dflt, a, i] => do
      let es ← elems a
      match i with
      | .box k =>
        if h : k < es.size then
          let v := es[k]
          if !borrowed then inc v
          return ← ret v
      | _ => pure ()
      inc dflt
      panicWith dflt "Error: index out of bounds"
    | as => arity 3 as
  update (a : Val) (i : Nat) (v : Val) (checked : Bool) : PrimM (Option Outcome) := do
    let es ← elems a
    if i ≥ es.size then
      if checked then
        -- `lean_array_set_panic`: the value is released and the array returned as it is.
        dec v
        let some out ← panicWith a "Error: index out of bounds" | unreachable!
        return some { out with consumed := [0, 2] }
      fail "index out of bounds"
    let (addr, o) ← exclusive a
    let .array es := o | fail "not an array"
    dec es[i]!
    return some { ret := some (← store addr (.array (es.set! i v))), consumed := [0, 2] }
  swap (a : Val) (i j : Nat) (checked : Bool) : PrimM (Option Outcome) := do
    let es ← elems a
    if i ≥ es.size || j ≥ es.size then
      if checked then return some { ret := some a, consumed := [0] }
      fail "index out of bounds"
    let (addr, o) ← exclusive a
    let .array es := o | fail "not an array"
    return some { ret := some (← store addr (.array (es.swapIfInBounds i j))), consumed := [0] }
  /-- `lean_panic_fn`: reports `msg` and returns `dflt` (owned). -/
  panicWith (dflt : Val) (msg : String) : PrimM (Option Outcome) := do
    panicFrames dflt (← mkStr msg)
  panicFrames (dflt msg : Val) : PrimM (Option Outcome) := do
    checkPanicSettings
    let fs ← lift (callExport (← read).P "lean_io_eprintln" [msg])
    return some { frames := fs ++ [.replace dflt] }
  checkPanicSettings : PrimM Unit := do
    if (← IO.getEnv "LEAN_ABORT_ON_PANIC").isSome then
      fail "LEAN_ABORT_ON_PANIC aborts the process at a panic, which the semantics does not model"
    if (← IO.getEnv "LEAN_BACKTRACE") != some "0" then
      fail "a panic prints a backtrace of the native stack unless LEAN_BACKTRACE=0; the semantics has no native stack"

/-! ## Byte and float arrays -/

def scalarArrayPrims : List (String × Prim) := [
  ("lean_mk_empty_byte_array", unary fun _ => alloc (.byteArray .empty)),
  ("lean_byte_array_size", unary fun a => do mkNat (← bytes a).size),
  ("lean_byte_array_get", binary fun a i => do
    let b ← bytes a
    let i ← nat i
    if h : i < b.size then return .u8 b[i] else fail "index out of bounds"),
  ("lean_byte_array_set", fun
    | [a, i, v] => do
      let i ← nat i
      let v ← u8 v
      let (addr, o) ← exclusive a
      let .byteArray b := o | fail "not a byte array"
      if i ≥ b.size then fail "index out of bounds"
      return some { ret := some (← store addr (.byteArray (b.set! i v))), consumed := [0] }
    | as => arity 3 as),
  ("lean_byte_array_push", fun
    | [a, v] => do
      let v ← u8 v
      let (addr, o) ← exclusive a
      let .byteArray b := o | fail "not a byte array"
      return some { ret := some (← store addr (.byteArray (b.push v))), consumed := [0] }
    | as => arity 2 as),
  ("lean_byte_array_mk", unary fun a => do
    let es ← elems a
    let bs ← es.mapM fun | .box n => pure (UInt8.ofNat n) | v => fail s!"{v.describe} is not a boxed UInt8"
    alloc (.byteArray ⟨bs⟩)),
  ("lean_byte_array_data", unary fun a => do
    alloc (.array ((← bytes a).data.map fun b => .box b.toNat))),
  ("lean_byte_array_copy_slice", fun
    | [src, srcOff, dest, destOff, len, exact] => do
      let s ← bytes src
      let r := s.copySlice (← nat srcOff) (← bytes dest) (← nat destOff) (← nat len) ((← u8 exact) != 0)
      ret (← alloc (.byteArray r))
    | as => arity 6 as),
  ("lean_string_validate_utf8", unary fun a => do return bool (← bytes a).validateUTF8),
  ("lean_string_from_utf8_unchecked", unary fun a => do
    let b ← bytes a
    match String.fromUTF8? b with
    | some s => mkStr s
    | none => fail "the bytes are not UTF-8"),
  ("lean_float_array_mk", unary fun a => do
    let es ← elems a
    let fs ← es.mapM fun v => do
      let (_, objs, sc) ← ctor v
      if !objs.isEmpty then fail "a boxed Float has no object fields"
      return Float.ofBits (UInt64.ofNat (← lift (readLE sc 0 8)))
    alloc (.floatArray ⟨fs⟩)),
  ("lean_float_array_data", unary fun a => do
    alloc (.array (← (← floats a).data.mapM mkBoxedFloat))),
  ("lean_float_array_size", unary fun a => do mkNat (← floats a).size),
  ("lean_float_array_fget", binary fun a i => do
    let fs ← floats a
    let i ← nat i
    if h : i < fs.size then return .float fs[i] else fail "index out of bounds"),
  ("lean_float_array_get", binary fun a i => do
    let fs ← floats a
    return .float (fs.get! (← nat i))),
  ("lean_float_array_push", fun
    | [a, v] => do
      let v ← float v
      let (addr, o) ← exclusive a
      let .floatArray b := o | fail "not a float array"
      return some { ret := some (← store addr (.floatArray (b.push v))), consumed := [0] }
    | as => arity 2 as)
]

/-! ## Numbers -/

def numberPrims : List (String × Prim) := [
  ("lean_nat_add", natBin Nat.add), ("lean_nat_sub", natBin Nat.sub), ("lean_nat_mul", natBin Nat.mul),
  ("lean_nat_div", natBin Nat.div), ("lean_nat_mod", natBin Nat.mod), ("lean_nat_pow", natBin Nat.pow),
  ("lean_nat_div_exact", binary fun a b => do
    let (a, b) := (← nat a, ← nat b)
    if h : b ∣ a then mkNat (Nat.divExact a b h) else fail "the divisor does not divide the dividend"),
  ("lean_nat_gcd", natBin Nat.gcd), ("lean_nat_land", natBin Nat.land), ("lean_nat_lor", natBin Nat.lor),
  ("lean_nat_lxor", natBin Nat.xor), ("lean_nat_shiftl", natBin Nat.shiftLeft),
  ("lean_nat_shiftr", natBin Nat.shiftRight),
  ("lean_nat_log2", unary fun a => do mkNat (Nat.log2 (← nat a))),
  ("lean_nat_pred", unary fun a => do mkNat (Nat.pred (← nat a))),
  ("lean_nat_dec_eq", natPred (· == ·)), ("lean_nat_dec_lt", natPred (· < ·)),
  ("lean_nat_dec_le", natPred (· ≤ ·)),
  ("lean_nat_to_int", unary fun a => do mkInt (Int.ofNat (← nat a))),
  ("lean_nat_abs", unary fun a => do mkNat (Int.natAbs (← int a))),
  ("lean_int_add", intBin Int.add), ("lean_int_sub", intBin Int.sub), ("lean_int_mul", intBin Int.mul),
  ("lean_int_div", intBin Int.tdiv), ("lean_int_mod", intBin Int.tmod),
  ("lean_int_div_exact", binary fun a b => do
    let (a, b) := (← int a, ← int b)
    if h : b ∣ a then mkInt (Int.divExact a b h) else fail "the divisor does not divide the dividend"),
  ("lean_int_ediv", intBin Int.ediv), ("lean_int_emod", intBin Int.emod),
  ("lean_int_neg", unary fun a => do mkInt (Int.neg (← int a))),
  ("lean_int_neg_succ_of_nat", unary fun a => do mkInt (Int.negSucc (← nat a))),
  ("lean_int_dec_eq", intPred (· == ·)), ("lean_int_dec_lt", intPred (· < ·)),
  ("lean_int_dec_le", intPred (· ≤ ·)),
  ("lean_int_dec_nonneg", unary fun a => do return bool (Int.decNonneg (← int a)).decide),
  ("lean_uint8_dec_eq", binary fun a b => do return bool ((← u8 a) == (← u8 b))),
  ("lean_uint8_land", binary fun a b => do return .u8 ((← u8 a) &&& (← u8 b))),
  ("lean_uint8_mod", binary fun a b => do return .u8 ((← u8 a) % (← u8 b))),
  ("lean_uint8_complement", unary fun a => do return .u8 (~~~(← u8 a))),
  ("lean_uint8_of_nat", unary fun a => do return .u8 (UInt8.ofNat (← nat a))),
  ("lean_uint8_to_nat", unary fun a => do mkNat (← u8 a).toNat),
  ("lean_uint8_to_uint64", unary fun a => do return .u64 (← u8 a).toUInt64),
  ("lean_uint16_add", binary fun a b => do return .u16 ((← u16 a) + (← u16 b))),
  ("lean_uint16_log2", unary fun a => do return .u16 (UInt16.log2 (← u16 a))),
  ("lean_uint16_of_nat", unary fun a => do return .u16 (UInt16.ofNat (← nat a))),
  ("lean_uint16_to_nat", unary fun a => do mkNat (← u16 a).toNat),
  ("lean_uint16_to_uint8", unary fun a => do return .u8 (← u16 a).toUInt8),
  ("lean_uint32_add", binary fun a b => do return .u32 ((← u32 a) + (← u32 b))),
  ("lean_uint32_dec_eq", binary fun a b => do return bool ((← u32 a) == (← u32 b))),
  ("lean_uint32_dec_le", binary fun a b => do return bool ((← u32 a) ≤ (← u32 b))),
  ("lean_uint32_of_nat", unary fun a => do return .u32 (UInt32.ofNat (← nat a))),
  ("lean_uint32_of_nat_mk", unary fun a => do return .u32 (UInt32.ofNat (← nat a))),
  ("lean_uint32_to_nat", unary fun a => do mkNat (← u32 a).toNat),
  ("lean_uint32_to_uint64", unary fun a => do return .u64 (← u32 a).toUInt64),
  ("lean_uint64_dec_eq", binary fun a b => do return bool ((← u64 a) == (← u64 b))),
  ("lean_uint64_mul", binary fun a b => do return .u64 ((← u64 a) * (← u64 b))),
  ("lean_uint64_add", binary fun a b => do return .u64 ((← u64 a) + (← u64 b))),
  ("lean_uint64_lor", binary fun a b => do return .u64 ((← u64 a) ||| (← u64 b))),
  ("lean_uint64_xor", binary fun a b => do return .u64 ((← u64 a) ^^^ (← u64 b))),
  ("lean_uint64_shift_left", binary fun a b => do return .u64 ((← u64 a) <<< (← u64 b))),
  ("lean_uint64_shift_right", binary fun a b => do return .u64 ((← u64 a) >>> (← u64 b))),
  ("lean_uint64_mix_hash", binary fun a b => do return .u64 (mixHash (← u64 a) (← u64 b))),
  ("lean_uint64_of_nat", unary fun a => do return .u64 (UInt64.ofNat (← nat a))),
  ("lean_uint64_of_nat_mk", unary fun a => do return .u64 (UInt64.ofNat (← nat a))),
  ("lean_uint64_to_nat", unary fun a => do mkNat (← u64 a).toNat),
  ("lean_uint64_to_usize", unary fun a => do return .usize (← u64 a)),
  ("lean_uint64_to_float", unary fun a => do return .float (← u64 a).toFloat),
  ("lean_uint64_to_float32", unary fun a => do return .float32 (← u64 a).toFloat32),
  ("lean_usize_add", binary fun a b => do return .usize ((← usize a) + (← usize b))),
  ("lean_usize_sub", binary fun a b => do return .usize ((← usize a) - (← usize b))),
  ("lean_usize_mul", binary fun a b => do return .usize ((← usize a) * (← usize b))),
  ("lean_usize_land", binary fun a b => do return .usize ((← usize a) &&& (← usize b))),
  ("lean_usize_dec_eq", binary fun a b => do return bool ((← usize a) == (← usize b))),
  ("lean_usize_dec_lt", binary fun a b => do return bool ((← usize a) < (← usize b))),
  ("lean_usize_of_nat", unary fun a => do return .usize (UInt64.ofNat (← nat a))),
  ("lean_usize_to_nat", unary fun a => do mkNat (← usize a).toNat),
  ("lean_string_of_usize", unary fun a => do mkStr (toString (← usize a).toNat)),
  ("lean_int8_add", binary fun a b => do return .u8 ((← i8 a) + (← i8 b)).toUInt8),
  ("lean_int8_sub", binary fun a b => do return .u8 ((← i8 a) - (← i8 b)).toUInt8),
  ("lean_int8_div", binary fun a b => do return .u8 ((← i8 a) / (← i8 b)).toUInt8),
  ("lean_int8_mod", binary fun a b => do return .u8 ((← i8 a) % (← i8 b)).toUInt8),
  ("lean_int8_neg", unary fun a => do return .u8 (-(← i8 a)).toUInt8),
  ("lean_int8_of_nat", unary fun a => do return .u8 (Int8.ofNat (← nat a)).toUInt8),
  ("lean_int8_of_int", unary fun a => do return .u8 (Int8.ofInt (← int a)).toUInt8),
  ("lean_int8_to_int", unary fun a => do mkInt (← i8 a).toInt),
  ("lean_int16_of_int", unary fun a => do return .u16 (Int16.ofInt (← int a)).toUInt16),
  ("lean_int16_of_nat", unary fun a => do return .u16 (Int16.ofNat (← nat a)).toUInt16),
  ("lean_int16_to_int", unary fun a => do mkInt (← i16 a).toInt),
  ("lean_int32_of_int", unary fun a => do return .u32 (Int32.ofInt (← int a)).toUInt32),
  ("lean_int32_of_nat", unary fun a => do return .u32 (Int32.ofNat (← nat a)).toUInt32),
  ("lean_int32_to_int", unary fun a => do mkInt (← i32 a).toInt),
  ("lean_int64_sub", binary fun a b => do return .u64 ((← i64 a) - (← i64 b)).toUInt64),
  ("lean_int64_div", binary fun a b => do return .u64 ((← i64 a) / (← i64 b)).toUInt64),
  ("lean_int64_mod", binary fun a b => do return .u64 ((← i64 a) % (← i64 b)).toUInt64),
  ("lean_int64_neg", unary fun a => do return .u64 (-(← i64 a)).toUInt64),
  ("lean_int64_shift_right", binary fun a b => do return .u64 ((← i64 a) >>> (← i64 b)).toUInt64),
  ("lean_int64_of_nat", unary fun a => do return .u64 (Int64.ofNat (← nat a)).toUInt64),
  ("lean_int64_of_int", unary fun a => do return .u64 (Int64.ofInt (← int a)).toUInt64),
  ("lean_int64_to_int_sint", unary fun a => do mkInt (← i64 a).toInt),
  ("lean_isize_of_nat", unary fun a => do return .usize (Int64.ofNat (← nat a)).toUInt64),
  ("lean_isize_of_int", unary fun a => do return .usize (Int64.ofInt (← int a)).toUInt64),
  ("lean_isize_to_int", unary fun a => do mkInt (Int64.ofUInt64 (← usize a)).toInt),
  ("lean_float_add", floatBin Float.add), ("lean_float_mul", floatBin Float.mul),
  ("lean_float_div", floatBin Float.div), ("lean_float_negate", floatUn Float.neg),
  ("atan", floatUn Float.atan), ("atan2", floatBin Float.atan2), ("cbrt", floatUn Float.cbrt),
  ("ceil", floatUn Float.ceil), ("cos", floatUn Float.cos), ("exp", floatUn Float.exp),
  ("fabs", floatUn Float.abs), ("floor", floatUn Float.floor), ("log", floatUn Float.log),
  ("log10", floatUn Float.log10), ("log2", floatUn Float.log2), ("pow", floatBin Float.pow),
  ("round", floatUn Float.round), ("sin", floatUn Float.sin), ("sqrt", floatUn Float.sqrt),
  ("tan", floatUn Float.tan),
  ("lean_float_beq", binary fun a b => do return bool (Float.beq (← float a) (← float b))),
  ("lean_float_decLt", binary fun a b => do return bool ((← float a) < (← float b))),
  ("lean_float_isnan", unary fun a => do return bool (← float a).isNaN),
  ("lean_float_isinf", unary fun a => do return bool (← float a).isInf),
  ("lean_float_isfinite", unary fun a => do return bool (← float a).isFinite),
  ("lean_float_to_bits", unary fun a => do return .u64 (← float a).toBits),
  ("lean_float_of_bits", unary fun a => do return .float (Float.ofBits (← u64 a))),
  ("lean_float_to_string", unary fun a => do mkStr (← float a).toString),
  ("lean_float_to_uint8", unary fun a => do return .u8 (← float a).toUInt8),
  ("lean_float_to_uint64", unary fun a => do return .u64 (← float a).toUInt64),
  ("lean_float_to_usize", unary fun a => do return .usize (← float a).toUSize.toUInt64),
  ("lean_float_to_int64", unary fun a => do return .u64 (← float a).toInt64.toUInt64),
  ("lean_float_to_float32", unary fun a => do return .float32 (← float a).toFloat32),
  ("lean_float_scaleb", binary fun a b => do return .float (Float.scaleB (← float a) (← int b))),
  ("lean_float_frexp", unary fun a => do
    let (m, e) := Float.frExp (← float a)
    mkObj 0 #[← mkBoxedFloat m, ← mkInt e]),
  ("lean_float32_div", binary fun a b => do return .float32 ((← float32 a) / (← float32 b))),
  ("lean_float32_mul", binary fun a b => do return .float32 ((← float32 a) * (← float32 b))),
  ("lean_float32_of_bits", unary fun a => do return .float32 (Float32.ofBits (← u32 a))),
  ("lean_float32_to_float", unary fun a => do return .float (← float32 a).toFloat),
  ("lean_float32_scaleb", binary fun a b => do return .float32 (Float32.scaleB (← float32 a) (← int b))),
  ("lean_float32_to_bits", unary fun a => do return .u32 (← float32 a).toBits),
  ("lean_float32_to_string", unary fun a => do mkStr (← float32 a).toString),
  ("lean_float32_to_uint8", unary fun a => do return .u8 (← float32 a).toUInt8),
  ("sqrtf", unary fun a => do return .float32 (Float32.sqrt (← float32 a)))
]

/-! ## Strings -/

def pos (v : Val) : PrimM String.Pos.Raw := return ⟨← nat v⟩

def stringPrims : List (String × Prim) := [
  ("lean_string_length", unary fun s => do mkNat (← str s).length),
  ("lean_string_utf8_byte_size", unary fun s => do mkNat (← str s).utf8ByteSize),
  ("lean_string_to_utf8", unary fun s => do alloc (.byteArray (← str s).toUTF8)),
  ("lean_string_append", binary fun s t => do mkStr ((← str s) ++ (← str t))),
  ("lean_string_push", binary fun s c => do mkStr ((← str s).push (← char c))),
  ("lean_string_dec_eq", binary fun s t => do return bool ((← str s) == (← str t))),
  ("lean_string_dec_lt", binary fun s t => do return bool (decide ((← str s) < (← str t)))),
  ("lean_string_compare", binary fun s t => do
    return .u8 (match compare (← str s) (← str t) with | .lt => 0 | .eq => 1 | .gt => 2)),
  ("lean_string_hash", unary fun s => do return .u64 (← str s).hash),
  ("lean_string_utf8_get", binary fun s i => do return .u32 ((← pos i).get (← str s)).val),
  ("lean_string_utf8_get_fast", binary fun s i => do return .u32 ((← pos i).get (← str s)).val),
  ("lean_string_utf8_next", binary fun s i => do mkNat ((← pos i).next (← str s)).byteIdx),
  ("lean_string_utf8_next_fast", binary fun s i => do mkNat ((← pos i).next (← str s)).byteIdx),
  ("lean_string_utf8_at_end", binary fun s i => do return bool ((← pos i).atEnd (← str s))),
  ("lean_string_utf8_extract", fun
    | [s, b, e] => do ret (← mkStr ((← pos b).extract (← str s) (← pos e)))
    | as => arity 3 as),
  ("lean_string_utf8_extract_fast", fun
    | [s, b, e] => do ret (← mkStr ((← pos b).extract (← str s) (← pos e)))
    | as => arity 3 as),
  ("lean_string_utf8_set", fun
    | [s, i, c] => do ret (← mkStr ((← pos i).set (← str s) (← char c)))
    | as => arity 3 as),
  ("lean_string_get_byte_fast", binary fun s i => do
    let s ← str s
    let p ← pos i
    if h : p < s.rawEndPos then return .u8 (s.getUTF8Byte p h) else fail "byte index out of bounds"),
  ("lean_string_memcmp", fun
    | [l, r, ls, rs, len] => do
      let l ← str l
      let r ← str r
      let ls ← pos ls
      let rs ← pos rs
      let len ← pos len
      if h₁ : len.offsetBy ls ≤ l.rawEndPos then
        if h₂ : len.offsetBy rs ≤ r.rawEndPos then
          return ← ret (bool (String.Slice.Pattern.Internal.memcmpStr l r ls rs len h₁ h₂))
      fail "comparison out of bounds"
    | as => arity 5 as),
  ("lungo_nat_to_digits", binary fun b n => do mkList ((Nat.toDigits (← nat b) (← nat n)).map fun c => .box c.val.toNat)),
  ("lean_string_data", unary fun s => do mkList ((← str s).toList.map fun c => .box c.val.toNat)),
  ("lean_string_mk", unary fun l => do
    let cs ← (← listVals l).mapM fun | .box n => char (.u32 (UInt32.ofNat n)) | v => fail s!"{v.describe} is not a boxed Char"
    mkStr (String.ofList cs)),
  ("lean_name_eq", binary fun a b => do return bool (← nameEq a b))
]

/-! ## References, thunks and tasks -/

def stateCellPrims : List (String × Prim) := [
  ("lean_st_mk_ref", fun
    | [v] => return some { ret := some (← alloc (.ref (some v))), consumed := [0] }
    | as => arity 1 as),
  ("lean_st_ref_get", fun
    | [r] => do
      match ← obj r with
      | (_, .ref (some v)) => inc v; ret v
      | (_, .ref none) => return none
      | (a, o) => fail s!"@{a} is a {o.kind}, not a reference"
    | as => arity 1 as),
  ("lean_st_ref_take", fun
    | [r] => do
      match ← obj r with
      | (a, .ref (some v)) => replaceObj a (.ref none); ret v
      | (_, .ref none) => return none
      | (a, o) => fail s!"@{a} is a {o.kind}, not a reference"
    | as => arity 1 as),
  ("lean_st_ref_put", fun
    | [r, v] => do
      match ← obj r with
      | (a, .ref old) =>
        if let some old := old then dec old
        replaceObj a (.ref (some v))
        return some { ret := some (.box 0), consumed := [1] }
      | (a, o) => fail s!"@{a} is a {o.kind}, not a reference"
    | as => arity 2 as),
  -- Up to Lean 4.34.1, `Ref.set` writes the reference, full or emptied by `take`.
  ("lean_st_ref_set", fun
    | [r, v] => do
      match ← obj r with
      | (a, .ref old) =>
        if let some old := old then dec old
        replaceObj a (.ref (some v))
        return some { ret := some (.box 0), consumed := [1] }
      | (a, o) => fail s!"@{a} is a {o.kind}, not a reference"
    | as => arity 2 as),
  ("lean_st_ref_swap", fun
    | [r, v] => do
      match ← obj r with
      | (a, .ref (some old)) =>
        replaceObj a (.ref (some v))
        return some { ret := some old, consumed := [1] }
      | (_, .ref none) => return none
      | (a, o) => fail s!"@{a} is a {o.kind}, not a reference"
    | as => arity 2 as),
  ("lean_mk_thunk", fun
    | [c] => return some { ret := some (← alloc (.thunk (.closure c))), consumed := [0] }
    | as => arity 1 as),
  ("lean_thunk_get_own", fun
    | [t] => do
      match ← obj t with
      | (_, .thunk (.value v)) => inc v; ret v
      | (a, .thunk (.closure c)) =>
        -- The closure moves out of the thunk into its application.
        replaceObj a (.thunk .forcing)
        return some { frames := [.apply [.box 0], .thunk a], ret := some c }
      | (_, .thunk .forcing) => return none
      | (a, o) => fail s!"@{a} is a {o.kind}, not a thunk"
    | as => arity 1 as),
  ("lean_task_spawn", fun
    | [c, _prio] => do
      let t ← newTask
      spawnThread [.apply [.box 0], .resolve t] (some c)
      return some { ret := some (.ref t), consumed := [0] }
    | as => arity 2 as),
  ("lean_task_pure", fun
    | [v] => return some { ret := some (← alloc (.task (.done v))), consumed := [0] }
    | as => arity 1 as),
  -- What is waited for in a promise that was dropped never comes.
  ("lean_option_get_or_block", fun
    | [o] => do
      let .ref _ := o | return none
      let (_, objs, _) ← ctor o
      let some v := objs[0]? | fail "not an option"
      inc v
      ret v
    | as => arity 1 as),
  ("lean_io_as_task", fun
    | [act, _prio] => do
      let t ← newTask
      spawnThread [.apply [.box 0], .resolve t] (some act)
      return some { ret := some (.ref t), consumed := [0] }
    | as => arity 2 as),
  ("lean_task_map", fun
    | [f, t, _prio, _sync] => do
      let .ref ta := t | fail "not a task"
      let r ← newTask
      spawnThread [.await ta [t], .applyFn f, .resolve r] none
      return some { ret := some (.ref r), consumed := [0, 1] }
    | as => arity 4 as),
  ("lean_task_bind", fun
    | [t, f, _prio, _sync] => do
      let .ref ta := t | fail "not a task"
      let r ← newTask
      spawnThread [.await ta [t], .applyFn f, .bindTask, .resolve r] none
      return some { ret := some (.ref r), consumed := [0, 1] }
    | as => arity 4 as),
  ("lean_task_get_own", fun
    | [t] => taskValue t
    | as => arity 1 as),
  ("lean_io_wait", fun
    | [t] => taskValue t
    | as => arity 1 as),
  ("lean_io_wait_any", fun
    | [l] => do
      for t in ← listVals l do
        if let some out ← taskValue t then return some out
      return none
    | as => arity 1 as),
  ("lean_io_promise_new", fun
    | [] => do
      let .ref t ← alloc (.task .pending) | unreachable!
      ret (← alloc (.promise t))
    | as => arity 0 as),
  ("lean_io_promise_resolve", fun
    | [v, p] => do
      let (_, .promise t) ← obj p | fail "not a promise"
      match ← lift ((← heap).obj t) with
      | .task .pending =>
        let some' ← some' v
        replaceObj t (.task (.done some'))
        return some { ret := some (.box 0), consumed := [0] }
      | _ => ret (.box 0)
    | as => arity 2 as),
  ("lean_io_promise_result_opt", unary fun p => do
    let (_, .promise t) ← obj p | fail "not a promise"
    inc (.ref t)
    return .ref t)
]
where
  /-- The value of the task `t`, once it is computed. -/
  taskValue (t : Val) : PrimM (Option Outcome) := do
    match ← obj t with
    | (_, .task (.done v)) => inc v; ret v
    | (_, .task .pending) => return none
    | (a, o) => fail s!"@{a} is a {o.kind}, not a task"

/-! ## Input and output -/

def handleOf (v : Val) : PrimM External := do
  match ← obj v with
  | (_, .external e) => return e
  | (a, o) => fail s!"@{a} is a {o.kind}, not a handle"

def stream (s : StdStream) : IO IO.FS.Stream :=
  match s with
  | .stdin => IO.getStdin | .stdout => IO.getStdout | .stderr => IO.getStderr

def fileHandle (e : External) : PrimM IO.FS.Handle := do
  match e with
  | .file h => return h
  | _ => fail "not a file handle"

def mkBytes (b : ByteArray) : PrimM Val := alloc (.byteArray b)

/-- `IO.FS.SystemTime` -/
def mkSystemTime (t : IO.FS.SystemTime) : PrimM Val := do
  mkObj 0 #[← mkInt t.sec] (← lift (writeLE (ByteArray.mk (Array.replicate 4 0)) 0 4 t.nsec.toNat))

/-- `IO.FS.Metadata`: the times, then `byteSize` and `numLinks`, then the file type. -/
def mkMetadata (md : IO.FS.Metadata) : PrimM Val := do
  let sc := ByteArray.mk (Array.replicate 17 0)
  let sc ← lift (writeLE sc 0 8 md.byteSize.toNat)
  let sc ← lift (writeLE sc 8 8 md.numLinks.toNat)
  let ty := match md.type with | .dir => 0 | .file => 1 | .symlink => 2 | .other => 3
  let sc ← lift (writeLE sc 16 1 ty)
  mkObj 0 #[← mkSystemTime md.accessed, ← mkSystemTime md.modified] sc

def stdioOf (n : Nat) : PrimM IO.Process.Stdio :=
  match n with
  | 0 => pure .piped | 1 => pure .inherit | 2 => pure .null
  | n => fail s!"{n} is not an IO.Process.Stdio"

/-- Reads `IO.Process.SpawnArgs`: the standard-stream configuration, the command, its
arguments, working directory and environment, then `inheritEnv` and `setsid`. -/
def spawnArgs (v : Val) : PrimM IO.Process.SpawnArgs := do
  let (_, objs, sc) ← ctor v
  let [cfg, cmd, args, cwd, env] := objs.toList | fail "malformed IO.Process.SpawnArgs"
  let (_, _, cfgSc) ← ctor cfg
  let stdio (i : Nat) : PrimM IO.Process.Stdio := do stdioOf (← lift (readLE cfgSc i 1))
  let args ← (← elems args).mapM str
  let cwd ← match cwd with
    | .box 0 => pure none
    | v => do let (_, fs, _) ← ctor v; pure (some ⟨← str fs[0]!⟩)
  let env ← (← elems env).mapM fun pair => do
    let (_, kv, _) ← ctor pair
    let value ← match kv[1]! with
      | .box 0 => pure none
      | v => do let (_, fs, _) ← ctor v; pure (some (← str fs[0]!))
    return (← str kv[0]!, value)
  return { stdin := ← stdio 0, stdout := ← stdio 1, stderr := ← stdio 2, cmd := ← str cmd, args, cwd, env,
           inheritEnv := (← lift (readLE sc 0 1)) != 0, setsid := (← lift (readLE sc 1 1)) != 0 }

/-- A handle object for one of a child's standard streams, or `()` when it is not piped. -/
def childStream (s : IO.Process.Stdio) (h : s.toHandleType) : PrimM Val :=
  match s, h with
  | .piped, h => alloc (.external (.file h))
  | .inherit, _ => pure (.box 0)
  | .null, _ => pure (.box 0)

/-- `IO.Process.Child`: its three standard streams, then the process itself. The standard input
handle is taken out of the host's child, so that releasing the program's handle closes the
child's input, as it does in Lean's runtime. -/
def mkChild (cfg : IO.Process.StdioConfig) (c : IO.Process.Child cfg) : IO (PrimM Val) := do
  let (stdin, c) ← c.takeStdin
  return do
    let i ← childStream cfg.stdin stdin
    let o ← childStream cfg.stdout c.stdout
    let e ← childStream cfg.stderr c.stderr
    mkObj 0 #[i, o, e, ← alloc (.external (.child ⟨_, c⟩))]

def childOf (v : Val) : PrimM (Array Val × ChildProcess) := do
  let (_, objs, _) ← ctor v
  let some p := objs[3]? | fail "malformed IO.Process.Child"
  match ← handleOf p with
  | .child c => return (objs, c)
  | _ => fail "malformed IO.Process.Child"

/-- The default standard stream `s`, built once with `lean_stream_of_handle`. -/
def getStream (s : StdStream) : PrimM (Option Outcome) := do
  match (← get).streams[s.index]? with
  | some v => inc v; ret v
  | none =>
    let h ← alloc (.external (.std s))
    let fs ← lift (callExport (← read).P "lean_stream_of_handle" [h])
    return some { frames := fs ++ [.stream s] }

def ioPrims : List (String × Prim) := [
  ("lean_get_stdin", fun | [] => getStream .stdin | as => arity 0 as),
  ("lean_get_stdout", fun | [] => getStream .stdout | as => arity 0 as),
  ("lean_get_stderr", fun | [] => getStream .stderr | as => arity 0 as),
  ("lean_io_prim_handle_put_str", fun
    | [h, s] => do
      let s ← str s
      match ← handleOf h with
      | .std st => io (do (← stream st).putStr s) fun _ => pure (.box 0)
      | e => io ((← fileHandle e).putStr s) fun _ => pure (.box 0)
    | as => arity 2 as),
  ("lean_io_prim_handle_write", fun
    | [h, b] => do
      let b ← bytes b
      match ← handleOf h with
      | .std st => io (do (← stream st).write b) fun _ => pure (.box 0)
      | e => io ((← fileHandle e).write b) fun _ => pure (.box 0)
    | as => arity 2 as),
  ("lean_io_prim_handle_flush", fun
    | [h] => do
      match ← handleOf h with
      | .std st => io (do (← stream st).flush) fun _ => pure (.box 0)
      | e => io ((← fileHandle e).flush) fun _ => pure (.box 0)
    | as => arity 1 as),
  ("lean_io_prim_handle_get_line", fun
    | [h] => do
      match ← handleOf h with
      | .std st => io (do (← stream st).getLine) mkStr
      | e => io ((← fileHandle e).getLine) mkStr
    | as => arity 1 as),
  ("lean_io_prim_handle_read", fun
    | [h, n] => do
      let n ← usize n
      match ← handleOf h with
      | .std st => io (do (← stream st).read n.toUSize) mkBytes
      | e => io ((← fileHandle e).read n.toUSize) mkBytes
    | as => arity 2 as),
  ("lean_io_prim_handle_is_tty", fun
    | [h] => do
      match ← handleOf h with
      | .std st => ret (bool (← (← stream st).isTty))
      | e => ret (bool (← (← fileHandle e).isTty))
    | as => arity 1 as),
  ("lean_io_prim_handle_mk", fun
    | [p, mode] => do
      let p ← str p
      let mode ← match ← u8 mode with
        | 0 => pure IO.FS.Mode.read | 1 => pure .write | 2 => pure .writeNew | 3 => pure .readWrite
        | 4 => pure .append | m => fail s!"{m} is not an IO.FS.Mode"
      io (IO.FS.Handle.mk p mode) fun h => alloc (.external (.file h))
    | as => arity 2 as),
  ("lean_io_getenv", unary fun n => do
    match ← IO.getEnv (← str n) with
    | some v => some' (← mkStr v)
    | none => pure none'),
  ("lean_io_current_dir", fun | [] => io IO.currentDir (fun p => mkStr p.toString) | as => arity 0 as),
  ("lean_io_create_tempdir", fun | [] => io IO.FS.createTempDir (fun p => mkStr p.toString) | as => arity 0 as),
  ("lean_io_remove_file", fun
    | [p] => do io (IO.FS.removeFile (← str p)) fun _ => pure (.box 0)
    | as => arity 1 as),
  ("lean_io_remove_dir", fun
    | [p] => do io (IO.FS.removeDir (← str p)) fun _ => pure (.box 0)
    | as => arity 1 as),
  ("lean_io_create_dir", fun
    | [p] => do io (IO.FS.createDir (← str p)) fun _ => pure (.box 0)
    | as => arity 1 as),
  ("lean_io_hard_link", fun
    | [o, l] => do io (IO.FS.hardLink (← str o) (← str l)) fun _ => pure (.box 0)
    | as => arity 2 as),
  ("lean_io_process_set_current_dir", fun
    | [p] => do io (IO.Process.setCurrentDir (← str p)) fun _ => pure (.box 0)
    | as => arity 1 as),
  ("lean_io_metadata", fun
    | [p] => do io (System.FilePath.metadata (← str p)) mkMetadata
    | as => arity 1 as),
  ("lean_io_symlink_metadata", fun
    | [p] => do io (System.FilePath.symlinkMetadata (← str p)) mkMetadata
    | as => arity 1 as),
  ("lean_io_read_dir", fun
    | [p] => do
      io (System.FilePath.readDir (← str p)) fun es => do
        alloc (.array (← es.mapM fun e => do mkObj 0 #[← mkStr e.root.toString, ← mkStr e.fileName]))
    | as => arity 1 as)]

/-- `Std.Time.TimeZone`: its offset in seconds, name and abbreviation, then whether it is
daylight saving time. -/
def mkTimeZone (tz : Std.Time.TimeZone) : PrimM Val := do
  mkObj 0 #[← mkInt tz.offset.second.val, ← mkStr tz.name, ← mkStr tz.abbreviation]
    (ByteArray.mk #[if tz.isDST then 1 else 0])

def systemPrims : List (String × Prim) := [
  ("lean_windows_get_next_transition", fun
    | [zone, tm, dflt] => do
      let next := Std.Time.Database.Windows.getNextTransition (← str zone) (← i64 tm) ((← u8 dflt) != 0)
      io next fun
        | none => pure none'
        | some (t, tz) => do
          let time ← mkObj 0 #[] (← lift (writeLE (ByteArray.mk (Array.replicate 8 0)) 0 8 t.toUInt64.toNat))
          some' (← mkObj 0 #[time, ← mkTimeZone tz])
    | as => arity 3 as),
  ("lean_io_mono_nanos_now", fun | [] => do ret (← mkNat (← IO.monoNanosNow)) | as => arity 0 as),
  ("lean_io_get_num_heartbeats", fun | [] => do ret (← mkNat (← IO.getNumHeartbeats)) | as => arity 0 as),
  ("lean_io_get_random_bytes", fun
    | [n] => do io (IO.getRandomBytes (← usize n).toUSize) mkBytes
    | as => arity 1 as),
  ("lean_io_initializing", fun | [] => do ret (bool (← get).initializing) | as => arity 0 as),
  ("lean_system_platform_nbits", unary fun _ => mkNat System.Platform.numBits),
  ("lean_system_platform_windows", unary fun _ => return bool System.Platform.isWindows),
  ("lean_ptr_addr", unary fun a => return .usize (ptrAddr a)),
  ("lean_is_exclusive_obj", unary fun a => do
    let .ref x := a | fail s!"{a.describe} is not an object"
    return bool (← lift ((← heap).isExclusive x))),
  ("lean_dbg_trace_if_shared", fun
    | [s, a] => do
      if let .ref x := a then
        unless ← lift ((← heap).isExclusive x) do IO.eprintln s!"shared RC {← str s}"
      return some { ret := some a, consumed := [1] }
    | as => arity 2 as),
  ("lean_panic_fn_borrowed", fun
    | [dflt, msg] => do
      inc dflt
      let some out ← arrayPrims.panicFrames dflt msg | unreachable!
      return some { out with consumed := [1] }
    | as => arity 2 as),
  ("lean_io_process_spawn", fun
    | [a] => do
      let args ← spawnArgs a
      match ← host (do mkChild args.toStdioConfig (← IO.Process.spawn args)) with
      | .ok child => ok (← child)
      | .error e => ioError e
    | as => arity 1 as),
  ("lean_io_process_child_wait", fun
    | [_cfg, c] => do
      let (_, c) ← childOf c
      io c.child.wait fun code => pure (.box code.toNat)
    | as => arity 2 as),
  ("lean_io_process_child_take_stdin", fun
    | [_cfg, c] => do
      let (objs, _) ← childOf c
      for v in objs.toList.drop 1 do inc v
      let rest ← mkObj 0 #[.box 0, objs[1]!, objs[2]!, objs[3]!]
      inc objs[0]!
      ok (← mkObj 0 #[objs[0]!, rest])
    | as => arity 2 as),
  -- Runtime services of the machine itself.
  ("lean_io_result_show_error", fun
    | [s] => do
      IO.eprintln s!"uncaught exception: {← str s}"
      modify fun m => { m with exitCode := some 1 }
      return some {}
    | as => arity 1 as),
  ("lean_internal_panic_unreachable", fun
    | [] => do
      IO.eprintln "INTERNAL PANIC: unreachable code has been reached"
      (← IO.getStdout).flush
      IO.Process.exit 1
    | as => arity 0 as)
]

def primTable : Std.HashMap String Prim :=
  .ofList (arrayPrims ++ scalarArrayPrims ++ numberPrims ++ stringPrims ++ stateCellPrims ++ ioPrims ++ systemPrims)

/-- Answers the primitive call `call` on machine `m`: its outcome, or `none` when the thread must
call it again later, and the machine after it. -/
def answer (P : Program) (m : Machine) (call : ExtCall) : IO (Except Fault (Option Outcome × Machine)) := do
  let some prim := primTable[call.symbol]?
    | return .error s!"the runtime primitive {call.symbol} is not part of the semantics' primitives"
  return ← ((prim call.args).run { P, call }).run m

end BridgeIR
