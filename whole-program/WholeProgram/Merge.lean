import WholeProgram.Behaviour

/-!
# Merging functions into their callers changes nothing

Every step of a program is one step or more of the program with functions merged
(`merge_step`), between states that say the same.
-/

namespace LungoWorker.Whole

variable {O A W : Type}

/-- Where a piece of code of the program has gone. -/
inductive Place (O A : Type) where
  /-- It stands where it stood, and its calls may have functions merged into them. -/
  | outer
  /-- It was merged into a caller. -/
  | body (out : Out O A)
  /-- It is a local function in a merged body. -/
  | inner

namespace Place

def var : Place O A → Nat → Nat
  | outer, x => 2 * x
  | _, x => 2 * x + 1

def label : Place O A → Nat → Nat
  | outer, j => 3 * j
  | _, j => 3 * j + 1

def code (can : Lean.Name → Option (Decl O A)) : Place O A → Code O A → Code O A
  | outer, c => c.merge can
  | body out, c => c.place out
  | inner, c => c.place .back

/-- Where its local functions are. -/
def fn : Place O A → Place O A
  | outer => outer
  | _ => inner

theorem var_inj (m : Place O A) {x y} (h : m.var x = m.var y) : x = y := by
  cases m <;> simp only [var] at h <;> omega

theorem label_inj (m : Place O A) {x y} (h : m.label x = m.label y) : x = y := by
  cases m <;> simp only [label] at h <;> omega

@[simp] theorem fn_var (m : Place O A) : m.fn.var = m.var := by cases m <;> rfl

end Place

section
variable (can : Lean.Name → Option (Decl O A))

/-- Values that say the same in the program and in the merged one. -/
inductive Same : Val O A → Val O A → Prop where
  | erased : Same .erased .erased
  | obj {o vs vs'} : Each Same vs vs' → Same (.obj o vs) (.obj o vs')
  | ctor {c vs vs'} : Each Same vs vs' → Same (.ctor c vs) (.ctor c vs')
  | pap {f vs vs'} : Each Same vs vs' → Same (.pap f vs) (.pap f vs')
  | clo {m : Place O A} {ρ ρ' : Env O A} {ps b vs vs'} (g : Nat → Val O A) (hm : m.fn = m)
      (bound : ∀ x v, ρ x = some v → ρ' (m.var x) = some (g x)) (same : ∀ x v, ρ x = some v → Same v (g x)) :
      Each Same vs vs' → Same (.clo ρ ps b vs) (.clo ρ' (ps.map m.var) (m.code can b) vs')

/-- Environments that say the same of every variable the program has bound. -/
def SameEnv (m : Place O A) (ρ ρ' : Env O A) : Prop :=
  ∀ x v, ρ x = some v → ∃ v', ρ' (m.var x) = some v' ∧ Same can v v'

def SameJoins (m : Place O A) (θ θ' : Joins O A) : Prop :=
  ∀ j ps b, θ j = some (ps, b) → θ' (m.label j) = some (Params.map m.var ps, m.code can b)

variable (R : W → W → Prop)

/-- The caller of a merged function goes on in the same environment. -/
structure Caller (out : Out O A) (y : Nat) (k : Code O A) (ρ : Env O A) (θ : Joins O A) (ρ' : Env O A) (θ' : Joins O A) : Prop where
  env : SameEnv can .outer ρ ρ'
  joins : SameJoins can .outer θ θ'
  back : (out = .jump ∧ ∃ a, θ' 2 = some ([(2 * y, a)], k.merge can)) ∨ ∃ a, out = .goOn (2 * y) a (k.merge can)

inductive SameStack : List (Frame O A W) → List (Frame O A W) → Prop where
  | nil : SameStack [] []
  | bind {m : Place O A} {x k ρ ρ' θ θ' S S'} (hm : ∀ out, m ≠ .body out) : SameEnv can m ρ ρ' → SameJoins can m θ θ' → SameStack S S' →
      SameStack (.bind x k ρ θ :: S) (.bind (m.var x) (m.code can k) ρ' θ' :: S')
  | merged {out x k ρ ρ' θ θ' y l σ τ S S'} : SameEnv can (.body out) ρ ρ' → SameJoins can (.body out) θ θ' → Caller can out y l σ τ ρ' θ' →
      SameStack S S' → SameStack (.bind x k ρ θ :: .bind y l σ τ :: S) (.bind (2 * x + 1) (k.place out) ρ' θ' :: S')
  | args {vs vs' S S'} : Each (Same can) vs vs' → SameStack S S' → SameStack (.args vs :: S) (.args vs' :: S')
  | outside {k k' S S'} : (∀ v v' w w', Same can v v' → R w w' → SameAct (Same can) R (k v w) (k' v' w')) → SameStack S S' →
      SameStack (.outside k :: S) (.outside k' :: S')

/-- The stacks of code at the place `m`: that of a merged body has its caller on top. -/
def StackAt (m : Place O A) (ρ' : Env O A) (θ' : Joins O A) (S S' : List (Frame O A W)) : Prop :=
  match m with
  | .body out => ∃ y k ρ θ S₀, S = .bind y k ρ θ :: S₀ ∧ Caller can out y k ρ θ ρ' θ' ∧ SameStack can R S₀ S'
  | _ => SameStack can R S S'

inductive SameState : State O A W → State O A W → Prop where
  | run {m : Place O A} {c ρ ρ' θ θ' S S' w w'} : SameEnv can m ρ ρ' → SameJoins can m θ θ' → StackAt can R m ρ' θ' S S' → R w w' →
      SameState (.run c ρ θ S w) (.run (m.code can c) ρ' θ' S' w')
  | app {f f' vs vs' S S' w w'} : Same can f f' → Each (Same can) vs vs' → SameStack can R S S' → R w w' →
      SameState (.app f vs S w) (.app f' vs' S' w')
  | act {a a' S S'} : SameAct (Same can) R a a' → SameStack can R S S' → SameState (.act a S) (.act a' S')
  | halt {v v' w w'} : Same can v v' → R w w' → SameState (.halt v w) (.halt v' w')

end

/-! ## Environments and lists -/

section
variable {can : Lean.Name → Option (Decl O A)} {R : W → W → Prop}

theorem SameEnv.empty {m : Place O A} {ρ' : Env O A} : SameEnv can m (fun _ => none) ρ' := by
  intro x v h; cases h

theorem SameJoins.empty {m : Place O A} {θ' : Joins O A} : SameJoins can m (fun _ => none) θ' := by
  intro x ps b h; cases h

theorem SameEnv.set {m : Place O A} {ρ ρ' : Env O A} (h : SameEnv can m ρ ρ') {x v v'} (hv : Same can v v') :
    SameEnv can m (set ρ x v) (set ρ' (m.var x) v') := by
  intro y u hu
  unfold Whole.set at hu ⊢
  split at hu
  · next e => cases hu; exact ⟨v', by simp [e], hv⟩
  · next e =>
    have : ¬ m.var y = m.var x := fun h => e (m.var_inj h)
    simpa [this] using h y u hu

theorem SameEnv.binds {m : Place O A} {ps : Params A} : ∀ {ρ ρ' : Env O A} {vs vs'}, SameEnv can m ρ ρ' → Each (Same can) vs vs' →
    SameEnv can m (binds ρ ps vs) (binds ρ' (ps.map m.var) vs') := by
  induction ps with
  | nil => intro ρ ρ' vs vs' h _; exact h
  | cons p ps ih =>
    intro ρ ρ' vs vs' h hv
    cases hv with
    | nil => exact h
    | cons a hv => exact ih (h.set a) hv

theorem SameJoins.set {m : Place O A} {θ θ' : Joins O A} (h : SameJoins can m θ θ') {j ps b} :
    SameJoins can m (set θ j (ps, b)) (set θ' (m.label j) (Params.map m.var ps, m.code can b)) := by
  intro i qs c hi
  unfold Whole.set at hi ⊢
  split at hi
  · next e => cases hi; simp [e]
  · next e =>
    have : ¬ m.label i = m.label j := fun h => e (m.label_inj h)
    simpa [this] using h i qs c hi

theorem Arg.val_same {m : Place O A} {ρ ρ' : Env O A} (h : SameEnv can m ρ ρ') {a : Arg} {v} (ha : a.val ρ = some v) :
    ∃ v', (a.map m.var).val ρ' = some v' ∧ Same can v v' := by
  cases a with
  | erased => cases ha; exact ⟨_, rfl, .erased⟩
  | var x => exact h x v ha

theorem vals_same {m : Place O A} {ρ ρ' : Env O A} (h : SameEnv can m ρ ρ') {as : List Arg} : ∀ {vs}, vals ρ as = some vs →
    ∃ vs', vals ρ' (as.map (·.map m.var)) = some vs' ∧ Each (Same can) vs vs' := by
  induction as with
  | nil => intro vs hv; cases hv; exact ⟨_, rfl, .nil⟩
  | cons a as ih =>
    intro vs hv
    simp only [vals] at hv
    split at hv
    · next u us hu hus =>
      cases hv
      obtain ⟨u', hu', su⟩ := Arg.val_same h hu
      obtain ⟨us', hus', sus⟩ := ih hus
      exact ⟨u' :: us', by simp [vals, hu', hus'], .cons su sus⟩
    · cases hv

theorem vals_length {ρ : Env O A} {as : List Arg} : ∀ {vs}, vals ρ as = some vs → vs.length = as.length := by
  induction as with
  | nil => intro vs hv; cases hv; rfl
  | cons a as ih =>
    intro vs hv
    simp only [vals] at hv
    split at hv
    · next hus => cases hv; simp [ih hus]
    · cases hv

theorem Params.length_map (r : Nat → Nat) (ps : Params A) : (ps.map r).length = ps.length := by
  simp [Params.map]

/-! ## Values that are given and functions that are entered -/

theorem give_same {v v' : Val O A} {S S' : List (Frame O A W)} {w w'} (hv : Same can v v') (hS : SameStack can R S S')
    (hw : R w w') : SameState can R (give v S w) (give v' S' w') := by
  cases hS with
  | nil => exact .halt hv hw
  | @bind m x k ρ ρ' θ θ' S S' hm hρ hθ hS =>
    refine .run (m := m) (hρ.set hv) hθ ?_ hw
    cases m <;> first | exact hS | exact absurd rfl (hm _)
  | @merged out x k ρ ρ' θ θ' y l σ τ S S' hρ hθ hc hS =>
    refine .run (m := .body out) (hρ.set hv) hθ ⟨y, l, σ, τ, S, rfl, ?_, hS⟩ hw
    refine ⟨?_, hc.joins, hc.back⟩
    intro z u hz
    obtain ⟨u', h, s⟩ := hc.env z u hz
    refine ⟨u', ?_, s⟩
    have : ¬ 2 * z = 2 * x + 1 := by omega
    simpa [Whole.set, Place.var, this] using h
  | args h hS => exact .app hv h hS hw
  | outside h hS => exact .act (h _ _ _ _ hv hw) hS

theorem enter_same {m : Place O A} (hm : ∀ out, m ≠ .body out) {short short' : Val O A} {ρ ρ' : Env O A} {ps b vs vs'} {S S' : List (Frame O A W)} {w w'}
    (hs : Same can short short') (hρ : SameEnv can m ρ ρ') (hv : Each (Same can) vs vs') (hS : SameStack can R S S') (hw : R w w') :
    SameState can R (enter short ρ ps b vs S w) (enter short' ρ' (ps.map m.var) (m.code can b) vs' S' w') := by
  have hl := hv.length
  have at_ : ∀ {ρ' θ'} {S S' : List (Frame O A W)}, SameStack can R S S' → StackAt can R m ρ' θ' S S' := by
    intro _ _ _ _ h; cases m <;> first | exact h | exact absurd rfl (hm _)
  unfold enter
  rw [← hl, Params.length_map]
  split
  · exact give_same hs hS hw
  · split
    · exact .run (hρ.binds hv) .empty (at_ hS) hw
    · exact .run (hρ.binds (hv.take _)) .empty (at_ (.args (hv.drop _) hS)) hw

/-- The program with functions merged. -/
def merged (can : Lean.Name → Option (Decl O A)) (P : Program O A) : Program O A := fun f => (P f).map (·.merge can)

variable {E : Outside O A W} {P : Program O A}

theorem call_same (hE : E.Respects (Same can) R) {f vs vs'} {S S' : List (Frame O A W)} {w w'} (hv : Each (Same can) vs vs')
    (hS : SameStack can R S S') (hw : R w w') :
    SameState can R (call E P f vs S w) (call E (merged can P) f vs' S' w') := by
  have hl := hv.length
  unfold call merged
  cases hP : P f with
  | some d => exact enter_same (m := .outer) (by simp) (.pap hv) .empty hv hS hw
  | none =>
    simp only [Option.map]
    rw [← hl]
    split
    · exact give_same (.pap hv) hS hw
    · split
      · exact .act (hE _ _ _ _ _ hv hw) hS
      · exact .act (hE _ _ _ _ _ (hv.take _) hw) (.args (hv.drop _) hS)

/-! ## The stack of code at a place -/

theorem StackAt.env {m : Place O A} {ρ' : Env O A} {θ'} {S S' : List (Frame O A W)} (h : StackAt can R m ρ' θ' S S') {x v} :
    StackAt can R m (Whole.set ρ' (m.var x) v) θ' S S' := by
  cases m with
  | outer => exact h
  | inner => exact h
  | body =>
    obtain ⟨y, k, ρ, θ, S₀, e, hc, hS⟩ := h
    refine ⟨y, k, ρ, θ, S₀, e, ⟨?_, hc.joins, hc.back⟩, hS⟩
    intro z u hz
    obtain ⟨u', h, s⟩ := hc.env z u hz
    refine ⟨u', ?_, s⟩
    have : ¬ 2 * z = 2 * x + 1 := by omega
    simpa [Whole.set, Place.var, this] using h

theorem StackAt.binds {m : Place O A} {θ'} {S S' : List (Frame O A W)} {ps : Params A} : ∀ {ρ' : Env O A} {vs}, StackAt can R m ρ' θ' S S' →
    StackAt can R m (Whole.binds ρ' (ps.map m.var) vs) θ' S S' := by
  induction ps with
  | nil => intro ρ' vs h; exact h
  | cons p ps ih => intro ρ' vs h; cases vs with
    | nil => exact h
    | cons v vs => exact ih h.env

theorem StackAt.join {m : Place O A} {ρ' : Env O A} {θ'} {S S' : List (Frame O A W)} (h : StackAt can R m ρ' θ' S S') {j b} :
    StackAt can R m ρ' (Whole.set θ' (m.label j) b) S S' := by
  cases m with
  | outer => exact h
  | inner => exact h
  | body =>
    obtain ⟨y, k, ρ, θ, S₀, e, hc, hS⟩ := h
    refine ⟨y, k, ρ, θ, S₀, e, ⟨hc.env, ?_, ?_⟩, hS⟩
    · intro i ps c hi
      have : ¬ 3 * i = 3 * j + 1 := by omega
      simpa [Whole.set, Place.label, this] using hc.joins i ps c hi
    · rcases hc.back with ⟨e, a, h⟩ | h
      · have : ¬ 2 = 3 * j + 1 := by omega
        exact .inl ⟨e, a, by simpa [Whole.set, Place.label, this] using h⟩
      · exact .inr h

theorem StackAt.push {m : Place O A} {ρ ρ' : Env O A} {θ θ'} {S S' : List (Frame O A W)} (h : StackAt can R m ρ' θ' S S') {x k}
    (hρ : SameEnv can m ρ ρ') (hθ : SameJoins can m θ θ') :
    SameStack can R (.bind x k ρ θ :: S) (.bind (m.var x) (m.code can k) ρ' θ' :: S') := by
  cases m with
  | outer => exact .bind (m := .outer) (by simp) hρ hθ h
  | inner => exact .bind (m := .inner) (by simp) hρ hθ h
  | body =>
    obtain ⟨y, l, σ, τ, S₀, e, hc, hS⟩ := h
    subst e
    exact .merged hρ hθ hc hS

/-! ## The arguments of a merged function -/

theorem copies_run {out : Out O A} {ps : Params A} {c : Code O A} {ρ : Env O A} {θ'} {S' : List (Frame O A W)} {w'} :
    ∀ {as : List Arg} {vs} {σ ρ' : Env O A}, vals ρ as = some vs → ps.length = as.length → SameEnv can .outer ρ ρ' →
      SameEnv can (.body out) σ ρ' →
      ∃ ρ'', Steps E (merged can P) (.run (copies ps (as.map (·.map (2 * ·))) c) ρ' θ' S' w') (.run c ρ'' θ' S' w') ∧
        (0 < ps.length → Runs E (merged can P) (.run (copies ps (as.map (·.map (2 * ·))) c) ρ' θ' S' w') (.run c ρ'' θ' S' w')) ∧
        SameEnv can .outer ρ ρ'' ∧ SameEnv can (.body out) (Whole.binds σ ps vs) ρ'' := by
  induction ps with
  | nil =>
    intro as vs σ ρ' hv hl hρ hσ
    cases as with
    | nil => cases hv; exact ⟨ρ', .refl, by simp, hρ, hσ⟩
    | cons a as => simp at hl
  | cons p ps ih =>
    intro as vs σ ρ' hv hl hρ hσ
    cases as with
    | nil => simp at hl
    | cons a as =>
      simp only [vals] at hv
      split at hv
      · next u us hu hus =>
        cases hv
        obtain ⟨u', hu', su⟩ := Arg.val_same (m := .outer) hρ hu
        have hρ₁ : SameEnv can .outer ρ (Whole.set ρ' (2 * p.1 + 1) u') := by
          intro z v hz
          obtain ⟨v', h, s⟩ := hρ z v hz
          have : ¬ 2 * z = 2 * p.1 + 1 := by omega
          exact ⟨v', by simpa [Whole.set, Place.var, this] using h, s⟩
        have hσ₁ : SameEnv can (.body out) (Whole.set σ p.1 u) (Whole.set ρ' (2 * p.1 + 1) u') := hσ.set (m := .body out) su
        obtain ⟨ρ'', hs, _, h₁, h₂⟩ := ih hus (by simpa using hl) hρ₁ hσ₁
        have first : step E (merged can P) (.run (copies (p :: ps) ((a :: as).map (·.map (2 * ·))) c) ρ' θ' S' w') =
            some (.run (copies ps (as.map (·.map (2 * ·))) c) (Whole.set ρ' (2 * p.1 + 1) u') θ' S' w') := by
          have hu' : (a.map (2 * ·)).val ρ' = some u' := hu'
          show step E _ (.run (.bind (2 * p.1 + 1) p.2 (.copy (a.map (2 * ·))) _) ρ' θ' S' w') = _
          simp [step, hu']
        exact ⟨ρ'', .head first hs, fun _ => ⟨_, first, hs⟩, h₁, h₂⟩
      · cases hv

/-! ## One step -/

/-- The step of a binding whose call, if it is one, stays a call. -/
theorem bind_step (hE : E.Respects (Same can) R) {m : Place O A} {x a r k} {ρ ρ' : Env O A} {θ θ'} {S S' : List (Frame O A W)} {w w' t}
    (hρ : SameEnv can m ρ ρ') (hθ : SameJoins can m θ θ') (hS : StackAt can R m ρ' θ' S S') (hw : R w w')
    (hs : step E P (.run (.bind x a r k) ρ θ S w) = some t) :
    ∃ t', step E (merged can P) (.run (.bind (m.var x) a (r.map m.var) (m.code can k)) ρ' θ' S' w') = some t' ∧
      SameState can R t t' := by
  cases r with
  | copy a =>
    simp only [step, bind, Option.bind, pure] at hs
    split at hs
    · cases hs
    · next v hv =>
      cases hs
      obtain ⟨v', hv', sv⟩ := Arg.val_same hρ hv
      exact ⟨_, by simp [step, Rhs.map, hv'], .run (hρ.set sv) hθ hS.env hw⟩
  | lit o => cases hs; exact ⟨_, rfl, .run (hρ.set (.obj .nil)) hθ hS.env hw⟩
  | ctor c as =>
    simp only [step, bind, Option.bind, pure] at hs
    split at hs
    · cases hs
    · next vs hv =>
      cases hs
      obtain ⟨vs', hv', sv⟩ := vals_same hρ hv
      exact ⟨_, by simp [step, Rhs.map, hv'], .run (hρ.set (.ctor sv)) hθ hS.env hw⟩
  | proj c i y =>
    simp only [step] at hs
    split at hs
    · next c' vs hy =>
      obtain ⟨y', hy', sy⟩ := hρ _ _ hy
      cases sy with
      | ctor sv =>
        split at hs
        · next e =>
          simp only [bind, Option.bind, pure] at hs
          split at hs
          · cases hs
          · next v hv =>
            cases hs
            obtain ⟨v', hv', s⟩ := sv.get hv
            exact ⟨_, by simp [step, Rhs.map, hy', e, hv'], .run (hρ.set s) hθ hS.env hw⟩
        · cases hs
    · cases hs
  | call f as =>
    simp only [step, bind, Option.bind, pure] at hs
    split at hs
    · cases hs
    · next vs hv =>
      cases hs
      obtain ⟨vs', hv', sv⟩ := vals_same hρ hv
      exact ⟨_, by simp [step, Rhs.map, hv'], call_same hE sv (hS.push hρ hθ) hw⟩
  | app f as =>
    simp only [step, bind, Option.bind, pure] at hs
    split at hs
    · cases hs
    · next g hg =>
      dsimp only at hs
      split at hs
      · cases hs
      · next vs hv =>
        cases hs
        obtain ⟨g', hg', sg⟩ := hρ _ _ hg
        obtain ⟨vs', hv', sv⟩ := vals_same hρ hv
        exact ⟨_, by simp [step, Rhs.map, hv', hg'], .app sg sv (hS.push hρ hθ) hw⟩

theorem Runs.one {s t : State O A W} (h : step E P s = some t) : Runs E P s t := ⟨t, h, .refl⟩

/-- What `can` gives are functions of the program. -/
theorem merge_step (hcan : ∀ f d, can f = some d → P f = some d) (hE : E.Respects (Same can) R) {s s' t}
    (h : SameState can R s s') (hs : step E P s = some t) :
    ∃ t', Runs E (merged can P) s' t' ∧ SameState can R t t' := by
  cases h with
  | halt => cases hs
  | act ha hS =>
    cases ha with
    | done hv hw => cases hs; exact ⟨_, .one rfl, give_same hv hS hw⟩
    | call hf hv hw hk => cases hs; exact ⟨_, .one rfl, .app hf hv (.outside hk hS) hw⟩
  | app hf hv hS hw =>
    cases hf with
    | erased => cases hs; exact ⟨_, .one rfl, give_same .erased hS hw⟩
    | obj => cases hs
    | ctor => cases hs
    | pap hu => cases hs; exact ⟨_, .one rfl, call_same hE (hu.append hv) hS hw⟩
    | @clo m ρ ρ' ps b us us' g hm bound same hu =>
      cases hs
      have hρ : SameEnv can m ρ ρ' := fun x v h => ⟨g x, bound x v h, same x v h⟩
      have hb : ∀ out, m ≠ .body out := by intro out e; subst e; cases hm
      exact ⟨_, .one rfl, enter_same hb (.clo g hm bound same (hu.append hv)) hρ (hu.append hv) hS hw⟩
  | @run m c ρ ρ' θ θ' S S' w w' hρ hθ hS hw =>
    cases c with
    | bind x a r k =>
      have same : ∀ {c'}, c' = Code.bind (m.var x) a (r.map m.var) (m.code can k) →
          ∃ t', Runs E (merged can P) (.run c' ρ' θ' S' w') t' ∧ SameState can R t t' := by
        intro c' e; subst e
        obtain ⟨t', h, s⟩ := bind_step hE hρ hθ hS hw hs
        exact ⟨t', .one h, s⟩
      cases m with
      | body out => exact same rfl
      | inner => exact same rfl
      | outer =>
        cases r with
        | call f as =>
          simp only [Place.code, Code.merge]
          split
          · next d hd =>
            split
            · next hl =>
              simp only [step, bind, Option.bind, pure] at hs
              split at hs
              · cases hs
              · next vs hv =>
                cases hs
                have hlen := vals_length hv
                have : call E P f vs (.bind x k ρ θ :: S) w =
                    .run d.body (Whole.binds (fun _ => none) d.params vs) (fun _ => none) (.bind x k ρ θ :: S) w := by
                  simp [call, hcan f d hd, enter, hlen, hl]
                rw [this]
                split
                · next hn =>
                  obtain ⟨ρ'', _, hr, h₁, h₂⟩ := copies_run (E := E) (P := P) (can := can) (out := .goOn (2 * x) a (k.merge can))
                    (c := d.body.place (.goOn (2 * x) a (k.merge can))) (S' := S') (w' := w') (θ' := θ') hv hl hρ .empty
                  exact ⟨_, hr hn.2, .run (m := .body _) h₂ .empty ⟨x, k, ρ, θ, S, rfl, ⟨h₁, hθ, .inr ⟨a, rfl⟩⟩, hS⟩ hw⟩
                · obtain ⟨ρ'', hr, _, h₁, h₂⟩ := copies_run (E := E) (P := P) (can := can) (out := .jump) (c := d.body.place .jump)
                    (S' := S') (w' := w') (θ' := Whole.set θ' 2 ([(2 * x, a)], k.merge can)) hv hl hρ .empty
                  refine ⟨_, ⟨_, rfl, hr⟩, ?_⟩
                  refine .run (m := .body .jump) h₂ .empty ⟨x, k, ρ, θ, S, rfl, ⟨h₁, ?_, .inl ⟨rfl, a, by simp [Whole.set]⟩⟩, hS⟩ hw
                  intro i ps c hi
                  have : ¬ 3 * i = 2 := by omega
                  simpa [Whole.set, Place.label, this] using hθ i ps c hi
            · exact same rfl
          · exact same rfl
        | _ => exact same rfl
    | fn f a ps b k =>
      cases hs
      have : m.code can (.fn f a ps b k) = .fn (m.var f) a (ps.map m.var) (m.fn.code can b) (m.code can k) := by
        cases m <;> rfl
      rw [this]
      refine ⟨_, .one rfl, .run (hρ.set ?_) hθ hS.env hw⟩
      have hm : m.fn.fn = m.fn := by cases m <;> rfl
      have := Same.clo (can := can) (m := m.fn) (ρ := ρ) (ρ' := ρ') (ps := ps) (b := b) (fun x => ((ρ' (m.var x)).getD .erased)) hm
        (fun x v h => by obtain ⟨v', h, _⟩ := hρ x v h; simp [h]) (fun x v h => by obtain ⟨v', h, s⟩ := hρ x v h; simpa [h] using s) .nil
      simpa using this
    | join j a ps b k =>
      cases hs
      have : m.code can (.join j a ps b k) = .join (m.label j) a (ps.map m.var) (m.code can b) (m.code can k) := by
        cases m <;> rfl
      rw [this]
      exact ⟨_, .one rfl, .run hρ hθ.set hS.join hw⟩
    | test x a c ps b k =>
      have : m.code can (.test x a c ps b k) = .test (m.var x) a c (ps.map m.var) (m.code can b) (m.code can k) := by
        cases m <;> rfl
      rw [this]
      simp only [step] at hs
      split at hs
      · next c' vs hx =>
        obtain ⟨x', hx', sx⟩ := hρ _ _ hx
        cases sx with
        | ctor sv =>
          split at hs
          · next e =>
            split at hs
            · next hl =>
              cases hs
              have hl' := sv.length
              exact ⟨_, .one (by simp [step, hx', e, ← hl', hl, Params.length_map]), .run (hρ.binds sv) hθ hS.binds hw⟩
            · cases hs
          · next e => cases hs; exact ⟨_, .one (by simp [step, hx', e]), .run hρ hθ hS hw⟩
      · cases hs
    | jump j as =>
      have : m.code can (.jump j as) = .jump (m.label j) (as.map (·.map m.var)) := by cases m <;> rfl
      rw [this]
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
            obtain ⟨vs', hv', sv⟩ := vals_same hρ hv
            have hl' := sv.length
            exact ⟨_, .one (by simp [step, hθ _ _ _ hj, hv', ← hl', hl, Params.length_map]), .run (hρ.binds sv) hθ hS.binds hw⟩
          · cases hs
      · cases hs
    | ret x =>
      simp only [step, bind, Option.bind, pure] at hs
      split at hs
      · cases hs
      · next v hv =>
        cases hs
        obtain ⟨v', hv', sv⟩ := hρ _ _ hv
        cases m with
        | outer =>
          have hv' : ρ' (2 * x) = some v' := hv'
          exact ⟨_, .one (t := give v' S' w') (by simp [step, Place.code, Code.merge, hv']), give_same sv hS hw⟩
        | inner =>
          have hv' : ρ' (2 * x + 1) = some v' := hv'
          exact ⟨_, .one (t := give v' S' w') (by simp [step, Place.code, Code.place, hv']), give_same sv hS hw⟩
        | body out =>
          obtain ⟨y, k, σ, τ, S₀, e, hc, hS⟩ := hS
          subst e
          have hx : ρ' (2 * x + 1) = some v' := hv'
          rcases hc.back with ⟨rfl, a, hb⟩ | ⟨a, rfl⟩
          · refine ⟨_, .one (by simp [step, Place.code, Code.place, hb, vals, Arg.val, hx]; rfl), ?_⟩
            exact .run (m := .outer) (hc.env.set sv) hc.joins hS hw
          · refine ⟨.run (k.merge can) (Whole.set ρ' (2 * y) v') θ' S' w', .one (by simp [step, Place.code, Code.place, Arg.val, hx]), ?_⟩
            exact .run (m := .outer) (hc.env.set sv) hc.joins hS hw
    | stop => cases hs

/-! ## Whole runs -/

theorem Same.structural : Structural (Same (O := O) (A := A) can) where
  erased := ⟨fun h => by cases h; rfl, fun h => by subst h; exact .erased⟩
  obj := ⟨fun h => by cases h with | obj h => exact ⟨_, rfl, h⟩, fun ⟨_, e, h⟩ => e ▸ .obj h⟩
  ctor := ⟨fun h => by cases h with | ctor h => exact ⟨_, rfl, h⟩, fun ⟨_, e, h⟩ => e ▸ .ctor h⟩
  pap := ⟨fun h => by cases h with | pap h => exact ⟨_, rfl, h⟩, fun ⟨_, e, h⟩ => e ▸ .pap h⟩
  clo h := by cases h with | clo => exact ⟨_, _, _, _, rfl⟩

theorem merge_simulation {T : Type} {out : W → T} (hcan : ∀ f d, can f = some d → P f = some d)
    (hE : E.Respects (Same can) R) (hout : ∀ w w', R w w' → out w = out w') :
    Simulation E P (merged can P) (Same can) out (SameState can R) where
  step := merge_step hcan hE
  halt h := by cases h with | halt hv hw => exact ⟨_, _, .refl, hv, hout _ _ hw⟩
  world h := by
    cases h with
    | run _ _ _ hw => simp [State.world, hout _ _ hw]
    | app _ _ _ hw => simp [State.world, hout _ _ hw]
    | halt _ hw => simp [State.world, hout _ _ hw]
    | act ha _ => cases ha with
      | done _ hw => simp [State.world, hout _ _ hw]
      | call _ _ hw _ => simp [State.world, hout _ _ hw]

/-- **Merging functions changes nothing.** Whichever functions of the program are merged, a call of
any function of the program, with the same arguments, computes the same. -/
theorem merge_agrees {T : Type} {out : W → T} {w₀ : W} (hcan : ∀ f d, can f = some d → P f = some d)
    (hE : E.Uniform out w₀) (f : Lean.Name) {vs vs' : List (Val O A)} (hv : Each (Same can) vs vs') :
    Agrees E P (merged can P) (Same can) out (.app (.pap f []) vs [] w₀) (.app (.pap f []) vs' [] w₀) := by
  obtain ⟨R, h₀, hout, hE⟩ := hE _ Same.structural
  exact (merge_simulation hcan hE hout).agrees (.app (.pap .nil) hv .nil h₀)

end
end LungoWorker.Whole
