import WholeProgram.Behaviour

/-!
# Passing an object's fields instead of the object changes nothing

Every step of a program is one step or more of the program in which a function has a second form
that takes an object's fields (`split_step`), as long as the function is only ever given objects
of that constructor, which Lean's types say, and the second form's name is new.
-/

namespace LungoWorker.Whole

variable {O A W : Type}

section
variable (s : Split O A)

/-- Values that say the same in both programs. -/
inductive Alike : Val O A → Val O A → Prop where
  | erased : Alike .erased .erased
  | obj {o vs vs'} : Each Alike vs vs' → Alike (.obj o vs) (.obj o vs')
  | ctor {c vs vs'} : Each Alike vs vs' → Alike (.ctor c vs) (.ctor c vs')
  | pap {f vs vs'} : Each Alike vs vs' → Alike (.pap f vs) (.pap f vs')
  | clo {ρ ρ' : Env O A} {ps b vs vs'} (g : Nat → Val O A)
      (bound : ∀ x v, ρ x = some v → ρ' (2 * x) = some (g x)) (same : ∀ x v, ρ x = some v → Alike v (g x)) :
      Each Alike vs vs' → Alike (.clo ρ ps b vs) (.clo ρ' (ps.map (2 * ·)) (b.split s) vs')

def AlikeEnv (ρ ρ' : Env O A) : Prop := ∀ x v, ρ x = some v → ∃ v', ρ' (2 * x) = some v' ∧ Alike s v v'

def AlikeJoins (θ θ' : Joins O A) : Prop :=
  ∀ j ps b, θ j = some (ps, b) → θ' j = some (Params.map (2 * ·) ps, b.split s)

variable (R : W → W → Prop)

inductive AlikeStack : List (Frame O A W) → List (Frame O A W) → Prop where
  | nil : AlikeStack [] []
  | bind {x k ρ ρ' θ θ' S S'} : AlikeEnv s ρ ρ' → AlikeJoins s θ θ' → AlikeStack S S' →
      AlikeStack (.bind x k ρ θ :: S) (.bind (2 * x) (k.split s) ρ' θ' :: S')
  | args {vs vs' S S'} : Each (Alike s) vs vs' → AlikeStack S S' → AlikeStack (.args vs :: S) (.args vs' :: S')
  | outside {k k' S S'} : (∀ v v' w w', Alike s v v' → R w w' → SameAct (Alike s) R (k v w) (k' v' w')) → AlikeStack S S' →
      AlikeStack (.outside k :: S) (.outside k' :: S')

inductive AlikeState : State O A W → State O A W → Prop where
  | run {c ρ ρ' θ θ' S S' w w'} : AlikeEnv s ρ ρ' → AlikeJoins s θ θ' → AlikeStack s R S S' → R w w' →
      AlikeState (.run c ρ θ S w) (.run (c.split s) ρ' θ' S' w')
  | app {f f' vs vs' S S' w w'} : Alike s f f' → Each (Alike s) vs vs' → AlikeStack s R S S' → R w w' →
      AlikeState (.app f vs S w) (.app f' vs' S' w')
  | act {a a' S S'} : SameAct (Alike s) R a a' → AlikeStack s R S S' → AlikeState (.act a S) (.act a' S')
  | halt {v v' w w'} : Alike s v v' → R w w' → AlikeState (.halt v w) (.halt v' w')

end

/-- The program with the second form of `s.function`. -/
def splitted (s : Split O A) (P : Program O A) : Program O A := fun f =>
  if f = s.form then some s.decl else (P f).map (·.split s)

/-- The function the next step calls, and what with. -/
def calls : State O A W → Option (Lean.Name × List (Val O A))
  | .run (.bind _ _ (.call f as) _) ρ _ _ _ => (vals ρ as).map (f, ·)
  | .app (.pap f us) vs _ _ => some (f, us ++ vs)
  | _ => none

/-- What is asked of a state: it does not call the new name, and gives the function an object of the
constructor where one is expected. -/
def Split.Fits (s : Split O A) (t : State O A W) : Prop :=
  ∀ f vs, calls t = some (f, vs) → f ≠ s.form ∧
    (f = s.function → vs.length = s.before.length + 1 + s.after.length →
      ∃ us, vs[s.before.length]? = some (.ctor s.ctor us) ∧ us.length = s.fields.length)

section
variable {s : Split O A} {R : W → W → Prop}

theorem AlikeEnv.empty {ρ' : Env O A} : AlikeEnv s (fun _ => none) ρ' := by intro x v h; cases h

theorem AlikeJoins.empty {θ' : Joins O A} : AlikeJoins s (fun _ => none) θ' := by intro x ps b h; cases h

theorem AlikeEnv.set {ρ ρ' : Env O A} (h : AlikeEnv s ρ ρ') {x v v'} (hv : Alike s v v') :
    AlikeEnv s (set ρ x v) (set ρ' (2 * x) v') := by
  intro y u hu
  unfold Whole.set at hu ⊢
  split at hu
  · next e => cases hu; exact ⟨v', by simp [e], hv⟩
  · next e =>
    have : ¬ 2 * y = 2 * x := by omega
    simpa [this] using h y u hu

theorem AlikeEnv.binds {ps : Params A} : ∀ {ρ ρ' : Env O A} {vs vs'}, AlikeEnv s ρ ρ' → Each (Alike s) vs vs' →
    AlikeEnv s (binds ρ ps vs) (binds ρ' (ps.map (2 * ·)) vs') := by
  induction ps with
  | nil => intro ρ ρ' vs vs' h _; exact h
  | cons p ps ih =>
    intro ρ ρ' vs vs' h hv
    cases hv with
    | nil => exact h
    | cons a hv => exact ih (h.set a) hv

/-- The fields' variables are none of the program's. -/
theorem AlikeEnv.fields {ρ : Env O A} {fs : List A} : ∀ {ρ' : Env O A} {n us}, AlikeEnv s ρ ρ' →
    AlikeEnv s ρ (Whole.binds ρ' (fieldParams n fs) us) := by
  induction fs with
  | nil => intro ρ' n us h; exact h
  | cons a fs ih =>
    intro ρ' n us h
    cases us with
    | nil => exact h
    | cons u us =>
      refine ih (fun x v hx => ?_)
      obtain ⟨v', h, sv⟩ := h x v hx
      have : ¬ 2 * x = 2 * n + 1 := by omega
      exact ⟨v', by simpa [Whole.set, this] using h, sv⟩

theorem AlikeJoins.set {θ θ' : Joins O A} (h : AlikeJoins s θ θ') {j ps b} :
    AlikeJoins s (set θ j (ps, b)) (set θ' j (Params.map (2 * ·) ps, b.split s)) := by
  intro i qs c hi
  unfold Whole.set at hi ⊢
  split at hi
  · next e => cases hi; simp [e]
  · next e => simpa [e] using h i qs c hi

theorem Arg.val_alike {ρ ρ' : Env O A} (h : AlikeEnv s ρ ρ') {a : Arg} {v} (ha : a.val ρ = some v) :
    ∃ v', (a.map (2 * ·)).val ρ' = some v' ∧ Alike s v v' := by
  cases a with
  | erased => cases ha; exact ⟨_, rfl, .erased⟩
  | var x => exact h x v ha

theorem vals_alike {ρ ρ' : Env O A} (h : AlikeEnv s ρ ρ') {as : List Arg} : ∀ {vs}, vals ρ as = some vs →
    ∃ vs', vals ρ' (as.map (·.map (2 * ·))) = some vs' ∧ Each (Alike s) vs vs' := by
  induction as with
  | nil => intro vs hv; cases hv; exact ⟨_, rfl, .nil⟩
  | cons a as ih =>
    intro vs hv
    simp only [vals] at hv
    split at hv
    · next u us hu hus =>
      cases hv
      obtain ⟨u', hu', su⟩ := Arg.val_alike h hu
      obtain ⟨us', hus', sus⟩ := ih hus
      exact ⟨u' :: us', by simp [vals, hu', hus'], .cons su sus⟩
    · cases hv

theorem vals_length' {ρ : Env O A} {as : List Arg} : ∀ {vs}, vals ρ as = some vs → vs.length = as.length := by
  induction as with
  | nil => intro vs hv; cases hv; rfl
  | cons a as ih =>
    intro vs hv
    simp only [vals] at hv
    split at hv
    · next hus => cases hv; simp [ih hus]
    · cases hv

theorem Params.length_map' (r : Nat → Nat) (ps : Params A) : (ps.map r).length = ps.length := by
  simp [Params.map]

theorem vals_append {ρ : Env O A} {as bs : List Arg} : ∀ {us vs}, vals ρ as = some us → vals ρ bs = some vs →
    vals ρ (as ++ bs) = some (us ++ vs) := by
  induction as with
  | nil => intro us vs h g; cases h; exact g
  | cons a as ih =>
    intro us vs h g
    simp only [vals] at h
    split at h
    · next hu hus => cases h; simp [vals, hu, ih hus g]
    · cases h

/-- The values of a list of arguments, at one of them. -/
theorem vals_split {ρ : Env O A} {as : List Arg} : ∀ {vs} {n : Nat} {a : Arg}, vals ρ as = some vs → as[n]? = some a →
    ∃ v, a.val ρ = some v ∧ vs[n]? = some v ∧ vals ρ (as.take n) = some (vs.take n) ∧
      vals ρ (as.drop (n + 1)) = some (vs.drop (n + 1)) := by
  induction as with
  | nil => intro vs n a _ h; simp at h
  | cons b as ih =>
    intro vs n a h ha
    simp only [vals] at h
    split at h
    · next u us hu hus =>
      cases h
      cases n with
      | zero => simp at ha; subst ha; exact ⟨u, hu, by simp, by simp [vals], by simpa using hus⟩
      | succ n =>
        obtain ⟨v, h₁, h₂, h₃, h₄⟩ := ih hus (by simpa using ha)
        exact ⟨v, h₁, by simpa using h₂, by simp [vals, hu, h₃], by simpa using h₄⟩
    · cases h

theorem vals_congr {ρ σ : Env O A} {as : List Arg} (h : ∀ a ∈ as, a.val ρ = a.val σ) : vals ρ as = vals σ as := by
  induction as with
  | nil => rfl
  | cons a as ih => simp [vals, h a (by simp), ih fun b hb => h b (by simp [hb])]

theorem binds_other {ps : Params A} {x : Nat} : ∀ {ρ : Env O A} {vs}, (∀ p ∈ ps, p.1 ≠ x) → Whole.binds ρ ps vs x = ρ x := by
  induction ps with
  | nil => intro ρ vs _; rfl
  | cons p ps ih =>
    intro ρ vs h
    cases vs with
    | nil => rfl
    | cons v vs =>
      have : ¬ x = p.1 := fun e => h p (by simp) e.symm
      simp [Whole.binds, ih fun q hq => h q (by simp [hq]), Whole.set, this]

theorem binds_append {ps qs : Params A} : ∀ {ρ : Env O A} {us vs}, us.length = ps.length →
    Whole.binds ρ (ps ++ qs) (us ++ vs) = Whole.binds (Whole.binds ρ ps us) qs vs := by
  induction ps with
  | nil => intro ρ us vs h; cases us <;> first | rfl | simp at h
  | cons p ps ih =>
    intro ρ us vs h
    cases us with
    | nil => simp at h
    | cons u us => simp only [List.cons_append, Whole.binds]; exact ih (by simpa using h)

theorem fieldParams_length {n : Nat} {fs : List A} : (fieldParams n fs).length = fs.length := by
  induction fs generalizing n with
  | nil => rfl
  | cons a fs ih => simp [fieldParams, ih]

theorem fieldParams_odd {fs : List A} : ∀ {n : Nat} {p}, p ∈ fieldParams n fs → ∃ m, n ≤ m ∧ p.1 = 2 * m + 1 := by
  induction fs with
  | nil => intro n p h; simp [fieldParams] at h
  | cons a fs ih =>
    intro n p h
    simp only [fieldParams, List.mem_cons] at h
    rcases h with rfl | h
    · exact ⟨n, Nat.le_refl _, rfl⟩
    · obtain ⟨m, hm, e⟩ := ih h; exact ⟨m, by omega, e⟩

/-- The fields' variables have the fields' values. -/
theorem fields_vals {fs : List A} : ∀ {ρ : Env O A} {n us}, us.length = fs.length →
    vals (Whole.binds ρ (fieldParams n fs) us) (Params.args (fieldParams n fs)) = some us := by
  induction fs with
  | nil => intro ρ n us h; cases us <;> first | rfl | simp at h
  | cons a fs ih =>
    intro ρ n us h
    cases us with
    | nil => simp at h
    | cons u us =>
      have hu : (Arg.var (2 * n + 1)).val (Whole.binds (Whole.set ρ (2 * n + 1) u) (fieldParams (n + 1) fs) us) = some u := by
        have : ∀ p ∈ fieldParams (n + 1) fs, p.1 ≠ 2 * n + 1 := by
          intro p hp; obtain ⟨m, hm, e⟩ := fieldParams_odd hp; omega
        simp [Arg.val, binds_other this, Whole.set]
      have := ih (ρ := Whole.set ρ (2 * n + 1) u) (n := n + 1) (us := us) (by simpa using h)
      simp only [fieldParams, Params.args, List.map, Whole.binds, vals] at this ⊢
      rw [hu, this]

/-- Binding even variables leaves the fields' alone. -/
theorem fields_vals_after {fs : List A} {ps : Params A} {ρ : Env O A} {n : Nat} {us vs} (h : us.length = fs.length) :
    vals (Whole.binds (Whole.binds ρ (fieldParams n fs) us) (ps.map (2 * ·)) vs) (Params.args (fieldParams n fs)) = some us := by
  rw [← fields_vals (ρ := ρ) (n := n) h]
  apply vals_congr
  intro a ha
  simp only [Params.args, List.mem_map] at ha
  obtain ⟨p, hp, rfl⟩ := ha
  obtain ⟨m, _, e⟩ := fieldParams_odd hp
  simp only [Arg.val]
  apply binds_other
  intro q hq
  simp only [Params.map, List.mem_map] at hq
  obtain ⟨r, _, rfl⟩ := hq
  simp only
  omega

/-- Environments that say the same of every variable but `x`. -/
def AlikeBut (s : Split O A) (x : Nat) (ρ ρ' : Env O A) : Prop :=
  ∀ y v, y ≠ x → ρ y = some v → ∃ v', ρ' (2 * y) = some v' ∧ Alike s v v'

theorem AlikeBut.binds {x : Nat} {ps : Params A} : ∀ {ρ ρ' : Env O A} {vs vs'}, AlikeBut s x ρ ρ' → Each (Alike s) vs vs' →
    AlikeBut s x (Whole.binds ρ ps vs) (Whole.binds ρ' (ps.map (2 * ·)) vs') := by
  induction ps with
  | nil => intro ρ ρ' vs vs' h _; exact h
  | cons p ps ih =>
    intro ρ ρ' vs vs' h hv
    cases hv with
    | nil => exact h
    | @cons u u' _ _ a hv =>
      refine ih (fun y v hy hv => ?_) hv
      simp only [Whole.set] at hv ⊢
      split at hv
      · next e => cases hv; exact ⟨u', by simp [e], a⟩
      · next e =>
        have : ¬ 2 * y = 2 * p.1 := by omega
        simpa [this] using h y v hy hv

variable {E : Outside O A W} {P : Program O A}

/-- The second form, given the fields, has the environment the function has, given the object. -/
theorem form_runs (hafter : ∀ p ∈ s.after, p.1 ≠ s.object.1) {us vs vs' fs'} {S' : List (Frame O A W)} {w'}
    (hv : Each (Alike s) vs vs') (hl : vs.length = s.before.length + 1 + s.after.length)
    (hu : vs[s.before.length]? = some (.ctor s.ctor us)) (hn : us.length = s.fields.length)
    (hf : vs'[s.before.length]? = some (.ctor s.ctor fs')) :
    ∃ ρ'', Steps E (splitted s P)
        (call E (splitted s P) s.form (vs'.take s.before.length ++ (fs' ++ vs'.drop (s.before.length + 1))) S' w')
        (.run (s.body.split s) ρ'' (fun _ => none) S' w') ∧
      AlikeEnv s (Whole.binds (fun _ => none) (s.before ++ s.object :: s.after) vs) ρ'' := by
  have hl' := hv.length
  obtain ⟨_, e, sf⟩ := hv.get hu
  rw [hf] at e; cases e
  have hf' : fs'.length = s.fields.length := by cases sf with | ctor h => rw [← h.length, hn]
  have h₁ : (vs'.take s.before.length).length = (Params.map (2 * ·) s.before).length := by
    rw [Params.length_map', List.length_take]; omega
  have h₂ : (vs'.drop (s.before.length + 1)).length = s.after.length := by rw [List.length_drop]; omega
  have hcall : call E (splitted s P) s.form (vs'.take s.before.length ++ (fs' ++ vs'.drop (s.before.length + 1))) S' w' =
      .run s.decl.body (Whole.binds (Whole.binds (Whole.binds (fun _ => none) (s.before.map (2 * ·)) (vs'.take s.before.length))
        (fieldParams 0 s.fields) fs') (s.after.map (2 * ·)) (vs'.drop (s.before.length + 1))) (fun _ => none) S' w' := by
    have hlen : (vs'.take s.before.length ++ (fs' ++ vs'.drop (s.before.length + 1))).length = s.decl.params.length := by
      simp only [Split.decl, List.length_append, h₁, hf', h₂, fieldParams_length, Params.length_map']
    simp only [call, splitted, ite_true, enter, hlen, Nat.lt_irrefl, ite_false]
    simp only [Split.decl]
    rw [binds_append h₁, binds_append (by rw [hf', fieldParams_length])]
  refine ⟨Whole.set (Whole.binds (Whole.binds (Whole.binds (fun _ => none) (s.before.map (2 * ·)) (vs'.take s.before.length))
    (fieldParams 0 s.fields) fs') (s.after.map (2 * ·)) (vs'.drop (s.before.length + 1))) (2 * s.object.1) (.ctor s.ctor fs'), ?_, ?_⟩
  · rw [hcall]
    exact .head
      (by simp [step, Split.decl, fields_vals_after hf']) .refl
  · have hd : vs = vs.take s.before.length ++ .ctor s.ctor us :: vs.drop (s.before.length + 1) := by
      have h : s.before.length < vs.length := by omega
      have hu := Option.some.inj ((List.getElem?_eq_getElem h).symm.trans hu)
      rw [← hu, ← List.drop_eq_getElem_cons h, List.take_append_drop]
    have h₃ : (vs.take s.before.length).length = s.before.length := by rw [List.length_take]; omega
    intro x v hx
    rw [hd, binds_append h₃, Whole.binds] at hx
    by_cases e : x = s.object.1
    · subst e
      rw [binds_other hafter] at hx
      simp [Whole.set] at hx
      subst hx
      exact ⟨_, by simp [Whole.set], sf⟩
    · have a₁ : AlikeEnv s (Whole.binds (fun _ => none) s.before (vs.take s.before.length))
          (Whole.binds (fun _ => none) (s.before.map (2 * ·)) (vs'.take s.before.length)) :=
        AlikeEnv.empty.binds (hv.take _)
      have a₂ := a₁.fields (fs := s.fields) (n := 0) (us := fs')
      have a₃ : AlikeBut s s.object.1 (Whole.set (Whole.binds (fun _ => none) s.before (vs.take s.before.length)) s.object.1 (.ctor s.ctor us)) _ :=
        fun y v hy hv => a₂ y v (by simpa [Whole.set, hy] using hv)
      obtain ⟨v', h, sv⟩ := (a₃.binds (ps := s.after) (hv.drop (s.before.length + 1))) x v e hx
      have : ¬ 2 * x = 2 * s.object.1 := by omega
      exact ⟨v', by simpa [Whole.set, this] using h, sv⟩

theorem give_alike {v v' : Val O A} {S S' : List (Frame O A W)} {w w'} (hv : Alike s v v') (hS : AlikeStack s R S S')
    (hw : R w w') : AlikeState s R (give v S w) (give v' S' w') := by
  cases hS with
  | nil => exact .halt hv hw
  | bind hρ hθ hS => exact .run (hρ.set hv) hθ hS hw
  | args h hS => exact .app hv h hS hw
  | outside h hS => exact .act (h _ _ _ _ hv hw) hS

theorem enter_alike {short short' : Val O A} {ρ ρ' : Env O A} {ps b vs vs'} {S S' : List (Frame O A W)} {w w'}
    (hs : Alike s short short') (hρ : AlikeEnv s ρ ρ') (hv : Each (Alike s) vs vs') (hS : AlikeStack s R S S') (hw : R w w') :
    AlikeState s R (enter short ρ ps b vs S w) (enter short' ρ' (ps.map (2 * ·)) (b.split s) vs' S' w') := by
  have hl := hv.length
  unfold enter
  rw [← hl, Params.length_map']
  split
  · exact give_alike hs hS hw
  · split
    · exact .run (hρ.binds hv) .empty hS hw
    · exact .run (hρ.binds (hv.take _)) .empty (.args (hv.drop _) hS) hw

theorem call_alike (hE : E.Respects (Alike s) R) {f vs vs'} {S S' : List (Frame O A W)} {w w'} (hf : f ≠ s.form)
    (hv : Each (Alike s) vs vs') (hS : AlikeStack s R S S') (hw : R w w') :
    AlikeState s R (call E P f vs S w) (call E (splitted s P) f vs' S' w') := by
  have hl := hv.length
  unfold call splitted
  simp only [hf, ite_false]
  cases hP : P f with
  | some d => exact enter_alike (.pap hv) .empty hv hS hw
  | none =>
    simp only [Option.map]
    rw [← hl]
    split
    · exact give_alike (.pap hv) hS hw
    · split
      · exact .act (hE _ _ _ _ _ hv hw) hS
      · exact .act (hE _ _ _ _ _ (hv.take _) hw) (.args (hv.drop _) hS)

/-- What the transformation is told of the program is so. -/
structure Split.Right (s : Split O A) (P : Program O A) : Prop where
  function : P s.function = some { params := s.before ++ s.object :: s.after, body := s.body }
  after : ∀ p ∈ s.after, p.1 ≠ s.object.1

/-- The step of a binding that stays as it is. -/
theorem bind_alike (hE : E.Respects (Alike s) R) {x a r k} {ρ ρ' : Env O A} {θ θ'} {S S' : List (Frame O A W)} {w w' t}
    (fits : s.Fits (.run (.bind x a r k) ρ θ S w)) (hρ : AlikeEnv s ρ ρ') (hθ : AlikeJoins s θ θ') (hS : AlikeStack s R S S')
    (hw : R w w') (hs : step E P (.run (.bind x a r k) ρ θ S w) = some t) :
    ∃ t', step E (splitted s P) (.run (.bind (2 * x) a (r.map (2 * ·)) (k.split s)) ρ' θ' S' w') = some t' ∧ AlikeState s R t t' := by
  cases r with
  | copy a =>
    simp only [step, bind, Option.bind, pure] at hs
    split at hs
    · cases hs
    · next v hv =>
      cases hs
      obtain ⟨v', hv', sv⟩ := Arg.val_alike hρ hv
      exact ⟨_, by simp [step, Rhs.map, hv'], .run (hρ.set sv) hθ hS hw⟩
  | lit o => cases hs; exact ⟨_, rfl, .run (hρ.set (.obj .nil)) hθ hS hw⟩
  | ctor c as =>
    simp only [step, bind, Option.bind, pure] at hs
    split at hs
    · cases hs
    · next vs hv =>
      cases hs
      obtain ⟨vs', hv', sv⟩ := vals_alike hρ hv
      exact ⟨_, by simp [step, Rhs.map, hv'], .run (hρ.set (.ctor sv)) hθ hS hw⟩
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
            obtain ⟨v', hv', sv⟩ := sv.get hv
            exact ⟨_, by simp [step, Rhs.map, hy', e, hv'], .run (hρ.set sv) hθ hS hw⟩
        · cases hs
    · cases hs
  | call f as =>
    simp only [step, bind, Option.bind, pure] at hs
    split at hs
    · cases hs
    · next vs hv =>
      cases hs
      obtain ⟨vs', hv', sv⟩ := vals_alike hρ hv
      have := (fits f vs (by simp [calls, hv])).1
      exact ⟨_, by simp [step, Rhs.map, hv'], call_alike hE this sv (.bind hρ hθ hS) hw⟩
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
        obtain ⟨vs', hv', sv⟩ := vals_alike hρ hv
        exact ⟨_, by simp [step, Rhs.map, hv', hg'], .app sg sv (.bind hρ hθ hS) hw⟩

theorem Runs.single {s t : State O A W} (h : step E P s = some t) : Runs E P s t := ⟨t, h, .refl⟩

theorem split_step (right : s.Right P) (hE : E.Respects (Alike s) R) {u u' t} (fits : s.Fits u)
    (h : AlikeState s R u u') (hs : step E P u = some t) :
    ∃ t', Runs E (splitted s P) u' t' ∧ AlikeState s R t t' := by
  cases h with
  | halt => cases hs
  | act ha hS =>
    cases ha with
    | done hv hw => cases hs; exact ⟨_, .single rfl, give_alike hv hS hw⟩
    | call hf hv hw hk => cases hs; exact ⟨_, .single rfl, .app hf hv (.outside hk hS) hw⟩
  | app hf hv hS hw =>
    cases hf with
    | erased => cases hs; exact ⟨_, .single rfl, give_alike .erased hS hw⟩
    | obj => cases hs
    | ctor => cases hs
    | pap hu => cases hs; exact ⟨_, .single rfl, call_alike hE (fits _ _ rfl).1 (hu.append hv) hS hw⟩
    | @clo ρ ρ' ps b us us' g bound same hu =>
      cases hs
      have hρ : AlikeEnv s ρ ρ' := fun x v h => ⟨g x, bound x v h, same x v h⟩
      exact ⟨_, .single rfl, enter_alike (.clo g bound same (hu.append hv)) hρ (hu.append hv) hS hw⟩
  | @run c ρ ρ' θ θ' S S' w w' hρ hθ hS hw =>
    cases c with
    | bind x a r k =>
      have same : ∀ {c'}, c' = Code.bind (2 * x) a (r.map (2 * ·)) (k.split s) →
          ∃ t', Runs E (splitted s P) (.run c' ρ' θ' S' w') t' ∧ AlikeState s R t t' := by
        intro c' e; subst e
        obtain ⟨t', h, r⟩ := bind_alike hE fits hρ hθ hS hw hs
        exact ⟨t', .single h, r⟩
      cases r with
      | call f as =>
        simp only [Code.split]
        split
        · next hc =>
          obtain ⟨hf, hl⟩ := hc
          split
          · next y hy =>
            simp only [step, bind, Option.bind, pure] at hs
            split at hs
            · cases hs
            · next vs hv =>
              cases hs
              have hlen := vals_length' hv
              obtain ⟨_, shape⟩ := fits f vs (by simp [calls, hv])
              obtain ⟨us, hu, hn⟩ := shape hf (by omega)
              obtain ⟨vs', hv', sv⟩ := vals_alike hρ hv
              have hy' : (as.map (·.map (2 * ·)))[s.before.length]? = some (.var (2 * y)) := by
                simp [List.getElem?_map, hy, Arg.map]
              obtain ⟨o', ho, hat, htake, hdrop⟩ := vals_split hv' hy'
              obtain ⟨_, e, so⟩ := sv.get hu
              rw [hat] at e; cases e
              cases so with
              | @ctor _ _ fs' sf =>
                have hn' : fs'.length = s.fields.length := by rw [← sf.length, hn]
                have hρ₁ := hρ.fields (fs := s.fields) (n := 0) (us := fs')
                obtain ⟨ρ'', runs, henv⟩ := form_runs (E := E) (P := P) (S' := .bind (2 * x) (k.split s)
                  (Whole.binds ρ' (fieldParams 0 s.fields) fs') θ' :: S') (w' := w') right.after sv (by omega) hu hn hat
                refine ⟨_, ⟨.run (.bind (2 * x) a (.call s.form
                    ((as.map (·.map (2 * ·))).take s.before.length ++ (Params.args (fieldParams 0 s.fields) ++
                      (as.map (·.map (2 * ·))).drop (s.before.length + 1)))) (k.split s)) (Whole.binds ρ' (fieldParams 0 s.fields) fs') θ' S' w',
                  ?_, .head ?_ runs⟩, ?_⟩
                · have ho : ρ' (2 * y) = some (.ctor s.ctor fs') := ho
                  simp only [step, ho, ite_true, hn', fieldParams_length]
                · have even : ∀ {bs : List Arg} {us}, vals ρ' (bs.map (·.map (2 * ·))) = some us →
                      vals (Whole.binds ρ' (fieldParams 0 s.fields) fs') (bs.map (·.map (2 * ·))) = some us := by
                    intro bs us h
                    rw [← h]
                    apply vals_congr
                    intro b hb
                    simp only [List.mem_map] at hb
                    obtain ⟨c, _, rfl⟩ := hb
                    cases c with
                    | erased => rfl
                    | var z =>
                      simp only [Arg.map, Arg.val]
                      apply binds_other
                      intro p hp
                      obtain ⟨m, _, e⟩ := fieldParams_odd hp
                      omega
                  rw [← List.map_take] at htake
                  rw [← List.map_drop] at hdrop
                  have := vals_append (even htake) (vals_append (fields_vals (ρ := ρ') (n := 0) hn') (even hdrop))
                  rw [List.map_take, List.map_drop] at this
                  simp only [step, this, bind, Option.bind, pure]
                · have : call E P f vs (.bind x k ρ θ :: S) w =
                      .run s.body (Whole.binds (fun _ => none) (s.before ++ s.object :: s.after) vs) (fun _ => none) (.bind x k ρ θ :: S) w := by
                    have : vs.length = s.before.length + (s.after.length + 1) := by omega
                    simp [call, hf, right.function, enter, this]
                  rw [this]
                  exact .run henv .empty (.bind hρ₁ hθ hS) hw
          · exact same rfl
        · exact same rfl
      | _ => exact same rfl
    | fn f a ps b k =>
      cases hs
      refine ⟨_, .single rfl, .run (hρ.set ?_) hθ hS hw⟩
      exact Alike.clo (fun x => ((ρ' (2 * x)).getD .erased))
        (fun x v h => by obtain ⟨v', h, _⟩ := hρ x v h; simp [h]) (fun x v h => by obtain ⟨v', h, r⟩ := hρ x v h; simpa [h] using r) .nil
    | join j a ps b k => cases hs; exact ⟨_, .single rfl, .run hρ hθ.set hS hw⟩
    | test x a c ps b k =>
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
              exact ⟨_, .single (by simp [step, Code.split, hx', e, ← hl', hl, Params.length_map']), .run (hρ.binds sv) hθ hS hw⟩
            · cases hs
          · next e => cases hs; exact ⟨_, .single (by simp [step, Code.split, hx', e]), .run hρ hθ hS hw⟩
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
            obtain ⟨vs', hv', sv⟩ := vals_alike hρ hv
            have hl' := sv.length
            exact ⟨_, .single (by simp [step, Code.split, hθ _ _ _ hj, hv', ← hl', hl, Params.length_map']), .run (hρ.binds sv) hθ hS hw⟩
          · cases hs
      · cases hs
    | ret x =>
      simp only [step, bind, Option.bind, pure] at hs
      split at hs
      · cases hs
      · next v hv =>
        cases hs
        obtain ⟨v', hv', sv⟩ := hρ _ _ hv
        exact ⟨_, .single (t := give v' S' w') (by simp [step, Code.split, hv']), give_alike sv hS hw⟩
    | stop => cases hs

theorem Alike.structural : Structural (Alike (O := O) (A := A) s) where
  erased := ⟨fun h => by cases h; rfl, fun h => by subst h; exact .erased⟩
  obj := ⟨fun h => by cases h with | obj h => exact ⟨_, rfl, h⟩, fun ⟨_, e, h⟩ => e ▸ .obj h⟩
  ctor := ⟨fun h => by cases h with | ctor h => exact ⟨_, rfl, h⟩, fun ⟨_, e, h⟩ => e ▸ .ctor h⟩
  pap := ⟨fun h => by cases h with | pap h => exact ⟨_, rfl, h⟩, fun ⟨_, e, h⟩ => e ▸ .pap h⟩
  clo h := by cases h with | clo => exact ⟨_, _, _, _, rfl⟩

/-- **Passing an object's fields changes nothing.** In a run in which every state fits what Lean's
types say of the function, a call of any function of the program, with the same arguments,
computes the same. -/
theorem split_agrees {T : Type} {out : W → T} {w₀ : W} (right : s.Right P) (hE : E.Uniform out w₀) (f : Lean.Name)
    {vs vs' : List (Val O A)} (hv : Each (Alike s) vs vs')
    (fits : ∀ t, Steps E P (.app (.pap f []) vs [] w₀) t → s.Fits t) :
    Agrees E P (splitted s P) (Alike s) out (.app (.pap f []) vs [] w₀) (.app (.pap f []) vs' [] w₀) := by
  obtain ⟨R, h₀, hout, hE⟩ := hE _ Alike.structural
  refine Simulation.agrees (I := fun t t' => Steps E P (.app (.pap f []) vs [] w₀) t ∧ AlikeState s R t t')
    ⟨?_, ?_, ?_⟩ ⟨.refl, .app (.pap .nil) hv .nil h₀⟩
  · intro u u' t ⟨hu, h⟩ hs
    obtain ⟨t', r, h⟩ := split_step right hE (fits u hu) h hs
    exact ⟨t', r, hu.trans (.head hs .refl), h⟩
  · intro v w u' ⟨_, h⟩
    cases h with | halt hv hw => exact ⟨_, _, .refl, hv, hout _ _ hw⟩
  · intro u u' ⟨_, h⟩
    cases h with
    | run _ _ _ hw => simp [State.world, hout _ _ hw]
    | app _ _ _ hw => simp [State.world, hout _ _ hw]
    | halt _ hw => simp [State.world, hout _ _ hw]
    | act ha _ => cases ha with
      | done _ hw => simp [State.world, hout _ _ hw]
      | call _ _ hw _ => simp [State.world, hout _ _ hw]

end
end LungoWorker.Whole
