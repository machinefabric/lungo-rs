import Lean.Compiler.IR
import LungoWorker.Whole.Convert

/-!
The whole-program stage: a program is taken from Lean's typed stage, where Lean keeps every compiled
function, and transformations run over all of it that Lean, which compiles file by file, cannot
make or does not: functions are merged into their callers wherever they come from (`Code.merge`), an
object a function only takes apart is passed as its fields (`Code.split`), small join points are put
in place of the jumps to them (`Code.follow`), tests are answered whose answer is known (`Code.know`),
and an object is made only where it is needed (`Code.sink`). All are proved to change nothing
(`lungo-rs/whole-program`). Between them Lean's own simplifier runs, and after them Lean's own last
passes, which place reference counts and choose the representation of values.

What follows decides which functions to merge and which objects to take apart. A bad choice makes a
program slower or larger, never wrong.
-/
namespace LungoWorker.Whole

open Lean Compiler

/-! ## Reading the program -/

/-- A function of the program: its code, and what Lean's compiler keeps of it besides. -/
structure Function where
  decl : MonoDecl
  /-- The type of what it returns. -/
  result : Expr
  safe : Bool
  recursive : Bool

abbrev Functions := Std.HashMap Name Function

/-- The functions `c` calls or makes values of, once for each place, with the number of arguments. -/
def callsOf : MonoCode → Array (Name × Nat) → Array (Name × Nat)
  | .bind _ _ r k, acc => callsOf k (match r with | .call f as => acc.push (f, as.length) | _ => acc)
  | .fn _ _ _ b k, acc | .join _ _ _ b k, acc | .test _ _ _ _ b k, acc => callsOf k (callsOf b acc)
  | .jump .., acc | .ret _, acc | .stop, acc => acc

def sizeOf : MonoCode → Nat
  | .bind _ _ _ k => sizeOf k + 1
  | .fn _ _ _ b k | .join _ _ _ b k | .test _ _ _ _ b k => sizeOf b + sizeOf k + 1
  | .jump .. | .ret _ | .stop => 1

/-- Renames the functions `c` calls. -/
def rename (f : Name → Name) : MonoCode → MonoCode
  | .bind x a r k => .bind x a (match r with | .call g as => .call (f g) as | r => r) (rename f k)
  | .fn x a ps b k => .fn x a ps (rename f b) (rename f k)
  | .join j a ps b k => .join j a ps (rename f b) (rename f k)
  | .test x a c ps b k => .test x a c ps (rename f b) (rename f k)
  | c => c

def function (d : LCNF.Decl .pure) (c : LCNF.Code .pure) : CoreM Function := do
  let read : FromLean MonoDecl := do
    let params ← d.params.toList.mapM paramOf
    return { params, body := ← fromLean c }
  return { decl := (← read.run' {}), result := resultType d.type d.params.size, safe := d.safe, recursive := d.recursive }

/-- Functions of Lean's library that lungo's runtime computes, by the names it has for them. They mean what
Lean's definitions say, and are much faster: Lean divides a number once by its base for every digit. -/
def inRuntime : List (Name × String) := [(``Nat.toDigits, "lungo_nat_to_digits")]

/-- Every function that `roots` reach and that Lean compiled from a definition; the others are
functions of the runtime and values that modules compute when the program starts. -/
def gather (roots : Array Name) : CoreM Functions := do
  let env ← getEnv
  let mut out : Functions := {}
  let mut seen : NameSet := {}
  let mut work := roots
  while h : work.size > 0 do
    let n := work.back
    work := work.pop
    if seen.contains n then continue
    seen := seen.insert n
    if isExtern env n || hasInitAttr env n then continue
    if (inRuntime.lookup n).isSome && !roots.contains n then continue
    let some d ← LCNF.getMonoDecl? n | continue
    let .code c := d.value | continue
    let f ← function d c
    out := out.insert n f
    work := work ++ (callsOf f.decl.body #[]).map (·.1)
  return out

/-! ## What to merge -/

/-- A function no larger than this is merged wherever it is called. -/
def smallSize : Nat := 14

/-- A function called in one place only is merged there up to this size. One that is used from outside also
has to stay, and so is in the program twice then: that is done only where the place is in a loop. -/
def singleSize : Nat := 200

/-- Whether `n` has to stay a function: it, or what it was made from, is marked `@[noinline]` or
`@[never_extract]`. Code with effects that its type does not show, such as `unsafeBaseIO`, is kept in one
piece by these marks. Merged, its parts would lose them, and Lean's last passes would compute them once. -/
partial def staysApart (env : Environment) (n : Name) : Bool :=
  hasNoInlineAttribute env n || hasNeverExtractAttribute env n || (n.isInternal && staysApart env n.getPrefix)

/-- The functions that may call a function: every one that does, and some that did. -/
abbrev Callers := Std.HashMap Name NameSet

def Callers.note (callers : Callers) (n : Name) (c : MonoCode) : Callers :=
  (callsOf c #[]).foldl (init := callers) fun callers (g, _) => callers.alter g fun s => some ((s.getD {}).insert n)

structure Groups where
  index : Std.HashMap Name Nat := {}
  low : Std.HashMap Name Nat := {}
  stack : Array Name := #[]
  on : Std.HashSet Name := {}
  out : Array (Array Name) := #[]

partial def Groups.visit (fs : Functions) (n : Name) (st : Groups) : Groups := Id.run do
  let i := st.index.size
  let mut st := { st with index := st.index.insert n i, low := st.low.insert n i, stack := st.stack.push n, on := st.on.insert n }
  let some f := fs[n]? | return st
  for (m, _) in callsOf f.decl.body #[] do
    unless fs.contains m do continue
    if !st.index.contains m then
      st := visit fs m st
      st := { st with low := st.low.insert n (min st.low[n]! st.low[m]!) }
    else if st.on.contains m then
      st := { st with low := st.low.insert n (min st.low[n]! st.index[m]!) }
  if st.low[n]! == i then
    let mut group := #[]
    repeat
      let m := st.stack.back!
      st := { st with stack := st.stack.pop, on := st.on.erase m }
      group := group.push m
      if m == n then break
    st := { st with out := st.out.push group.reverse }
  return st

/-- Strongly connected groups of functions, callees first (Tarjan's algorithm). -/
def groups (fs : Functions) : Array (Array Name) := Id.run do
  let names := (fs.toArray.map (·.1)).qsort (fun a b => a.toString < b.toString)
  let mut st : Groups := {}
  for n in names do
    unless st.index.contains n do st := st.visit fs n
  return st.out

/-! ## Which join points to follow -/

/-- A join point no larger than this is put in place of the jumps to it, if it asks what one of its
parameters is: each way to it may know. -/
def followedSize : Nat := 12

/-- Whether `c` tests one of `ps`. -/
def tests (ps : List Nat) : MonoCode → Bool
  | .bind _ _ _ k => tests ps k
  | .fn _ _ _ _ k => tests ps k
  | .join _ _ _ b k => tests ps b || tests ps k
  | .test x _ _ _ b k => ps.contains x || tests ps b || tests ps k
  | .jump .. | .ret _ | .stop => false

/-- The join points of `c`. -/
def joinsOf : MonoCode → Array (Nat × Params Ann × MonoCode) → Array (Nat × Params Ann × MonoCode)
  | .bind _ _ _ k, acc => joinsOf k acc
  | .join j _ ps b k, acc => joinsOf k (joinsOf b (acc.push (j, ps, b)))
  | .fn _ _ _ b k, acc | .test _ _ _ _ b k, acc => joinsOf k (joinsOf b acc)
  | .jump .., acc | .ret _, acc | .stop, acc => acc

/-- `c` with the jumps followed that are worth it, if there are any. Every join point of a function has a
number of its own (see `FromLean`), so the code a number stands for is the one it is defined with. -/
def follow? (c : MonoCode) : Option MonoCode := do
  let chosen := (joinsOf c #[]).filter fun (_, ps, b) =>
    !ps.isEmpty && sizeOf b ≤ followedSize && tests (List.map (·.1) ps) b
  guard !chosen.isEmpty
  let short : Std.HashMap Nat (Params Ann × MonoCode) := chosen.foldl (fun m (j, d) => m.insert j d) {}
  return c.follow (short[·]?)

/-! ## What to take apart -/

/-- Types whose values the runtime represents in its own way, or that are numbers. -/
def noObjects : List Name := [``Array, ``ByteArray, ``FloatArray, ``String, ``Thunk, ``Task, ``UInt8, ``UInt16,
  ``UInt32, ``UInt64, ``USize, ``Int8, ``Int16, ``Int32, ``Int64, ``ISize, ``Float, ``Float32, ``Char, ``Fin, ``BitVec,
  ``Nat, ``Int]

/-- An object with more fields is not taken apart, and no function gets more parameters than `mostParams`
by it: a function of more than sixteen takes them in memory. -/
def mostFields : Nat := 8
def mostParams : Nat := 15

structure Fields where
  ctor : Name
  inductiveType : Name
  types : List Expr

/-- The constructor and the fields of a value of type `type`, if the type has one constructor. -/
def fieldsOf? (type : Expr) : CoreM (Option Fields) := do
  let .const n _ := type.getAppFn | return none
  if noObjects.contains n then return none
  let env ← getEnv
  let some (.inductInfo ii) := env.find? n | return none
  let [c] := ii.ctors | return none
  if ii.isRec || ii.numIndices != 0 || isExtern env c then return none
  let some (.ctorInfo ci) := env.find? c | return none
  if ci.numFields == 0 || ci.numFields > mostFields then return none
  let mut t ← LCNF.getOtherDeclBaseType c (← levelsOf c)
  for a in type.getAppArgs[:ii.numParams] do
    let .forallE _ _ b _ := t.headBeta | return none
    t := b.instantiate1 a
  let mut types := #[]
  for _ in [0:ci.numFields] do
    let .forallE _ d b _ := t.headBeta | return none
    types := types.push (← LCNF.toMonoType d.headBeta)
    t := b.instantiate1 LCNF.erasedExpr
  return some { ctor := c, inductiveType := n, types := types.toList }

/-- How an object is used besides being taken apart or given to the next round of a loop. -/
inductive Use where
  /-- Not at all. -/
  | never
  /-- Only where the loop ends, so once at most. -/
  | atEnd
  | often
  deriving BEq

def Use.max : Use → Use → Use
  | .often, _ | _, .often => .often
  | .atEnd, _ | _, .atEnd => .atEnd
  | .never, .never => .never

/-- What is known of a join point of a loop: whether the loop goes on from it, and how it uses each of its
parameters. -/
structure JoinUse where
  goesOn : Bool
  params : List Use

/-- Whether the loop `f` goes on from `c`. -/
def goesOn (f : Name) (joins : Std.HashMap Nat JoinUse) : MonoCode → Bool
  | .bind _ _ r k => (match r with | .call g _ => g == f | _ => false) || goesOn f joins k
  | .fn _ _ _ _ k => goesOn f joins k
  | .join _ _ _ b k | .test _ _ _ _ b k => goesOn f joins b || goesOn f joins k
  | .jump j _ => (joins[j]?.map (·.goesOn)).getD true
  | .ret _ | .stop => false

/-- How `c` uses the object `x`, which the loop `f` may get as its argument `i`. -/
def useOf (f : Name) (i : Nat) (x : Nat) (joins : Std.HashMap Nat JoinUse) : MonoCode → Use
  | .bind _ _ r k =>
    let here := match r with
      | .copy a => isX a
      | .ctor _ as => as.any isX
      | .call g as => if g == f then (as.take i ++ as.drop (i + 1)).any isX else as.any isX
      | .app g as => g == x || as.any isX
      | .lit _ | .proj .. => false
    (if !here then Use.never else if goesOn f joins k then .often else .atEnd).max (useOf f i x joins k)
  | .fn _ _ _ b k => (if useOf f i x {} b == .never then Use.never else .often).max (useOf f i x joins k)
  | .join j _ ps b k =>
    let joins := joins.insert j { goesOn := goesOn f joins b, params := List.map (fun p => useOf f i p.1 joins b) ps }
    (useOf f i x joins b).max (useOf f i x joins k)
  | .test _ _ _ _ b k => (useOf f i x joins b).max (useOf f i x joins k)
  | .jump j as =>
    let uses := (joins[j]?.map (·.params)).getD []
    (as.zipIdx.map fun (a, n) => if isX a then uses.getD n Use.often else .never).foldl Use.max .never
  | .ret y => if y == x then .atEnd else .never
  | .stop => .never
where isX : Arg → Bool
  | .var y => y == x
  | .erased => false

/-- The arguments of each call of `f` in `c`. -/
def argumentsOf (f : Name) : MonoCode → Array (List Arg) → Array (List Arg)
  | .bind _ _ r k, acc => argumentsOf f k (match r with
      | .call g as => if g == f then acc.push as else acc
      | _ => acc)
  | .fn _ _ _ b k, acc | .join _ _ _ b k, acc | .test _ _ _ _ b k, acc => argumentsOf f k (argumentsOf f b acc)
  | .jump .., acc | .ret _, acc | .stop, acc => acc

/-- Where the object in a variable may come from: made in this function, or the parameter in question. What
comes from neither is not in the map. -/
structure Origin where
  made : Bool := false
  given : Bool := false

/-- The variables of a function that hold an object made in it or the one in its parameter `x`: by a
constructor, or as a parameter of a join point to which every jump gives such an object. (No two binders
of a function have one number.) -/
partial def originsIn (c : MonoCode) (x : Option Nat) : Std.HashMap Nat Origin := Id.run do
  let mut origins : Std.HashMap Nat Origin := (constructed c {}).fold (init := {}) fun m y => m.insert y { made := true }
  if let some x := x then origins := origins.insert x { given := true }
  let jumps := jumpsIn c {}
  repeat
    let mut changed := false
    for (j, ps) in joinsIn c #[] do
      let some calls := jumps[j]? | continue
      for h : i in [0:ps.length] do
        let p := (ps[i]'(Membership.get_elem_helper h rfl)).1
        if origins.contains p then continue
        let from_ := calls.map fun args => match args[i]? with
          | some (.var y) => origins[y]?
          | _ => none
        if from_.all (·.isSome) then
          let o := from_.foldl (init := ({} : Origin)) fun o a =>
            { made := o.made || (a.map (·.made)).getD false, given := o.given || (a.map (·.given)).getD false }
          origins := origins.insert p o
          changed := true
    if !changed then break
  return origins
where
  constructed : MonoCode → Std.HashSet Nat → Std.HashSet Nat
    | .bind x _ r k, acc => constructed k (if r matches .ctor .. then acc.insert x else acc)
    | .fn _ _ _ b k, acc | .join _ _ _ b k, acc | .test _ _ _ _ b k, acc => constructed k (constructed b acc)
    | .jump .., acc | .ret _, acc | .stop, acc => acc
  jumpsIn : MonoCode → Std.HashMap Nat (Array (List Arg)) → Std.HashMap Nat (Array (List Arg))
    | .bind _ _ _ k, acc => jumpsIn k acc
    | .fn _ _ _ b k, acc | .join _ _ _ b k, acc | .test _ _ _ _ b k, acc => jumpsIn k (jumpsIn b acc)
    | .jump j as, acc => acc.insert j ((acc.getD j #[]).push as)
    | .ret _, acc | .stop, acc => acc
  joinsIn : MonoCode → Array (Nat × Params Ann) → Array (Nat × Params Ann)
    | .bind _ _ _ k, acc => joinsIn k acc
    | .join j _ ps b k, acc => joinsIn k (joinsIn b (acc.push (j, ps)))
    | .fn _ _ _ b k, acc | .test _ _ _ _ b k, acc => joinsIn k (joinsIn b acc)
    | .jump .., acc | .ret _, acc | .stop, acc => acc

/-- A parameter of the loop `n` that is better passed as its fields: an object that the loop takes apart.

If the loop does nothing else with it, nobody makes the object any more. An object that the loop also uses
whole is made again from its fields, which costs nothing where the object would have been made anyway: so
every call, from the loop and from outside, has to give one made for it. A call from the loop may also give
the object the loop was given, if it is used whole only where the loop ends, since it is then made once.
A call that gives an object that was there already would make another, and the parameter stays. -/
def split? (fs : Functions) (callers : Callers) (n : Name) (f : Function) (form : Name) : CoreM (Option (Split LCNF.LitValue Ann)) := do
  let params := f.decl.params
  let own := argumentsOf n f.decl.body #[]
  if own.isEmpty || own.any (·.length != params.length) then return none
  for h : i in [0:params.length] do
    let (x, a) := params[i]'(Membership.get_elem_helper h rfl)
    let some fields ← fieldsOf? a.type | continue
    if params.length + fields.types.length > mostParams then continue
    let after := params.drop (i + 1)
    if after.any (·.1 == x) then continue
    let use := useOf n i x {} f.decl.body
    unless use == .never do
      let origins := originsIn f.decl.body (some x)
      let gives := own.map fun as => match as[i]? with
        | some (.var y) => origins[y]?
        | _ => none
      if gives.any (·.isNone) || !gives.any (·.any (·.made)) then continue
      if use == .often && gives.any (·.any (·.given)) then continue
      let outside := (callers.getD n {}).toArray.all fun g => g == n || (fs[g]?.map fun h =>
        let calls := argumentsOf n h.decl.body #[]
        calls.isEmpty ||
          let origins := originsIn h.decl.body none
          calls.all fun as => match as[i]? with
            | some (.var y) => origins.contains y
            | some .erased => false
            | none => true).getD true
      unless outside do continue
    return some {
      function := n, before := params.take i, after, body := f.decl.body, ctor := fields.ctor, form
      object := (x, { a with inductiveType := fields.inductiveType })
      fields := fields.types.map fun type => { type } }
  return none

/-! ## The stage -/

/-- The end of the name of every function of the stage. Lean's compiler finds a function's attributes, and
lungo its source, by the name without it. -/
def mark : String := "_w"

def named (n : Name) : Name := .str n mark

def runPasses (ps : Array LCNF.Pass) (to : LCNF.Purity) (ds : Array (LCNF.Decl .pure)) :
    LCNF.CompilerM (Array (LCNF.Decl to)) := do
  let mut state : (from_ : LCNF.Purity) × Array (LCNF.Decl from_) := ⟨.pure, ds⟩
  for p in ps do
    let out ← LCNF.withPhase p.phase do
      state.fst.withAssertPurity p.phase.toPurity fun h => p.run (h ▸ state.snd)
    state := ⟨_, out⟩
  return state.fst.withAssertPurity to fun h => h ▸ state.snd

/-- The function for Lean's compiler. -/
def toDecl (n : Name) (f : Function) : LCNF.CompilerM (LCNF.Decl .pure) := do
  let (params, scope) ← ({} : Scope).bind f.decl.params
  let body ← toLean f.result scope f.decl.body
  let type := params.foldr (init := f.result) fun p t => .forallE p.binderName p.type t .default
  return {
    name := n
    levelParams := []
    type := type
    params := params
    value := .code body
    safe := f.safe
    recursive := f.recursive
    inlineAttr? := none
  }

/-- Passes of Lean's typed stage that clean up after each transformation. -/
def cleaning : List Name := [`simp, `commonJoinPointArgs, `reduceJpArity, `structProjCases, `floatLetIn]

/-- `f` as Lean's simplifier leaves it. -/
def clean (n : Name) (f : Function) : CoreM Function := LCNF.CompilerM.run (phase := .mono) do
  let passes := LCNF.builtinPassManager.monoPasses.filter (cleaning.contains ·.name)
  let #[d] ← runPasses passes .pure #[← toDecl n f] | throwError "cleaning `{n}` made other functions"
  let .code c := d.value | throwError "cleaning `{n}` left no code"
  function d c

/-- `f` cleaned, with what the transformations of a single function can do: jumps are followed as long as
there are some worth it, tests are answered whose answer is known, and objects are made only where they
are needed. -/
def settle (n : Name) (f : Function) : CoreM Function := do
  let mut f ← clean n f
  for _ in [0:3] do
    let some body := follow? f.decl.body | break
    f ← clean n { f with decl := { f.decl with body := body.know [] } }
  clean n { f with decl := { f.decl with body := (f.decl.body.know []).sink [] } }

/-- The last passes of Lean's compiler, over a group of functions that call each other. Left out, here and
above, is `extendJoinPointContext`. It moves a join point out of the one it stands in and passes it the
fields of an object in place of the object, whose memory is then no longer at hand where the join point
makes another. Merging puts join points into join points often, which is rare in what Lean compiles. -/
def lower (group : Array (Name × Function)) : CoreM (Array Lean.IR.Decl) := LCNF.CompilerM.run (phase := .mono) do
  let passes := (LCNF.builtinPassManager.monoPassesNoLambda ++ LCNF.builtinPassManager.impurePasses).filter
    (fun (p : LCNF.Pass) => p.name != `inferVisibility && p.name != `extendJoinPointContext)
  let out ← runPasses passes .impure (← group.mapM fun (n, f) => toDecl n f)
  LCNF.withPhase .impure <| Lean.IR.toIR out

/-- How often the functions are looked through: what one round merges shows the next what else to do. -/
def rounds : Nat := 3

/-- The functions `roots` still reach. -/
def reachable (fs : Functions) (roots : Array Name) : Functions := Id.run do
  let mut seen : Functions := {}
  let mut work := roots
  while h : work.size > 0 do
    let n := work.back
    work := work.pop
    if seen.contains n then continue
    let some f := fs[n]? | continue
    seen := seen.insert n f
    work := work ++ (callsOf f.decl.body #[]).map (·.1)
  return seen

/-- Marks the stage's functions that are made from an exported one, or from `main`, as exported too. Lean
looks that up by the exact name of a function when it decides which parameters a function borrows: whoever
calls an exported symbol hands every object over. (`@[noinline]` and `@[never_extract]` it finds through the
name that the stage's is made from.) -/
def keepExports (names : Array Name) : CoreM Unit := do
  for n in names do
    let env ← getEnv
    if isExport env n then
      setEnv (← ofExcept <| exportAttr.setParam env (named n) ((getExportNameFor? env n).getD n))

/-- The IR of the program that `roots` reach. The functions have `mark` at the end of their names; what
is not in the result is a function of the runtime or a value of a module's initializer. -/
def compile (roots : Array Name) : CoreM (Array Lean.IR.Decl) := do
  let env ← getEnv
  let gathered ← gather roots
  let here n := if gathered.contains n then named n else n
  keepExports gathered.keysArray
  let mut fs : Functions := gathered.fold (init := {}) fun fs n f =>
    fs.insert (named n) { f with decl := { f.decl with body := rename here f.decl.body } }
  let roots := roots.map here
  let used : NameSet := roots.foldl (·.insert ·) {}
  for _ in [0:rounds] do
    let mut places : Std.HashMap Name Nat := {}
    let mut callers : Callers := {}
    for (n, f) in fs do
      callers := callers.note n f.decl.body
      for (g, _) in callsOf f.decl.body #[] do places := places.insert g (places.getD g 0 + 1)
    for group in groups fs do
      for n in group do
        let some f := fs[n]? | continue
        let now := fs
        -- A loop, or a part of one.
        let loops := (callsOf f.decl.body #[]).any (group.contains ·.1)
        let can (g : Name) : Option MonoDecl := do
          let h ← now[g]?
          -- A constant is computed once; merged, it would be computed at every use.
          guard (!h.decl.params.isEmpty && !group.contains g && !h.recursive)
          guard (!staysApart env g)
          let size := sizeOf h.decl.body
          guard (size ≤ smallSize || (places.getD g 0 == 1 && size ≤ singleSize && (loops || !used.contains g)))
          return h.decl
        let mut n := n
        let mut f ← settle n { f with decl := f.decl.merge can }
        fs := fs.insert n f
        callers := callers.note n f.decl.body
        for i in [0:mostFields] do
          let some s ← split? fs callers n f (.str n s!"_f{i}") | break
          for g in (callers.getD n {}).toArray do
            let some h := fs[g]? | continue
            let h := { h with decl := h.decl.split s }
            fs := fs.insert g h
            callers := callers.note g h.decl.body
          let some whole := fs[n]? | break
          fs := fs.insert n (← settle n whole)
          f ← settle s.form { f with decl := s.decl }
          n := s.form
          fs := fs.insert n f
          callers := callers.note n f.decl.body
    fs := reachable fs roots
  let mut out := #[]
  for group in groups fs do
    out := out ++ (← lower (group.filterMap fun n => fs[n]?.map (n, ·)))
  return out

/-! ## Names outside the stage -/

/-- The definition that a function of the stage comes from. -/
def definition (n : Name) : Name :=
  match n with
  | .str p s => if s == mark then p else definition p
  | .num p _ => definition p
  | .anonymous => .anonymous

/-- A function that stands for a whole definition has that definition's name outside the stage. What was
made of it besides (a form that takes fields, a constant taken out of it) keeps the longer name, which
no function that Lean stored has. -/
def unmark (n : Name) : Name :=
  match n with
  | .str p s => if s == mark then p else n
  | _ => n

partial def unmarked (d : Lean.IR.Decl) : Lean.IR.Decl :=
  match d with
  | .fdecl f xs type b info => .fdecl (unmark f) xs type (body b) info
  | .extern f xs type data => .extern (unmark f) xs type data
where
  body : Lean.IR.FnBody → Lean.IR.FnBody
    | .vdecl x type e k =>
      let e := match e with
        | .fap f ys => .fap (unmark f) ys
        | .pap f ys => .pap (unmark f) ys
        | e => e
      .vdecl x type e (body k)
    | .jdecl j xs v k => .jdecl j xs (body v) (body k)
    | .case t x type alts => .case t x type (alts.map fun
      | .ctor c k => .ctor c (body k)
      | .default k => .default (body k))
    | .set x i y k => .set x i y (body k)
    | .setTag x i k => .setTag x i (body k)
    | .uset x i y k => .uset x i y (body k)
    | .sset x i o y type k => .sset x i o y type (body k)
    | .inc x n c p k => .inc x n c p (body k)
    | .dec x n c p k => .dec x n c p (body k)
    | .del x k => .del x (body k)
    | b => b

end LungoWorker.Whole
