import WholeProgram.Follow

/-!
# Answering a test whose answer is known changes nothing
-/

namespace LungoWorker.Whole

variable {O A W : Type} {E : Outside O A W}

namespace Know

/-- What is known is so. -/
def Holds (K : Known) (ρ : Env O A) : Prop :=
  ∀ x c as, (x, c, as) ∈ K → ∃ vs, ρ x = some (.ctor c vs) ∧ vals ρ as = some vs

theorem Holds.nil {ρ : Env O A} : Holds [] ρ := fun _ _ _ h => by simp at h

def Started (b b' : Code O A) : Prop := b' = b.know []

def EqualJoins (θ θ' : Joins O A) : Prop := ∀ j ps b, θ j = some (ps, b) → θ' j = some (ps, b.know [])

def Running : CodeRel O A := fun c ρ θ c' ρ' θ' =>
  ∃ K, c' = c.know K ∧ Holds K ρ ∧ EqualEnv Started ρ ρ' ∧ EqualJoins θ θ'

/-- Code that waits for the value of `x` knows nothing of `x`, which comes anew. -/
def Waiting (x : Nat) : CodeRel O A := fun c ρ θ c' ρ' θ' =>
  ∃ K, c' = c.know (K.forget x) ∧ Holds K ρ ∧ EqualEnv Started ρ ρ' ∧ EqualJoins θ θ'

theorem val_set {ρ : Env O A} {a : Arg} {y : Nat} {v} (h : a ≠ .var y) : a.val (set ρ y v) = a.val ρ := by
  cases a with
  | erased => rfl
  | var x =>
    have : ¬ x = y := fun e => h (e ▸ rfl)
    simp [Arg.val, Whole.set, this]

theorem Holds.forget {K : Known} {ρ : Env O A} (h : Holds K ρ) {y v} : Holds (K.forget y) (set ρ y v) := by
  intro x c as hm
  simp only [Known.forget, List.mem_filter, decide_eq_true_eq] at hm
  obtain ⟨hm, hx, ha⟩ := hm
  obtain ⟨vs, h₁, h₂⟩ := h x c as hm
  refine ⟨vs, by simpa [Whole.set, hx] using h₁, ?_⟩
  rw [← h₂]
  exact vals_congr fun a hb => val_set fun e => ha (e ▸ hb)

theorem Holds.weaken {K : Known} {ρ : Env O A} (h : Holds K ρ) {y} : Holds (K.forget y) ρ := by
  intro x c as hm
  exact h x c as (List.mem_filter.mp hm).1

theorem Holds.forgetAll {ps : Params A} : ∀ {K : Known} {ρ : Env O A} {vs}, Holds K ρ → vs.length = ps.length →
    Holds (K.forgetAll ps) (binds ρ ps vs) := by
  induction ps with
  | nil => intro K ρ vs h _; exact h
  | cons p ps ih =>
    intro K ρ vs h hl
    cases vs with
    | nil => simp at hl
    | cons v vs => exact ih h.forget (by simpa using hl)

theorem binds_vals {ps : Params A} : ∀ {ρ : Env O A} {vs}, (List.map (·.1) ps).Nodup → vs.length = ps.length →
    vals (binds ρ ps vs) (List.map (fun p => .var p.1) ps) = some vs := by
  induction ps with
  | nil => intro ρ vs _ hl; cases vs <;> first | rfl | simp at hl
  | cons p ps ih =>
    intro ρ vs hn hl
    cases vs with
    | nil => simp at hl
    | cons v vs =>
      simp only [List.map, List.nodup_cons, List.mem_map, not_exists, not_and] at hn
      have hv : (Arg.var p.1).val (binds (set ρ p.1 v) ps vs) = some v := by
        simp only [Arg.val]
        rw [binds_other fun q hq e => hn.1 q hq e]
        simp [Whole.set]
      have := ih (ρ := set ρ p.1 v) hn.2 (by simpa using hl)
      simp only [List.map, Whole.binds, vals, hv, this]

theorem Holds.found {K : Known} {ρ : Env O A} {x c} {ps : Params A} {vs} (h : Holds K ρ) (hx : ρ x = some (.ctor c vs))
    (hl : vs.length = ps.length) : Holds (K.found x c ps) (binds ρ ps vs) := by
  have hK := h.forgetAll (ps := ps) hl
  unfold Known.found
  simp only
  split
  · next hn =>
    obtain ⟨hn, hm⟩ := hn
    intro y d as hy
    rcases List.mem_cons.mp hy with e | hy
    · cases e
      refine ⟨vs, ?_, binds_vals hn hl⟩
      rw [binds_other fun p hp e => hm (List.mem_map.mpr ⟨p, hp, e⟩)]
      exact hx
    · exact hK.weaken y d as hy
  · exact hK

theorem Holds.find {K : Known} {ρ : Env O A} (h : Holds K ρ) {x d as} (hf : K.find x = some (d, as)) :
    ∃ vs, ρ x = some (.ctor d vs) ∧ vals ρ as = some vs := by
  simp only [Known.find, Option.map_eq_some_iff] at hf
  obtain ⟨⟨y, e⟩, hm, rfl⟩ := hf
  have := List.find?_some hm
  simp at this
  subst this
  exact h _ _ _ (List.mem_of_find?_eq_some hm)

theorem set_same {ρ : Env O A} {x v} (h : ρ x = some v) : set ρ x v = ρ := by
  funext y
  unfold Whole.set
  split
  · next e => rw [e, h]
  · rfl

end Know

open Know

/-- The program with the tests answered whose answers are known. -/
def known (P : Program O A) : Program O A := fun f => (P f).map fun d => { d with body := d.body.know [] }

variable {P : Program O A}

theorem Know.transformation : Transformation (O := O) (A := A) Started Running Waiting P (known P) where
  undefined f h := by simp [known, h]
  defined f d h := ⟨_, by simp [known, h], rfl⟩
  start := fun h hρ => ⟨[], h, .nil, hρ, fun _ _ _ h => by cases h⟩
  resume := fun ⟨K, h, hK, hρ, hθ⟩ hv => ⟨_, h, hK.forget, hρ.set hv, hθ⟩

/-- **Answering a test whose answer is known changes nothing.** -/
theorem know_agrees {T : Type} {out : W → T} {w₀ : W} (hE : E.Uniform out w₀) (f : Lean.Name) {vs vs' : List (Val O A)}
    (hv : Each (Equal Started) vs vs') :
    Agrees E P (known P) (Equal Started) out (.app (.pap f []) vs [] w₀) (.app (.pap f []) vs' [] w₀) := by
  have T := Know.transformation (P := P)
  refine T.agrees ?_ hE f hv
  intro R hE c c' ρ ρ' θ θ' S S' w w' t ⟨K, hc, hK, hρ, hθ⟩ hS hw hs
  subst hc
  cases c with
  | bind x a r k =>
    have plain : ∀ {c'}, c' = Code.bind x a r (k.know (K.forget x)) →
        ∃ t', Runs E (known P) (.run c' ρ' θ' S' w') t' ∧ EqualState Started Running Waiting R t t' := by
      intro c' e
      subst e
      obtain ⟨t', h, r⟩ := bind_equal T hE (k' := k.know (K.forget x)) ⟨K, rfl, hK, hρ, hθ⟩ hρ hS hw hs
      exact ⟨t', .single h, r⟩
    cases r with
    | ctor c as =>
      simp only [Code.know]
      split
      · exact plain rfl
      · next hx =>
        simp only [step, bind, Option.bind, pure] at hs
        split at hs
        · cases hs
        · next vs hv =>
          cases hs
          obtain ⟨vs', hv', sv⟩ := vals_equal hρ hv
          refine ⟨_, .single (by simp only [step, hv', bind, Option.bind, pure]), .run ⟨(x, c, as) :: K.forget x, rfl, ?_, hρ.set (.ctor sv), hθ⟩ hS hw⟩
          intro y d bs hm
          rcases List.mem_cons.mp hm with e | hm
          · cases e
            refine ⟨vs, by simp [Whole.set], ?_⟩
            rw [← hv]
            refine vals_congr fun a ha => val_set fun e => hx ?_
            exact e ▸ ha
          · exact hK.forget y d bs hm
    | _ => exact plain rfl
  | fn f a ps b k => cases hs; exact ⟨_, .single rfl, .run ⟨_, rfl, hK.forget, hρ.set (hρ.clo rfl), hθ⟩ hS hw⟩
  | join j a ps b k =>
    cases hs
    refine ⟨_, .single rfl, .run ⟨K, rfl, hK, hρ, ?_⟩ hS hw⟩
    intro i qs c hi
    unfold Whole.set at hi ⊢
    split at hi
    · next e => cases hi; simp [e]
    · next e => simpa [e] using hθ i qs c hi
  | test x a c ps b k =>
    simp only [step] at hs
    split at hs
    · next c₀ vs hx =>
      obtain ⟨_, hx', sx⟩ := hρ _ _ hx
      cases sx with
      | @ctor _ _ vs' sv =>
        have plain : ∃ t', Runs E (known P) (.run (.test x a c ps (b.know (K.found x c ps)) (k.know K)) ρ' θ' S' w') t' ∧
            EqualState Started Running Waiting R t t' := by
          split at hs
          · next e =>
            subst e
            split at hs
            · next hl =>
              cases hs
              have hl' := sv.length
              exact ⟨_, .single (by simp [step, hx', ← hl', hl]), .run ⟨_, rfl, hK.found hx hl, hρ.binds sv, hθ⟩ hS hw⟩
            · cases hs
          · next e => cases hs; exact ⟨_, .single (by simp [step, hx', e]), .run ⟨K, rfl, hK, hρ, hθ⟩ hS hw⟩
        have itself : ∀ (c' : Code O A), step E (known P) (.run (.bind x a (.copy (.var x)) c') ρ' θ' S' w') = some (.run c' ρ' θ' S' w') := by
          intro c'; simp [step, Arg.val, hx', set_same hx']
        simp only [Code.know]
        split
        · next d as hf =>
          obtain ⟨us, hx₂, hus⟩ := hK.find hf
          rw [hx] at hx₂
          cases hx₂
          split at hs
          · next e =>
            subst e
            split at hs
            · next hl =>
              cases hs
              simp only [ite_true]
              split
              · next ha =>
                obtain ⟨hn, ha⟩ := ha
                obtain ⟨us', hus', su⟩ := vals_equal hρ hus
                have run := (assigns_run (E := E) (Q := known P) (ps := ps) (c := b.know (K.forgetAll ps)) (θ := θ') (S := S') (w := w')
                  hus' hn (by simpa [List.all_eq_true] using ha)).1
                exact ⟨_, ⟨_, itself _, run⟩, .run ⟨_, rfl, hK.forgetAll hl, hρ.binds su, hθ⟩ hS hw⟩
              · simpa using plain
            · cases hs
          · next e => cases hs; simp only [e, ite_false]; exact ⟨_, .single (itself _), .run ⟨K, rfl, hK, hρ, hθ⟩ hS hw⟩
        · exact plain
    · cases hs
  | jump j as =>
    simp only [step] at hs
    split at hs
    · next ps b hj =>
      simp only [bind, Option.bind] at hs
      split at hs
      · cases hs
      · next vs hv =>
        dsimp only at hs
        split at hs
        · next hl =>
          cases hs
          obtain ⟨vs', hv', sv⟩ := vals_equal hρ hv
          have hl' := sv.length
          exact ⟨_, .single (by simp [step, Code.know, hθ _ _ _ hj, hv', ← hl', hl]),
            .run ⟨[], rfl, .nil, hρ.binds sv, hθ⟩ hS hw⟩
        · cases hs
    · cases hs
  | ret x =>
    simp only [step, bind, Option.bind, pure] at hs
    split at hs
    · cases hs
    · next v hv =>
      cases hs
      obtain ⟨v', hv', sv⟩ := hρ _ _ hv
      exact ⟨_, .single (t := give v' S' w') (by simp [step, Code.know, hv']), give_equal T sv hS hw⟩
  | stop => cases hs

end LungoWorker.Whole
