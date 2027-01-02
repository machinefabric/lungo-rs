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
  deriving Repr, Inhabited, DecidableEq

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
follows the call; where the callee returns in one place only, it follows right there. -/

/-- What a merged function does where it returned. -/
inductive Out (O A : Type) where
  /-- It is a local function in a merged body, and returns. -/
  | back
  /-- It goes on at join point 2. -/
  | jump
  /-- It goes on with `k`, where `y` is what it returned. -/
  | goOn (y : Nat) (a : A) (k : Code O A)

/-- The body of a merged function. -/
def Code.place (to : Out O A) : Code O A → Code O A
  | .bind x a r k => .bind (2 * x + 1) a (r.map (2 * · + 1)) (k.place to)
  | .fn f a ps b k => .fn (2 * f + 1) a (ps.map (2 * · + 1)) (b.place .back) (k.place to)
  | .join j a ps b k => .join (3 * j + 1) a (ps.map (2 * · + 1)) (b.place to) (k.place to)
  | .test x a c ps b k => .test (2 * x + 1) a c (ps.map (2 * · + 1)) (b.place to) (k.place to)
  | .jump j as => .jump (3 * j + 1) (as.map (·.map (2 * · + 1)))
  | .ret x => match to with
    | .back => .ret (2 * x + 1)
    | .jump => .jump 2 [.var (2 * x + 1)]
    | .goOn y a k => .bind y a (.copy (.var (2 * x + 1))) k
  | .stop => .stop

/-- Binds the parameters `ps` of a merged function to the arguments `as`. -/
def copies : Params A → List Arg → Code O A → Code O A
  | (p, a) :: ps, v :: as, k => .bind (2 * p + 1) a (.copy v) (copies ps as k)
  | _, _, k => k

/-- In how many places `c` returns. -/
def Code.returns : Code O A → Nat
  | .bind _ _ _ k | .fn _ _ _ _ k => k.returns
  | .join _ _ _ b k | .test _ _ _ _ b k => b.returns + k.returns
  | .ret _ => 1
  | .jump .. | .stop => 0

/-- Merges every function that `can` gives into its calls with exactly its arguments. -/
def Code.merge (can : Lean.Name → Option (Decl O A)) : Code O A → Code O A
  | .bind x a r k =>
    let same := Code.bind (2 * x) a (r.map (2 * ·)) (k.merge can)
    match r with
    | .call f as => match can f with
      | some d =>
        if d.params.length = as.length then
          let given := as.map (·.map (2 * ·))
          if d.body.returns ≤ 1 ∧ 0 < d.params.length then
            copies d.params given (d.body.place (.goOn (2 * x) a (k.merge can)))
          else .join 2 a [(2 * x, a)] (k.merge can) (copies d.params given (d.body.place .jump))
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

/-! ## Putting a join point in place of a jump to it

Where several ways through a function meet and go on with little code, that code is put at the end of
each way, which then knows what it gives: an object that one way makes and the code after it takes apart
is not made. Variables keep their numbers. -/

/-- Binds the parameters `ps` to the arguments `as`. -/
def assigns : Params A → List Arg → Code O A → Code O A
  | (p, a) :: ps, v :: as, k => .bind p a (.copy v) (assigns ps as k)
  | _, _, k => k

/-- Whether an argument is one of the parameters. -/
def Arg.among (ps : Params A) : Arg → Bool
  | .erased => false
  | .var x => ps.any (·.1 == x)

/-- Puts the code that `short` gives for a join point in place of every jump to it, if the join point has
parameters. -/
def Code.follow (short : Nat → Option (Params A × Code O A)) : Code O A → Code O A
  | .bind x a r k => .bind x a r (k.follow short)
  | .fn f a ps b k => .fn f a ps (b.follow short) (k.follow short)
  | .join j a ps b k => .join j a ps (b.follow short) (k.follow short)
  | .test x a c ps b k => .test x a c ps (b.follow short) (k.follow short)
  | .jump j as => match short j with
    | some (ps, b) => if 0 < ps.length ∧ ps.length = as.length ∧ as.all (!·.among ps) then assigns ps as b else .jump j as
    | none => .jump j as
  | .ret x => .ret x
  | .stop => .stop

/-- Whether every join point of `c` for which `short` gives code is the one it gives the code of. -/
def Code.Defines (short : Nat → Option (Params A × Code O A)) : Code O A → Prop
  | .bind _ _ _ k => k.Defines short
  | .fn _ _ _ b k | .test _ _ _ _ b k => b.Defines short ∧ k.Defines short
  | .join j _ ps b k => (∀ d, short j = some d → d = (ps, b)) ∧ b.Defines short ∧ k.Defines short
  | .jump .. | .ret _ | .stop => True

/-! ## Answering a test whose answer is known

A variable that was bound to an object, or that a test found to be one, is that object from there on. -/

/-- What is known of variables: each is the object of a constructor with the fields given. -/
abbrev Known := List (Nat × Lean.Name × List Arg)

/-- What is still known after `y` is bound anew. -/
def Known.forget (K : Known) (y : Nat) : Known :=
  K.filter fun (x, _, as) => x ≠ y ∧ .var y ∉ as

def Known.forgetAll (K : Known) : Params A → Known
  | [] => K
  | p :: ps => (K.forget p.1).forgetAll ps

def Known.find (K : Known) (x : Nat) : Option (Lean.Name × List Arg) := (K.find? (·.1 == x)).map (·.2)

/-- What is known where `x` was found to be an object of `c` with the fields `ps`. -/
def Known.found (K : Known) (x : Nat) (c : Lean.Name) (ps : Params A) : Known :=
  let K := K.forgetAll ps
  if (List.map (·.1) ps).Nodup ∧ x ∉ List.map (·.1) ps then (x, c, List.map (fun p => .var p.1) ps) :: K.forget x else K

/-- Answers the tests of `c` whose answer is known. The variable is then bound to itself, where the test was. -/
def Code.know (K : Known) : Code O A → Code O A
  | .bind x a r k => .bind x a r (k.know (match r with
      | .ctor c as => if .var x ∈ as then K.forget x else (x, c, as) :: K.forget x
      | _ => K.forget x))
  | .fn f a ps b k => .fn f a ps (b.know []) (k.know (K.forget f))
  | .join j a ps b k => .join j a ps (b.know []) (k.know K)
  | .test x a c ps b k =>
    match K.find x with
    | some (d, as) =>
      if d = c then
        if ps.length = as.length ∧ as.all (!·.among ps) then
          .bind x a (.copy (.var x)) (assigns ps as (b.know (K.forgetAll ps)))
        else .test x a c ps (b.know (K.found x c ps)) (k.know K)
      else .bind x a (.copy (.var x)) (k.know K)
    | none => .test x a c ps (b.know (K.found x c ps)) (k.know K)
  | .jump j as => .jump j as
  | .ret x => .ret x
  | .stop => .stop

/-! ## Making an object only where it is needed

An object that is made before a test and needed in some of its branches is made in those. It moves down
as far as the code only tests, or computes what has nothing to do with it; where it arrives and is not
used, the simplifier that runs afterwards drops it. Its variable holds nothing until then. -/

/-- An object still to be made. -/
structure Delayed (A : Type) where
  var : Nat
  ann : A
  ctor : Lean.Name
  fields : List Arg

/-- Makes the objects `ds`. -/
def make : List (Delayed A) → Code O A → Code O A
  | [], k => k
  | d :: ds, k => .bind d.var d.ann (.ctor d.ctor d.fields) (make ds k)

/-- Whether `r` names `x`. -/
def Rhs.names (x : Nat) : Rhs O → Bool
  | .copy a => a = .var x
  | .lit _ => false
  | .ctor _ as | .call _ as => .var x ∈ as
  | .proj _ _ y => y = x
  | .app f as => f = x ∨ .var x ∈ as

/-- Whether binding `y` anew interferes with the object. -/
def Delayed.meets (d : Delayed A) (y : Nat) : Bool := d.var = y ∨ .var y ∈ d.fields

def Code.sink (ds : List (Delayed A)) : Code O A → Code O A
  | .bind x a r k =>
    let now (d : Delayed A) := r.names d.var || d.meets x
    let later := ds.filter (!now ·)
    make (ds.filter now) <| match r with
      | .ctor c as =>
        if .var x ∈ as then .bind x a r (k.sink later)
        else .bind x a (.copy .erased) (k.sink ({ var := x, ann := a, ctor := c, fields := as } :: later))
      | _ => .bind x a r (k.sink later)
  | .fn f a ps b k => make ds (.fn f a ps (b.sink []) (k.sink []))
  | .join j a ps b k => make ds (.join j a ps (b.sink []) (k.sink []))
  | .test x a c ps b k =>
    let now (d : Delayed A) := d.var = x || ps.any (d.meets ·.1)
    let later := ds.filter (!now ·)
    make (ds.filter now) (.test x a c ps (b.sink later) (k.sink later))
  | .jump j as => make ds (.jump j as)
  | .ret x => make ds (.ret x)
  | .stop => .stop

end LungoWorker.Whole
