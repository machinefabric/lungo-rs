import WholeProgram.Local

/-!
# Putting a join point in place of a jump to it changes nothing

Every function chooses for itself the join points whose code stands in place of the jumps to them.
-/

namespace LungoWorker.Whole

variable {O A W : Type} {E : Outside O A W}

/-- Assigning arguments that are none of the parameters binds the parameters to their values. -/
theorem assigns_run {Q : Program O A} {ps : Params A} {c : Code O A} {θ} {S : List (Frame O A W)} {w} :
    ∀ {as : List Arg} {vs} {ρ : Env O A}, vals ρ as = some vs → ps.length = as.length → (∀ a ∈ as, a.among ps = false) →
      Steps E Q (.run (assigns ps as c) ρ θ S w) (.run c (Whole.binds ρ ps vs) θ S w) ∧
        (0 < ps.length → Runs E Q (.run (assigns ps as c) ρ θ S w) (.run c (Whole.binds ρ ps vs) θ S w)) := by
  induction ps with
  | nil => intro as vs ρ hv hl _; cases as <;> first | (cases hv; exact ⟨.refl, by simp⟩) | simp at hl
  | cons p ps ih =>
    intro as vs ρ hv hl ha
    cases as with
    | nil => simp at hl
    | cons a as =>
      simp only [vals] at hv
      split at hv
      · next u us hu hus =>
        cases hv
        have first : step E Q (.run (assigns (p :: ps) (a :: as) c) ρ θ S w) =
            some (.run (assigns ps as c) (Whole.set ρ p.1 u) θ S w) := by
          show step E Q (.run (.bind p.1 p.2 (.copy a) (assigns ps as c)) ρ θ S w) = _
          simp [step, hu]
        have rest := ih (as := as) (vs := us) (ρ := Whole.set ρ p.1 u) ?_ (by simpa using hl) fun b hb => ?_
        · exact ⟨.head first rest.1, fun _ => ⟨_, first, rest.1⟩⟩
        · rw [← hus]
          apply vals_congr
          intro b hb
          cases b with
          | erased => rfl
          | var x =>
            have := ha (.var x) (by simp [hb])
            simp only [Arg.among, List.any_cons, Bool.or_eq_false_iff, beq_eq_false_iff_ne] at this
            have : ¬ x = p.1 := fun e => this.1 e.symm
            simp [Arg.val, Whole.set, this]
        · have := ha b (by simp [hb])
          cases b with
          | erased => rfl
          | var x => simp only [Arg.among, List.any_cons, Bool.or_eq_false_iff] at this ⊢; exact this.2
      · cases hv

theorem assigns_step {Q : Program O A} {p} {ps : Params A} {c : Code O A} {θ} {S : List (Frame O A W)} {w} {as : List Arg} {vs}
    {ρ : Env O A} (hv : vals ρ as = some vs) (hl : List.length (p :: ps) = as.length) (ha : ∀ a ∈ as, a.among (p :: ps) = false) :
    Runs E Q (.run (assigns (p :: ps) as c) ρ θ S w) (.run c (Whole.binds ρ (p :: ps) vs) θ S w) :=
  (assigns_run hv hl ha).2 (by simp)

abbrev Short (O A : Type) := Nat → Option (Params A × Code O A)

namespace Follow

/-- A piece of code and what became of it: nothing, or jumps to the join points of `short` followed. -/
inductive Followed (short : Short O A) : Code O A → Code O A → Prop where
  | same {c} : c.Defines short → Followed short c c
  | followed {c} : c.Defines short → Followed short c (c.follow short)

def Started (b b' : Code O A) : Prop := ∃ short, Followed short b b'

/-- The join points of a function: what `short` gives for one is its code. -/
def EqualJoins (short : Short O A) (θ θ' : Joins O A) : Prop :=
  ∀ j ps b, θ j = some (ps, b) →
    (∀ d, short j = some d → d = (ps, b)) ∧ ∃ b', θ' j = some (ps, b') ∧ Followed short b b'

def Running : CodeRel O A := fun c ρ θ c' ρ' θ' =>
  ∃ short, Followed short c c' ∧ EqualEnv Started ρ ρ' ∧ EqualJoins short θ θ'

def Waiting (_ : Nat) : CodeRel O A := Running

theorem EqualJoins.set {short : Short O A} {θ θ' : Joins O A} (h : EqualJoins short θ θ') {j ps b b'}
    (hj : ∀ d, short j = some d → d = (ps, b)) (hb : Followed short b b') :
    EqualJoins short (set θ j (ps, b)) (set θ' j (ps, b')) := by
  intro i qs c hi
  unfold Whole.set at hi ⊢
  split at hi
  · next e => cases hi; subst e; exact ⟨hj, b', by simp, hb⟩
  · next e => simpa [e] using h i qs c hi

end Follow

open Follow

/-- The program in which the function `f` follows the jumps that `short f` chooses. -/
def followed (short : Lean.Name → Short O A) (P : Program O A) : Program O A := fun f =>
  (P f).map fun d => { d with body := d.body.follow (short f) }

variable {P : Program O A} {shorts : Lean.Name → Short O A}

theorem Follow.transformation (hP : ∀ f d, P f = some d → d.body.Defines (shorts f)) :
    Transformation Started Running Waiting P (followed shorts P) where
  undefined f h := by simp [followed, h]
  defined f d h := ⟨_, by simp [followed, h], shorts f, .followed (hP f d h)⟩
  start := fun ⟨short, h⟩ hρ => ⟨short, h, hρ, fun _ _ _ h => by cases h⟩
  resume := fun ⟨short, h, hρ, hθ⟩ hv => ⟨short, h, hρ.set hv, hθ⟩

/-- **Following jumps changes nothing.** Whatever jumps each function follows, where what it takes for a
join point's code is that join point's code, a call of any function of the program, with the same
arguments, computes the same. -/
theorem follow_agrees {T : Type} {out : W → T} {w₀ : W} (hP : ∀ f d, P f = some d → d.body.Defines (shorts f))
    (hE : E.Uniform out w₀) (f : Lean.Name) {vs vs' : List (Val O A)} (hv : Each (Equal Started) vs vs') :
    Agrees E P (followed shorts P) (Equal Started) out (.app (.pap f []) vs [] w₀) (.app (.pap f []) vs' [] w₀) := by
  have T := Follow.transformation hP
  refine T.agrees ?_ hE f hv
  intro R hE c c' ρ ρ' θ θ' S S' w w' t ⟨short, hc, hρ, hθ⟩ hS hw hs
  cases c with
  | bind x a r k =>
    have : ∃ k', c' = .bind x a r k' ∧ Followed short k k' := by
      cases hc with
      | same h => exact ⟨k, rfl, .same h⟩
      | followed h => exact ⟨_, rfl, .followed h⟩
    obtain ⟨k', rfl, hk⟩ := this
    obtain ⟨t', h, r⟩ := bind_equal T hE ⟨short, hk, hρ, hθ⟩ hρ hS hw hs
    exact ⟨t', .single h, r⟩
  | fn f a ps b k =>
    have : ∃ b' k', c' = .fn f a ps b' k' ∧ Followed short b b' ∧ Followed short k k' := by
      cases hc with
      | same h => exact ⟨b, k, rfl, .same h.1, .same h.2⟩
      | followed h => exact ⟨_, _, rfl, .followed h.1, .followed h.2⟩
    obtain ⟨b', k', rfl, hb, hk⟩ := this
    cases hs
    exact ⟨_, .single rfl, .run ⟨short, hk, hρ.set (hρ.clo ⟨short, hb⟩), hθ⟩ hS hw⟩
  | join j a ps b k =>
    have : ∃ b' k', c' = .join j a ps b' k' ∧ (∀ d, short j = some d → d = (ps, b)) ∧ Followed short b b' ∧ Followed short k k' := by
      cases hc with
      | same h => exact ⟨b, k, rfl, h.1, .same h.2.1, .same h.2.2⟩
      | followed h => exact ⟨_, _, rfl, h.1, .followed h.2.1, .followed h.2.2⟩
    obtain ⟨b', k', rfl, hj, hb, hk⟩ := this
    cases hs
    exact ⟨_, .single rfl, .run ⟨short, hk, hρ, hθ.set hj hb⟩ hS hw⟩
  | test x a c ps b k =>
    have : ∃ b' k', c' = .test x a c ps b' k' ∧ Followed short b b' ∧ Followed short k k' := by
      cases hc with
      | same h => exact ⟨b, k, rfl, .same h.1, .same h.2⟩
      | followed h => exact ⟨_, _, rfl, .followed h.1, .followed h.2⟩
    obtain ⟨b', k', rfl, hb, hk⟩ := this
    simp only [step] at hs
    split at hs
    · next c₀ vs hx =>
      obtain ⟨x', hx', sx⟩ := hρ _ _ hx
      cases sx with
      | ctor sv =>
        split at hs
        · next e =>
          split at hs
          · next hl =>
            cases hs
            have hl' := sv.length
            exact ⟨_, .single (by simp [step, hx', e, ← hl', hl]), .run ⟨short, hb, hρ.binds sv, hθ⟩ hS hw⟩
          · cases hs
        · next e => cases hs; exact ⟨_, .single (by simp [step, hx', e]), .run ⟨short, hk, hρ, hθ⟩ hS hw⟩
    · cases hs
  | jump j as =>
    simp only [step] at hs
    split at hs
    · next ps b hj =>
      obtain ⟨only, b', hj', hb⟩ := hθ _ _ _ hj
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
          have stays : ∃ t', Runs E (followed shorts P) (.run (.jump j as) ρ' θ' S' w') t' ∧
              EqualState Started Running Waiting R (.run b (Whole.binds ρ ps vs) θ S w) t' :=
            ⟨_, .single (by simp [step, hj', hv', ← hl', hl]), .run ⟨short, hb, hρ.binds sv, hθ⟩ hS hw⟩
          cases hc with
          | same => exact stays
          | followed =>
            simp only [Code.follow]
            split
            · next qs d hd =>
              cases only _ hd
              split
              · next ha =>
                obtain ⟨some, hn, ha⟩ := ha
                obtain ⟨p, ps, rfl⟩ : ∃ p qs, ps = p :: qs := by cases ps with
                  | nil => simp at some
                  | cons p qs => exact ⟨p, qs, rfl⟩
                have hs := assigns_step (E := E) (Q := followed shorts P) (c := b) (θ := θ') (S := S') (w := w')
                  hv' hn (by simpa [List.all_eq_true] using ha)
                have hb : b.Defines short := by cases hb <;> assumption
                exact ⟨_, hs, .run ⟨short, .same hb, hρ.binds sv, hθ⟩ hS hw⟩
              · exact stays
            · exact stays
        · cases hs
    · cases hs
  | ret x =>
    have : c' = .ret x := by cases hc <;> rfl
    subst this
    simp only [step, bind, Option.bind, pure] at hs
    split at hs
    · cases hs
    · next v hv =>
      cases hs
      obtain ⟨v', hv', sv⟩ := hρ _ _ hv
      exact ⟨_, .single (t := give v' S' w') (by simp [step, hv']), give_equal T sv hS hw⟩
  | stop => cases hs

end LungoWorker.Whole
