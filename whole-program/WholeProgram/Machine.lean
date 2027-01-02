import LungoWorker.Whole.Code

/-!
# What a program of the whole-program stage computes

A machine with an environment, join points and a stack. What the program does not define (the
runtime's functions, and with them every effect) is a parameter: such a function gets its
arguments and the state `W` of everything outside, and may call function values it was given.
-/

namespace LungoWorker.Whole

/-- Values: constructor objects, functions of the program with fewer arguments than they take,
closures, and everything else, as `o` and the values it holds (an array's elements, say). -/
inductive Val (O A : Type) where
  | erased
  | obj (o : O) (vs : List (Val O A))
  | ctor (c : Lean.Name) (vs : List (Val O A))
  | pap (f : Lean.Name) (vs : List (Val O A))
  | clo (ρ : Nat → Option (Val O A)) (ps : Params A) (b : Code O A) (vs : List (Val O A))

/-- What a function outside the program does: it ends, or has a function value called first. -/
inductive Act (O A W : Type) where
  | done (v : Val O A) (w : W)
  | call (f : Val O A) (vs : List (Val O A)) (w : W) (k : Val O A → W → Act O A W)

/-- The functions a program does not define. -/
structure Outside (O A W : Type) where
  arity : Lean.Name → Nat
  run : Lean.Name → List (Val O A) → W → Act O A W

abbrev Env (O A : Type) := Nat → Option (Val O A)
abbrev Joins (O A : Type) := Nat → Option (Params A × Code O A)

inductive Frame (O A W : Type) where
  /-- The value is bound to `x`, and `k` goes on. -/
  | bind (x : Nat) (k : Code O A) (ρ : Env O A) (θ : Joins O A)
  /-- The value is a function that gets these arguments too. -/
  | args (vs : List (Val O A))
  /-- A function outside the program waits for the value. -/
  | outside (k : Val O A → W → Act O A W)

inductive State (O A W : Type) where
  | run (c : Code O A) (ρ : Env O A) (θ : Joins O A) (S : List (Frame O A W)) (w : W)
  | app (f : Val O A) (vs : List (Val O A)) (S : List (Frame O A W)) (w : W)
  | act (a : Act O A W) (S : List (Frame O A W))
  | halt (v : Val O A) (w : W)

abbrev Program (O A : Type) := Lean.Name → Option (Decl O A)

variable {O A W : Type}

def set {α : Type} (ρ : Nat → Option α) (x : Nat) (v : α) : Nat → Option α :=
  fun y => if y = x then some v else ρ y

def binds (ρ : Env O A) : Params A → List (Val O A) → Env O A
  | p :: ps, v :: vs => binds (set ρ p.1 v) ps vs
  | _, _ => ρ

def Arg.val (ρ : Env O A) : Arg → Option (Val O A)
  | .erased => some .erased
  | .var x => ρ x

def vals (ρ : Env O A) : List Arg → Option (List (Val O A))
  | [] => some []
  | a :: as => match a.val ρ, vals ρ as with
    | some v, some vs => some (v :: vs)
    | _, _ => none

/-- Gives the value `v` to who waits for it. -/
def give (v : Val O A) (S : List (Frame O A W)) (w : W) : State O A W :=
  match S with
  | [] => .halt v w
  | .bind x k ρ θ :: S => .run k (set ρ x v) θ S w
  | .args vs :: S => .app v vs S w
  | .outside k :: S => .act (k v w) S

/-- Code `b` with the parameters `ps`, in the environment `ρ`, given `vs`: `short` if they are too
few, and what is too many waits for the result. -/
def enter (short : Val O A) (ρ : Env O A) (ps : Params A) (b : Code O A) (vs : List (Val O A))
    (S : List (Frame O A W)) (w : W) : State O A W :=
  if vs.length < ps.length then give short S w
  else if vs.length = ps.length then .run b (binds ρ ps vs) (fun _ => none) S w
  else .run b (binds ρ ps (vs.take ps.length)) (fun _ => none) (.args (vs.drop ps.length) :: S) w

def call (E : Outside O A W) (P : Program O A) (f : Lean.Name) (vs : List (Val O A))
    (S : List (Frame O A W)) (w : W) : State O A W :=
  match P f with
  | some d => enter (.pap f vs) (fun _ => none) d.params d.body vs S w
  | none =>
    if vs.length < E.arity f then give (.pap f vs) S w
    else if vs.length = E.arity f then .act (E.run f vs w) S
    else .act (E.run f (vs.take (E.arity f)) w) (.args (vs.drop (E.arity f)) :: S)

/-- One step, or none where the program has ended or has no meaning. -/
def step (E : Outside O A W) (P : Program O A) : State O A W → Option (State O A W)
  | .run (.bind x _ r k) ρ θ S w => match r with
    | .copy a => do return .run k (set ρ x (← a.val ρ)) θ S w
    | .lit o => some (.run k (set ρ x (.obj o [])) θ S w)
    | .ctor c as => do return .run k (set ρ x (.ctor c (← vals ρ as))) θ S w
    | .proj c i y => match ρ y with
      | some (.ctor c' vs) => if c' = c then do return .run k (set ρ x (← vs[i]?)) θ S w else none
      | _ => none
    | .call f as => do return call E P f (← vals ρ as) (.bind x k ρ θ :: S) w
    | .app f as => do return .app (← ρ f) (← vals ρ as) (.bind x k ρ θ :: S) w
  | .run (.fn f _ ps b k) ρ θ S w => some (.run k (set ρ f (.clo ρ ps b [])) θ S w)
  | .run (.join j _ ps b k) ρ θ S w => some (.run k ρ (set θ j (ps, b)) S w)
  | .run (.test x _ c ps b k) ρ θ S w => match ρ x with
    | some (.ctor c' vs) =>
      if c' = c then if vs.length = ps.length then some (.run b (binds ρ ps vs) θ S w) else none
      else some (.run k ρ θ S w)
    | _ => none
  | .run (.jump j as) ρ θ S w => match θ j with
    | some (ps, b) => do
      let vs ← vals ρ as
      if vs.length = ps.length then some (.run b (binds ρ ps vs) θ S w) else none
    | none => none
  | .run (.ret x) ρ _ S w => do return give (← ρ x) S w
  | .run .stop _ _ _ _ => none
  | .app f vs S w => match f with
    | .pap g us => some (call E P g (us ++ vs) S w)
    | .clo ρ ps b us => some (enter (.clo ρ ps b (us ++ vs)) ρ ps b (us ++ vs) S w)
    | .erased => some (give .erased S w)
    | _ => none
  | .act (.done v w) S => some (give v S w)
  | .act (.call f vs w k) S => some (.app f vs (.outside k :: S) w)
  | .halt _ _ => none

/-- `t` comes from `s` after some steps. -/
inductive Steps (E : Outside O A W) (P : Program O A) : State O A W → State O A W → Prop where
  | refl {s} : Steps E P s s
  | head {s t u} : step E P s = some t → Steps E P t u → Steps E P s u

theorem Steps.trans {E : Outside O A W} {P : Program O A} {s t u} (h : Steps E P s t) (g : Steps E P t u) :
    Steps E P s u := by
  induction h with
  | refl => exact g
  | head a _ ih => exact .head a (ih g)

/-- `t` comes from `s` after one step or more. -/
def Runs (E : Outside O A W) (P : Program O A) (s u : State O A W) : Prop :=
  ∃ t, step E P s = some t ∧ Steps E P t u

end LungoWorker.Whole
