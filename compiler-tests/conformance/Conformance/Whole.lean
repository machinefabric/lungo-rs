/-! What a compiler that sees the whole program could get wrong: how often and in what order things
happen, when functions are merged into their callers and objects passed as their fields. -/

/-! ## Constants are computed once, and effects happen as often as they are asked for. -/

initialize ticks : IO.Ref Nat ← IO.mkRef 0

/-- Counts its evaluations. -/
@[never_extract] unsafe def tickUnsafe (n : Nat) : Nat :=
  let t := unsafeBaseIO (ticks.modifyGet fun t => (t, t + 1))
  if t == 1000000000 then 0 else n

@[never_extract, implemented_by tickUnsafe] def tick (n : Nat) : Nat := n

/-- A small constant, which is used at many places and must be computed at none of them. -/
def small : Nat := tick 5

def table : Array Nat := (Array.range 50).map fun i => tick (i * i)

def useSmall (n : Nat) : Nat := small + n
def useTable (i : Nat) : Nat := table[i % 50]! + useSmall i

def constants : IO Unit := do
  let mut s := 0
  for i in [0:1000] do s := s + useTable i + small
  let once ← ticks.get
  for i in [0:10] do s := s + tick 1 + i
  IO.println s!"constants {s} computed {once} then {(← ticks.get) - once}"

/-! ## The order of effects, and failures among them. -/

def say (log : IO.Ref (Array String)) (s : String) : IO Nat := do
  log.modify (·.push s)
  return s.length

def sayTwice (log : IO.Ref (Array String)) (s : String) : IO Nat := do
  let a ← say log (s ++ "1")
  let b ← say log (s ++ "2")
  return a * 10 + b

def failing (log : IO.Ref (Array String)) (n : Nat) : IO Nat := do
  if n % 3 == 0 then
    let _ ← say log s!"fail{n}"
    throw (IO.userError s!"no {n}")
  let m ← sayTwice log s!"ok{n}"
  return m + n

def effects : IO Unit := do
  let log ← IO.mkRef #[]
  let mut s := 0
  for n in [1:8] do
    try s := s + (← failing log n)
    catch e => s := s + (← say log (toString e))
    finally discard <| say log "done"
  IO.println s!"effects {s} {(← log.get).toList}"

/-! ## Functions reached in other ways than by a call. -/

@[export conformance_whole_twice] def twiceOf (n : Nat) : Nat := 2 * n + small
@[extern "conformance_whole_twice"] opaque twiceByName (n : Nat) : Nat

def slowSum (n : Nat) : Nat := (List.range n).foldl (· + ·) 0
def fastSum (n : Nat) : Nat := n * (n - 1) / 2 + 0 * tick n
attribute [implemented_by fastSum] slowSum

@[noinline] def apart (n : Nat) : Nat := n + 1

def values : List (Nat → Nat) := [twiceOf, twiceByName, slowSum, apart, useSmall, fun n => apart (useSmall n)]

def reached : IO Unit :=
  IO.println s!"reached {values.map (· 7)} {twiceByName 3 + slowSum 10 + apart 1}"

/-! ## Objects that a loop carries, takes apart, returns, keeps and gives away. -/

structure State where
  a : Nat
  b : UInt64
  c : Float
  d : List Nat
  deriving Repr

def State.show (s : State) : String := s!"({s.a} {s.b} {s.c} {s.d.length})"

/-- Only takes the object apart. -/
def takeApart (s : State) : Nat → Nat
  | 0 => s.a + s.d.length
  | n + 1 => takeApart { s with a := s.a + n, b := s.b * 3, d := if n % 4 == 0 then n :: s.d else s.d } n

/-- Returns it. -/
def returned (s : State) : Nat → State
  | 0 => s
  | n + 1 => if n % 5 == 0 then returned s n else returned { s with a := s.a * 2 % 1009, c := s.c + 0.5 } n

/-- Keeps every one of them, and its caller keeps the first. -/
def kept (s : State) (all : List State) : Nat → List State
  | 0 => s :: all
  | n + 1 => kept { s with b := s.b + 1, a := s.a + all.length } (s :: all) n

/-- Gives on what another function made, or what it was given. -/
@[noinline] def other (s : State) (n : Nat) : State := if n % 2 == 0 then s else { s with a := n }
def givenOn (s : State) (acc : Nat) : Nat → Nat
  | 0 => acc
  | n + 1 => givenOn (other s n) (acc + s.a + (other s (n + 1)).a) n

/-- Two objects at once, one inside the other. -/
def nested (p : State × (Nat × Nat)) : Nat → State × (Nat × Nat)
  | 0 => p
  | n + 1 => nested ({ p.1 with a := p.2.1 }, (p.2.2, (p.2.1 + p.2.2) % 1000003)) n

def objects : IO Unit := do
  let s : State := { a := 1, b := 7, c := 0.25, d := [] }
  IO.println s!"objects {takeApart s 20} {(returned s 23).show} {s.show} {(kept s [] 5).map State.show}"
  IO.println s!"objects {givenOn s 0 9} {(nested (s, (0, 1)) 60).2} {(nested (s, (0, 1)) 0).1.show}"
  let (x, y, z) := Id.run do
    let mut (x, y, z) := (1, 2, [3])
    for i in [0:30] do
      if i % 7 == 6 then continue
      if i == 27 then break
      (x, y) := (y, (x + y) % 977)
      if i % 3 == 0 then z := x :: z
    return (x, y, z)
  IO.println s!"objects {x} {y} {z}"

/-! ## Deep recursion, through functions that are merged into each other. -/

mutual
  def evenSum : Nat → Nat
    | 0 => 0
    | n + 1 => step n + oddSum n
  def oddSum : Nat → Nat
    | 0 => 1
    | n + 1 => step (n + 2) + evenSum n
  def step (n : Nat) : Nat := if n % 2 == 0 then n % 10 else useSmall (n % 3)
end

partial def chain (n : Nat) (s : State) : List Nat :=
  if n == 0 then s.d else (3 * n + s.a) % 100 :: chain (n - 1) { s with a := s.a + 1 }

def deep : IO Unit := do
  IO.println s!"deep {evenSum 20000} {(chain 20000 { a := 0, b := 0, c := 0, d := [] }).foldl (· + ·) 0}"

/-! ## Tasks, promises and a reference they share. -/

def work (total : IO.Ref Nat) (n : Nat) : IO Nat := do
  let mut s := 0
  for i in [0:200] do
    s := s + useTable (i * n)
    if i % 10 == 0 then total.modify (· + 1)
  return s

def tasks : IO Unit := do
  let total ← IO.mkRef 0
  let started ← (List.range 8).mapM fun n => IO.asTask (work total n)
  let gate ← IO.Promise.new (α := Nat)
  let waiting := started.map fun t => t.bind fun
    | .ok n => gate.result!.map (· + n)
    | .error _ => .pure 0
  gate.resolve (small * 1000)
  let sums ← waiting.mapM fun t => (IO.wait t : IO Nat)
  let state := Task.spawn fun _ => returned { a := 3, b := 1, c := 0, d := [1] } 11
  IO.println s!"tasks {sums} {← total.get} {state.get.show} {(state.map (·.a)).get}"

/-! ## What looks at addresses and reference counts still gives what it promises. -/

unsafe def lookingUnsafe (xs ys : List Nat) : Bool × Nat :=
  let same := ptrEq xs xs || xs == ys
  let zs := if isExclusiveUnsafe ys then ys else ys.map id
  (same && zs == ys, (dbgTraceIfShared "not shown unless shared" (zs.length + 1)))

@[implemented_by lookingUnsafe] def looking (xs ys : List Nat) : Bool × Nat := (xs == xs, ys.length + 1)

def addresses : IO Unit := do
  let xs := (List.range 5).map (· + small)
  IO.println s!"addresses {looking xs (xs.map (· + 1))} {withPtrEq xs xs (fun _ => xs == xs) (by intro; simp)}"

/-! ## Comparisons of values whose type has many constructors, which have branches that cannot be reached. -/

inductive Refusal where
  | empty | late | closed | denied | busy | broken
  | tooLong (n : Nat)
  | unknown (name : String)
  | twice (name : String) (n : Nat)
  | both (a b : Nat)
  | other (why : String)
  deriving DecidableEq, Repr, Inhabited

def refusals : List Refusal := [.empty, .late, .tooLong small, .tooLong 7, .unknown "x", .unknown "", .twice "x" 1,
  .twice "x" 2, .both 1 2, .both 2 1, .other "x", .broken]

def refused : IO Unit := do
  let same := refusals.map fun r => (refusals.filter (· = r)).length
  let known := refusals.map fun r => (decide (r = .empty), r == .unknown "x", decide (Refusal.tooLong r.ctorIdx = .both 1 2))
  IO.println s!"refusals {same} {known} {repr (refusals.getLast!)}"

/-! ## The digits of numbers, which the runtime computes in place of Lean's library. -/

def digits : IO Unit := do
  let large : Nat := (List.range 90).foldl (fun a i => a * (i + 2)) 1
  IO.println s!"digits {large} {-Int.ofNat large} {(toString (large * large)).length}"
  let ways : List (Nat → List Char) := [Nat.toDigits 10, Nat.toDigits 16, Nat.toDigits 2, Nat.toDigits 0, Nat.toDigits 300]
  IO.println s!"digits {ways.map fun f => [0, 9, 255, 2 ^ 70].map fun n => String.ofList (f n)}"
  let bases := (List.range 20).map fun b => String.ofList (Nat.toDigits b (small * 3))
  IO.println s!"digits {bases} {(Nat.toDigits 1 5).length} {Nat.toDigits large (large * 7 + 3)}"

def main : IO Unit := do
  constants
  effects
  reached
  objects
  deep
  tasks
  addresses
  refused
  digits
