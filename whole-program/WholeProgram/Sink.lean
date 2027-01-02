import WholeProgram.Know

/-!
# Making an object only where it is needed changes nothing
-/

namespace LungoWorker.Whole

variable {O A W : Type} {E : Outside O A W}

namespace Sink

def Started (b b' : Code O A) : Prop := b' = b.sink []

/-- The environments while the objects `ds` are still to be made: the second program lacks them, and has
what they are made of. -/
structure Lacks (ds : List (Delayed A)) (ρ ρ' : Env O A) : Prop where
  others : ∀ y v, ρ y = some v → (∀ d ∈ ds, d.var ≠ y) → ∃ v', ρ' y = some v' ∧ Equal Started v v'
  delayed : ∀ d ∈ ds, ∃ vs, ρ d.var = some (.ctor d.ctor vs) ∧ vals ρ d.fields = some vs ∧
    ∀ e ∈ ds, .var e.var ∉ d.fields

def EqualJoins (θ θ' : Joins O A) : Prop := ∀ j ps b, θ j = some (ps, b) → θ' j = some (ps, b.sink [])

def Running : CodeRel O A := fun c ρ θ c' ρ' θ' => ∃ ds, c' = c.sink ds ∧ Lacks ds ρ ρ' ∧ EqualJoins θ θ'

def Waiting (x : Nat) : CodeRel O A := fun c ρ θ c' ρ' θ' =>
  ∃ ds, c' = c.sink ds ∧ Lacks ds ρ ρ' ∧ (∀ d ∈ ds, d.meets x = false) ∧ EqualJoins θ θ'

theorem Lacks.none {ρ ρ' : Env O A} (h : EqualEnv Started ρ ρ') : Lacks [] ρ ρ' where
  others y v hy _ := h y v hy
  delayed d hd := by simp at hd

theorem Lacks.equal {ρ ρ' : Env O A} (h : Lacks [] ρ ρ') : EqualEnv Started ρ ρ' :=
  fun y v hy => h.others y v hy (by simp)

theorem meets_false {d : Delayed A} {y : Nat} (h : d.meets y = false) : d.var ≠ y ∧ .var y ∉ d.fields := by
  simpa [Delayed.meets] using h

theorem Lacks.set {ds : List (Delayed A)} {ρ ρ' : Env O A} (h : Lacks ds ρ ρ') {x v v'} (hx : ∀ d ∈ ds, d.meets x = false)
    (hv : Equal Started v v') : Lacks ds (set ρ x v) (set ρ' x v') where
  others y u hy hd := by
    unfold Whole.set at hy ⊢
    split at hy
    · next e => cases hy; exact ⟨v', by simp [e], hv⟩
    · next e => simpa [e] using h.others y u hy hd
  delayed d hd := by
    obtain ⟨vs, h₁, h₂, h₃⟩ := h.delayed d hd
    obtain ⟨n₁, n₂⟩ := meets_false (hx d hd)
    refine ⟨vs, by simpa [Whole.set, n₁] using h₁, ?_, h₃⟩
    rw [← h₂]
    exact vals_congr fun a ha => Know.val_set fun e => n₂ (e ▸ ha)

theorem Lacks.binds {ds : List (Delayed A)} {ps : Params A} : ∀ {ρ ρ' : Env O A} {vs vs'}, Lacks ds ρ ρ' →
    (∀ d ∈ ds, ∀ p ∈ ps, d.meets p.1 = false) → Each (Equal Started) vs vs' → Lacks ds (binds ρ ps vs) (binds ρ' ps vs') := by
  induction ps with
  | nil => intro ρ ρ' vs vs' h _ _; exact h
  | cons p ps ih =>
    intro ρ ρ' vs vs' h hp hv
    cases hv with
    | nil => exact h
    | cons a hv => exact ih (h.set (fun d hd => hp d hd p (by simp)) a) (fun d hd q hq => hp d hd q (by simp [hq])) hv

/-- Arguments that name none of the objects to be made have their values. -/
theorem Lacks.vals {ds : List (Delayed A)} {ρ ρ' : Env O A} (h : Lacks ds ρ ρ') {as : List Arg}
    (ha : ∀ d ∈ ds, .var d.var ∉ as) : ∀ {vs}, Whole.vals ρ as = some vs →
      ∃ vs', Whole.vals ρ' as = some vs' ∧ Each (Equal Started) vs vs' := by
  induction as with
  | nil => intro vs hv; cases hv; exact ⟨_, rfl, .nil⟩
  | cons a as ih =>
    intro vs hv
    simp only [Whole.vals] at hv
    split at hv
    · next u us hu hus =>
      cases hv
      have : ∃ u', a.val ρ' = some u' ∧ Equal Started u u' := by
        cases a with
        | erased => cases hu; exact ⟨_, rfl, .erased⟩
        | var x => exact h.others x u hu fun d hd e => ha d hd (by simp [e])
      obtain ⟨u', hu', su⟩ := this
      obtain ⟨us', hus', sus⟩ := ih (fun d hd hm => ha d hd (by simp [hm])) hus
      exact ⟨u' :: us', by simp [Whole.vals, hu', hus'], .cons su sus⟩
    · cases hv

/-- Making some of the objects leaves the others to be made. -/
theorem make_run {Q : Program O A} {c : Code O A} {θ} {S : List (Frame O A W)} {w} {later : List (Delayed A)} {ρ : Env O A} :
    ∀ {now : List (Delayed A)} {ρ' : Env O A}, Lacks (now ++ later) ρ ρ' →
      ∃ ρ'', Steps E Q (.run (make now c) ρ' θ S w) (.run c ρ'' θ S w) ∧ Lacks later ρ ρ'' := by
  intro now
  induction now with
  | nil => intro ρ' h; exact ⟨ρ', .refl, h⟩
  | cons d now ih =>
    intro ρ' h
    obtain ⟨vs, h₁, h₂, h₃⟩ := h.delayed d (by simp)
    obtain ⟨vs', hv', sv⟩ := h.vals (fun e he => h₃ e he) h₂
    have : Lacks (now ++ later) ρ (Whole.set ρ' d.var (.ctor d.ctor vs')) := by
      refine ⟨fun y v hy hd => ?_, fun e he => ?_⟩
      · by_cases e : y = d.var
        · subst e
          rw [h₁] at hy
          cases hy
          exact ⟨_, by simp [Whole.set], .ctor sv⟩
        · obtain ⟨v', hv, sv⟩ := h.others y v hy (by
            intro f hf
            rcases List.mem_append.mp hf with hf | hf
            · rcases List.mem_cons.mp hf with rfl | hf
              · exact fun g => e g.symm
              · exact hd f (by simp [hf])
            · exact hd f (by simp [hf]))
          exact ⟨v', by simpa [Whole.set, e] using hv, sv⟩
      · obtain ⟨us, g₁, g₂, g₃⟩ := h.delayed e (by simp at he ⊢; exact .inr he)
        exact ⟨us, g₁, g₂, fun f hf => g₃ f (by simp at hf ⊢; exact .inr hf)⟩
    obtain ⟨ρ'', hs, hl⟩ := ih this
    exact ⟨ρ'', .head (by simp [step, make, hv']) hs, hl⟩

theorem Lacks.split {ds : List (Delayed A)} {ρ ρ' : Env O A} (h : Lacks ds ρ ρ') (now : Delayed A → Bool) :
    Lacks (ds.filter now ++ ds.filter (!now ·)) ρ ρ' := by
  have mem : ∀ d, d ∈ ds.filter now ++ ds.filter (!now ·) ↔ d ∈ ds := by
    intro d
    simp only [List.mem_append, List.mem_filter]
    cases now d <;> simp
  refine ⟨fun y v hy hd => h.others y v hy fun d hm => hd d ((mem d).mpr hm), fun d hd => ?_⟩
  obtain ⟨vs, h₁, h₂, h₃⟩ := h.delayed d ((mem d).mp hd)
  exact ⟨vs, h₁, h₂, fun e he => h₃ e ((mem e).mp he)⟩

end Sink

open Sink

/-- The program in which objects are made only where they are needed. -/
def sunk (P : Program O A) : Program O A := fun f => (P f).map fun d => { d with body := d.body.sink [] }

variable {P : Program O A}

theorem Sink.transformation : Transformation (O := O) (A := A) Started Running Waiting P (sunk P) where
  undefined f h := by simp [sunk, h]
  defined f d h := ⟨_, by simp [sunk, h], rfl⟩
  start := fun h hρ => ⟨[], h, .none hρ, fun _ _ _ h => by cases h⟩
  resume := fun ⟨ds, h, hL, hx, hθ⟩ hv => ⟨ds, h, hL.set hx hv, hθ⟩

theorem Steps.runs {Q : Program O A} {s t u : State O A W} (h : Steps E Q s t) (g : Runs E Q t u) : Runs E Q s u := by
  cases h with
  | refl => exact g
  | head a h => obtain ⟨v, b, g⟩ := g; exact ⟨_, a, h.trans (.head b g)⟩

/-- **Making an object only where it is needed changes nothing.** -/
theorem sink_agrees {T : Type} {out : W → T} {w₀ : W} (hE : E.Uniform out w₀) (f : Lean.Name) {vs vs' : List (Val O A)}
    (hv : Each (Equal Started) vs vs') :
    Agrees E P (sunk P) (Equal Started) out (.app (.pap f []) vs [] w₀) (.app (.pap f []) vs' [] w₀) := by
  have T := Sink.transformation (P := P)
  refine T.agrees ?_ hE f hv
  intro R hE c c' ρ ρ' θ θ' S S' w w' t ⟨ds, hc, hL, hθ⟩ hS hw hs
  subst hc
  -- Where every object is made first, the environments say the same.
  have all : ∀ (c : Code O A), ∃ ρ'', Steps E (sunk P) (.run (make ds c) ρ' θ' S' w') (.run c ρ'' θ' S' w') ∧ EqualEnv Started ρ ρ'' := by
    intro c
    obtain ⟨ρ'', hs, hl⟩ := make_run (E := E) (Q := sunk P) (c := c) (θ := θ') (S := S') (w := w') (later := []) (now := ds) (by simpa using hL)
    exact ⟨ρ'', hs, hl.equal⟩
  cases c with
  | bind x a r k =>
    let now (d : Delayed A) := r.names d.var || d.meets x
    have hlater : ∀ d ∈ ds.filter (!now ·), r.names d.var = false ∧ d.meets x = false := by
      intro d hd
      have := (List.mem_filter.mp hd).2
      simpa [now] using this
    have some_ : ∀ (c : Code O A), ∃ ρ'', Steps E (sunk P) (.run (make (ds.filter now) c) ρ' θ' S' w') (.run c ρ'' θ' S' w') ∧
        Lacks (ds.filter (!now ·)) ρ ρ'' := fun c => make_run (hL.split now)
    have plain : ∃ t', Runs E (sunk P) (.run (make (ds.filter now) (.bind x a r (k.sink (ds.filter (!now ·))))) ρ' θ' S' w') t' ∧
        EqualState Started Running Waiting R t t' := by
      obtain ⟨ρ'', hm, hl⟩ := some_ (.bind x a r (k.sink (ds.filter (!now ·))))
      have hk : Waiting x k ρ θ (k.sink (ds.filter (!now ·))) ρ'' θ' := ⟨_, rfl, hl, fun d hd => (hlater d hd).2, hθ⟩
      obtain ⟨t', h, q⟩ := bind_named T hE hk (fun y hy v hv => hl.others y v hv fun d hd e => by
        have := (hlater d hd).1
        rw [e, hy] at this
        cases this) hS hw hs
      exact ⟨t', hm.runs (.single h), q⟩
    cases r with
    | ctor c as =>
      simp only [Code.sink]
      split
      · exact plain
      · next hx =>
        simp only [step, bind, Option.bind, pure] at hs
        split at hs
        · cases hs
        · next vs hv =>
          cases hs
          obtain ⟨ρ'', hm, hl⟩ := some_ (.bind x a (.copy .erased) (k.sink ({ var := x, ann := a, ctor := c, fields := as } :: ds.filter (!now ·))))
          refine ⟨_, hm.runs (.single rfl),
            .run ⟨{ var := x, ann := a, ctor := c, fields := as } :: ds.filter (!now ·), rfl, ?_, hθ⟩ hS hw⟩
          have free : ∀ d ∈ ds.filter (!now ·), .var d.var ∉ as := by
            intro d hd
            have := (hlater d hd).1
            simpa [Rhs.names] using this
          constructor
          · intro y v hy hd
            have e : ¬ y = x := fun e => hd _ List.mem_cons_self e.symm
            have hy : ρ y = some v := by simpa [Whole.set, e] using hy
            obtain ⟨v', h, sv⟩ := hl.others y v hy fun d hm => hd d (by simp at hm ⊢; exact .inr hm)
            exact ⟨v', by simpa [Whole.set, e] using h, sv⟩
          · intro d hd
            rcases List.mem_cons.mp hd with rfl | hd
            · refine ⟨vs, by simp [Whole.set], ?_, fun e he => ?_⟩
              · rw [← hv]
                exact vals_congr fun a ha => Know.val_set fun e => hx (e ▸ ha)
              · rcases List.mem_cons.mp he with rfl | he
                · exact hx
                · exact free e he
            · obtain ⟨us, h₁, h₂, h₃⟩ := hl.delayed d hd
              obtain ⟨n₁, n₂⟩ := meets_false (hlater d hd).2
              refine ⟨us, by simpa [Whole.set, n₁] using h₁, ?_, fun e he => ?_⟩
              · rw [← h₂]
                exact vals_congr fun a ha => Know.val_set fun e => n₂ (e ▸ ha)
              · rcases List.mem_cons.mp he with rfl | he
                · exact n₂
                · exact h₃ e he
    | _ => exact plain
  | fn f a ps b k =>
    cases hs
    obtain ⟨ρ'', hm, hρ⟩ := all (.fn f a ps (b.sink []) (k.sink []))
    exact ⟨_, hm.runs (.single rfl), .run ⟨[], rfl, .none (hρ.set (hρ.clo rfl)), hθ⟩ hS hw⟩
  | join j a ps b k =>
    cases hs
    obtain ⟨ρ'', hm, hρ⟩ := all (.join j a ps (b.sink []) (k.sink []))
    refine ⟨_, hm.runs (.single rfl), .run ⟨[], rfl, .none hρ, ?_⟩ hS hw⟩
    intro i qs c hi
    unfold Whole.set at hi ⊢
    split at hi
    · next e => cases hi; simp [e]
    · next e => simpa [e] using hθ i qs c hi
  | test x a c ps b k =>
    let now (d : Delayed A) := d.var = x || ps.any (d.meets ·.1)
    obtain ⟨ρ'', hm, hl⟩ := make_run (E := E) (Q := sunk P) (c := .test x a c ps (b.sink (ds.filter (!now ·))) (k.sink (ds.filter (!now ·))))
      (θ := θ') (S := S') (w := w') (hL.split now)
    have hlater : ∀ d ∈ ds.filter (!now ·), d.var ≠ x ∧ ∀ p ∈ ps, d.meets p.1 = false := by
      intro d hd
      have := (List.mem_filter.mp hd).2
      simpa [now] using this
    simp only [step] at hs
    split at hs
    · next c₀ vs hx =>
      obtain ⟨_, hx', sx⟩ := hl.others _ _ hx fun d hd => (hlater d hd).1
      cases sx with
      | ctor sv =>
        split at hs
        · next e =>
          split at hs
          · next hn =>
            cases hs
            have hl' := sv.length
            exact ⟨_, hm.runs (.single (by simp [step, hx', e, ← hl', hn])),
              .run ⟨_, rfl, hl.binds (fun d hd => (hlater d hd).2) sv, hθ⟩ hS hw⟩
          · cases hs
        · next e => cases hs; exact ⟨_, hm.runs (.single (by simp [step, hx', e])), .run ⟨_, rfl, hl, hθ⟩ hS hw⟩
    · cases hs
  | jump j as =>
    obtain ⟨ρ'', hm, hρ⟩ := all (.jump j as)
    simp only [step] at hs
    split at hs
    · next ps b hj =>
      simp only [bind, Option.bind] at hs
      split at hs
      · cases hs
      · next vs hv =>
        dsimp only at hs
        split at hs
        · next hn =>
          cases hs
          obtain ⟨vs', hv', sv⟩ := vals_equal hρ hv
          have hl' := sv.length
          exact ⟨_, hm.runs (.single (by simp [step, hθ _ _ _ hj, hv', ← hl', hn])), .run ⟨[], rfl, .none (hρ.binds sv), hθ⟩ hS hw⟩
        · cases hs
    · cases hs
  | ret x =>
    obtain ⟨ρ'', hm, hρ⟩ := all (.ret x)
    simp only [step, bind, Option.bind, pure] at hs
    split at hs
    · cases hs
    · next v hv =>
      cases hs
      obtain ⟨v', hv', sv⟩ := hρ _ _ hv
      exact ⟨_, hm.runs (.single (t := give v' S' w') (by simp [step, hv'])), give_equal T sv hS hw⟩
  | stop => cases hs

end LungoWorker.Whole
