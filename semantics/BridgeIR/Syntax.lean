import Std.Data.HashMap
import Std.Data.HashSet

/-!
# The syntax of Bridge IR

Bridge IR (BIR) is lungo's encoding of `Lean.IR`, the λRC representation Lean's compiler hands
to a backend after it has inferred borrowed parameters, boxed and unboxed values, inserted
reference-count operations and turned in-place updates into explicit checks. This module
mirrors the Rust data model of `lungo-bir` (`crates/lungo-bir/src/lib.rs`) constructor for
constructor: a program is the closure of every declaration its `main` and its initializers can
reach, `Init` and `Std` included.

Straight-line code is a list of statements ending in a terminator; nesting happens only in join
points and `case` alternatives, as in BIR.
-/

namespace BridgeIR

/-- The runtime representation of a value (`lungo_bir::IrType`). -/
inductive IrType where
  | float | float32 | uint8 | uint16 | uint32 | uint64 | usize
  /-- Types, propositions and proofs, represented by the scalar `box(0)`. -/
  | erased
  /-- A pointer to a heap object. -/
  | object
  /-- A heap object or a tagged scalar. -/
  | tobject
  /-- A tagged scalar. -/
  | tagged
  /-- The `IO` world token, which has no runtime representation. -/
  | void
  deriving DecidableEq, Repr, Inhabited

namespace IrType

/-- Unboxed scalar types. -/
def isScalar : IrType → Bool
  | .float | .float32 | .uint8 | .uint16 | .uint32 | .uint64 | .usize => true
  | _ => false

/-- Types represented by an object pointer or a tagged scalar. -/
def isObject (t : IrType) : Bool := !t.isScalar

def name : IrType → String
  | .float => "float" | .float32 => "float32" | .uint8 => "u8" | .uint16 => "u16"
  | .uint32 => "u32" | .uint64 => "u64" | .usize => "usize" | .erased => "◾"
  | .object => "obj" | .tobject => "tobj" | .tagged => "tagged" | .void => "void"

end IrType

/-- A constructor's identity and layout: `size` object fields, then `usize` word fields, then
`ssize` bytes of other scalar fields. -/
structure CtorInfo where
  name : String
  tag : Nat
  size : Nat
  usize : Nat
  ssize : Nat
  deriving DecidableEq, Repr, Inhabited

/-- Constructors without fields are represented as tagged scalars. -/
def CtorInfo.isScalar (i : CtorInfo) : Bool := i.size == 0 && i.usize == 0 && i.ssize == 0

inductive Arg where
  | var (x : Nat)
  /-- An erased value, represented by `box(0)`. -/
  | erased
  deriving DecidableEq, Repr, Inhabited

inductive Lit where
  /-- A natural number literal; its representation follows the type of the variable bound. -/
  | num (n : Nat)
  | str (s : String)
  deriving DecidableEq, Repr, Inhabited

inductive Expr where
  /-- Allocate a constructor object, or a tagged scalar when it has no fields. -/
  | ctor (info : CtorInfo) (args : List Arg)
  /-- Prepare an exclusive object for reuse, or release a shared one. -/
  | reset (fields : Nat) (x : Nat)
  /-- Reuse a reset object's memory for a constructor. -/
  | reuse (x : Nat) (info : CtorInfo) (updateHeader : Bool) (args : List Arg)
  /-- Borrow an object field. -/
  | proj (index : Nat) (x : Nat)
  /-- Read a `usize` field, at `index` words from the start of the fields. -/
  | uproj (index : Nat) (x : Nat)
  /-- Read a scalar field at `fields` words plus `offset` bytes from the start of the fields. -/
  | sproj (fields : Nat) (offset : Nat) (x : Nat)
  /-- Full application of a declaration. -/
  | fap (f : String) (args : List Arg)
  /-- Partial application, creating a closure. -/
  | pap (f : String) (args : List Arg)
  /-- Application of a closure. -/
  | ap (x : Nat) (args : List Arg)
  | box (ty : IrType) (x : Nat)
  | unbox (x : Nat)
  | lit (l : Lit)
  /-- `1 : u8` iff the object is shared. -/
  | isShared (x : Nat)
  deriving Repr, Inhabited

/-- Whether the expression is a call: of a declaration or of a closure. -/
def Expr.isCall : Expr → Bool
  | .fap .. | .ap .. => true
  | _ => false

structure Param where
  var : Nat
  ty : IrType
  /-- A borrowed parameter is not consumed by the callee. -/
  borrow : Bool
  deriving DecidableEq, Repr, Inhabited

mutual

inductive Stmt where
  /-- `let x : ty := e` -/
  | bind (x : Nat) (ty : IrType) (e : Expr)
  /-- A join point, in scope for the rest of the enclosing block. -/
  | join (j : Nat) (params : List Param) (body : Block)
  /-- Store an object field of an exclusive constructor object. -/
  | set (x : Nat) (index : Nat) (a : Arg)
  | setTag (x : Nat) (tag : Nat)
  /-- Store a `usize` field, at `index` words from the start of the fields. -/
  | uset (x : Nat) (index : Nat) (y : Nat)
  /-- Store a scalar at `index` words plus `offset` bytes from the start of the fields. -/
  | sset (x : Nat) (index : Nat) (offset : Nat) (y : Nat) (ty : IrType)
  /-- `checked`: the value may be a tagged scalar. `persistent`: statically known to be
  persistent, so no reference counting is performed. -/
  | inc (x : Nat) (n : Nat) (checked : Bool) (persistent : Bool)
  | dec (x : Nat) (n : Nat) (checked : Bool) (persistent : Bool)
  /-- Free an object without touching its fields. -/
  | del (x : Nat)
  deriving Repr

inductive Block where
  | mk (stmts : List Stmt) (term : Terminator)
  deriving Repr

inductive Terminator where
  | case (typeName : String) (x : Nat) (ty : IrType) (alts : List Alt)
  | ret (a : Arg)
  | jmp (j : Nat) (args : List Arg)
  | unreachable
  deriving Repr

inductive Alt where
  | ctor (info : CtorInfo) (body : Block)
  | default (body : Block)
  deriving Repr

end

instance : Inhabited Terminator := ⟨.unreachable⟩
instance : Inhabited Block := ⟨.mk [] .unreachable⟩
instance : Inhabited Stmt := ⟨.del 0⟩
instance : Inhabited Alt := ⟨.default default⟩

inductive ExternEntry where
  | adhoc (backend : String)
  | inline (backend : String) (pattern : String)
  | standard (backend : String) (symbol : String)
  | opaque
  deriving DecidableEq, Repr, Inhabited

inductive Body where
  | function (block : Block)
  /-- An implementation supplied outside Lean: a runtime primitive, or the Lean definition
  `exportedBy` that provides the selected symbol with `@[export]`. -/
  | extern (entries : List ExternEntry) (selected : ExternEntry) (exportedBy : Option String)
  deriving Repr, Inhabited

structure Decl where
  name : String
  module : String
  origin : Option String
  params : List Param
  result : IrType
  body : Body
  deriving Repr, Inhabited

inductive Initializer where
  /-- An `IO Unit` action run once, for its effects, during initialization. -/
  | io (decl : String)
  /-- `decl` holds the value produced by running the `IO` action `initFn`. -/
  | value (decl : String) (initFn : String)
  deriving Repr, Inhabited

/-- The `IO` action an initializer runs. -/
def Initializer.fn : Initializer → String
  | .io d => d
  | .value _ f => f

structure Module where
  name : String
  imports : List String
  initializers : List Initializer
  deriving Repr, Inhabited

/-- The program's `main`. -/
structure EntryPoint where
  decl : String
  /-- `main : List String → IO _` -/
  takesArgs : Bool
  /-- `main : … → IO UInt32` -/
  returnsExitCode : Bool
  deriving Repr, Inhabited

/-- A Bridge IR program, as the semantics reads it. -/
structure Program where
  /-- The Lean release that compiled the program. -/
  leanVersion : String
  /-- Every loaded module, in initialization order. -/
  modules : List Module
  decls : Std.HashMap String Decl
  /-- The Lean definitions providing the `@[export]` symbols the runtime calls. -/
  exports : Std.HashMap String String
  entry : Option EntryPoint
  /-- The declarations whose value a module initializer sets (`Initializer.value`). -/
  initValues : Std.HashSet String

namespace Program

def decl? (P : Program) (f : String) : Option Decl := P.decls[f]?

def export? (P : Program) (symbol : String) : Option String := P.exports[symbol]?

end Program

end BridgeIR
