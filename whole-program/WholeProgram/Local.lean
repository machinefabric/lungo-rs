import WholeProgram.Split

/-!
# Transformations of a function's code alone

What the proofs of the transformations that change how a function computes, but neither its
parameters nor the numbers of its variables, have in common. Such a transformation says what becomes of
the code of a function (`Started`), of code that runs (`Running`) and of code that waits for a value
(`Waiting`); it has to prove that the steps of running code agree (`Transformation.run`), and gets
`Transformation.agrees`.
-/

namespace LungoWorker.Whole

variable {O A W : Type}

section
variable (Started : Code O A → Code O A → Prop)

/-- Values that say the same in both programs. -/
inductive Equal : Val O A → Val O A → Prop where
  | erased : Equal .erased .erased
  | obj {o vs vs'} : Each Equal vs vs' → Equal (.obj o vs) (.obj o vs')
  | ctor {c vs vs'} : Each Equal vs vs' → Equal (.ctor c vs) (.ctor c vs')
  | pap {f vs vs'} : Each Equal vs vs' → Equal (.pap f vs) (.pap f vs')
  | clo {ρ ρ' : Env O A} {ps b b' vs vs'} (g : Nat → Val O A) (code : Started b b')
      (bound : ∀ x v, ρ x = some v → ρ' x = some (g x)) (same : ∀ x v, ρ x = some v → Equal v (g x)) :
      Each Equal vs vs' → Equal (.clo ρ ps b vs) (.clo ρ' ps b' vs')

def EqualEnv (ρ ρ' : Env O A) : Prop := ∀ x v, ρ x = some v → ∃ v', ρ' x = some v' ∧ Equal Started v v'

end

/-- Code, its variables and its join points, in both programs. -/
abbrev CodeRel (O A : Type) := Code O A → Env O A → Joins O A → Code O A → Env O A → Joins O A → Prop

section
variable (Started : Code O A → Code O A → Prop) (Running : CodeRel O A) (Waiting : Nat → CodeRel O A) (R : W → W → Prop)

inductive EqualStack : List (Frame O A W) → List (Frame O A W) → Prop where
  | nil : EqualStack [] []
  | bind {x k k' ρ ρ' θ θ' S S'} : Waiting x k ρ θ k' ρ' θ' → EqualStack S S' →
      EqualStack (.bind x k ρ θ :: S) (.bind x k' ρ' θ' :: S')
  | args {vs vs' S S'} : Each (Equal Started) vs vs' → EqualStack S S' → EqualStack (.args vs :: S) (.args vs' :: S')
  | outside {k k' S S'} : (∀ v v' w w', Equal Started v v' → R w w' → SameAct (Equal Started) R (k v w) (k' v' w')) →
      EqualStack S S' → EqualStack (.outside k :: S) (.outside k' :: S')

inductive EqualState : State O A W → State O A W → Prop where
  | run {c c' ρ ρ' θ θ' S S' w w'} : Running c ρ θ c' ρ' θ' → EqualStack Started Waiting R S S' → R w w' →
      EqualState (.run c ρ θ S w) (.run c' ρ' θ' S' w')
  | app {f f' vs vs' S S' w w'} : Equal Started f f' → Each (Equal Started) vs vs' → EqualStack Started Waiting R S S' → R w w' →
      EqualState (.app f vs S w) (.app f' vs' S' w')
  | act {a a' S S'} : SameAct (Equal Started) R a a' → EqualStack Started Waiting R S S' → EqualState (.act a S) (.act a' S')
  | halt {v v' w w'} : Equal Started v v' → R w w' → EqualState (.halt v w) (.halt v' w')

/-- What a transformation has to prove. -/
structure Transformation (P P' : Program O A) : Prop where
  /-- Both programs have the same functions, with the same parameters. -/
  undefined : ∀ f, P f = none → P' f = none
  defined : ∀ f d, P f = some d → ∃ b', P' f = some { params := d.params, body := b' } ∧ Started d.body b'
  start : ∀ {b b' ρ ρ'}, Started b b' → EqualEnv Started ρ ρ' → Running b ρ (fun _ => none) b' ρ' (fun _ => none)
  resume : ∀ {x k ρ θ k' ρ' θ' v v'}, Waiting x k ρ θ k' ρ' θ' → Equal Started v v' → Running k (set ρ x v) θ k' (set ρ' x v') θ'

end

section
variable {Started : Code O A → Code O A → Prop} {Running : CodeRel O A} {Waiting : Nat → CodeRel O A} {R : W → W → Prop}
  {P P' : Program O A} {E : Outside O A W}

theorem EqualEnv.empty {ρ' : Env O A} : EqualEnv Started (fun _ => none) ρ' := by intro x v h; cases h

theorem EqualEnv.set {ρ ρ' : Env O A} (h : EqualEnv Started ρ ρ') {x v v'} (hv : Equal Started v v') :
    EqualEnv Started (set ρ x v) (set ρ' x v') := by
  intro y u hu
  unfold Whole.set at hu ⊢
  split at hu
  · next e => cases hu; exact ⟨v', by simp [e], hv⟩
  · next e => simpa [e] using h y u hu

theorem EqualEnv.binds {ps : Params A} : ∀ {ρ ρ' : Env O A} {vs vs'}, EqualEnv Started ρ ρ' → Each (Equal Started) vs vs' →
    EqualEnv Started (binds ρ ps vs) (binds ρ' ps vs') := by
  induction ps with
  | nil => intro ρ ρ' vs vs' h _; exact h
  | cons p ps ih =>
    intro ρ ρ' vs vs' h hv
    cases hv with
    | nil => exact h
    | cons a hv => exact ih (h.set a) hv

theorem EqualEnv.clo {ρ ρ' : Env O A} (h : EqualEnv Started ρ ρ') {ps b b'} (hb : Started b b') :
    Equal Started (.clo ρ ps b []) (.clo ρ' ps b' []) :=
  .clo (fun x => ((ρ' x).getD .erased)) hb
    (fun x v hx => by obtain ⟨v', hx, _⟩ := h x v hx; simp [hx]) (fun x v hx => by obtain ⟨v', hx, r⟩ := h x v hx; simpa [hx] using r) .nil

theorem Arg.val_equal {ρ ρ' : Env O A} (h : EqualEnv Started ρ ρ') {a : Arg} {v} (ha : a.val ρ = some v) :
    ∃ v', a.val ρ' = some v' ∧ Equal Started v v' := by
  cases a with
  | erased => cases ha; exact ⟨_, rfl, .erased⟩
  | var x => exact h x v ha

theorem vals_equal {ρ ρ' : Env O A} (h : EqualEnv Started ρ ρ') {as : List Arg} : ∀ {vs}, vals ρ as = some vs →
    ∃ vs', vals ρ' as = some vs' ∧ Each (Equal Started) vs vs' := by
  induction as with
  | nil => intro vs hv; cases hv; exact ⟨_, rfl, .nil⟩
  | cons a as ih =>
    intro vs hv
    simp only [vals] at hv
    split at hv
    · next u us hu hus =>
      cases hv
      obtain ⟨u', hu', su⟩ := Arg.val_equal h hu
      obtain ⟨us', hus', sus⟩ := ih hus
      exact ⟨u' :: us', by simp [vals, hu', hus'], .cons su sus⟩
    · cases hv

variable (T : Transformation Started Running Waiting P P')
include T

theorem give_equal {v v' : Val O A} {S S' : List (Frame O A W)} {w w'} (hv : Equal Started v v')
    (hS : EqualStack Started Waiting R S S') (hw : R w w') : EqualState Started Running Waiting R (give v S w) (give v' S' w') := by
  cases hS with
  | nil => exact .halt hv hw
  | bind hc hS => exact .run (T.resume hc hv) hS hw
  | args h hS => exact .app hv h hS hw
  | outside h hS => exact .act (h _ _ _ _ hv hw) hS

theorem enter_equal {a a' : Val O A} {ρ ρ' : Env O A} {ps b b' vs vs'} {S S' : List (Frame O A W)} {w w'} (hb : Started b b')
    (hs : Equal Started a a') (hρ : EqualEnv Started ρ ρ') (hv : Each (Equal Started) vs vs')
    (hS : EqualStack Started Waiting R S S') (hw : R w w') :
    EqualState Started Running Waiting R (enter a ρ ps b vs S w) (enter a' ρ' ps b' vs' S' w') := by
  have hl := hv.length
  unfold enter
  rw [← hl]
  split
  · exact give_equal T hs hS hw
  · split
    · exact .run (T.start hb (hρ.binds hv)) hS hw
    · exact .run (T.start hb (hρ.binds (hv.take _))) (.args (hv.drop _) hS) hw

theorem call_equal (hE : E.Respects (Equal Started) R) {f vs vs'} {S S' : List (Frame O A W)} {w w'}
    (hv : Each (Equal Started) vs vs') (hS : EqualStack Started Waiting R S S') (hw : R w w') :
    EqualState Started Running Waiting R (call E P f vs S w) (call E P' f vs' S' w') := by
  have hl := hv.length
  unfold call
  cases h : P f with
  | some d =>
    obtain ⟨b', hb, hs⟩ := T.defined f d h
    rw [hb]
    exact enter_equal T hs (.pap hv) .empty hv hS hw
  | none =>
    rw [T.undefined f h]
    simp only
    rw [← hl]
    split
    · exact give_equal T (.pap hv) hS hw
    · split
      · exact .act (hE _ _ _ _ _ hv hw) hS
      · exact .act (hE _ _ _ _ _ (hv.take _) hw) (.args (hv.drop _) hS)

omit T in
theorem vals_named {ρ ρ' : Env O A} {as : List Arg} (h : ∀ x, .var x ∈ as → ∀ v, ρ x = some v → ∃ v', ρ' x = some v' ∧ Equal Started v v') :
    ∀ {vs}, vals ρ as = some vs → ∃ vs', vals ρ' as = some vs' ∧ Each (Equal Started) vs vs' := by
  induction as with
  | nil => intro vs hv; cases hv; exact ⟨_, rfl, .nil⟩
  | cons a as ih =>
    intro vs hv
    simp only [vals] at hv
    split at hv
    · next u us hu hus =>
      cases hv
      have : ∃ u', a.val ρ' = some u' ∧ Equal Started u u' := by
        cases a with
        | erased => cases hu; exact ⟨_, rfl, .erased⟩
        | var x => exact h x (by simp) u hu
      obtain ⟨u', hu', su⟩ := this
      obtain ⟨us', hus', sus⟩ := ih (fun x hx => h x (by simp [hx])) hus
      exact ⟨u' :: us', by simp [vals, hu', hus'], .cons su sus⟩
    · cases hv

/-- The step of a binding that stays as it is, in environments that say the same of what it names. -/
theorem bind_named (hE : E.Respects (Equal Started) R) {x a r k k'} {ρ ρ' : Env O A} {θ θ'} {S S' : List (Frame O A W)} {w w' t}
    (hk : Waiting x k ρ θ k' ρ' θ') (hρ : ∀ y, r.names y = true → ∀ v, ρ y = some v → ∃ v', ρ' y = some v' ∧ Equal Started v v') (hS : EqualStack Started Waiting R S S') (hw : R w w')
    (hs : step E P (.run (.bind x a r k) ρ θ S w) = some t) :
    ∃ t', step E P' (.run (.bind x a r k') ρ' θ' S' w') = some t' ∧ EqualState Started Running Waiting R t t' := by
  cases r with
  | copy a =>
    simp only [step, bind, Option.bind, pure] at hs
    split at hs
    · cases hs
    · next v hv =>
      cases hs
      have : ∃ v', a.val ρ' = some v' ∧ Equal Started v v' := by
        cases a with
        | erased => cases hv; exact ⟨_, rfl, .erased⟩
        | var y => exact hρ y (by simp [Rhs.names]) v hv
      obtain ⟨v', hv', sv⟩ := this
      exact ⟨_, by simp [step, hv'], .run (T.resume hk sv) hS hw⟩
  | lit o => cases hs; exact ⟨_, rfl, .run (T.resume hk (.obj .nil)) hS hw⟩
  | ctor c as =>
    simp only [step, bind, Option.bind, pure] at hs
    split at hs
    · cases hs
    · next vs hv =>
      cases hs
      obtain ⟨vs', hv', sv⟩ := vals_named (fun y hy => hρ y (by simp [Rhs.names, hy])) hv
      exact ⟨_, by simp [step, hv'], .run (T.resume hk (.ctor sv)) hS hw⟩
  | proj c i y =>
    simp only [step] at hs
    split at hs
    · next c' vs hy =>
      obtain ⟨y', hy', sy⟩ := hρ y (by simp [Rhs.names]) _ hy
      cases sy with
      | ctor sv =>
        split at hs
        · next e =>
          simp only [bind, Option.bind, pure] at hs
          split at hs
          · cases hs
          · next v hv =>
            cases hs
            obtain ⟨v', hv', sv⟩ := sv.get hv
            exact ⟨_, by simp [step, hy', e, hv'], .run (T.resume hk sv) hS hw⟩
        · cases hs
    · cases hs
  | call f as =>
    simp only [step, bind, Option.bind, pure] at hs
    split at hs
    · cases hs
    · next vs hv =>
      cases hs
      obtain ⟨vs', hv', sv⟩ := vals_named (fun y hy => hρ y (by simp [Rhs.names, hy])) hv
      exact ⟨_, by simp [step, hv'], call_equal T hE sv (.bind hk hS) hw⟩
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
        obtain ⟨g', hg', sg⟩ := hρ f (by simp [Rhs.names]) _ hg
        obtain ⟨vs', hv', sv⟩ := vals_named (fun y hy => hρ y (by simp [Rhs.names, hy])) hv
        exact ⟨_, by simp [step, hv', hg'], .app sg sv (.bind hk hS) hw⟩

/-- The step of a binding that stays as it is. -/
theorem bind_equal (hE : E.Respects (Equal Started) R) {x a r k k'} {ρ ρ' : Env O A} {θ θ'} {S S' : List (Frame O A W)} {w w' t}
    (hk : Waiting x k ρ θ k' ρ' θ') (hρ : EqualEnv Started ρ ρ') (hS : EqualStack Started Waiting R S S') (hw : R w w')
    (hs : step E P (.run (.bind x a r k) ρ θ S w) = some t) :
    ∃ t', step E P' (.run (.bind x a r k') ρ' θ' S' w') = some t' ∧ EqualState Started Running Waiting R t t' :=
  bind_named T hE hk (fun y _ v h => hρ y v h) hS hw hs

omit T in
theorem Equal.structural : Structural (Equal Started) where
  erased := ⟨fun h => by cases h; rfl, fun h => by subst h; exact .erased⟩
  obj := ⟨fun h => by cases h with | obj h => exact ⟨_, rfl, h⟩, fun ⟨_, e, h⟩ => e ▸ .obj h⟩
  ctor := ⟨fun h => by cases h with | ctor h => exact ⟨_, rfl, h⟩, fun ⟨_, e, h⟩ => e ▸ .ctor h⟩
  pap := ⟨fun h => by cases h with | pap h => exact ⟨_, rfl, h⟩, fun ⟨_, e, h⟩ => e ▸ .pap h⟩
  clo h := by cases h with | clo => exact ⟨_, _, _, _, rfl⟩

/-- **Such a transformation changes nothing**, if the steps of running code agree. -/
theorem Transformation.agrees {U : Type} {out : W → U} {w₀ : W}
    (run : ∀ {R : W → W → Prop}, E.Respects (Equal Started) R →
      ∀ {c c' ρ ρ' θ θ'} {S S' : List (Frame O A W)} {w w'} {t : State O A W}, Running c ρ θ c' ρ' θ' →
      EqualStack Started Waiting R S S' → R w w' → step E P (.run c ρ θ S w) = some t →
      ∃ t', Runs E P' (.run c' ρ' θ' S' w') t' ∧ EqualState Started Running Waiting R t t')
    (hE : E.Uniform out w₀) (f : Lean.Name) {vs vs' : List (Val O A)} (hv : Each (Equal Started) vs vs') :
    Agrees E P P' (Equal Started) out (.app (.pap f []) vs [] w₀) (.app (.pap f []) vs' [] w₀) := by
  obtain ⟨R, h₀, hout, hE⟩ := hE _ Equal.structural
  refine Simulation.agrees (I := EqualState Started Running Waiting R) ⟨?_, ?_, ?_⟩ (.app (.pap .nil) hv .nil h₀)
  · intro u u' t h hs
    cases h with
    | halt => cases hs
    | run hc hS hw => exact run hE hc hS hw hs
    | act ha hS =>
      cases ha with
      | done hv hw => cases hs; exact ⟨_, .single rfl, give_equal T hv hS hw⟩
      | call hf hv hw hk => cases hs; exact ⟨_, .single rfl, .app hf hv (.outside hk hS) hw⟩
    | app hf hv hS hw =>
      cases hf with
      | erased => cases hs; exact ⟨_, .single rfl, give_equal T .erased hS hw⟩
      | obj => cases hs
      | ctor => cases hs
      | pap hu => cases hs; exact ⟨_, .single rfl, call_equal T hE (hu.append hv) hS hw⟩
      | clo g code bound same hu =>
        cases hs
        have hρ : EqualEnv Started _ _ := fun x v h => ⟨g x, bound x v h, same x v h⟩
        exact ⟨_, .single rfl, enter_equal T code (.clo g code bound same (hu.append hv)) hρ (hu.append hv) hS hw⟩
  · intro v w u' h
    cases h with | halt hv hw => exact ⟨_, _, .refl, hv, hout _ _ hw⟩
  · intro u u' h
    cases h with
    | run _ _ hw => simp [State.world, hout _ _ hw]
    | app _ _ _ hw => simp [State.world, hout _ _ hw]
    | halt _ hw => simp [State.world, hout _ _ hw]
    | act ha _ => cases ha with
      | done _ hw => simp [State.world, hout _ _ hw]
      | call _ _ hw _ => simp [State.world, hout _ _ hw]

end
end LungoWorker.Whole
