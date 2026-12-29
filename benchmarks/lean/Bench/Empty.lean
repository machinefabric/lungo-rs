import Bench.Arg
/-! Nothing but starting, reading the argument and printing: what the other programs' times hold besides their work. -/
def main (args : List String) : IO UInt32 := withSize args fun n => s!"{n}"
