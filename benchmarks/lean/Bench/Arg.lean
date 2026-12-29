/-! What every program shares: its size, read from the command line so that no compiler can
compute the result while it builds. -/

/-- Runs `f` with the first argument as a number and prints the line it answers. -/
def withSize (args : List String) (f : Nat → String) : IO UInt32 := do
  match args.head?.bind String.toNat? with
  | some n => IO.println (f n); return 0
  | none => IO.eprintln "usage: PROGRAM SIZE"; return 2
