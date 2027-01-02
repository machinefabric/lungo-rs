/-!
# The language of the whole-program stage

lungo's own transformations of a program work on this small language, which has one form for each
construct of Lean's typed stage ("mono"), and `lungo-rs/whole-program` proves of these very
definitions that they do not change what a program computes.

Variables and join points are numbers. What Lean's compiler knows of a binder besides, its type
and its name, is an annotation of type `A` that no transformation looks at; literals, and the
values that are no constructors, are of a type `O` that none looks at either.
-/

namespace LungoWorker.Whole

/-- An argument: a variable, or a type or proof, which says nothing when the program runs. -/
inductive Arg where
  | erased
  | var (x : Nat)
  deriving Repr, Inhabited, BEq

/-- What a variable is bound to. -/
inductive Rhs (O : Type) where
  | copy (a : Arg)
  | lit (o : O)
  /-- The object of constructor `c` with the fields `as`. -/
  | ctor (c : Lean.Name) (as : List Arg)
  /-- Field `i` of `x`, an object of constructor `c`. -/
  | proj (c : Lean.Name) (i : Nat) (x : Nat)
  /-- The function `f` of the program, or one it does not define, with any number of arguments. -/
  | call (f : Lean.Name) (as : List Arg)
  /-- The function value `f` with any number of arguments. -/
  | app (f : Nat) (as : List Arg)

abbrev Params (A : Type) := List (Nat × A)

inductive Code (O A : Type) where
  | bind (x : Nat) (a : A) (r : Rhs O) (k : Code O A)
  /-- A local function. -/
  | fn (f : Nat) (a : A) (ps : Params A) (b k : Code O A)
  /-- A join point. -/
  | join (j : Nat) (a : A) (ps : Params A) (b k : Code O A)
  /-- `b` with the fields `ps` of `x` if it is an object of constructor `c`, or else `k`. -/
  | test (x : Nat) (a : A) (c : Lean.Name) (ps : Params A) (b k : Code O A)
  | jump (j : Nat) (as : List Arg)
  | ret (x : Nat)
  /-- Code that no run reaches. -/
  | stop

structure Decl (O A : Type) where
  params : Params A
  body : Code O A

variable {O A : Type}

def Arg.map (r : Nat → Nat) : Arg → Arg
  | .erased => .erased
  | .var x => .var (r x)

def Rhs.map (r : Nat → Nat) : Rhs O → Rhs O
  | .copy a => .copy (a.map r)
  | .lit o => .lit o
  | .ctor c as => .ctor c (as.map (·.map r))
  | .proj c i x => .proj c i (r x)
  | .call f as => .call f (as.map (·.map r))
  | .app f as => .app (r f) (as.map (·.map r))

def Params.map (r : Nat → Nat) (ps : Params A) : Params A :=
  List.map (fun p => (r p.1, p.2)) ps

/-! ## Merging a function into its caller

The caller's variables become the even numbers and the callee's the odd ones, its join points the
multiples of three and the callee's the numbers after them. That leaves join point 2 for what
follows the call. -/

/-- The body of a merged function, which goes on at join point `to` where it returned. -/
def Code.place (to : Option Nat) : Code O A → Code O A
  | .bind x a r k => .bind (2 * x + 1) a (r.map (2 * · + 1)) (k.place to)
  | .fn f a ps b k => .fn (2 * f + 1) a (ps.map (2 * · + 1)) (b.place none) (k.place to)
  | .join j a ps b k => .join (3 * j + 1) a (ps.map (2 * · + 1)) (b.place to) (k.place to)
  | .test x a c ps b k => .test (2 * x + 1) a c (ps.map (2 * · + 1)) (b.place to) (k.place to)
  | .jump j as => .jump (3 * j + 1) (as.map (·.map (2 * · + 1)))
  | .ret x => match to with
    | none => .ret (2 * x + 1)
    | some j => .jump j [.var (2 * x + 1)]
  | .stop => .stop

/-- Binds the parameters `ps` of a merged function to the arguments `as`. -/
def copies : Params A → List Arg → Code O A → Code O A
  | (p, a) :: ps, v :: as, k => .bind (2 * p + 1) a (.copy v) (copies ps as k)
  | _, _, k => k

/-- Merges every function that `can` gives into its calls with exactly its arguments. -/
def Code.merge (can : Lean.Name → Option (Decl O A)) : Code O A → Code O A
  | .bind x a r k =>
    let same := Code.bind (2 * x) a (r.map (2 * ·)) (k.merge can)
    match r with
    | .call f as => match can f with
      | some d =>
        if d.params.length = as.length then
          .join 2 a [(2 * x, a)] (k.merge can)
            (copies d.params (as.map (·.map (2 * ·))) (d.body.place (some 2)))
        else same
      | none => same
    | _ => same
  | .fn f a ps b k => .fn (2 * f) a (ps.map (2 * ·)) (b.merge can) (k.merge can)
  | .join j a ps b k => .join (3 * j) a (ps.map (2 * ·)) (b.merge can) (k.merge can)
  | .test x a c ps b k => .test (2 * x) a c (ps.map (2 * ·)) (b.merge can) (k.merge can)
  | .jump j as => .jump (3 * j) (as.map (·.map (2 * ·)))
  | .ret x => .ret (2 * x)
  | .stop => .stop

def Decl.merge (can : Lean.Name → Option (Decl O A)) (d : Decl O A) : Decl O A :=
  { params := d.params.map (2 * ·), body := d.body.merge can }

/-! ## Passing an object's fields instead of the object

A function that takes an object of a type with one constructor gets a second form, which takes the
object's fields, and every call that gives it an object calls that form. The second form makes the
object again; the simplifier that runs afterwards drops what nobody reads. The program's variables
become the even numbers, the fields take odd ones. -/

structure Split (O A : Type) where
  /-- The function, whose parameters are `before`, the object `object`, and `after`. -/
  function : Lean.Name
  before : Params A
  object : Nat × A
  after : Params A
  body : Code O A
  /-- The constructor of the object, and what is known of each field. -/
  ctor : Lean.Name
  fields : List A
  /-- The name of the second form. -/
  form : Lean.Name

/-- The variables of the fields: the odd numbers from `2 * n + 1` on. -/
def fieldParams : Nat → List A → Params A
  | _, [] => []
  | n, a :: as => (2 * n + 1, a) :: fieldParams (n + 1) as

def Params.args (ps : Params A) : List Arg := List.map (fun p => .var p.1) ps

def Code.split (s : Split O A) : Code O A → Code O A
  | .bind x a r k =>
    let same := Code.bind (2 * x) a (r.map (2 * ·)) (k.split s)
    match r with
    | .call f as =>
      if f = s.function ∧ as.length = s.before.length + 1 + s.after.length then
        match as[s.before.length]? with
        | some (.var y) =>
          let given := as.map (·.map (2 * ·))
          .test (2 * y) s.object.2 s.ctor (fieldParams 0 s.fields)
            (.bind (2 * x) a (.call s.form
              (given.take s.before.length ++ (Params.args (fieldParams 0 s.fields) ++ given.drop (s.before.length + 1))))
              (k.split s))
            .stop
        | _ => same
      else same
    | _ => same
  | .fn f a ps b k => .fn (2 * f) a (ps.map (2 * ·)) (b.split s) (k.split s)
  | .join j a ps b k => .join j a (ps.map (2 * ·)) (b.split s) (k.split s)
  | .test x a c ps b k => .test (2 * x) a c (ps.map (2 * ·)) (b.split s) (k.split s)
  | .jump j as => .jump j (as.map (·.map (2 * ·)))
  | .ret x => .ret (2 * x)
  | .stop => .stop

def Decl.split (s : Split O A) (d : Decl O A) : Decl O A :=
  { params := d.params.map (2 * ·), body := d.body.split s }

/-- The second form of the function. -/
def Split.decl (s : Split O A) : Decl O A :=
  { params := s.before.map (2 * ·) ++ (fieldParams 0 s.fields ++ s.after.map (2 * ·))
    body := .bind (2 * s.object.1) s.object.2 (.ctor s.ctor (Params.args (fieldParams 0 s.fields))) (s.body.split s) }

end LungoWorker.Whole
