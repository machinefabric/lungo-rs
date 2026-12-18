import BridgeIR.Machine

/-!
# One step of a thread

`step P m i` takes one step of thread `i` of machine `m` running program `P`, or says why it
cannot. A step performs one unit of heap work the thread owes, one instruction of its top IR
frame, or one action of a runtime frame. A call of a runtime primitive is not taken here: it is
returned as an `ExtCall`, which the environment answers (see `BridgeIR.Run`), and `resume`
applies its answer. Everything else is pure.

The rules each case implements are those of `BridgeIR.Semantics`; `BridgeIR.Sound` proves that
every step taken here is a step of that relation.
-/

namespace BridgeIR

/-- What a thread does next. -/
inductive Next where
  /-- It took a step, giving this machine. -/
  | step (m : Machine)
  /-- It calls a runtime primitive, from this machine. -/
  | extern (call : ExtCall) (m : Machine)
  /-- It waits for a task or a constant another thread computes; the machine is unchanged. -/
  | blocked (m : Machine)
  /-- It has nothing left to run; the machine is unchanged. -/
  | finished (m : Machine)
  deriving Inhabited

section

variable (P : Program)

def lookupVar (env : Env) (x : Nat) : Except Fault Val :=
  match env.get? x with
  | some v => .ok v
  | none => .error s!"x_{x} is not bound"

def argVal (env : Env) : Arg → Except Fault Val
  | .erased => .ok .erased
  | .var x => lookupVar env x

def argVals (env : Env) (as : List Arg) : Except Fault (List Val) := as.mapM (argVal env)

/-- Binds parameters to values, checking each value's representation. -/
def bindParams (env : Env) : List Param → List Val → Except Fault Env
  | [], [] => .ok env
  | p :: ps, v :: vs =>
    if v.hasType p.ty then bindParams (env.set p.var v) ps vs
    else .error s!"{v.describe} passed for x_{p.var} of type {p.ty.name}"
  | ps, vs => .error s!"{vs.length} arguments left for {ps.length} parameters"

def lookupDecl (f : String) : Except Fault Decl :=
  match P.decl? f with
  | some d => .ok d
  | none => .error s!"call of {f}, which is not a declaration of the program"

/-- A frame running the body of `d` on `args`. -/
def enter (d : Decl) (args : List Val) : Except Fault IRFrame := do
  let .function (.mk stmts term) := d.body
    | throw s!"{d.name} is not a compiled function"
  if d.params.length != args.length then
    throw s!"{d.name} takes {d.params.length} arguments but is given {args.length}"
  let env ← bindParams #[] d.params args
  return { decl := d.name, env, joins := [], stmts, term }

/-- `lean_inc`: a no-op on tagged scalars. -/
def incVal (h : Heap) : Val → Except Fault Heap
  | .ref a => h.incRef a 1
  | .box _ => .ok h
  | v => .error s!"inc of the scalar {v.describe}"

def incVals (h : Heap) : List Val → Except Fault Heap
  | [] => .ok h
  | v :: vs => do incVals (← incVal h v) vs

/-- The parameters of an extern declaration passed to its implementation: Lean's C emitter
drops erased and `void` ones. -/
def implParams (d : Decl) : List (Param × Nat) :=
  (d.params.zipIdx).filter fun (p, _) => p.ty != .erased && p.ty != .void

/-- How a call of a declaration proceeds. -/
inductive Call where
  /-- Push these frames (the last is the bottom one), with this heap. -/
  | frames (fs : List Frame) (h : Heap)
  /-- Call this runtime primitive. -/
  | prim (symbol : String) (args : List Val) (owned : List Bool) (result : IrType)
  /-- The value is known now. -/
  | value (v : Val)
  /-- Wait for a constant another thread is computing. -/
  | waitConst (name : String)
  /-- Compute a constant first. -/
  | constant (name : String) (f : IRFrame)

/-- Whether `f` is a declaration whose value a module initializer sets. -/
def isInitValue (f : String) : Bool := P.initValues.contains f

/-- A call of the declaration `d` with `args`, the constants computed so far being `consts`. -/
def callDecl (consts : Std.HashMap String ConstState) (h : Heap) (d : Decl) (args : List Val) : Except Fault Call := do
  if d.params.isEmpty && isInitValue P d.name then
    match consts[d.name]? with
    | some (.value v) => return .value v
    | _ => throw s!"{d.name} is read before its initializer has run"
  match d.body with
  | .function _ =>
    if d.params.isEmpty then
      match consts[d.name]? with
      | some (.value v) => return .value v
      | some .computing => return .waitConst d.name
      | none => return .constant d.name (← enter d [])
    return .frames [.ir (← enter d args)] h
  | .extern _ selected exportedBy =>
    let ps := implParams d
    let vals := ps.map fun (_, i) => args.getD i .erased
    match exportedBy with
    | some implName =>
      let impl ← lookupDecl P implName
      if impl.params.length != ps.length then
        throw s!"{impl.name} implements {d.name} with {impl.params.length} parameters for {ps.length}"
      -- Lean lends what the implementation consumes: retain it. Lean passes owned what the
      -- implementation borrows: release it after the call.
      let pairs := (ps.map (·.1)).zip impl.params
      let retain := (pairs.zip vals).filterMap fun ((p, q), v) => if p.borrow && !q.borrow && p.ty.isObject then some v else none
      let release := (pairs.zip vals).filterMap fun ((p, q), v) => if !p.borrow && q.borrow && p.ty.isObject then some v else none
      let h ← incVals h retain
      let f ← enter impl vals
      return .frames [.ir f, .release release] h
    | none =>
      -- The primitive is named by the entry's C symbol, or, for an entry that names none, by the
      -- declaration, as lungo resolves externs.
      let key ← match selected with
        | .standard _ sym => pure sym
        | .adhoc _ | .inline .. => pure d.name
        | .opaque => throw s!"{d.name} is an extern with an opaque entry"
      return .prim key vals (ps.map fun (p, _) => !p.borrow && p.ty.isObject) d.result

/-! ## Expressions -/

/-- A constructor object for `info` with fields `vs`, or its tagged scalar. -/
def mkCtor (h : Heap) (info : CtorInfo) (vs : List Val) : Heap × Val :=
  if info.isScalar then (h, .box info.tag)
  else
    let (h, a) := h.alloc (.ctor info.tag vs.toArray (ByteArray.mk (Array.replicate (8 * info.usize + info.ssize) 0)))
    (h, .ref a)

def ctorOf (h : Heap) (v : Val) : Except Fault (Addr × Nat × Array Val × ByteArray) := do
  let .ref a := v | throw s!"{v.describe} is not a constructor object"
  match ← h.obj a with
  | .ctor tag objs sc => return (a, tag, objs, sc)
  | o => throw s!"@{a} is a {o.kind}, not a constructor object"

/-- The byte offset in the scalar area of a field `words` words plus `bytes` bytes from the
start of the fields of a constructor with `size` object fields. -/
def scalarOffset (size words bytes : Nat) : Except Fault Nat :=
  if size ≤ words then .ok (8 * (words - size) + bytes)
  else .error s!"scalar access at word {words}, inside the {size} object fields"

/-- `lean_unbox_*` for a variable bound as `ty`. -/
def unbox (h : Heap) (v : Val) (ty : IrType) : Except Fault Val := do
  match ty with
  | .uint8 | .uint16 | .uint32 =>
    let .box n := v | throw s!"unbox to {ty.name} of {v.describe}, which is not a tagged scalar"
    ofScalarBits ty n
  | .uint64 | .usize | .float | .float32 =>
    let (_, _, objs, sc) ← ctorOf h v
    if objs.size != 0 then throw s!"unbox to {ty.name} of a constructor with object fields"
    ofScalarBits ty (← readLE sc 0 (scalarWidth ty).get!)
  | _ => throw s!"unbox bound as {ty.name}"

/-- `lean_box_*` of the scalar `v` of type `ty`. -/
def box (h : Heap) (v : Val) (ty : IrType) : Except Fault (Heap × Val) := do
  let bits ← scalarBits v ty
  match ty with
  | .uint8 | .uint16 | .uint32 => return (h, .box bits)
  | .uint64 | .usize | .float | .float32 =>
    let w := (scalarWidth ty).get!
    let sc ← writeLE (ByteArray.mk (Array.replicate w 0)) 0 w bits
    let (h, a) := h.alloc (.ctor 0 #[] sc)
    return (h, .ref a)
  | _ => throw s!"box of type {ty.name}"

/-- A numeric literal bound as `ty`. -/
def numLit (h : Heap) (n : Nat) (ty : IrType) : Except Fault (Heap × Val) :=
  match scalarWidth ty, ty with
  | _, .float | _, .float32 => .error s!"numeric literal bound as {ty.name}"
  | some w, _ =>
    if n < 2 ^ (8 * w) then do return (h, ← ofScalarBits ty n)
    else .error s!"literal {n} does not fit {ty.name}"
  | none, _ => .ok (natVal h n)

/-- The result of evaluating an expression that is not a call. -/
structure Eval where
  heap : Heap
  val : Val
  work : List Work := []

/-- Evaluates `e`, bound as `ty`, when it is not a call. -/
def evalExpr (h : Heap) (env : Env) (ty : IrType) : Expr → Except Fault Eval
  | .ctor info as => do
    let vs ← argVals env as
    let (h, v) := mkCtor h info vs
    return { heap := h, val := v }
  | .reset n x => do
    let v ← lookupVar env x
    let .ref a := v | throw s!"reset of {v.describe}"
    if ← h.isExclusive a then
      -- `lean_ctor_release` of the first `n` fields: release each and clear it.
      let (_, tag, objs, sc) ← ctorOf h v
      if n > objs.size then throw s!"reset of {n} fields of a constructor with {objs.size}"
      let released := (objs.toList.take n).map Work.dec
      let cleared := (List.range n).foldl (fun o i => o.set! i (.box 0)) objs
      return { heap := ← h.setObj a (.ctor tag cleared sc), val := v, work := released }
    else
      let (h, w) ← h.decRef a
      return { heap := h, val := .box 0, work := w }
  | .reuse x info upd as => do
    let vs ← argVals env as
    match ← lookupVar env x with
    | .box _ =>
      let (h, v) := mkCtor h info vs
      return { heap := h, val := v }
    | v@(.ref a) =>
      let (_, tag, objs, sc) ← ctorOf h v
      if objs.size != info.size || sc.size != 8 * info.usize + info.ssize then
        throw s!"reuse of a constructor of another layout for {info.name}"
      let h ← h.setObj a (.ctor (if upd then info.tag else tag) vs.toArray sc)
      return { heap := h, val := v }
    | v => throw s!"reuse of {v.describe}"
  | .proj i x => do
    let (_, _, objs, _) ← ctorOf h (← lookupVar env x)
    match objs[i]? with
    | some v => return { heap := h, val := v }
    | none => throw s!"proj {i} of a constructor with {objs.size} object fields"
  | .uproj i x => do
    let (_, _, objs, sc) ← ctorOf h (← lookupVar env x)
    let off ← scalarOffset objs.size i 0
    return { heap := h, val := ← ofScalarBits .usize (← readLE sc off 8) }
  | .sproj n off x => do
    let (_, _, objs, sc) ← ctorOf h (← lookupVar env x)
    let some w := scalarWidth ty | throw s!"sproj bound as {ty.name}"
    let o ← scalarOffset objs.size n off
    return { heap := h, val := ← ofScalarBits ty (← readLE sc o w) }
  | .pap f as => do
    let vs ← argVals env as
    let some d := P.decl? f | throw s!"closure over {f}, which is not a declaration of the program"
    let (h, a) := h.alloc (.closure f d.params.length vs.toArray)
    return { heap := h, val := .ref a }
  | .box bty x => do
    let (h, v) ← box h (← lookupVar env x) bty
    return { heap := h, val := v }
  | .unbox x => do return { heap := h, val := ← unbox h (← lookupVar env x) ty }
  | .lit (.num n) => do
    let (h, v) ← numLit h n ty
    return { heap := h, val := v }
  | .lit (.str s) => do
    let (h, a) := h.alloc (.string s)
    return { heap := h, val := .ref a }
  | .isShared x => do
    let v ← lookupVar env x
    let .ref a := v | throw s!"isShared of {v.describe}"
    return { heap := h, val := .u8 (if ← h.isExclusive a then 0 else 1) }
  | .fap .. | .ap .. => throw "a call is not evaluated as an expression"

/-! ## Statements and terminators -/

/-- Sets field `i` of the constructor `v`. -/
def setField (h : Heap) (v : Val) (i : Nat) (w : Val) : Except Fault Heap := do
  let (a, tag, objs, sc) ← ctorOf h v
  if i ≥ objs.size then throw s!"set of field {i} of a constructor with {objs.size} object fields"
  h.setObj a (.ctor tag (objs.set! i w) sc)

/-- Writes `w`, of type `ty`, `words` words plus `bytes` bytes into the fields of `v`. -/
def setScalar (h : Heap) (v : Val) (words bytes : Nat) (w : Val) (ty : IrType) : Except Fault Heap := do
  let (a, tag, objs, sc) ← ctorOf h v
  let some width := scalarWidth ty | throw s!"scalar store of type {ty.name}"
  let off ← scalarOffset objs.size words bytes
  let sc ← writeLE sc off width (← scalarBits w ty)
  h.setObj a (.ctor tag objs sc)

/-- The tag a `case` dispatches on. -/
def caseTag (h : Heap) (v : Val) (ty : IrType) : Except Fault Nat := do
  match v, ty with
  | .u8 b, .uint8 => return b.toNat
  | .u16 b, .uint16 => return b.toNat
  | .u32 b, .uint32 => return b.toNat
  | .box n, _ => if ty.isObject then return n else throw s!"case on box({n}) declared as {ty.name}"
  | .ref a, _ =>
    if !ty.isObject then throw s!"case on @{a} declared as {ty.name}"
    match ← h.obj a with
    | .ctor tag .. => return tag
    | o => throw s!"case on a {o.kind}"
  | v, ty => throw s!"case on {v.describe} declared as {ty.name}"

/-- The alternative for `tag`: the constructor alternative with that tag, otherwise the default
alternative. -/
def selectAlt (tag : Nat) : List Alt → Option Block
  | [] => none
  | .ctor info b :: alts => if info.tag == tag then some b else selectAlt tag alts
  | .default b :: _ => some b

def lookupJoin (joins : List (Nat × JoinPoint)) (j : Nat) : Except Fault JoinPoint :=
  match joins.lookup j with
  | some jp => .ok jp
  | none => .error s!"jump to block_{j}, which is not in scope"

/-- The thread with its top frame replaced. -/
def Thread.withTop (t : Thread) (fs : List Frame) (rest : List Frame) : Thread :=
  { t with stack := fs ++ rest }

/-- Performs one unit of heap work. -/
def doWork (h : Heap) : Work → Except Fault (Heap × List Work)
  | .dec (.ref a) => h.decRef a
  | .dec (.box _) => .ok (h, [])
  | .dec v => .error s!"release of the scalar {v.describe}"
  | .persist (.ref a) => do
    let c ← h.get a
    if c.rc == 0 then return (h, [])
    return (h.put a { c with rc := 0 }, c.obj.children.map .persist)
  | .persist _ => .ok (h, [])
  | .dropPromise t => do
    let c ← h.get t
    match c.obj with
    | .task .pending => return (h.put t { c with obj := .task (.done (.box 0)) }, [.dec (.ref t)])
    | .task (.done _) => return (h, [.dec (.ref t)])
    | o => throw s!"the promise's task @{t} is a {o.kind}"

/-- The values of an IO result object: `ok a` (tag 0) or `error e` (tag 1). -/
def ioResult (h : Heap) (r : Val) : Except Fault (Bool × Val) := do
  let (_, tag, objs, _) ← ctorOf h r
  match tag, objs.toList with
  | 0, [a] => return (true, a)
  | 1, [e] => return (false, e)
  | _, _ => throw s!"{r.describe} is not an IO result"

/-- The Lean list of strings `ss`. -/
def mkStringList (h : Heap) : List String → Heap × Val
  | [] => (h, .box 0)
  | s :: ss =>
    let (h, tail) := mkStringList h ss
    let (h, a) := h.alloc (.string s)
    let (h, c) := h.alloc (.ctor 1 #[.ref a, tail] ByteArray.empty)
    (h, .ref c)

/-- The arguments of a call of `params` from C: `void` parameters are not passed. -/
def fillArgs : List Param → List Val → Except Fault (List Val)
  | [], [] => .ok []
  | p :: ps, vs =>
    if p.ty == .void then do return .erased :: (← fillArgs ps vs)
    else match vs with
      | v :: vs => do return v :: (← fillArgs ps vs)
      | [] => .error "too few arguments for a runtime export"
  | [], _ => .error "too many arguments for a runtime export"

/-- Frames calling the Lean definition that provides the runtime export `symbol`, passing `args`
owned, as the C runtime does; the definition's borrowed parameters are released after it. -/
def callExport (symbol : String) (args : List Val) : Except Fault (List Frame) := do
  let some name := P.export? symbol | throw s!"the program does not provide the runtime export {symbol}"
  let d ← lookupDecl P name
  let all ← fillArgs d.params args
  let release := (d.params.zip all).filterMap fun (p, v) => if p.borrow && p.ty.isObject && p.ty != .void then some v else none
  return [.ir (← enter d all), .release release]

/-- What `localStep` finds. -/
inductive LocalResult where
  /-- A local step, giving this frame and heap and owing this work. -/
  | local (r : IRFrame × Heap × List Work)
  /-- The next instruction is not local; the frame and heap, unchanged. -/
  | other (f : IRFrame) (h : Heap)

/-- One step of the IR frame `f` that stays within it: a statement other than a call, a jump, or
a `case`. Returns the frame, the heap, and the heap work the step owes (`.local`); or, when the
next instruction is a call, a return or `unreachable`, the frame and heap it was given
(`.other`). -/
def localStep (h : Heap) (f : IRFrame) : Except Fault LocalResult := do
  match f.stmts with
  | [] =>
    match f.term with
    | .jmp j as =>
      let (ps, .mk stmts term) ← lookupJoin f.joins j
      let vs ← argVals f.env as
      if ps.length != vs.length then throw s!"jump to block_{j} with {vs.length} arguments for {ps.length}"
      let env ← bindParams f.env ps vs
      return .local ({ f with env, stmts, term }, h, [])
    | .case _ x ty alts =>
      let tag ← caseTag h (← lookupVar f.env x) ty
      let some (.mk stmts term) := selectAlt tag alts | throw s!"case on tag {tag} has no alternative for it"
      return .local ({ f with stmts, term }, h, [])
    | .ret _ | .unreachable => return .other f h
  | s :: ss =>
    match s with
    | .join j ps b => return .local ({ f with joins := (j, (ps, b)) :: f.joins, stmts := ss }, h, [])
    | .set x idx a => return .local ({ f with stmts := ss }, ← setField h (← lookupVar f.env x) idx (← argVal f.env a), [])
    | .setTag x tag => do
      let (a, _, objs, sc) ← ctorOf h (← lookupVar f.env x)
      return .local ({ f with stmts := ss }, ← h.setObj a (.ctor tag objs sc), [])
    | .uset x idx y =>
      return .local ({ f with stmts := ss }, ← setScalar h (← lookupVar f.env x) idx 0 (← lookupVar f.env y) .usize, [])
    | .sset x idx off y ty =>
      return .local ({ f with stmts := ss }, ← setScalar h (← lookupVar f.env x) idx off (← lookupVar f.env y) ty, [])
    | .inc x n checked persistent =>
      if persistent then return .local ({ f with stmts := ss }, h, [])
      match ← lookupVar f.env x with
      | .ref a => return .local ({ f with stmts := ss }, ← h.incRef a n, [])
      | .box k => if checked then return .local ({ f with stmts := ss }, h, []) else throw s!"unchecked inc of box({k})"
      | v => throw s!"inc of the scalar {v.describe}"
    | .dec x n checked persistent =>
      if n != 1 then throw s!"dec by {n}"
      if persistent then return .local ({ f with stmts := ss }, h, [])
      match ← lookupVar f.env x with
      | .ref a => let (h, w) ← h.decRef a; return .local ({ f with stmts := ss }, h, w)
      | .box k => if checked then return .local ({ f with stmts := ss }, h, []) else throw s!"unchecked dec of box({k})"
      | v => throw s!"dec of the scalar {v.describe}"
    | .del x =>
      -- `lean_del_object`: frees an object without touching its fields; a no-op on a tagged scalar.
      match ← lookupVar f.env x with
      | .ref a => return .local ({ f with stmts := ss }, ← h.free a, [])
      | .box _ => return .local ({ f with stmts := ss }, h, [])
      | v => throw s!"del of the scalar {v.describe}"
    | .bind _ _ (.fap ..) | .bind _ _ (.ap ..) => return .other f h
    | .bind x ty e =>
      let r ← evalExpr P h f.env ty e
      if !r.val.hasType ty then throw s!"{r.val.describe} bound as {ty.name}"
      return .local ({ f with env := f.env.set x r.val, stmts := ss }, r.heap, r.work)

/-- Local steps of `f`, up to `fuel` of them and at least one, stopping after one that owes heap
work (which the thread performs first) or before an instruction that is not local. -/
def localSteps (h : Heap) (f : IRFrame) (w : List Work) : Nat → Except Fault (IRFrame × Heap × List Work)
  | 0 => .ok (f, h, w)
  | fuel + 1 => do
    if !w.isEmpty then return (f, h, w)
    match ← localStep P h f with
    | .local (f, h, w) => localSteps h f w fuel
    | .other f h => return (f, h, w)

/-- Steps an IR frame takes in a row, when they stay within it. -/
def localFuel : Nat := 64

/-- What `lean_apply_n` does with the closure at `a` (counted `rc`) once it has its fixed
arguments: when `move` and the closure is exclusive, the arguments move out and the closure is
freed; otherwise the arguments are retained and the closure released. -/
def releaseClosure (h : Heap) (a : Addr) (rc : Nat) (fixed : Array Val) (move : Bool) :
    Except Fault (Heap × List Work) := do
  if move && rc == 1 then return (← h.free a, [])
  (← incVals h fixed.toList).decRef a

/-- The stack below a closure's call when it is applied to `args` and takes `first` of them: the
application of its result to the others, if any. -/
def applyBelow (args : List Val) (first : Nat) (rest : List Frame) : List Frame :=
  if (args.drop first).isEmpty then rest else .apply (args.drop first) :: rest

/-- The callee's frame when the call `let x := …` followed by `ss` and `term` is a tail call:
the call is the block's last statement and the block returns its result. -/
def tailCallee (fs : List Frame) (x : Nat) (ss : List Stmt) (term : Terminator) : Option IRFrame :=
  match fs, ss, term with
  | [.ir callee], [], .ret (.var r) => if r == x then some callee else none
  | _, _, _ => none

/-- Runs the IR frame `f` of thread `t` (`rest` is the stack below it): local steps, or the call,
return or `unreachable` its next instruction is. -/
def stepIR (m : Machine) (h : Heap) (i : Nat) (t : Thread) (f : IRFrame) (rest : List Frame) : Except Fault Next := do
  match ← localStep P h f with
  | .local (f, h, w) =>
    let (f, h, w) ← localSteps P h f w localFuel
    return .step (m.put h i { t with stack := .ir f :: rest, work := w ++ t.work })
  | .other f h =>
  match f.stmts with
  | [] =>
    match f.term with
    | .ret a =>
      let v ← argVal f.env a
      return .step (m.put h i { t with stack := rest, ret := some v })
    | .unreachable =>
      return .extern { thread := i, symbol := "lean_internal_panic_unreachable", args := [], owned := [],
                       result := .object } (m.put h i { t with stack := .ir f :: rest })
    | _ => throw "a local step was not taken"
  | .bind _ _ (.ap y as) :: _ =>
    let c ← lookupVar f.env y
    let vs ← argVals f.env as
    return .step (m.put h i { t with stack := .apply vs :: .ir f :: rest, ret := some c })
  | .bind x ty (.fap g as) :: ss =>
    let d ← lookupDecl P g
    let vs ← argVals f.env as
    match ← callDecl P m.consts h d vs with
    | .value v =>
      if !v.hasType ty then throw s!"{g} returns {v.describe}, bound as {ty.name}"
      return .step (m.put h i { t with stack := .ir { f with env := f.env.set x v, stmts := ss } :: rest })
    | .frames fs h' =>
      match tailCallee fs x ss f.term with
      -- A tail call replaces the caller's frame.
      | some callee => return .step (m.put h' i { t with stack := .ir callee :: rest })
      | none => return .step (m.put h' i { t with stack := fs ++ .ir f :: rest })
    | .prim sym args owned result =>
      return .extern { thread := i, symbol := sym, args, owned, result, retryable := true } (m.put h i { t with stack := .ir f :: rest })
    | .waitConst c => return .step (m.put h i { t with stack := .awaitConst c :: .ir f :: rest })
    | .constant c callee =>
      return .step ({ m with consts := m.consts.insert c .computing }.put h i
        { t with stack := .ir callee :: .constant c :: .ir f :: rest })
  | _ => throw "a local step was not taken"

/-- Applies the closure `c` to `args` (`lean_apply_n`), on thread `t` whose stack below the
application is `rest`. -/
def applyClosure (m : Machine) (h : Heap) (i : Nat) (t : Thread) (c : Val) (args : List Val) (rest : List Frame) :
    Except Fault Next := do
  match c with
  | .box _ =>
    -- An erased proof: the arguments are released and the proof returned.
    return .step (m.put h i { t with stack := rest, ret := some c, work := args.map .dec ++ t.work })
  | .ref a =>
    let cell ← h.get a
    let .closure fn arity fixed := cell.obj | throw s!"application of a {cell.obj.kind}"
    let n := args.length
    let k := fixed.size
    if k + n < arity then
      -- A new closure with more arguments fixed.
      let (h, w) ← releaseClosure h a cell.rc fixed true
      let (h, a') := h.alloc (.closure fn arity (fixed ++ args.toArray))
      return .step (m.put h i { t with stack := rest, ret := some (.ref a'), work := w ++ t.work })
    let first := arity - k
    let callArgs := fixed.toList ++ args.take first
    let (h, w) ← releaseClosure h a cell.rc fixed (k + n == arity)
    let below := applyBelow args first rest
    let d ← lookupDecl P fn
    match ← callDecl P m.consts h d callArgs with
    | .frames fs h' =>
      return .step (m.put h' i { t with stack := fs ++ below, work := w ++ t.work })
    | .prim sym pargs owned result =>
      return .extern { thread := i, symbol := sym, args := pargs, owned, result }
        (m.put h i { t with stack := below, work := w ++ t.work })
    | .value v => return .step (m.put h i { t with stack := below, ret := some v, work := w ++ t.work })
    | .waitConst _ | .constant .. => throw s!"application of a closure over the constant {fn}"
  | v => throw s!"application of {v.describe}"

/-- The states of the tasks `tasks`. -/
def taskStates (h : Heap) (tasks : List Addr) : Except Fault (List TaskState) :=
  tasks.mapM fun a => do
    match ← h.obj a with
    | .task st => pure st
    | o => throw s!"wait for a {o.kind}"

/-- The value of the first computed task. -/
def firstDone : List TaskState → Option Val
  | [] => none
  | .done v :: _ => some v
  | .pending :: sts => firstDone sts

/-- Whether every thread but `i` has finished. -/
def othersFinished (m : Machine) (i : Nat) : Bool :=
  (m.threads.toList.zipIdx).all fun (th, k) => k == i || (th.stack.isEmpty && th.ret.isNone)

/-- The exit code `main` returning `x` gives. -/
def exitCodeOf (x : Val) : Except Fault UInt32 :=
  if P.entry.any (·.returnsExitCode) then
    match x with
    | .box n => pure (UInt32.ofNat n)
    | x => throw s!"main returned {x.describe}, not a UInt32"
  else pure 0

/-- The arguments `main` is called with: the command line, when it takes it, and the world. -/
def mainArgs (h : Heap) (e : EntryPoint) (args : List String) : Heap × List Val :=
  if e.takesArgs then
    let (h, l) := mkStringList h args
    (h, [l, .erased])
  else (h, [.erased])

/-- Frame `f` of thread `t` receives the value `v` returned to it. -/
def receive (m : Machine) (h : Heap) (i : Nat) (t : Thread) (v : Val) (f : Frame) (rest : List Frame) : Except Fault Next := do
  let set (t' : Thread) (h' : Heap := h) (m' : Machine := m) : Next := .step (m'.put h' i t')
  match f with
  | .ir fr =>
    match fr.stmts with
    | .bind x ty (.fap ..) :: ss | .bind x ty (.ap ..) :: ss =>
      if !v.hasType ty then throw s!"{v.describe} returned for x_{x} of type {ty.name}"
      return set { t with stack := .ir { fr with env := fr.env.set x v, stmts := ss } :: rest, ret := none }
    | _ => throw s!"{v.describe} returned to {fr.decl}, which is not waiting for a call"
  | .apply args => applyClosure P m h i { t with ret := none } v args rest
  | .release vals => return set { t with stack := rest, work := vals.map .dec ++ t.work }
  | .thunk a =>
    let (c, h) ← h.take a
    let .thunk .forcing := c.obj | throw s!"@{a} is a {c.obj.kind}, not a thunk being forced"
    let h ← incVal (h.put a { c with obj := .thunk (.value v) }) v
    return set { t with stack := rest } h
  | .constant c =>
    return set { t with stack := rest, work := .persist v :: t.work } h { m with consts := m.consts.insert c (.value v) }
  | .bindTask =>
    let .ref a := v | throw s!"Task.bind's function returned {v.describe}, not a task"
    return set { t with stack := .await a [v] :: rest, ret := none }
  | .resolve task =>
    let (c, h) ← h.take task
    let .task .pending := c.obj | throw s!"@{task} is not a pending task"
    let h := h.put task { c with obj := .task (.done v) }
    return set { t with stack := rest, ret := none, work := .dec (.ref task) :: t.work } h
  | .initResult init =>
    let (ok, x) ← ioResult h v
    if ok then
      match init with
      | .io _ => return set { t with stack := rest, ret := none, work := .dec v :: t.work }
      | .value d _ =>
        let decl ← lookupDecl P d
        if decl.result.isScalar then
          let s ← unbox h x decl.result
          return set { t with stack := rest, ret := none, work := .dec v :: t.work }
            h { m with consts := m.consts.insert d (.value s) }
        return set { t with stack := rest, ret := none, work := .persist x :: .dec v :: t.work }
          h { m with consts := m.consts.insert d (.value x) }
    -- An initializer failed: `main` does not run; the error is reported once every task is done.
    let h ← incVal h x
    let fs ← callExport P "lean_io_error_to_string" [x]
    return set { t with stack := .quiesce :: fs ++ [.uncaught], ret := none, work := .dec v :: t.work }
      h { m with initializing := false }
  | .mainResult =>
    let (ok, x) ← ioResult h v
    if ok then
      let code ← exitCodeOf P x
      return set { t with stack := rest, ret := none, work := .dec v :: t.work } h { m with exitCode := some code }
    let h ← incVal h x
    let fs ← callExport P "lean_io_error_to_string" [x]
    return set { t with stack := .quiesce :: fs ++ .uncaught :: rest, ret := none, work := .dec v :: t.work } h
  | .applyFn g => return set { t with stack := .apply [v] :: rest, ret := some g }
  | .uncaught =>
    return .extern { thread := i, symbol := "lean_io_result_show_error", args := [v], owned := [true], result := .object }
      (m.put h i { t with stack := rest, ret := none })
  | .replace w => return set { t with stack := rest, ret := some w, work := .dec v :: t.work }
  | .ioError =>
    let (h, a) := h.alloc (.ctor 1 #[v] ByteArray.empty)
    return set { t with stack := rest, ret := some (.ref a) } h
  | .stream s =>
    return set { t with stack := rest, work := .persist v :: t.work } h { m with streams := m.streams.insert s.index v }
  | .awaitConst _ | .awaitThunk _ | .quiesce | .await .. | .awaitAny _ | .init _ | .main =>
    throw "a value was returned to a frame that is not waiting for one"

/-- Frame `f` of thread `t`, which receives no value, runs. -/
def run (m : Machine) (h : Heap) (i : Nat) (t : Thread) (f : Frame) (rest : List Frame) : Except Fault Next := do
  match f with
  | .ir fr => stepIR P m h i t fr rest
  | .await task release =>
    match ← h.obj task with
    | .task (.done v) =>
      let h ← incVal h v
      return .step (m.put h i { t with stack := rest, ret := some v, work := release.map .dec ++ t.work })
    | .task .pending => return .blocked (m.put h i { t with stack := f :: rest })
    | o => throw s!"wait for a {o.kind}"
  | .awaitAny tasks =>
    match firstDone (← taskStates h tasks) with
    | some v =>
      let h ← incVal h v
      return .step (m.put h i { t with stack := rest, ret := some v })
    | none => return .blocked (m.put h i { t with stack := f :: rest })
  | .awaitConst c =>
    match m.consts[c]? with
    | some (.value v) => return .step (m.put h i { t with stack := rest, ret := some v })
    | _ => return .blocked (m.put h i { t with stack := f :: rest })
  | .awaitThunk a =>
    match ← h.obj a with
    | .thunk (.value v) =>
      let h ← incVal h v
      return .step (m.put h i { t with stack := rest, ret := some v })
    | .thunk _ => return .blocked (m.put h i { t with stack := f :: rest })
    | o => throw s!"wait for a {o.kind}, not a thunk"
  | .quiesce =>
    if othersFinished m i then return .step (m.put h i { t with stack := rest }) else return .blocked (m.put h i { t with stack := f :: rest })
  | .init [] => return .step (m.put h i { t with stack := rest })
  | .init (init :: inits) =>
    let callee ← enter (← lookupDecl P init.fn) [.erased]
    return .step (m.put h i { t with stack := .ir callee :: .initResult init :: .init inits :: rest })
  | .main =>
    let some e := P.entry | throw "the program has no main"
    let d ← lookupDecl P e.decl
    let m := { m with initializing := false }
    let (h, args) := mainArgs h e m.args
    let callee ← enter d (args.take d.params.length)
    return .step (m.put h i { t with stack := .ir callee :: .mainResult :: rest })
  | _ => throw "a frame waiting for a value runs without one"

/-- One step of thread `i`. The thread is taken out of the machine while it steps, so that its
frames are updated in place. -/
def step (m : Machine) (i : Nat) : Except Fault Next := do
  let t ← m.thread i
  -- The heap and the thread are taken out of the machine while the thread steps, so that what it
  -- updates is not shared with the machine it came from.
  let h := m.heap
  let m := m.put {} i default
  match t.work with
  | w :: ws =>
    let (h, more) ← doWork h w
    return .step (m.put h i { t with work := more ++ ws })
  | [] =>
    match t.ret, t.stack with
    | none, [] => return .finished (m.put h i t)
    | some v, [] => throw s!"{v.describe} returned with no frame to receive it"
    -- The thread is passed without its stack, so that the frames it steps are not shared.
    | some v, f :: rest => receive P m h i { t with stack := [] } v f rest
    | none, f :: rest => run P m h i { t with stack := [] } f rest

/-- The machine after the primitive `call` answered `out`, `m` being the machine the primitive
left: its frames and value go to the calling thread, and the owned arguments it did not take
over are released. -/
def resume (m : Machine) (call : ExtCall) (out : Outcome) : Except Fault Machine := do
  let t ← m.thread call.thread
  let release := ((call.args.zip call.owned).zipIdx).filterMap fun ((v, o), k) =>
    if o && !out.consumed.contains k then some (Work.dec v) else none
  return m.setThread call.thread { t with stack := out.frames ++ t.stack, ret := out.ret, work := release ++ t.work }

end

end BridgeIR
