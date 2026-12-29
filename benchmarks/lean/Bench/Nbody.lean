import Bench.Arg
/-! Floats in structures: five bodies pulling on each other, the state rebuilt every step. -/
namespace Nbody

structure Body where
  x : Float
  y : Float
  z : Float
  vx : Float
  vy : Float
  vz : Float
  m : Float

/-- The pull of `o` on `b` over the time `dt`. -/
def pull (dt : Float) (b o : Body) : Body :=
  let dx := b.x - o.x
  let dy := b.y - o.y
  let dz := b.z - o.z
  let d2 := dx * dx + dy * dy + dz * dz + 0.01
  let mag := dt / (d2 * d2.sqrt)
  { b with vx := b.vx - dx * o.m * mag, vy := b.vy - dy * o.m * mag, vz := b.vz - dz * o.m * mag }

def move (dt : Float) (b : Body) : Body :=
  { b with x := b.x + dt * b.vx, y := b.y + dt * b.vy, z := b.z + dt * b.vz }

def step (dt : Float) (bodies : List Body) : List Body :=
  bodies.map fun b => move dt (bodies.foldl (pull dt) b)

def steps (dt : Float) : Nat → List Body → List Body
  | 0, bodies => bodies
  | n + 1, bodies => steps dt n (step dt bodies)

def energy (bodies : List Body) : Float :=
  bodies.foldl (fun e b => e + 0.5 * b.m * (b.vx * b.vx + b.vy * b.vy + b.vz * b.vz)) 0.0

def start : List Body :=
  [ ⟨0, 0, 0, 0, 0, 0, 39.5⟩,
    ⟨4.84, -1.16, -0.10, 0.6, 2.8, -0.02, 0.037⟩,
    ⟨8.34, 4.12, -0.4, -1.01, 1.8, 0.008, 0.011⟩,
    ⟨12.89, -15.11, -0.22, 1.08, 0.86, -0.01, 0.0017⟩,
    ⟨15.37, -25.9, 0.179, 0.979, 0.594, -0.034, 0.002⟩ ]

def run (n : Nat) : String :=
  let final := steps 0.01 n start
  s!"{(energy final).toBits} {final.map (·.x.toBits)}"

end Nbody

def main (args : List String) : IO UInt32 := withSize args Nbody.run
