import BridgeIR.Step

/-!
# The operational semantics of Bridge IR

The small-step semantics, as an inductive relation with one constructor per rule. A rule says
when a machine steps to another: which instruction the thread runs, what it must find in its
frame and in the heap, and what changes. Its premises use the definitions of the runtime model
(`BridgeIR.Value`, `BridgeIR.Machine`, and the small functions of `BridgeIR.Step` that read and
write objects as `lean.h` lays them out); no premise runs a program.

* `Local P h f r`: the IR frame `f` takes a step that stays within it — a statement other than a
  call, a jump, or a `case` — giving the frame, the heap and the heap work in `r`.
* `Step P Ans m m'`: some thread of machine `m` takes a step, giving `m'`. A call of a runtime
  primitive is a step whose outcome the environment chooses: `Ans` relates the machine at the
  call to the primitive's answer and the machine after it. The semantics allows any thread to
  step; the interpreter runs one schedule of them.

`BridgeIR.Sound` proves that every step the interpreter (`BridgeIR.step`) takes is a step of
this relation. The table in `lungo-rs/semantics/README.md` names the rule of every instruction.
-/

namespace BridgeIR

variable (P : Program)

/-- The evaluation of the expressions that are not calls, as `lean.h` performs them. -/
inductive Evaluates : Heap → Env → IrType → Expr → Eval → Prop where
  /-- `ctor_c ys`: a constructor object with the arguments as fields, or `box(c)` when it has
  no fields. -/
  | ctor {h env ty info as vs} :
      argVals env as = .ok vs →
      Evaluates h env ty (.ctor info as) { heap := (mkCtor h info vs).1, val := (mkCtor h info vs).2 }
  /-- `reset n x` of an exclusive object: its first `n` fields are released and cleared, and the
  object is kept for reuse. -/
  | resetExclusive {h env ty n x a a' tag objs sc h'} :
      lookupVar env x = .ok (.ref a) → h.isExclusive a = .ok true →
      ctorOf h (.ref a) = .ok (a', tag, objs, sc) → n ≤ objs.size →
      h.setObj a (.ctor tag ((List.range n).foldl (fun o i => o.set! i (.box 0)) objs) sc) = .ok h' →
      Evaluates h env ty (.reset n x) { heap := h', val := .ref a, work := (objs.toList.take n).map Work.dec }
  /-- `reset n x` of a shared object: it is released, and `box(0)` says nothing is reused. -/
  | resetShared {h env ty n x a h' w} :
      lookupVar env x = .ok (.ref a) → h.isExclusive a = .ok false → h.decRef a = .ok (h', w) →
      Evaluates h env ty (.reset n x) { heap := h', val := .box 0, work := w }
  /-- `reuse x in ctor_c ys` when nothing was reset: a new constructor object. -/
  | reuseFresh {h env ty x info u as vs k} :
      argVals env as = .ok vs → lookupVar env x = .ok (.box k) →
      Evaluates h env ty (.reuse x info u as) { heap := (mkCtor h info vs).1, val := (mkCtor h info vs).2 }
  /-- `reuse x in ctor_c ys` of a reset object of the same layout: it becomes the constructor,
  its tag rewritten when `u` says so. -/
  | reuseObject {h env ty x info u as vs a a' tag objs sc h'} :
      argVals env as = .ok vs → lookupVar env x = .ok (.ref a) →
      ctorOf h (.ref a) = .ok (a', tag, objs, sc) →
      objs.size = info.size → sc.size = 8 * info.usize + info.ssize →
      h.setObj a (.ctor (if u then info.tag else tag) vs.toArray sc) = .ok h' →
      Evaluates h env ty (.reuse x info u as) { heap := h', val := .ref a }
  /-- `proj i x`: the field, borrowed. -/
  | proj {h env ty i x v a tag objs sc w} :
      lookupVar env x = .ok v → ctorOf h v = .ok (a, tag, objs, sc) → objs[i]? = some w →
      Evaluates h env ty (.proj i x) { heap := h, val := w }
  /-- `uproj i x`: the word `i` words from the start of the fields. -/
  | uproj {h env ty i x v a tag objs sc off bits w} :
      lookupVar env x = .ok v → ctorOf h v = .ok (a, tag, objs, sc) →
      scalarOffset objs.size i 0 = .ok off → readLE sc off 8 = .ok bits →
      ofScalarBits .usize bits = .ok w →
      Evaluates h env ty (.uproj i x) { heap := h, val := w }
  /-- `sproj n o x`: the scalar of type `ty` `n` words plus `o` bytes from the start of the
  fields. -/
  | sproj {h env ty n o x v a tag objs sc width off bits w} :
      lookupVar env x = .ok v → ctorOf h v = .ok (a, tag, objs, sc) → scalarWidth ty = some width →
      scalarOffset objs.size n o = .ok off → readLE sc off width = .ok bits →
      ofScalarBits ty bits = .ok w →
      Evaluates h env ty (.sproj n o x) { heap := h, val := w }
  /-- `pap c ys`: a closure of the declaration with the arguments fixed. -/
  | pap {h env ty g as vs d} :
      argVals env as = .ok vs → P.decl? g = some d →
      Evaluates h env ty (.pap g as)
        { heap := (h.alloc (.closure g d.params.length vs.toArray)).1,
          val := .ref (h.alloc (.closure g d.params.length vs.toArray)).2 }
  /-- `box x`: the scalar boxed as `lean_box_*` boxes it. -/
  | box {h env ty bty x v h' w} :
      lookupVar env x = .ok v → BridgeIR.box h v bty = .ok (h', w) →
      Evaluates h env ty (.box bty x) { heap := h', val := w }
  /-- `unbox x`: the scalar of type `ty` a boxed value holds. -/
  | unbox {h env ty x v w} :
      lookupVar env x = .ok v → BridgeIR.unbox h v ty = .ok w →
      Evaluates h env ty (.unbox x) { heap := h, val := w }
  /-- A numeric literal: a scalar of type `ty`, or a `Nat`. -/
  | num {h env ty n h' w} :
      numLit h n ty = .ok (h', w) →
      Evaluates h env ty (.lit (.num n)) { heap := h', val := w }
  /-- A string literal: a new string object. -/
  | str {h env ty s} :
      Evaluates h env ty (.lit (.str s)) { heap := (h.alloc (.string s)).1, val := .ref (h.alloc (.string s)).2 }
  /-- `isShared x`: `1` unless the object is exclusive. -/
  | isShared {h env ty x a e} :
      lookupVar env x = .ok (.ref a) → h.isExclusive a = .ok e →
      Evaluates h env ty (.isShared x) { heap := h, val := .u8 (if e then 0 else 1) }

/-- The steps an IR frame takes within itself. -/
inductive Local : Heap → IRFrame → IRFrame × Heap × List Work → Prop where
  /-- `jmp j ys`: the join point's parameters are bound to the arguments and its body runs. -/
  | jmp {h f j as ps stmts term vs env} :
      f.stmts = [] → f.term = .jmp j as →
      lookupJoin f.joins j = .ok (ps, .mk stmts term) → argVals f.env as = .ok vs →
      ps.length = vs.length → bindParams f.env ps vs = .ok env →
      Local h f ({ f with env, stmts, term }, h, [])
  /-- `case x of alts`: the alternative for the tag of `x` runs. -/
  | case {h f n x ty alts v tag stmts term} :
      f.stmts = [] → f.term = .case n x ty alts →
      lookupVar f.env x = .ok v → caseTag h v ty = .ok tag →
      selectAlt tag alts = some (.mk stmts term) →
      Local h f ({ f with stmts, term }, h, [])
  /-- `jp j ps := b`: the join point is in scope for the rest of the block. -/
  | join {h f j ps b ss} :
      f.stmts = .join j ps b :: ss →
      Local h f ({ f with joins := (j, (ps, b)) :: f.joins, stmts := ss }, h, [])
  /-- `set x[i] := y`: the object field is written. -/
  | set {h f x k a ss v w h'} :
      f.stmts = .set x k a :: ss → lookupVar f.env x = .ok v → argVal f.env a = .ok w →
      setField h v k w = .ok h' →
      Local h f ({ f with stmts := ss }, h', [])
  /-- `setTag x := c`: the constructor's tag is written. -/
  | setTag {h f x tag ss v a tag₀ objs sc h'} :
      f.stmts = .setTag x tag :: ss → lookupVar f.env x = .ok v →
      ctorOf h v = .ok (a, tag₀, objs, sc) → h.setObj a (.ctor tag objs sc) = .ok h' →
      Local h f ({ f with stmts := ss }, h', [])
  /-- `uset x[i] := y`: a word of the scalar area is written. -/
  | uset {h f x k y ss v w h'} :
      f.stmts = .uset x k y :: ss → lookupVar f.env x = .ok v → lookupVar f.env y = .ok w →
      setScalar h v k 0 w .usize = .ok h' →
      Local h f ({ f with stmts := ss }, h', [])
  /-- `sset x[i, o] : ty := y`: a scalar of the scalar area is written. -/
  | sset {h f x k o y ty ss v w h'} :
      f.stmts = .sset x k o y ty :: ss → lookupVar f.env x = .ok v → lookupVar f.env y = .ok w →
      setScalar h v k o w ty = .ok h' →
      Local h f ({ f with stmts := ss }, h', [])
  /-- `inc x n`, statically persistent: nothing is counted. -/
  | incPersistent {h f x n c ss} :
      f.stmts = .inc x n c true :: ss →
      Local h f ({ f with stmts := ss }, h, [])
  /-- `inc x n` of an object: its count grows by `n` (unless it is persistent). -/
  | incRef {h f x n c ss a h'} :
      f.stmts = .inc x n c false :: ss → lookupVar f.env x = .ok (.ref a) → h.incRef a n = .ok h' →
      Local h f ({ f with stmts := ss }, h', [])
  /-- `inc x n` of a tagged scalar, when the instruction allows one: nothing is counted. -/
  | incBox {h f x n ss k} :
      f.stmts = .inc x n true false :: ss → lookupVar f.env x = .ok (.box k) →
      Local h f ({ f with stmts := ss }, h, [])
  /-- `dec x`, statically persistent: nothing is counted. -/
  | decPersistent {h f x c ss} :
      f.stmts = .dec x 1 c true :: ss →
      Local h f ({ f with stmts := ss }, h, [])
  /-- `dec x` of an object: its count drops; at zero it is freed and its fields are owed a
  release each. -/
  | decRef {h f x c ss a h' w} :
      f.stmts = .dec x 1 c false :: ss → lookupVar f.env x = .ok (.ref a) → h.decRef a = .ok (h', w) →
      Local h f ({ f with stmts := ss }, h', w)
  /-- `dec x` of a tagged scalar, when the instruction allows one. -/
  | decBox {h f x ss k} :
      f.stmts = .dec x 1 true false :: ss → lookupVar f.env x = .ok (.box k) →
      Local h f ({ f with stmts := ss }, h, [])
  /-- `del x`: the object is freed without touching its fields. -/
  | delRef {h f x ss a h'} :
      f.stmts = .del x :: ss → lookupVar f.env x = .ok (.ref a) → h.free a = .ok h' →
      Local h f ({ f with stmts := ss }, h', [])
  /-- `del x` of a tagged scalar does nothing. -/
  | delBox {h f x ss k} :
      f.stmts = .del x :: ss → lookupVar f.env x = .ok (.box k) →
      Local h f ({ f with stmts := ss }, h, [])
  /-- `let x : ty := e` for an expression `e` that is not a call: `e` evaluates to a value of
  representation `ty` (`Evaluates`). -/
  | bind {h f x ty e ss r} :
      f.stmts = .bind x ty e :: ss → Evaluates P h f.env ty e r → r.val.hasType ty →
      Local h f ({ f with env := f.env.set x r.val, stmts := ss }, r.heap, r.work)


/-- Thread `i` of machine `m` calls a runtime primitive: `call`, from the machine `m'`. -/
inductive Calls : Machine → ExtCall → Machine → Prop where
  /-- `unreachable`: Lean's runtime reports it and exits. -/
  | unreachable {m : Machine} {i : Nat} {t : Thread} {f rest} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .ir f :: rest →
      f.stmts = [] → f.term = .unreachable →
      Calls m { thread := i, symbol := "lean_internal_panic_unreachable", args := [], owned := [], result := .object }
        (m.put m.heap i { t with stack := .ir f :: rest })
  /-- `let x := c ys` of an extern implemented by the runtime. -/
  | prim {m : Machine} {i : Nat} {t : Thread} {f rest x ty g as ss d vs sym args owned result} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .ir f :: rest →
      f.stmts = .bind x ty (.fap g as) :: ss → lookupDecl P g = .ok d → argVals f.env as = .ok vs →
      callDecl P m.consts m.heap d vs = .ok (.prim sym args owned result) →
      Calls m { thread := i, symbol := sym, args, owned, result, retryable := true }
        (m.put m.heap i { t with stack := .ir f :: rest })
  /-- A closure application that saturates a closure over an extern implemented by the runtime. -/
  | applyPrim {m : Machine} {i : Nat} {t : Thread} {v args rest a cell fn arity fixed h w d sym pargs owned result} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .apply args :: rest →
      v = .ref a → m.heap.get a = .ok cell → cell.obj = .closure fn arity fixed →
      ¬ fixed.size + args.length < arity →
      releaseClosure m.heap a cell.rc fixed (fixed.size + args.length == arity) = .ok (h, w) →
      lookupDecl P fn = .ok d →
      callDecl P m.consts h d (fixed.toList ++ args.take (arity - fixed.size)) = .ok (.prim sym pargs owned result) →
      Calls m { thread := i, symbol := sym, args := pargs, owned, result }
        (m.put h i { t with stack := applyBelow args (arity - fixed.size) rest, ret := none, work := w ++ t.work })
  /-- `main` failed: its error is printed and the process exits with code 1. -/
  | uncaught {m : Machine} {i : Nat} {t : Thread} {v rest} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .uncaught :: rest →
      Calls m { thread := i, symbol := "lean_io_result_show_error", args := [v], owned := [true], result := .object }
        (m.put m.heap i { t with stack := rest, ret := none })

/-- One step of some thread `i` of machine `m`. `Ans m call out m'` says what a runtime
primitive may answer: called by `call` from machine `m`, it answers `out` and leaves `m'`. -/
inductive Step (Ans : Machine → ExtCall → Outcome → Machine → Prop) : Machine → Machine → Prop where
  /-- Heap work the thread owes is done before its next instruction. -/
  | work {m : Machine} {i : Nat} {t : Thread} {w ws h more} :
      m.threads[i]? = some t → t.work = w :: ws → doWork m.heap w = .ok (h, more) →
      Step Ans m (m.put h i { t with work := more ++ ws })
  /-- A local step of the IR frame on top. -/
  | local {m : Machine} {i : Nat} {t : Thread} {f rest f' h w} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .ir f :: rest →
      Local P m.heap f (f', h, w) →
      Step Ans m (m.put h i { t with stack := .ir f' :: rest, work := w ++ t.work })
  /-- `ret y`: the frame is popped and returns `y`. -/
  | ret {m : Machine} {i : Nat} {t : Thread} {f rest a v} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .ir f :: rest →
      f.stmts = [] → f.term = .ret a → argVal f.env a = .ok v →
      Step Ans m (m.put m.heap i { t with stack := rest, ret := some v })
  /-- `let x := y zs`: the closure is applied to the arguments (`apply` frame). -/
  | ap {m : Machine} {i : Nat} {t : Thread} {f rest x ty y as ss c vs} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .ir f :: rest →
      f.stmts = .bind x ty (.ap y as) :: ss → lookupVar f.env y = .ok c → argVals f.env as = .ok vs →
      Step Ans m (m.put m.heap i { t with stack := .apply vs :: .ir f :: rest, ret := some c })
  /-- `let x := c ys` of a constant already computed, or of a declaration an initializer set. -/
  | callValue {m : Machine} {i : Nat} {t : Thread} {f rest x ty g as ss d vs v} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .ir f :: rest →
      f.stmts = .bind x ty (.fap g as) :: ss → lookupDecl P g = .ok d → argVals f.env as = .ok vs →
      callDecl P m.consts m.heap d vs = .ok (.value v) → v.hasType ty →
      Step Ans m (m.put m.heap i { t with stack := .ir { f with env := f.env.set x v, stmts := ss } :: rest })
  /-- `let x := c ys; ret x`: a tail call, whose frame replaces the caller's. -/
  | tailCall {m : Machine} {i : Nat} {t : Thread} {f rest x ty g as ss d vs fs h callee} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .ir f :: rest →
      f.stmts = .bind x ty (.fap g as) :: ss → lookupDecl P g = .ok d → argVals f.env as = .ok vs →
      callDecl P m.consts m.heap d vs = .ok (.frames fs h) → tailCallee fs x ss f.term = some callee →
      Step Ans m (m.put h i { t with stack := .ir callee :: rest })
  /-- `let x := c ys`: the callee's frames are pushed; the caller waits for the result. -/
  | call {m : Machine} {i : Nat} {t : Thread} {f rest x ty g as ss d vs fs h} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .ir f :: rest →
      f.stmts = .bind x ty (.fap g as) :: ss → lookupDecl P g = .ok d → argVals f.env as = .ok vs →
      callDecl P m.consts m.heap d vs = .ok (.frames fs h) → tailCallee fs x ss f.term = none →
      Step Ans m (m.put h i { t with stack := fs ++ .ir f :: rest })
  /-- `let x := c` of a constant another thread is computing: wait for it. -/
  | callWait {m : Machine} {i : Nat} {t : Thread} {f rest x ty g as ss d vs c} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .ir f :: rest →
      f.stmts = .bind x ty (.fap g as) :: ss → lookupDecl P g = .ok d → argVals f.env as = .ok vs →
      callDecl P m.consts m.heap d vs = .ok (.waitConst c) →
      Step Ans m (m.put m.heap i { t with stack := .awaitConst c :: .ir f :: rest })
  /-- `let x := c` of a constant not yet computed: compute it. -/
  | callConstant {m : Machine} {i : Nat} {t : Thread} {f rest x ty g as ss d vs c callee} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .ir f :: rest →
      f.stmts = .bind x ty (.fap g as) :: ss → lookupDecl P g = .ok d → argVals f.env as = .ok vs →
      callDecl P m.consts m.heap d vs = .ok (.constant c callee) →
      Step Ans m ({ m with consts := m.consts.insert c .computing }.put m.heap i
        { t with stack := .ir callee :: .constant c :: .ir f :: rest })
  /-- A call returns `v` to the frame waiting for it, which binds it. -/
  | bindResult {m : Machine} {i : Nat} {t : Thread} {v f rest x ty e ss} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .ir f :: rest →
      f.stmts = .bind x ty e :: ss → e.isCall → v.hasType ty →
      Step Ans m (m.put m.heap i { t with stack := .ir { f with env := f.env.set x v, stmts := ss } :: rest, ret := none })
  /-- Application of an erased proof: the arguments are released and the proof returned. -/
  | applyBox {m : Machine} {i : Nat} {t : Thread} {v args rest k} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .apply args :: rest → v = .box k →
      Step Ans m (m.put m.heap i { t with stack := rest, ret := some v, work := args.map .dec ++ t.work })
  /-- Application of a closure to fewer arguments than it lacks: a closure with more fixed. -/
  | applyPartial {m : Machine} {i : Nat} {t : Thread} {v args rest a cell fn arity fixed h w h' a'} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .apply args :: rest →
      v = .ref a → m.heap.get a = .ok cell → cell.obj = .closure fn arity fixed →
      fixed.size + args.length < arity → releaseClosure m.heap a cell.rc fixed true = .ok (h, w) →
      h.alloc (.closure fn arity (fixed ++ args.toArray)) = (h', a') →
      Step Ans m (m.put h' i { t with stack := rest, ret := some (.ref a'), work := w ++ t.work })
  /-- Application of a closure to at least the arguments it lacks: its declaration is called on
  its fixed arguments and the first ones, and the result applied to the rest. -/
  | applyCall {m : Machine} {i : Nat} {t : Thread} {v args rest a cell fn arity fixed h w d fs h'} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .apply args :: rest →
      v = .ref a → m.heap.get a = .ok cell → cell.obj = .closure fn arity fixed →
      ¬ fixed.size + args.length < arity →
      releaseClosure m.heap a cell.rc fixed (fixed.size + args.length == arity) = .ok (h, w) →
      lookupDecl P fn = .ok d →
      callDecl P m.consts h d (fixed.toList ++ args.take (arity - fixed.size)) = .ok (.frames fs h') →
      Step Ans m (m.put h' i { t with stack := fs ++ applyBelow args (arity - fixed.size) rest, ret := none, work := w ++ t.work })
  /-- The same, when the declaration's value is known at once. -/
  | applyValue {m : Machine} {i : Nat} {t : Thread} {v args rest a cell fn arity fixed h w d v'} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .apply args :: rest →
      v = .ref a → m.heap.get a = .ok cell → cell.obj = .closure fn arity fixed →
      ¬ fixed.size + args.length < arity →
      releaseClosure m.heap a cell.rc fixed (fixed.size + args.length == arity) = .ok (h, w) →
      lookupDecl P fn = .ok d →
      callDecl P m.consts h d (fixed.toList ++ args.take (arity - fixed.size)) = .ok (.value v') →
      Step Ans m (m.put h i { t with stack := applyBelow args (arity - fixed.size) rest, ret := some v', work := w ++ t.work })
  /-- The returned value passes through; the values the frame holds are released. -/
  | release {m : Machine} {i : Nat} {t : Thread} {v vals rest} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .release vals :: rest →
      Step Ans m (m.put m.heap i { t with stack := rest, work := vals.map .dec ++ t.work })
  /-- A forced thunk stores its value and returns it. -/
  | thunk {m : Machine} {i : Nat} {t : Thread} {v a rest c h h'} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .thunk a :: rest →
      m.heap.take a = .ok (c, h) → c.obj = .thunk .forcing →
      incVal (h.put a { c with obj := .thunk (.value v) }) v = .ok h' →
      Step Ans m (m.put h' i { t with stack := rest })
  /-- A computed constant is recorded, persistent. -/
  | constant {m : Machine} {i : Nat} {t : Thread} {v c rest} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .constant c :: rest →
      Step Ans m ({ m with consts := m.consts.insert c (.value v) }.put m.heap i
        { t with stack := rest, work := .persist v :: t.work })
  /-- `Task.bind`'s function returned the task to wait for. -/
  | bindTask {m : Machine} {i : Nat} {t : Thread} {v a rest} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .bindTask :: rest → v = .ref a →
      Step Ans m (m.put m.heap i { t with stack := .await a [v] :: rest, ret := none })
  /-- A task's thread finished: the task is resolved with its result. -/
  | resolve {m : Machine} {i : Nat} {t : Thread} {v task rest c h} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .resolve task :: rest →
      m.heap.take task = .ok (c, h) → c.obj = .task .pending →
      Step Ans m (m.put (h.put task { c with obj := .task (.done v) }) i
        { t with stack := rest, ret := none, work := .dec (.ref task) :: t.work })
  /-- A module initializer run for its effects succeeded. -/
  | initIo {m : Machine} {i : Nat} {t : Thread} {v d rest x} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .initResult (.io d) :: rest →
      ioResult m.heap v = .ok (true, x) →
      Step Ans m (m.put m.heap i { t with stack := rest, ret := none, work := .dec v :: t.work })
  /-- A module initializer computed the scalar value of its declaration. -/
  | initScalar {m : Machine} {i : Nat} {t : Thread} {v d g rest x decl s} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .initResult (.value d g) :: rest →
      ioResult m.heap v = .ok (true, x) → lookupDecl P d = .ok decl → decl.result.isScalar = true →
      unbox m.heap x decl.result = .ok s →
      Step Ans m ({ m with consts := m.consts.insert d (.value s) }.put m.heap i
        { t with stack := rest, ret := none, work := .dec v :: t.work })
  /-- A module initializer computed the value of its declaration, which becomes persistent. -/
  | initObject {m : Machine} {i : Nat} {t : Thread} {v d g rest x decl} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .initResult (.value d g) :: rest →
      ioResult m.heap v = .ok (true, x) → lookupDecl P d = .ok decl → decl.result.isScalar = false →
      Step Ans m ({ m with consts := m.consts.insert d (.value x) }.put m.heap i
        { t with stack := rest, ret := none, work := .persist x :: .dec v :: t.work })
  /-- A module initializer failed: `main` does not run, and the error is reported once every
  other thread has finished. -/
  | initError {m : Machine} {i : Nat} {t : Thread} {v init rest x h fs} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .initResult init :: rest →
      ioResult m.heap v = .ok (false, x) → incVal m.heap x = .ok h →
      callExport P "lean_io_error_to_string" [x] = .ok fs →
      Step Ans m ({ m with initializing := false }.put h i
        { t with stack := Frame.quiesce :: fs ++ [Frame.uncaught], ret := none, work := .dec v :: t.work })
  /-- `main` succeeded: its exit code is the process's. -/
  | mainOk {m : Machine} {i : Nat} {t : Thread} {v rest x code} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .mainResult :: rest →
      ioResult m.heap v = .ok (true, x) → exitCodeOf P x = .ok code →
      Step Ans m ({ m with exitCode := some code }.put m.heap i
        { t with stack := rest, ret := none, work := .dec v :: t.work })
  /-- `main` failed: the error is rendered once every other thread has finished. -/
  | mainError {m : Machine} {i : Nat} {t : Thread} {v rest x h fs} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .mainResult :: rest →
      ioResult m.heap v = .ok (false, x) → incVal m.heap x = .ok h →
      callExport P "lean_io_error_to_string" [x] = .ok fs →
      Step Ans m (m.put h i { t with stack := Frame.quiesce :: fs ++ Frame.uncaught :: rest, ret := none, work := .dec v :: t.work })
  /-- The value returned is applied to by a fixed closure (`Task.map`, `Task.bind`). -/
  | applyFn {m : Machine} {i : Nat} {t : Thread} {v g rest} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .applyFn g :: rest →
      Step Ans m (m.put m.heap i { t with stack := .apply [v] :: rest, ret := some g })
  /-- The value returned is released and another returned instead (a panic's default). -/
  | replace {m : Machine} {i : Nat} {t : Thread} {v w rest} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .replace w :: rest →
      Step Ans m (m.put m.heap i { t with stack := rest, ret := some w, work := .dec v :: t.work })
  /-- An `IO.Error` built for a primitive becomes its error result. -/
  | ioError {m : Machine} {i : Nat} {t : Thread} {v rest h a} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .ioError :: rest →
      m.heap.alloc (.ctor 1 #[v] ByteArray.empty) = (h, a) →
      Step Ans m (m.put h i { t with stack := rest, ret := some (.ref a) })
  /-- A standard stream built on first use is recorded, persistent. -/
  | stream {m : Machine} {i : Nat} {t : Thread} {v s rest} :
      m.threads[i]? = some t → t.work = [] → t.ret = some v → t.stack = .stream s :: rest →
      Step Ans m ({ m with streams := m.streams.insert s.index v }.put m.heap i
        { t with stack := rest, work := .persist v :: t.work })
  /-- A task waited for is computed: its value is returned. -/
  | await {m : Machine} {i : Nat} {t : Thread} {task rel rest v h} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .await task rel :: rest →
      m.heap.obj task = .ok (.task (.done v)) → incVal m.heap v = .ok h →
      Step Ans m (m.put h i { t with stack := rest, ret := some v, work := rel.map .dec ++ t.work })
  /-- One of the tasks waited for is computed: the first such one's value is returned. -/
  | awaitAny {m : Machine} {i : Nat} {t : Thread} {tasks rest sts v h} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .awaitAny tasks :: rest →
      taskStates m.heap tasks = .ok sts → firstDone sts = some v → incVal m.heap v = .ok h →
      Step Ans m (m.put h i { t with stack := rest, ret := some v })
  /-- A constant waited for is computed. -/
  | awaitConst {m : Machine} {i : Nat} {t : Thread} {c rest v} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .awaitConst c :: rest →
      m.consts[c]? = some (.value v) →
      Step Ans m (m.put m.heap i { t with stack := rest, ret := some v })
  /-- A thunk waited for is forced. -/
  | awaitThunk {m : Machine} {i : Nat} {t : Thread} {a rest v h} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .awaitThunk a :: rest →
      m.heap.obj a = .ok (.thunk (.value v)) → incVal m.heap v = .ok h →
      Step Ans m (m.put h i { t with stack := rest, ret := some v })
  /-- Every other thread has finished. -/
  | quiesce {m : Machine} {i : Nat} {t : Thread} {rest} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .quiesce :: rest →
      othersFinished (m.put {} i default) i = true →
      Step Ans m (m.put m.heap i { t with stack := rest })
  /-- Every module initializer has run. -/
  | initDone {m : Machine} {i : Nat} {t : Thread} {rest} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .init [] :: rest →
      Step Ans m (m.put m.heap i { t with stack := rest })
  /-- The next module initializer runs. -/
  | initNext {m : Machine} {i : Nat} {t : Thread} {init inits rest d callee} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .init (init :: inits) :: rest →
      lookupDecl P init.fn = .ok d → enter d [.erased] = .ok callee →
      Step Ans m (m.put m.heap i { t with stack := .ir callee :: .initResult init :: .init inits :: rest })
  /-- Initialization is over; `main` runs on the command line. -/
  | main {m : Machine} {i : Nat} {t : Thread} {rest e d h args callee} :
      m.threads[i]? = some t → t.work = [] → t.ret = none → t.stack = .main :: rest →
      P.entry = some e → lookupDecl P e.decl = .ok d → mainArgs m.heap e m.args = (h, args) →
      enter d (args.take d.params.length) = .ok callee →
      Step Ans m ({ m with initializing := false }.put h i { t with stack := .ir callee :: .mainResult :: rest })
  /-- A runtime primitive is called and answers. -/
  | ext {m : Machine} {call m₁ out m₂ m'} :
      Calls P m call m₁ → Ans m₁ call out m₂ → resume m₂ call out = .ok m' →
      Step Ans m m'

end BridgeIR
