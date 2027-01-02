import WholeProgram.Machine

/-!
# Programs that compute the same

`Agrees` says that two programs, started alike, compute the same: one ends where the other ends,
with the same value; whatever the one has done to the outside at any time, the other has done at
some time, in the same order; and one runs forever if the other does. Nor does the second do more than
the first. `Simulation.agrees` draws
all of it from an agreement of single steps, which is what is proved of each transformation.
-/

namespace LungoWorker.Whole

variable {O A W : Type}

/-! ## Lists of values -/

/-- Lists of equal length whose elements are related one by one. -/
inductive Each {α β : Type} (V : α → β → Prop) : List α → List β → Prop where
  | nil : Each V [] []
  | cons {v v' vs vs'} : V v v' → Each V vs vs' → Each V (v :: vs) (v' :: vs')

namespace Each
variable {α β : Type} {V : α → β → Prop}

theorem length {vs vs'} (h : Each V vs vs') : vs.length = vs'.length := by
  induction h with
  | nil => rfl
  | cons _ _ ih => simp [ih]

theorem append {us us' vs vs'} (h : Each V us us') (g : Each V vs vs') : Each V (us ++ vs) (us' ++ vs') := by
  induction h with
  | nil => exact g
  | cons a _ ih => exact .cons a ih

theorem take {vs vs'} (h : Each V vs vs') (n : Nat) : Each V (vs.take n) (vs'.take n) := by
  induction h generalizing n with
  | nil => simpa using Each.nil
  | cons a _ ih => cases n with
    | zero => simpa using Each.nil
    | succ n => exact .cons a (ih n)

theorem drop {vs vs'} (h : Each V vs vs') (n : Nat) : Each V (vs.drop n) (vs'.drop n) := by
  induction h generalizing n with
  | nil => simpa using Each.nil
  | cons a h ih => cases n with
    | zero => exact .cons a h
    | succ n => exact ih n

theorem get {vs vs'} (h : Each V vs vs') {i : Nat} {v : α} (hi : vs[i]? = some v) : ∃ v', vs'[i]? = some v' ∧ V v v' := by
  induction h generalizing i with
  | nil => simp at hi
  | cons a _ ih => cases i with
    | zero => simp at hi; subst hi; exact ⟨_, by simp, a⟩
    | succ i => simp at hi; simpa using ih hi

end Each

/-! ## Functions outside the program -/

/-- Functions outside the program that do the same with values that say the same. -/
inductive SameAct (V : Val O A → Val O A → Prop) (R : W → W → Prop) : Act O A W → Act O A W → Prop where
  | done {v v' w w'} : V v v' → R w w' → SameAct V R (.done v w) (.done v' w')
  | call {f f' vs vs' w w' k k'} : V f f' → Each V vs vs' → R w w' →
      (∀ v v' w w', V v v' → R w w' → SameAct V R (k v w) (k' v' w')) → SameAct V R (.call f vs w k) (.call f' vs' w' k')

def Outside.Respects (E : Outside O A W) (V : Val O A → Val O A → Prop) (R : W → W → Prop) : Prop :=
  ∀ f vs vs' w w', Each V vs vs' → R w w' → SameAct V R (E.run f vs w) (E.run f vs' w')

/-- A relation that holds of values written alike but for the inside of closures. -/
structure Structural (V : Val O A → Val O A → Prop) : Prop where
  erased {v'} : V .erased v' ↔ v' = .erased
  obj {o vs v'} : V (.obj o vs) v' ↔ ∃ vs', v' = .obj o vs' ∧ Each V vs vs'
  ctor {c vs v'} : V (.ctor c vs) v' ↔ ∃ vs', v' = .ctor c vs' ∧ Each V vs vs'
  pap {f vs v'} : V (.pap f vs) v' ↔ ∃ vs', v' = .pap f vs' ∧ Each V vs vs'
  clo {ρ ps b vs v'} : V (.clo ρ ps b vs) v' → ∃ ρ' ps' b' vs', v' = .clo ρ' ps' b' vs'

/-- **What is assumed of the functions outside the program**, started in the state `w₀`: they do not
look into a closure, they only call it. `out` is what can be seen of a state from outside (what
was written, say). Comparing addresses and asking for reference counts is looking. -/
def Outside.Uniform (E : Outside O A W) {T : Type} (out : W → T) (w₀ : W) : Prop :=
  ∀ V, Structural V → ∃ R : W → W → Prop, R w₀ w₀ ∧ (∀ w w', R w w' → out w = out w') ∧ E.Respects V R

/-! ## Runs -/

variable {E : Outside O A W}

inductive StepsN (E : Outside O A W) (P : Program O A) : Nat → State O A W → State O A W → Prop where
  | zero {s} : StepsN E P 0 s s
  | succ {n s t u} : step E P s = some t → StepsN E P n t u → StepsN E P (n + 1) s u

theorem Steps.count {P : Program O A} {s t} (h : Steps E P s t) : ∃ n, StepsN E P n s t := by
  induction h with
  | refl => exact ⟨0, .zero⟩
  | head a _ ih => obtain ⟨n, h⟩ := ih; exact ⟨n + 1, .succ a h⟩

theorem StepsN.steps {P : Program O A} {n s t} (h : StepsN E P n s t) : Steps E P s t := by
  induction h with
  | zero => exact .refl
  | succ a _ ih => exact .head a ih

/-- The run from `s` does not end, in no way. -/
def Forever (E : Outside O A W) (P : Program O A) (s : State O A W) : Prop := ∀ n, ∃ t, StepsN E P n s t

theorem StepsN.trans {P : Program O A} {m n s t u} (h : StepsN E P m s t) (g : StepsN E P n t u) : StepsN E P (m + n) s u := by
  induction h with
  | zero => simpa using g
  | succ a _ ih => rw [Nat.add_right_comm]; exact .succ a (ih g)

theorem StepsN.cut {P : Program O A} {m s t} (h : StepsN E P m s t) : ∀ {n}, n ≤ m → ∃ u, StepsN E P n s u := by
  induction h with
  | zero => intro n hn; exact ⟨_, by have : n = 0 := by omega
                                     subst this; exact .zero⟩
  | succ a _ ih => intro n hn; cases n with
    | zero => exact ⟨_, .zero⟩
    | succ n => obtain ⟨u, h⟩ := ih (Nat.le_of_succ_le_succ hn); exact ⟨u, .succ a h⟩

/-- A run that has ended goes no further, and there is one run only. -/
theorem StepsN.to_end {P : Program O A} {n s t} (h : StepsN E P n s t) : ∀ {m u}, step E P u = none → StepsN E P m s u →
    ∃ k, StepsN E P k t u ∧ n + k = m := by
  induction h with
  | zero => intro m u _ g; exact ⟨m, g, by omega⟩
  | succ a _ ih =>
    intro m u hu g
    cases g with
    | zero => rw [hu] at a; cases a
    | succ b g => rw [a] at b; cases b; obtain ⟨k, h, e⟩ := ih hu g; exact ⟨k, h, by omega⟩

/-- Of two states of one run, the later comes from the earlier. -/
theorem StepsN.later {P : Program O A} {m s t} (h : StepsN E P m s t) : ∀ {n u}, m ≤ n → StepsN E P n s u → Steps E P t u := by
  induction h with
  | zero => intro n u _ g; exact g.steps
  | succ a _ ih =>
    intro n u hn g
    cases g with
    | zero => omega
    | succ b g => rw [a] at b; cases b; exact ih (Nat.le_of_succ_le_succ hn) g

/-- What can be seen from outside of a state. -/
def State.world : State O A W → Option W
  | .run _ _ _ _ w | .app _ _ _ w | .halt _ w => some w
  | .act (.done _ w) _ | .act (.call _ _ w _) _ => some w

/-- The run from `s` never meets what has no meaning: where it stops, it has ended with a value. -/
def Sound (E : Outside O A W) (P : Program O A) (s : State O A W) : Prop :=
  ∀ t, Steps E P s t → step E P t = none → ∃ v w, t = .halt v w

/-- **Two programs compute the same** from the states `s` and `s'`. `V` relates their results and
`out` is what can be seen of the outside. The last two are said of a run of the first program that
never meets what has no meaning. -/
structure Agrees (E : Outside O A W) (P P' : Program O A) (V : Val O A → Val O A → Prop) {T : Type} (out : W → T)
    (s s' : State O A W) : Prop where
  ends : ∀ v w, Steps E P s (.halt v w) → ∃ v' w', Steps E P' s' (.halt v' w') ∧ V v v' ∧ out w = out w'
  seen : ∀ t, Steps E P s t → ∃ t', Steps E P' s' t' ∧ t.world.map out = t'.world.map out
  forever : Forever E P s → Forever E P' s'
  back : Sound E P s → ∀ v' w', Steps E P' s' (.halt v' w') → ∃ v w, Steps E P s (.halt v w) ∧ V v v' ∧ out w = out w'
  /-- The second program does no more than the first, also in a run that never ends: whatever it has
  done, it comes to a state in which what it has done is what the first has done at some time. -/
  noMore : Sound E P s → ∀ t', Steps E P' s' t' →
    ∃ u u', Steps E P s u ∧ Steps E P' t' u' ∧ u.world.map out = u'.world.map out

/-- An agreement of single steps. -/
structure Simulation (E : Outside O A W) (P P' : Program O A) (V : Val O A → Val O A → Prop) {T : Type} (out : W → T)
    (I : State O A W → State O A W → Prop) : Prop where
  step : ∀ {s s' t}, I s s' → step E P s = some t → ∃ t', Runs E P' s' t' ∧ I t t'
  halt : ∀ {v w s'}, I (.halt v w) s' → ∃ v' w', Steps E P' s' (.halt v' w') ∧ V v v' ∧ out w = out w'
  world : ∀ {s s'}, I s s' → s.world.map out = s'.world.map out

theorem Simulation.steps {P P' : Program O A} {V} {T : Type} {out : W → T} {I} (h : Simulation E P P' V out I) {n s s' t}
    (hs : StepsN E P n s t) : I s s' → ∃ m t', n ≤ m ∧ StepsN E P' m s' t' ∧ I t t' := by
  induction hs generalizing s' with
  | zero => intro i; exact ⟨0, s', Nat.le_refl _, .zero, i⟩
  | succ a _ ih =>
    intro i
    obtain ⟨u, ⟨x, hx, hu⟩, j⟩ := h.step i a
    obtain ⟨p, hu⟩ := hu.count
    obtain ⟨m, t', hm, ht, k⟩ := ih j
    exact ⟨(p + 1) + m, t', by omega, (StepsN.succ hx hu).trans ht, k⟩

theorem Simulation.agrees {P P' : Program O A} {V} {T : Type} {out : W → T} {I} (h : Simulation E P P' V out I) {s s'}
    (i : I s s') : Agrees E P P' V out s s' := by
  have ends : ∀ v w, Steps E P s (.halt v w) → ∃ v' w', Steps E P' s' (.halt v' w') ∧ V v v' ∧ out w = out w' := by
    intro v w hs
    obtain ⟨n, hn⟩ := hs.count
    obtain ⟨m, t', _, ht, j⟩ := h.steps hn i
    obtain ⟨v', w', hh, r⟩ := h.halt j
    exact ⟨v', w', ht.steps.trans hh, r⟩
  have forever : Forever E P s → Forever E P' s' := by
    intro hf n
    obtain ⟨t, ht⟩ := hf n
    obtain ⟨m, t', hm, ht', _⟩ := h.steps ht i
    exact ht'.cut hm
  -- A sound run goes on forever, or ends with a value.
  have way (safe : Sound E P s) : Forever E P s ∨ ∃ v w, Steps E P s (.halt v w) := by
    by_cases hf : Forever E P s
    · exact .inl hf
    · refine .inr ?_
      obtain ⟨n, hn⟩ := Classical.not_forall.mp hf
      have : ∃ t, Steps E P s t ∧ LungoWorker.Whole.step E P t = none := by
        clear ends forever hf
        induction n with
        | zero => exact absurd ⟨s, .zero⟩ hn
        | succ n ih =>
          by_cases hp : ∃ t, StepsN E P n s t
          · obtain ⟨t, ht⟩ := hp
            refine ⟨t, ht.steps, ?_⟩
            cases e : LungoWorker.Whole.step E P t with
            | none => rfl
            | some u => exact absurd ⟨u, ht.trans (.succ e .zero)⟩ hn
          · exact ih hp
      obtain ⟨t, ht, e⟩ := this
      obtain ⟨v, w, rfl⟩ := safe t ht e
      exact ⟨v, w, ht⟩
  refine ⟨ends, ?_, forever, ?_, ?_⟩
  · intro t ht
    obtain ⟨n, hn⟩ := ht.count
    obtain ⟨m, t', _, ht', j⟩ := h.steps hn i
    exact ⟨t', ht'.steps, h.world j⟩
  · intro safe v' w' hs'
    obtain ⟨m, hm⟩ := hs'.count
    rcases way safe with hf | ⟨v, w, ht⟩
    · obtain ⟨t, ht⟩ := forever hf (m + 1)
      obtain ⟨k, _, e⟩ := ht.to_end rfl hm
      omega
    · obtain ⟨v₁, w₁, h₁, r, o⟩ := ends v w ht
      obtain ⟨m₁, h₁⟩ := h₁.count
      obtain ⟨k, h₂, _⟩ := h₁.to_end rfl hm
      cases h₂ with
      | zero => exact ⟨v, w, ht, r, o⟩
      | succ a _ => cases a
  · intro safe t' ht'
    obtain ⟨m, hm⟩ := ht'.count
    rcases way safe with hf | ⟨v, w, ht⟩
    · obtain ⟨u, hu⟩ := hf m
      obtain ⟨n, u', hn, hu', j⟩ := h.steps hu i
      exact ⟨u, u', hu.steps, hm.later hn hu', h.world j⟩
    · obtain ⟨v₁, w₁, h₁, _, o⟩ := ends v w ht
      obtain ⟨m₁, h₁⟩ := h₁.count
      refine ⟨_, .halt v₁ w₁, ht, ?_, by simp [State.world, o]⟩
      by_cases hle : m ≤ m₁
      · exact hm.later hle h₁
      · obtain ⟨k, h₂⟩ := (h₁.later (Nat.le_of_not_le hle) hm).count
        cases h₂ with
        | zero => exact .refl
        | succ a _ => cases a

end LungoWorker.Whole
