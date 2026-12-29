import Bench.Arg
/-! A realistic program: JSON made, printed, parsed from its bytes and printed again. -/
namespace Json

inductive Value where
  | null
  | bool (b : Bool)
  | num (n : Int)
  | str (s : String)
  | arr (items : List Value)
  | obj (fields : List (String × Value))

/-- A document with every kind of value in it, `n` records long. -/
def document : Nat → List Value → Value
  | 0, acc => .arr acc
  | n + 1, acc =>
    let record := Value.obj [
      ("id", .num n),
      ("delta", .num (500 - (n * 7919 % 1000 : Nat))),
      ("name", .str s!"record \"{n}\"\n"),
      ("live", .bool (n % 2 == 0)),
      ("tags", .arr [.str "alpha", .null, .num (n * n)]) ]
    document n (record :: acc)

def escape (s : String) (out : String) : String :=
  s.foldl (fun out c =>
    if c = '"' then out ++ "\\\"" else if c = '\\' then out ++ "\\\\"
    else if c = '\n' then out ++ "\\n" else out.push c) (out.push '"') |>.push '"'

mutual
def print : Value → String → String
  | .null, out => out ++ "null"
  | .bool b, out => out ++ (if b then "true" else "false")
  | .num n, out => out ++ toString n
  | .str s, out => escape s out
  | .arr items, out => (printItems items true (out.push '[')).push ']'
  | .obj fields, out => (printFields fields true (out.push '{')).push '}'
def printItems : List Value → Bool → String → String
  | [], _, out => out
  | v :: vs, first, out => printItems vs false (print v (if first then out else out.push ','))
def printFields : List (String × Value) → Bool → String → String
  | [], _, out => out
  | (k, v) :: vs, first, out =>
    printFields vs false (print v ((escape k (if first then out else out.push ',')).push ':'))
end

@[inline] def at' (b : ByteArray) (i : Nat) : UInt8 := if h : i < b.size then b[i] else 0

partial def number (b : ByteArray) (i : Nat) (acc : Nat) : Nat × Nat :=
  let c := at' b i
  if 48 ≤ c && c ≤ 57 then number b (i + 1) (acc * 10 + (c - 48).toNat) else (acc, i)

partial def string (b : ByteArray) (i : Nat) (acc : ByteArray) : Except String (String × Nat) :=
  if i ≥ b.size then .error s!"unterminated string at {i}" else
  let c := at' b i
  if c = 34 then
    match String.fromUTF8? acc with
    | some s => .ok (s, i + 1)
    | none => .error s!"invalid UTF-8 before {i}"
  else if c = 92 then
    let e := at' b (i + 1)
    if e = 110 then string b (i + 2) (acc.push 10)
    else if e = 34 || e = 92 then string b (i + 2) (acc.push e)
    else .error s!"unknown escape at {i}"
  else string b (i + 1) (acc.push c)

def word (b : ByteArray) (i : Nat) (w : ByteArray) (v : Value) : Except String (Value × Nat) :=
  if (List.range w.size).all (fun k => at' b (i + k) == at' w k) then .ok (v, i + w.size)
  else .error s!"unexpected byte at {i}"

mutual
partial def value (b : ByteArray) (i : Nat) : Except String (Value × Nat) :=
  let c := at' b i
  if c = 34 then do let (s, i) ← string b (i + 1) .empty; return (.str s, i)
  else if c = 91 then
    if at' b (i + 1) = 93 then .ok (.arr [], i + 2) else items b (i + 1) []
  else if c = 123 then
    if at' b (i + 1) = 125 then .ok (.obj [], i + 2) else fields b (i + 1) []
  else if c = 45 then let (n, j) := number b (i + 1) 0; .ok (.num (-(n : Int)), j)
  else if 48 ≤ c && c ≤ 57 then let (n, j) := number b i 0; .ok (.num n, j)
  else if c = 110 then word b i "null".toUTF8 .null
  else if c = 116 then word b i "true".toUTF8 (.bool true)
  else word b i "false".toUTF8 (.bool false)
partial def items (b : ByteArray) (i : Nat) (acc : List Value) : Except String (Value × Nat) := do
  let (v, i) ← value b i
  let c := at' b i
  if c = 44 then items b (i + 1) (v :: acc)
  else if c = 93 then return (.arr (v :: acc).reverse, i + 1)
  else throw s!"expected , or ] at {i}"
partial def fields (b : ByteArray) (i : Nat) (acc : List (String × Value)) : Except String (Value × Nat) := do
  if at' b i ≠ 34 then throw s!"expected a key at {i}"
  let (k, i) ← string b (i + 1) .empty
  if at' b i ≠ 58 then throw s!"expected : at {i}"
  let (v, i) ← value b (i + 1)
  let c := at' b i
  if c = 44 then fields b (i + 1) ((k, v) :: acc)
  else if c = 125 then return (.obj ((k, v) :: acc).reverse, i + 1)
  else throw "expected , or }"
end

def run (n : Nat) : String :=
  let text := print (document n []) ""
  match value text.toUTF8 0 with
  | .error e => s!"error: {e}"
  | .ok (v, stop) =>
    let again := print v ""
    s!"{text.utf8ByteSize} {stop} {again == text} {again.foldl (fun (h : UInt64) c => h * 31 + c.toNat.toUInt64) 7}"

end Json

def main (args : List String) : IO UInt32 := withSize args Json.run
