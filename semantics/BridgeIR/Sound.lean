import BridgeIR.Semantics

/-!
# The interpreter takes the steps of the semantics

Every step the reference interpreter takes is a step of the relation `BridgeIR.Step`:

* `evalExpr_sound`, `localStep_sound`: an expression the interpreter evaluates, and a local step
  it takes, are those the rules `Evaluates` and `Local` allow;
* `step_sound`: a step of a thread (`BridgeIR.step`) is one or more steps of `Step`, whatever
  the primitives answer;
* `step_calls`: when a thread calls a primitive, the call is one `Calls` allows, so that the
  primitive's answer, applied by `resume`, is a step of `Step` (`resume_sound`).

So a run of `bir-run` is a run of the semantics, in one of the schedules it allows, with the
primitives answered by Lean's runtime.
-/

namespace BridgeIR

theorem except_bind_ok {ε α β} {x : Except ε α} {f : α → Except ε β} {b : β} :
    (x >>= f) = .ok b ↔ ∃ a, x = .ok a ∧ f a = .ok b := by
  cases x <;> simp [bind, Except.bind]

theorem except_pure_ok {ε α} {a b : α} : (pure a : Except ε α) = .ok b ↔ a = b := by
  simp [pure, Except.pure]

theorem except_throw_ok {ε α} {e : ε} {b : α} : (throw e : Except ε α) = .ok b ↔ False := by
  simp [throw, throwThe, MonadExceptOf.throw]

/-- Rewrites a computation in `Except` that succeeded into what each of its steps gave. -/
macro "unfold_ok" H:ident : tactic =>
  `(tactic| simp (config := { failIfUnchanged := false }) only [except_bind_ok, except_pure_ok, except_throw_ok, Prod.mk.injEq, exists_eq_left,
     exists_and_left, exists_prop, and_false, false_and, exists_false, or_false, reduceCtorEq,
     LocalResult.local.injEq, LocalResult.other.injEq, Next.step.injEq, Next.extern.injEq] at $H:ident)

variable (P : Program)

theorem evalExpr_sound {h env ty e r} : evalExpr P h env ty e = .ok r → Evaluates P h env ty e r := by
  intro H
  cases e with
  | ctor info as =>
    simp only [evalExpr] at H; unfold_ok H
    obtain ⟨vs, hv, H⟩ := H
    subst H
    exact .ctor hv
  | reset n x =>
    simp only [evalExpr] at H; unfold_ok H
    obtain ⟨v, hx, H⟩ := H
    split at H
    · rename_i a
      unfold_ok H
      obtain ⟨ex, hex, H⟩ := H
      cases ex
      · simp only [Bool.false_eq_true, ite_false] at H; unfold_ok H
        obtain ⟨⟨h', w⟩, hd, H⟩ := H
        subst H
        exact .resetShared hx hex hd
      · simp only [ite_true] at H; unfold_ok H
        obtain ⟨⟨a', tag, objs, sc⟩, hc, H⟩ := H
        dsimp only at H
        split at H
        · unfold_ok H
        · unfold_ok H
          obtain ⟨h', hs, H⟩ := H
          subst H
          rename_i hn
          exact .resetExclusive hx hex hc (by omega) hs
    · unfold_ok H
  | reuse x info u as =>
    simp only [evalExpr] at H; unfold_ok H
    obtain ⟨vs, hv, v, hx, H⟩ := H
    split at H
    · unfold_ok H; subst H; exact .reuseFresh hv hx
    · rename_i a
      unfold_ok H
      obtain ⟨⟨a', tag, objs, sc⟩, hc, H⟩ := H
      dsimp only at H
      split at H
      · unfold_ok H
      · rename_i hl
        unfold_ok H
        obtain ⟨h', hs, H⟩ := H
        subst H
        simp only [Bool.or_eq_true, bne_iff_ne, ne_eq, not_or, Decidable.not_not] at hl
        exact .reuseObject hv hx hc hl.1 hl.2 hs
    · unfold_ok H
  | proj i x =>
    simp only [evalExpr] at H; unfold_ok H
    obtain ⟨v, hx, ⟨a, tag, objs, sc⟩, hc, H⟩ := H
    dsimp only at H
    split at H
    · rename_i w hw
      unfold_ok H; subst H; exact .proj hx hc hw
    · unfold_ok H
  | uproj i x =>
    simp only [evalExpr] at H; unfold_ok H
    obtain ⟨v, hx, ⟨a, tag, objs, sc⟩, hc, off, ho, bits, hb, w, hw, H⟩ := H
    subst H
    exact .uproj hx hc ho hb hw
  | sproj n o x =>
    simp only [evalExpr] at H; unfold_ok H
    obtain ⟨v, hx, ⟨a, tag, objs, sc⟩, hc, H⟩ := H
    dsimp only at H
    split at H
    · rename_i width hw
      unfold_ok H
      obtain ⟨off, ho, bits, hb, w, hv, H⟩ := H
      subst H
      exact .sproj hx hc hw ho hb hv
    · unfold_ok H
  | fap => simp only [evalExpr] at H; unfold_ok H
  | pap g as =>
    simp only [evalExpr] at H; unfold_ok H
    obtain ⟨vs, hv, H⟩ := H
    split at H
    · rename_i d hd
      unfold_ok H; subst H; exact .pap hv hd
    · unfold_ok H
  | ap => simp only [evalExpr] at H; unfold_ok H
  | box bty x =>
    simp only [evalExpr] at H; unfold_ok H
    obtain ⟨v, hx, ⟨h', w⟩, hb, H⟩ := H
    subst H
    exact .box hx hb
  | unbox x =>
    simp only [evalExpr] at H; unfold_ok H
    obtain ⟨v, hx, w, hw, H⟩ := H
    subst H
    exact .unbox hx hw
  | lit l =>
    cases l with
    | num n =>
      simp only [evalExpr] at H; unfold_ok H
      obtain ⟨⟨h', w⟩, hn, H⟩ := H
      subst H
      exact .num hn
    | str s =>
      simp only [evalExpr] at H; unfold_ok H
      subst H
      exact .str
  | isShared x =>
    simp only [evalExpr] at H; unfold_ok H
    obtain ⟨v, hx, H⟩ := H
    split at H
    · rename_i a
      unfold_ok H
      obtain ⟨e, he, H⟩ := H
      subst H
      exact .isShared hx he
    · unfold_ok H

theorem localStep_sound {h f r} : localStep P h f = .ok (.local r) → Local P h f r := by
  intro H
  unfold localStep at H
  rcases hs : f.stmts with _ | ⟨s, ss⟩ <;> simp only [hs] at H
  · cases ht : f.term with
    | case n x ty alts =>
      simp only [ht] at H; unfold_ok H
      obtain ⟨v, hx, tag, htag, H⟩ := H
      split at H
      · rename_i stmts term hsel
        unfold_ok H; cases H; exact .case hs ht hx htag hsel
      · unfold_ok H
    | ret a => simp only [ht] at H; unfold_ok H
    | unreachable => simp only [ht] at H; unfold_ok H
    | jmp j as =>
      simp only [ht] at H; unfold_ok H
      obtain ⟨⟨ps, ⟨stmts, term⟩⟩, hj, H⟩ := H
      dsimp only at H; unfold_ok H
      obtain ⟨vs, hv, H⟩ := H
      split at H
      · unfold_ok H
      · rename_i hl
        unfold_ok H
        obtain ⟨env, he, H⟩ := H
        cases H
        simp only [bne_iff_ne, ne_eq, Decidable.not_not] at hl
        exact .jmp hs ht hj hv hl he
  · cases s with
    | bind x ty e =>
      cases e with
      | fap => simp only at H; unfold_ok H
      | ap => simp only at H; unfold_ok H
      | _ =>
        simp only at H; unfold_ok H
        obtain ⟨r', hr, H⟩ := H
        split at H
        · unfold_ok H
        · rename_i hty
          unfold_ok H; cases H
          simp only [Bool.not_eq_true', Bool.not_eq_false] at hty
          exact .bind hs (evalExpr_sound P hr) (by simpa using hty)
    | join j ps b => simp only at H; unfold_ok H; cases H; exact .join hs
    | set x k a =>
      simp only at H; unfold_ok H
      obtain ⟨v, hx, w, ha, h', hh, H⟩ := H
      cases H; exact .set hs hx ha hh
    | setTag x tag =>
      simp only at H; unfold_ok H
      obtain ⟨v, hx, ⟨a, tag₀, objs, sc⟩, hc, h', hh, H⟩ := H
      cases H; exact .setTag hs hx hc hh
    | uset x k y =>
      simp only at H; unfold_ok H
      obtain ⟨v, hx, w, hy, h', hh, H⟩ := H
      cases H; exact .uset hs hx hy hh
    | sset x k o y ty =>
      simp only at H; unfold_ok H
      obtain ⟨v, hx, w, hy, h', hh, H⟩ := H
      cases H; exact .sset hs hx hy hh
    | inc x n c p =>
      cases p
      · simp only [Bool.false_eq_true, ite_false] at H; unfold_ok H
        obtain ⟨v, hx, H⟩ := H
        split at H
        · rename_i a
          unfold_ok H
          obtain ⟨h', hh, H⟩ := H
          cases H; exact .incRef hs hx hh
        · rename_i k
          cases c
          · simp only [Bool.false_eq_true, ite_false] at H; unfold_ok H
          · simp only [ite_true] at H; unfold_ok H; cases H; exact .incBox hs hx
        · unfold_ok H
      · simp only [ite_true] at H; unfold_ok H; cases H; exact .incPersistent hs
    | dec x n c p =>
      simp only at H
      split at H
      · unfold_ok H
      · rename_i hn
        simp only [bne_iff_ne, ne_eq, Decidable.not_not] at hn
        subst hn
        cases p
        · simp only [Bool.false_eq_true, ite_false] at H; unfold_ok H
          obtain ⟨v, hx, H⟩ := H
          split at H
          · rename_i a
            unfold_ok H
            obtain ⟨⟨h', w⟩, hh, H⟩ := H
            cases H; exact .decRef hs hx hh
          · rename_i k
            cases c
            · simp only [Bool.false_eq_true, ite_false] at H; unfold_ok H
            · simp only [ite_true] at H; unfold_ok H; cases H; exact .decBox hs hx
          · unfold_ok H
        · simp only [ite_true] at H; unfold_ok H; cases H; exact .decPersistent hs
    | del x =>
      simp only at H; unfold_ok H
      obtain ⟨v, hx, H⟩ := H
      split at H
      · rename_i a
        unfold_ok H
        obtain ⟨h', hh, H⟩ := H
        cases H; exact .delRef hs hx hh
      · unfold_ok H; cases H; exact .delBox hs hx
      · unfold_ok H

theorem localStep_other {h f f' h'} : localStep P h f = .ok (.other f' h') → f' = f ∧ h' = h := by
  intro H
  unfold localStep at H
  rcases hs : f.stmts with _ | ⟨s, ss⟩ <;> simp only [hs] at H
  · cases ht : f.term with
    | case n x ty alts =>
      simp only [ht] at H; unfold_ok H
      obtain ⟨v, hx, tag, htag, H⟩ := H
      split at H <;> unfold_ok H
    | ret a => simp only [ht] at H; unfold_ok H; exact ⟨H.1.symm, H.2.symm⟩
    | unreachable => simp only [ht] at H; unfold_ok H; exact ⟨H.1.symm, H.2.symm⟩
    | jmp j as =>
      simp only [ht] at H; unfold_ok H
      obtain ⟨⟨ps, ⟨stmts, term⟩⟩, hj, H⟩ := H
      dsimp only at H; unfold_ok H
      obtain ⟨vs, hv, H⟩ := H
      split at H <;> unfold_ok H
  · cases s with
    | bind x ty e =>
      cases e <;> simp only at H <;> unfold_ok H <;> (try exact ⟨H.1.symm, H.2.symm⟩)
      all_goals
        obtain ⟨r', hr, H⟩ := H
        split at H <;> unfold_ok H
    | join => simp only at H; unfold_ok H
    | set => simp only at H; unfold_ok H
    | setTag => simp only at H; unfold_ok H
    | uset => simp only at H; unfold_ok H
    | sset => simp only at H; unfold_ok H
    | inc x n c p =>
      cases p <;> simp only [Bool.false_eq_true, ite_false, ite_true] at H <;> unfold_ok H
      obtain ⟨v, hx, H⟩ := H
      split at H <;> unfold_ok H
      cases c <;> simp only [Bool.false_eq_true, ite_false, ite_true] at H <;> unfold_ok H
    | dec x n c p =>
      simp only at H
      split at H
      · unfold_ok H
      · cases p <;> simp only [Bool.false_eq_true, ite_false, ite_true] at H <;> unfold_ok H
        obtain ⟨v, hx, H⟩ := H
        split at H <;> unfold_ok H
        cases c <;> simp only [Bool.false_eq_true, ite_false, ite_true] at H <;> unfold_ok H
    | del x =>
      simp only at H; unfold_ok H
      obtain ⟨v, hx, H⟩ := H
      split at H <;> unfold_ok H

/-! ## Machines -/

namespace Machine

@[simp] theorem put_heap (m : Machine) (h i t) : (m.put h i t).heap = h := rfl
@[simp] theorem put_consts (m : Machine) (h i t) : (m.put h i t).consts = m.consts := rfl
@[simp] theorem put_args (m : Machine) (h i t) : (m.put h i t).args = m.args := rfl
@[simp] theorem put_streams (m : Machine) (h i t) : (m.put h i t).streams = m.streams := rfl

@[simp] theorem put_put (m : Machine) (h h' : Heap) (i : Nat) (t t' : Thread) :
    (m.put h i t).put h' i t' = m.put h' i t' := by
  simp [put]

@[simp] theorem with_consts_put (m : Machine) (h h' : Heap) (i : Nat) (t t' : Thread) (c) :
    { m.put h i t with consts := c }.put h' i t' = { m with consts := c }.put h' i t' := by
  simp [put]

@[simp] theorem with_initializing_put (m : Machine) (h h' : Heap) (i : Nat) (t t' : Thread) (b) :
    { m.put h i t with initializing := b }.put h' i t' = { m with initializing := b }.put h' i t' := by
  simp [put]

@[simp] theorem with_exitCode_put (m : Machine) (h h' : Heap) (i : Nat) (t t' : Thread) (c) :
    { m.put h i t with exitCode := c }.put h' i t' = { m with exitCode := c }.put h' i t' := by
  simp [put]

@[simp] theorem with_streams_put (m : Machine) (h h' : Heap) (i : Nat) (t t' : Thread) (c) :
    { m.put h i t with streams := c }.put h' i t' = { m with streams := c }.put h' i t' := by
  simp [put]

theorem put_thread {m : Machine} {i t} (hT : m.threads[i]? = some t) (h : Heap) (t' : Thread) :
    (m.put h i t').threads[i]? = some t' := by
  have : i < m.threads.size := by
    rcases Nat.lt_or_ge i m.threads.size with hi | hi
    · exact hi
    · simp [Array.getElem?_eq_none hi] at hT
  simp [put, this]

end Machine

theorem thread_ok {m : Machine} {i t} : m.thread i = .ok t ↔ m.threads[i]? = some t := by
  unfold Machine.thread
  split <;> simp_all

/-- Steps of the semantics, none or more. -/
inductive Steps (Ans : Machine → ExtCall → Outcome → Machine → Prop) : Machine → Machine → Prop where
  | refl {m} : Steps Ans m m
  | tail {a b c} : Steps Ans a b → Step P Ans b c → Steps Ans a c

/-- Steps of the semantics, one or more. -/
def Plus (Ans : Machine → ExtCall → Outcome → Machine → Prop) (a c : Machine) : Prop :=
  ∃ b, Step P Ans a b ∧ Steps P Ans b c

theorem Steps.trans {Ans a b c} : Steps P Ans a b → Steps P Ans b c → Steps P Ans a c := by
  intro hab hbc
  induction hbc with
  | refl => exact hab
  | tail _ s ih => exact .tail ih s

theorem Steps.head {Ans a b c} : Step P Ans a b → Steps P Ans b c → Steps P Ans a c := by
  intro s h
  exact Steps.trans P (.tail .refl s) h

theorem plus_of_step {Ans a b c} : Step P Ans a b → b = c → Plus P Ans a c := by
  rintro s rfl
  exact ⟨_, s, .refl⟩

/-- The local steps `localSteps` takes are steps of the semantics. -/
theorem localSteps_sound {Ans} {m : Machine} {i t rest} (hT : m.threads[i]? = some t) (hr : t.ret = none) :
    ∀ n hA fA wA r, localSteps P hA fA wA n = .ok r →
      Steps P Ans (m.put hA i { t with stack := .ir fA :: rest, work := wA })
        (m.put r.2.1 i { t with stack := .ir r.1 :: rest, work := r.2.2 }) := by
  intro n
  induction n with
  | zero => intro hA fA wA r H; simp [localSteps] at H; subst H; exact .refl
  | succ n ih =>
    intro hA fA wA r H
    unfold localSteps at H
    split at H
    · unfold_ok H; subst H; exact .refl
    · rename_i hw
      unfold_ok H
      obtain ⟨res, hres, H⟩ := H
      simp only [Bool.not_eq_true', List.isEmpty_eq_false_iff, ne_eq, Decidable.not_not] at hw
      subst hw
      cases res with
      | «local» r1 =>
        obtain ⟨f1, h1, w1⟩ := r1
        have hs := Step.local (Ans := Ans) (Machine.put_thread hT hA _) rfl (by simpa using hr) rfl
          (show Local P (m.put hA i { t with stack := .ir fA :: rest, work := [] }).heap fA (f1, h1, w1) from
            localStep_sound P hres)
        refine Steps.head P hs ?_
        simpa using ih h1 f1 w1 r H
      | other f' h' =>
        obtain ⟨rfl, rfl⟩ := localStep_other P hres
        unfold_ok H; subst H; exact .refl

/-! ## The interpreter's step -/

section
variable {Ans : Machine → ExtCall → Outcome → Machine → Prop}

theorem stepIR_sound {m : Machine} {i t f rest m'} (hT : m.threads[i]? = some t) (hw : t.work = [])
    (hr : t.ret = none) (hs : t.stack = .ir f :: rest) :
    stepIR P (m.put {} i default) m.heap i { t with stack := [] } f rest = .ok (.step m') → Plus P Ans m m' := by
  intro H
  unfold stepIR at H
  unfold_ok H
  obtain ⟨res, hres, H⟩ := H
  cases res with
  | «local» r1 =>
    obtain ⟨f1, h1, w1⟩ := r1
    simp only at H; unfold_ok H
    obtain ⟨⟨f2, h2, w2⟩, hl, H⟩ := H
    simp only at H; unfold_ok H; subst H
    have s1 := Step.local (Ans := Ans) hT hw hr hs (localStep_sound P hres)
    refine ⟨_, s1, ?_⟩
    have := localSteps_sound P (Ans := Ans) (rest := rest) hT hr localFuel h1 f1 w1 _ hl
    simpa [hw] using this
  | other f' h' =>
    obtain ⟨rfl, rfl⟩ := localStep_other P hres
    simp only at H
    split at H
    · rename_i hst
      split at H
      · rename_i a hterm
        unfold_ok H
        obtain ⟨v, hv, H⟩ := H
        subst H
        exact plus_of_step P (Step.ret hT hw hr hs hst hterm hv) (by simp)
      · unfold_ok H
      · unfold_ok H
    · rename_i x ty y as ss hst
      unfold_ok H
      obtain ⟨c, hc, vs, hvs, H⟩ := H
      subst H
      exact plus_of_step P (Step.ap hT hw hr hs hst hc hvs) (by simp)
    · rename_i x ty g as ss hst
      unfold_ok H
      obtain ⟨d, hd, vs, hvs, call, hcall, H⟩ := H
      cases call with
      | value v =>
        simp only at H
        split at H
        · unfold_ok H
        · rename_i hty
          unfold_ok H; subst H
          simp only [Bool.not_eq_true', Bool.not_eq_false] at hty
          exact plus_of_step P (Step.callValue hT hw hr hs hst hd hvs (by simpa using hcall) (by simpa using hty)) (by simp)
      | frames fs h'' =>
        simp only at H
        split at H
        · rename_i callee htail
          unfold_ok H; subst H
          exact plus_of_step P (Step.tailCall hT hw hr hs hst hd hvs (by simpa using hcall) htail) (by simp)
        · rename_i htail
          unfold_ok H; subst H
          exact plus_of_step P (Step.call hT hw hr hs hst hd hvs (by simpa using hcall) htail) (by simp)
      | prim => simp only at H; unfold_ok H
      | waitConst c =>
        simp only at H; unfold_ok H; subst H
        exact plus_of_step P (Step.callWait hT hw hr hs hst hd hvs (by simpa using hcall)) (by simp)
      | constant c callee =>
        simp only at H; unfold_ok H; subst H
        exact plus_of_step P (Step.callConstant hT hw hr hs hst hd hvs (by simpa using hcall)) (by simp [Machine.put])
    · unfold_ok H

end

section
variable {Ans : Machine → ExtCall → Outcome → Machine → Prop}

theorem applyClosure_sound {m : Machine} {i t v args rest m'} (hT : m.threads[i]? = some t) (hw : t.work = [])
    (hr : t.ret = some v) (hs : t.stack = .apply args :: rest) :
    applyClosure P (m.put {} i default) m.heap i { t with stack := [], ret := none } v args rest = .ok (.step m') →
      Plus P Ans m m' := by
  intro H
  unfold applyClosure at H
  split at H
  · rename_i k
    unfold_ok H; subst H
    exact plus_of_step P (Step.applyBox hT hw hr hs rfl) (by simp)
  · rename_i a
    unfold_ok H
    obtain ⟨cell, hcell, H⟩ := H
    split at H
    · rename_i fn arity fixed hobj
      split at H
      · rename_i hlt
        unfold_ok H
        obtain ⟨⟨h1, w⟩, hrel, H⟩ := H
        simp only at H; unfold_ok H; subst H
        exact plus_of_step P (Step.applyPartial hT hw hr hs rfl hcell hobj hlt hrel rfl) (by simp [Heap.alloc])
      · rename_i hlt
        unfold_ok H
        obtain ⟨⟨h1, w⟩, hrel, d, hd, call, hcall, H⟩ := H
        cases call with
        | frames fs h2 =>
          simp only at H; unfold_ok H; subst H
          exact plus_of_step P (Step.applyCall hT hw hr hs rfl hcell hobj hlt hrel hd (by simpa using hcall)) (by simp)
        | value v' =>
          simp only at H; unfold_ok H; subst H
          exact plus_of_step P (Step.applyValue hT hw hr hs rfl hcell hobj hlt hrel hd (by simpa using hcall)) (by simp)
        | prim => simp only at H; unfold_ok H
        | waitConst => simp only at H; unfold_ok H
        | constant => simp only at H; unfold_ok H
    · unfold_ok H
  · unfold_ok H

theorem applyClosure_calls {m : Machine} {i t v args rest call m₁} (hT : m.threads[i]? = some t) (hw : t.work = [])
    (hr : t.ret = some v) (hs : t.stack = .apply args :: rest) :
    applyClosure P (m.put {} i default) m.heap i { t with stack := [], ret := none } v args rest =
      .ok (.extern call m₁) → Calls P m call m₁ := by
  intro H
  unfold applyClosure at H
  split at H
  · unfold_ok H
  · rename_i a
    unfold_ok H
    obtain ⟨cell, hcell, H⟩ := H
    split at H
    · rename_i fn arity fixed hobj
      split at H
      · unfold_ok H
        try (obtain ⟨_, _, H⟩ := H; simp at H)
      · rename_i hlt
        unfold_ok H
        obtain ⟨⟨h1, w⟩, hrel, d, hd, call', hcall, H⟩ := H
        cases call' with
        | prim sym pargs owned result =>
          simp only at H; unfold_ok H
          obtain ⟨rfl, rfl⟩ := H
          have := Calls.applyPrim (P := P) hT hw hr hs rfl hcell hobj hlt hrel hd (by simpa using hcall)
          simpa using this
        | _ => simp only at H; unfold_ok H
    · unfold_ok H
  · unfold_ok H

end

section
variable {Ans : Machine → ExtCall → Outcome → Machine → Prop}

theorem receive_sound {m : Machine} {i t v fr rest m'} (hT : m.threads[i]? = some t) (hw : t.work = [])
    (hr : t.ret = some v) (hs : t.stack = fr :: rest) :
    receive P (m.put {} i default) m.heap i { t with stack := [] } v fr rest = .ok (.step m') →
      Plus P Ans m m' := by
  intro H
  unfold receive at H
  cases fr with
  | ir f =>
    simp only at H
    split at H
    · rename_i x ty g as ss hst
      split at H
      · unfold_ok H
      · rename_i hty
        unfold_ok H; subst H
        simp only [Bool.not_eq_true', Bool.not_eq_false] at hty
        exact plus_of_step P (Step.bindResult hT hw hr hs hst rfl (by simpa using hty)) (by simp)
    · rename_i x ty y as ss hst
      split at H
      · unfold_ok H
      · rename_i hty
        unfold_ok H; subst H
        simp only [Bool.not_eq_true', Bool.not_eq_false] at hty
        exact plus_of_step P (Step.bindResult hT hw hr hs hst rfl (by simpa using hty)) (by simp)
    · unfold_ok H
  | apply args =>
    simp only at H
    exact applyClosure_sound P hT hw hr hs (by simpa using H)
  | release vals =>
    simp only at H; unfold_ok H; subst H
    exact plus_of_step P (Step.release hT hw hr hs) (by simp)
  | thunk a =>
    simp only at H; unfold_ok H
    obtain ⟨⟨c, h1⟩, htake, H⟩ := H
    simp only at H
    split at H
    · rename_i hobj
      unfold_ok H
      obtain ⟨h2, hinc, H⟩ := H
      subst H
      exact plus_of_step P (Step.thunk hT hw hr hs htake hobj hinc) (by simp)
    · unfold_ok H
  | constant c =>
    simp only at H; unfold_ok H; subst H
    exact plus_of_step P (Step.constant hT hw hr hs) (by simp [Machine.put])
  | bindTask =>
    simp only at H
    split at H
    · rename_i a
      unfold_ok H; subst H
      exact plus_of_step P (Step.bindTask hT hw hr hs rfl) (by simp)
    · unfold_ok H
  | resolve task =>
    simp only at H; unfold_ok H
    obtain ⟨⟨c, h1⟩, htake, H⟩ := H
    simp only at H
    split at H
    · rename_i hobj
      unfold_ok H; subst H
      exact plus_of_step P (Step.resolve hT hw hr hs htake hobj) (by simp)
    · unfold_ok H
  | initResult init =>
    simp only at H; unfold_ok H
    obtain ⟨⟨ok, x⟩, hio, H⟩ := H
    simp only at H
    cases ok
    · simp only [Bool.false_eq_true, ite_false] at H
      unfold_ok H
      obtain ⟨h1, hinc, fs, hfs, H⟩ := H
      subst H
      exact plus_of_step P (Step.initError hT hw hr hs hio hinc hfs) (by simp [Machine.put])
    · simp only [ite_true] at H
      cases init with
      | io d =>
        simp only at H; unfold_ok H; subst H
        exact plus_of_step P (Step.initIo hT hw hr hs hio) (by simp)
      | value d g =>
        simp only at H; unfold_ok H
        obtain ⟨decl, hdecl, H⟩ := H
        split at H
        · rename_i hsc
          unfold_ok H
          obtain ⟨s, hs', H⟩ := H
          subst H
          exact plus_of_step P (Step.initScalar hT hw hr hs hio hdecl hsc hs') (by simp [Machine.put])
        · rename_i hsc
          unfold_ok H; subst H
          exact plus_of_step P (Step.initObject hT hw hr hs hio hdecl (by simpa using hsc)) (by simp [Machine.put])
  | mainResult =>
    simp only at H; unfold_ok H
    obtain ⟨⟨ok, x⟩, hio, H⟩ := H
    simp only at H
    cases ok
    · simp only [Bool.false_eq_true, ite_false] at H
      unfold_ok H
      obtain ⟨h1, hinc, fs, hfs, H⟩ := H
      subst H
      exact plus_of_step P (Step.mainError hT hw hr hs hio hinc hfs) (by simp)
    · simp only [ite_true] at H
      unfold_ok H
      obtain ⟨code, hcode, H⟩ := H
      subst H
      exact plus_of_step P (Step.mainOk hT hw hr hs hio hcode) (by simp [Machine.put])
  | applyFn g =>
    simp only at H; unfold_ok H; subst H
    exact plus_of_step P (Step.applyFn hT hw hr hs) (by simp)
  | uncaught => simp only at H; unfold_ok H
  | replace w =>
    simp only at H; unfold_ok H; subst H
    exact plus_of_step P (Step.replace hT hw hr hs) (by simp)
  | ioError =>
    simp only at H; unfold_ok H; subst H
    exact plus_of_step P (Step.ioError hT hw hr hs rfl) (by simp [Heap.alloc])
  | stream st =>
    simp only at H; unfold_ok H; subst H
    exact plus_of_step P (Step.stream hT hw hr hs) (by simp [Machine.put])
  | awaitConst | awaitThunk | quiesce | await | awaitAny | init | main =>
    simp only at H; unfold_ok H

theorem receive_calls {m : Machine} {i t v fr rest call m₁} (hT : m.threads[i]? = some t) (hw : t.work = [])
    (hr : t.ret = some v) (hs : t.stack = fr :: rest) :
    receive P (m.put {} i default) m.heap i { t with stack := [] } v fr rest = .ok (.extern call m₁) →
      Calls P m call m₁ := by
  intro H
  unfold receive at H
  cases fr with
  | apply args =>
    simp only at H
    exact applyClosure_calls P hT hw hr hs (by simpa using H)
  | uncaught =>
    simp only at H; unfold_ok H
    obtain ⟨rfl, rfl⟩ := H
    simpa using Calls.uncaught (P := P) hT hw hr hs
  | ir f =>
    simp only at H
    split at H
    · split at H <;> unfold_ok H
    · split at H <;> unfold_ok H
    · unfold_ok H
  | thunk a =>
    simp only at H; unfold_ok H
    obtain ⟨⟨c, h1⟩, _, H⟩ := H
    split at H
    · unfold_ok H
    · unfold_ok H
  | resolve task =>
    simp only at H; unfold_ok H
    obtain ⟨⟨c, h1⟩, _, H⟩ := H
    split at H <;> unfold_ok H
  | initResult init =>
    simp only at H; unfold_ok H
    obtain ⟨⟨ok, x⟩, hio, H⟩ := H
    cases ok
    · simp only [Bool.false_eq_true, ite_false] at H; unfold_ok H
    · simp only [ite_true] at H
      cases init with
      | io d => simp only at H; unfold_ok H
      | value d g =>
        simp only at H; unfold_ok H
        obtain ⟨_, _, H⟩ := H
        split at H
        · unfold_ok H
        · unfold_ok H
  | mainResult =>
    simp only at H; unfold_ok H
    obtain ⟨⟨ok, x⟩, hio, H⟩ := H
    cases ok
    · simp only [Bool.false_eq_true, ite_false] at H; unfold_ok H
    · simp only [ite_true] at H; unfold_ok H
  | bindTask => simp only at H; split at H <;> unfold_ok H
  | release | constant | applyFn | replace | ioError | stream | awaitConst | awaitThunk | quiesce
    | await | awaitAny | init | main => simp only at H; unfold_ok H
end

section
variable {Ans : Machine → ExtCall → Outcome → Machine → Prop}

theorem stepIR_calls {m : Machine} {i t f rest call m₁} (hT : m.threads[i]? = some t) (hw : t.work = [])
    (hr : t.ret = none) (hs : t.stack = .ir f :: rest) :
    stepIR P (m.put {} i default) m.heap i { t with stack := [] } f rest = .ok (.extern call m₁) →
      Calls P m call m₁ := by
  intro H
  unfold stepIR at H
  unfold_ok H
  obtain ⟨res, hres, H⟩ := H
  cases res with
  | «local» r1 =>
    obtain ⟨f1, h1, w1⟩ := r1
    simp only at H; unfold_ok H
  | other f' h' =>
    obtain ⟨rfl, rfl⟩ := localStep_other P hres
    simp only at H
    split at H
    · rename_i hst
      split at H
      · unfold_ok H
      · rename_i hterm
        unfold_ok H
        obtain ⟨rfl, rfl⟩ := H
        simpa using Calls.unreachable (P := P) hT hw hr hs hst hterm
      · unfold_ok H
    · unfold_ok H
    · rename_i x ty g as ss hst
      unfold_ok H
      obtain ⟨d, hd, vs, hvs, call', hcall, H⟩ := H
      cases call' with
      | prim sym args owned result =>
        simp only at H; unfold_ok H
        obtain ⟨rfl, rfl⟩ := H
        simpa using Calls.prim (P := P) hT hw hr hs hst hd hvs (by simpa using hcall)
      | value => simp only at H; split at H <;> unfold_ok H
      | frames => simp only at H; split at H <;> unfold_ok H
      | waitConst => simp only at H; unfold_ok H
      | constant => simp only at H; unfold_ok H
    · unfold_ok H

theorem run_sound {m : Machine} {i t fr rest m'} (hT : m.threads[i]? = some t) (hw : t.work = [])
    (hr : t.ret = none) (hs : t.stack = fr :: rest) :
    run P (m.put {} i default) m.heap i { t with stack := [] } fr rest = .ok (.step m') →
      Plus P Ans m m' := by
  intro H
  unfold run at H
  cases fr with
  | ir f => exact stepIR_sound P hT hw hr hs H
  | await task rel =>
    simp only at H; unfold_ok H
    obtain ⟨o, ho, H⟩ := H
    split at H
    · rename_i v
      unfold_ok H
      obtain ⟨h1, hinc, H⟩ := H
      subst H
      exact plus_of_step P (Step.await hT hw hr hs ho hinc) (by simp)
    · unfold_ok H
    · unfold_ok H
  | awaitAny tasks =>
    simp only at H; unfold_ok H
    obtain ⟨sts, hsts, H⟩ := H
    split at H
    · rename_i v hv
      unfold_ok H
      obtain ⟨h1, hinc, H⟩ := H
      subst H
      exact plus_of_step P (Step.awaitAny hT hw hr hs hsts hv hinc) (by simp)
    · unfold_ok H
  | awaitConst c =>
    simp only at H
    split at H
    · rename_i v hv
      unfold_ok H; subst H
      exact plus_of_step P (Step.awaitConst hT hw hr hs (by simpa using hv)) (by simp)
    · unfold_ok H
  | awaitThunk a =>
    simp only at H; unfold_ok H
    obtain ⟨o, ho, H⟩ := H
    split at H
    · rename_i v
      unfold_ok H
      obtain ⟨h1, hinc, H⟩ := H
      subst H
      exact plus_of_step P (Step.awaitThunk hT hw hr hs ho hinc) (by simp)
    · unfold_ok H
    · unfold_ok H
  | quiesce =>
    simp only at H
    split at H
    · rename_i hq
      unfold_ok H; subst H
      exact plus_of_step P (Step.quiesce hT hw hr hs hq) (by simp)
    · unfold_ok H
  | init inits =>
    cases inits with
    | nil =>
      simp only at H; unfold_ok H; subst H
      exact plus_of_step P (Step.initDone hT hw hr hs) (by simp)
    | cons init inits =>
      simp only at H; unfold_ok H
      obtain ⟨d, hd, callee, hcallee, H⟩ := H
      subst H
      exact plus_of_step P (Step.initNext hT hw hr hs hd hcallee) (by simp)
  | main =>
    simp only at H
    split at H
    · rename_i e he
      unfold_ok H
      obtain ⟨d, hd, callee, hcallee, H⟩ := H
      subst H
      exact plus_of_step P (Step.main (h := (mainArgs m.heap e m.args).1) (args := (mainArgs m.heap e m.args).2)
        hT hw hr hs he hd (Prod.eta _).symm (by simpa only [Machine.put_args] using hcallee)) (by simp [Machine.put])
    · unfold_ok H
  | _ => simp only at H; unfold_ok H

theorem run_calls {m : Machine} {i t fr rest call m₁} (hT : m.threads[i]? = some t) (hw : t.work = [])
    (hr : t.ret = none) (hs : t.stack = fr :: rest) :
    run P (m.put {} i default) m.heap i { t with stack := [] } fr rest = .ok (.extern call m₁) →
      Calls P m call m₁ := by
  intro H
  unfold run at H
  cases fr with
  | ir f => exact stepIR_calls P hT hw hr hs H
  | await =>
    simp only at H; unfold_ok H
    obtain ⟨o, ho, H⟩ := H
    split at H <;> unfold_ok H
  | awaitAny =>
    simp only at H; unfold_ok H
    obtain ⟨sts, hsts, H⟩ := H
    split at H <;> unfold_ok H
  | awaitConst => simp only at H; split at H <;> unfold_ok H
  | awaitThunk =>
    simp only at H; unfold_ok H
    obtain ⟨o, ho, H⟩ := H
    split at H <;> unfold_ok H
  | quiesce => simp only at H; split at H <;> unfold_ok H
  | init inits => cases inits <;> simp only at H <;> unfold_ok H
  | main =>
    simp only at H
    split at H <;> unfold_ok H
  | _ => simp only at H; unfold_ok H

/-- **Soundness.** A step the interpreter takes is one or more steps of the semantics, whatever
the runtime primitives answer. -/
theorem step_sound {m : Machine} {i m'} : step P m i = .ok (.step m') → Plus P Ans m m' := by
  intro H
  unfold step at H
  unfold_ok H
  obtain ⟨t, hT, H⟩ := H
  rw [thread_ok] at hT
  split at H
  · rename_i w ws hw
    unfold_ok H
    obtain ⟨⟨h, more⟩, hdo, H⟩ := H
    subst H
    exact plus_of_step P (Step.work hT hw hdo) (by simp)
  · rename_i hw
    split at H
    · unfold_ok H
    · unfold_ok H
    · rename_i v fr rest hr hs
      exact receive_sound P hT hw hr hs H
    · rename_i fr rest hr hs
      exact run_sound P hT hw hr hs H

/-- **Soundness of calls.** When a thread calls a runtime primitive, the call is one the
semantics makes, from the machine the interpreter hands the primitive. -/
theorem step_calls {m : Machine} {i call m₁} : step P m i = .ok (.extern call m₁) → Calls P m call m₁ := by
  intro H
  unfold step at H
  unfold_ok H
  obtain ⟨t, hT, H⟩ := H
  rw [thread_ok] at hT
  split at H
  · unfold_ok H
  · rename_i hw
    split at H
    · unfold_ok H
    · unfold_ok H
    · rename_i v fr rest hr hs
      exact receive_calls P hT hw hr hs H
    · rename_i fr rest hr hs
      exact run_calls P hT hw hr hs H

/-- **Soundness of answers.** The machine `resume` gives after a primitive's answer is a step of
the semantics, for every answer the primitives may give (`Ans`). -/
theorem resume_sound {m : Machine} {i call m₁ out m₂ m'} :
    step P m i = .ok (.extern call m₁) → Ans m₁ call out m₂ → resume m₂ call out = .ok m' →
      Step P Ans m m' :=
  fun h a r => .ext (step_calls P h) a r

end

end BridgeIR
