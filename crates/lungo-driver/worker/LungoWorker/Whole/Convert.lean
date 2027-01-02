import Lean.Compiler.LCNF.Passes
import LungoWorker.Whole.Code

/-!
Between Lean's typed stage ("mono", the last one in which Lean's compiler knows the types of a
program's values) and the language of the whole-program stage. This is not proved: it is one case
for each construct, and the conformance programs run through it.
-/
namespace LungoWorker.Whole

open Lean Compiler

/-- What Lean's compiler knows of a binder, a call or a case besides what it computes. -/
structure Ann where
  type : Expr
  name : Name := .anonymous
  borrow : Bool := false
  /-- Of a test: the inductive type of the tested value, and whether its `cases` begins here. -/
  inductiveType : Name := .anonymous
  first : Bool := true
  deriving Inhabited

abbrev MonoCode := Code LCNF.LitValue Ann
abbrev MonoDecl := Decl LCNF.LitValue Ann

/-! ## From Lean -/

structure Numbering where
  next : Nat := 0
  numbers : Std.HashMap FVarId Nat := {}

abbrev FromLean := StateT Numbering CoreM

def number (x : FVarId) : FromLean Nat := do
  let some n := (← get).numbers[x]? | throwError "a variable is used that nothing binds"
  return n

def fresh (x : FVarId) : FromLean Nat :=
  modifyGet fun s => (s.next, { next := s.next + 1, numbers := s.numbers.insert x s.next })

def argOf : LCNF.Arg .pure → FromLean Arg
  | .fvar x => return .var (← number x)
  | .erased | .type _ => return .erased

def paramOf (p : LCNF.Param .pure) : FromLean (Nat × Ann) :=
  return (← fresh p.fvarId, { type := p.type, name := p.binderName, borrow := p.borrow })

/-- The constructor `n`, if an application of it to `args` makes an object whose fields the rest of the
arguments are. A type the runtime represents in its own way has constructors that are functions. -/
def objectOf? (env : Environment) (n : Name) (args : Nat) : Option ConstructorVal := do
  let .ctorInfo c ← env.find? n | none
  guard (args == c.numParams + c.numFields && !isExtern env n)
  return c

partial def fromLean (c : LCNF.Code .pure) : FromLean MonoCode := do
  match c with
  | .let d k =>
    let r ← match d.value with
      | .lit v => pure (.lit v)
      | .erased => pure (.copy .erased)
      | .proj type i x _ => do
        let some (.inductInfo { ctors := [c], .. }) := (← getEnv).find? type
          | throwError "a field of `{type}` is read, which is no structure"
        pure (.proj c i (← number x))
      | .const f _ args _ => do
        let args ← args.toList.mapM argOf
        match objectOf? (← getEnv) f args.length with
        | some c => pure (.ctor f (args.drop c.numParams))
        | none => pure (.call f args)
      | .fvar f args => do
        if args.isEmpty then pure (.copy (.var (← number f)))
        else pure (.app (← number f) (← args.toList.mapM argOf))
    let x ← fresh d.fvarId
    return .bind x { type := d.type, name := d.binderName } r (← fromLean k)
  | .fun d k _ =>
    let ps ← d.params.toList.mapM paramOf
    let b ← fromLean d.value
    let f ← fresh d.fvarId
    return .fn f { type := d.type, name := d.binderName } ps b (← fromLean k)
  | .jp d k =>
    let ps ← d.params.toList.mapM paramOf
    let b ← fromLean d.value
    let j ← fresh d.fvarId
    return .join j { type := d.type, name := d.binderName } ps b (← fromLean k)
  | .cases cs =>
    let x ← number cs.discr
    let rec chain (first : Bool) : List (LCNF.Alt .pure) → FromLean MonoCode
      | [] => return .stop
      | .default k :: _ => fromLean k
      | .alt c ps k _ :: rest => do
        let ps ← ps.toList.mapM paramOf
        let b ← fromLean k
        return .test x { type := cs.resultType, inductiveType := cs.typeName, first } c ps b (← chain false rest)
    chain true cs.alts.toList
  | .jmp j args => return .jump (← number j) (← args.toList.mapM argOf)
  | .return x => return .ret (← number x)
  | .unreach _ => return .stop

/-! ## To Lean -/

/-- Universe levels for a use of the constant `n`. They mean nothing at this stage, and Lean drops them in
much of what it stores, but the types it infers are instantiated with as many as `n` declares. -/
def levelsOf (n : Name) : CoreM (List Level) := do
  let declared := ((← getEnv).find? n).map (·.levelParams)
  let names := ((← LCNF.getMonoDecl? n).map (·.levelParams) <|> declared).getD []
  return names.map fun _ => .zero

structure Scope where
  vars : Std.HashMap Nat (LCNF.Arg .pure) := {}
  joins : Std.HashMap Nat FVarId := {}

namespace Scope

def arg (ρ : Scope) : Arg → LCNF.CompilerM (LCNF.Arg .pure)
  | .erased => return .erased
  | .var x => do
    let some a := ρ.vars[x]? | throwError "variable {x} is used where nothing binds it"
    return a

def bind (ρ : Scope) (ps : Params Ann) : LCNF.CompilerM (Array (LCNF.Param .pure) × Scope) := do
  let mut ρ := ρ
  let mut out := #[]
  for (x, a) in ps do
    let p ← LCNF.mkParam a.name a.type a.borrow
    ρ := { ρ with vars := ρ.vars.insert x (.fvar p.fvarId) }
    out := out.push p
  return (out, ρ)

end Scope

/-- The type of what a function of type `type` returns for `n` arguments; such a type does not depend on
them at this stage. -/
def resultType (type : Expr) : Nat → Expr
  | 0 => type
  | n + 1 => match type with
    | .forallE _ _ b _ => resultType b n
    | _ => LCNF.anyExpr

/-- The code for Lean's compiler, where `type` is the type of what it returns. -/
partial def toLean (type : Expr) (ρ : Scope) (c : MonoCode) : LCNF.CompilerM (LCNF.Code .pure) := do
  match c with
  | .bind x _ (.copy a) k => toLean type { ρ with vars := ρ.vars.insert x (← ρ.arg a) } k
  | .bind x a r k =>
    let value : LCNF.LetValue .pure ← match r with
      | .lit v => pure (.lit v)
      | .copy _ => pure .erased
      | .ctor c as => do
        let some (.ctorInfo i) := (← getEnv).find? c | throwError "`{c}` is no constructor"
        pure (.const c (i.levelParams.map fun _ => .zero) (Array.replicate i.numParams .erased ++ (← as.toArray.mapM ρ.arg)))
      | .proj c i y => match ← ρ.arg (.var y) with
        | .fvar y => do
          let some (.ctorInfo info) := (← getEnv).find? c | throwError "`{c}` is no constructor"
          pure (.proj info.induct i y)
        | _ => pure .erased
      | .call f as => do pure (.const f (← levelsOf f) (← as.toArray.mapM ρ.arg))
      | .app f as => match ← ρ.arg (.var f) with
        | .fvar f => do pure (.fvar f (← as.toArray.mapM ρ.arg))
        | _ => pure .erased
    let d ← LCNF.mkLetDecl a.name a.type value
    return .let d (← toLean type { ρ with vars := ρ.vars.insert x (.fvar d.fvarId) } k)
  | .fn f a ps b k =>
    let (params, σ) ← ρ.bind ps
    let b ← toLean (resultType a.type ps.length) { σ with joins := {} } b
    let d ← LCNF.mkFunDecl a.name a.type params b
    return .fun d (← toLean type { ρ with vars := ρ.vars.insert f (.fvar d.fvarId) } k)
  | .join j _ ps b k =>
    let (params, σ) ← ρ.bind ps
    let d ← LCNF.mkAuxJpDecl params (← toLean type σ b)
    return .jp d (← toLean type { ρ with joins := ρ.joins.insert j d.fvarId } k)
  | .test x a .. =>
    let .fvar y ← ρ.arg (.var x) | return .unreach type
    let (alts, rest) ← alternatives x a.inductiveType true c
    let alts ← match rest with
      | some k => pure (alts.push (.default (← toLean type ρ k)))
      | none => do
        -- A constructor that cannot occur here has no alternative. Lean's compiler still looks for one,
        -- in code that is never run, and takes an unreachable one as the promise that it cannot.
        let some (.inductInfo i) := (← getEnv).find? a.inductiveType | throwError "`{a.inductiveType}` is no inductive type"
        let all := i.ctors.all fun c => alts.any fun | .alt c' .. => c == c' | _ => false
        pure (if all then alts else alts.push (.default (.unreach type)))
    return .cases (.mk a.inductiveType type y alts)
  | .jump j as =>
    let some j := ρ.joins[j]? | throwError "join point {j} is jumped to where nothing defines it"
    return .jmp j (← as.toArray.mapM ρ.arg)
  | .ret x => match ← ρ.arg (.var x) with
    | .fvar x => return .return x
    | _ => LCNF.mkReturnErased
  | .stop => return .unreach type
where
  /-- The alternatives that begin here for `x`, and what is done when it is none of them: nothing
  where they are all there are. -/
  alternatives (x : Nat) (type' : Name) (first : Bool) (c : MonoCode) :
      LCNF.CompilerM (Array (LCNF.Alt .pure) × Option MonoCode) := do
    if let .test y a ctor ps b k := c then
      if y == x && (first || (!a.first && a.inductiveType == type')) then
        let (params, σ) ← ρ.bind ps
        let alt := .alt ctor params (← toLean type σ b)
        let (alts, rest) ← alternatives x type' false k
        return (#[alt] ++ alts, rest)
    if let .stop := c then
      return (#[], none)
    return (#[], some c)

end LungoWorker.Whole
