import WholeProgram.Merge
import WholeProgram.Split
import WholeProgram.Follow
import WholeProgram.Know
import WholeProgram.Sink

/-!
The whole-program stage changes nothing a program computes: `merge_agrees` says it of merging
functions into their callers, `split_agrees` of passing an object's fields instead of the object,
`follow_agrees` of putting the code of a join point in place of the jumps to it, `know_agrees` of
answering a test whose answer is known, and `sink_agrees` of making an object only where it is needed.
`Agrees` says what "the same" is, and `Outside.Uniform` what is assumed of the functions a program
does not define.

All are about the definitions in `LungoWorker.Whole.Code`, which the worker runs. What lies between
them and a program is not proved: the conversion from and to Lean's typed stage
(`LungoWorker.Whole.Convert`), and Lean's own simplifier and last passes.
-/

open LungoWorker.Whole

/-- info: 'LungoWorker.Whole.merge_agrees' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in #print axioms merge_agrees

/-- info: 'LungoWorker.Whole.split_agrees' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in #print axioms split_agrees

/-- info: 'LungoWorker.Whole.follow_agrees' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in #print axioms follow_agrees

/-- info: 'LungoWorker.Whole.know_agrees' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in #print axioms know_agrees

/-- info: 'LungoWorker.Whole.sink_agrees' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in #print axioms sink_agrees
