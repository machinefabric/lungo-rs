import Lean.Data.Json
import BridgeIR.Syntax

/-!
# Reading Bridge IR

Decodes the JSON form of a Bridge IR program, as `serde_json` writes `lungo_bir::Program`
(externally tagged enumerations, unit variants as strings), together with what running the
program needs besides its declarations: its `main`, the Lean definitions the runtime calls, and
the Lean release that compiled it. Anything else is refused, naming what is wrong and where.
-/

namespace BridgeIR.Json

open Lean (Json)

/-- The Bridge IR data-model version this semantics reads (`lungo_bir::BIR_VERSION`). -/
def birVersion : Nat := 3

abbrev D := Except String

def field (j : Json) (k : String) (ctx : String) : D Json :=
  match j.getObjVal? k with
  | .ok v => pure v
  | .error _ => throw s!"{ctx}: missing field `{k}`"

def nat (j : Json) (ctx : String) : D Nat :=
  match j.getNat? with
  | .ok n => pure n
  | .error _ => throw s!"{ctx}: expected a natural number, found {j.compress}"

def str (j : Json) (ctx : String) : D String :=
  match j.getStr? with
  | .ok s => pure s
  | .error _ => throw s!"{ctx}: expected a string, found {j.compress}"

def bool (j : Json) (ctx : String) : D Bool :=
  match j.getBool? with
  | .ok b => pure b
  | .error _ => throw s!"{ctx}: expected a boolean, found {j.compress}"

def arr (j : Json) (ctx : String) : D (Array Json) :=
  match j.getArr? with
  | .ok a => pure a
  | .error _ => throw s!"{ctx}: expected an array, found {j.compress}"

def list (j : Json) (ctx : String) (f : Json → D α) : D (List α) := do
  return (← (← arr j ctx).mapM f).toList

def natField (j : Json) (k ctx : String) : D Nat := do nat (← field j k ctx) s!"{ctx}.{k}"
def strField (j : Json) (k ctx : String) : D String := do str (← field j k ctx) s!"{ctx}.{k}"
def boolField (j : Json) (k ctx : String) : D Bool := do bool (← field j k ctx) s!"{ctx}.{k}"

/-- An externally tagged enumeration value: a unit variant's name, or a one-entry object
mapping the variant's name to its contents. -/
def variant (j : Json) (ctx : String) : D (String × Json) :=
  match j with
  | .str s => pure (s, .null)
  | .obj kvs =>
    match kvs.toArray with
    | #[⟨k, v⟩] => pure (k, v)
    | _ => throw s!"{ctx}: expected a single-variant object, found {j.compress}"
  | _ => throw s!"{ctx}: expected an enumeration value, found {j.compress}"

def irType (j : Json) (ctx : String) : D IrType := do
  match ← str j ctx with
  | "float" => pure .float | "float32" => pure .float32 | "uint8" => pure .uint8
  | "uint16" => pure .uint16 | "uint32" => pure .uint32 | "uint64" => pure .uint64
  | "usize" => pure .usize | "erased" => pure .erased | "object" => pure .object
  | "tobject" => pure .tobject | "tagged" => pure .tagged | "void" => pure .void
  | t => throw s!"{ctx}: unknown IR type `{t}`"

def tyField (j : Json) (k ctx : String) : D IrType := do irType (← field j k ctx) s!"{ctx}.{k}"

def arg (j : Json) (ctx : String) : D Arg := do
  match ← variant j ctx with
  | ("erased", .null) => pure .erased
  | ("var", v) => return .var (← nat v ctx)
  | (k, _) => throw s!"{ctx}: unknown argument `{k}`"

def args (j : Json) (k ctx : String) : D (List Arg) := do
  list (← field j k ctx) s!"{ctx}.{k}" (arg · s!"{ctx}.{k}")

def ctorInfo (j : Json) (ctx : String) : D CtorInfo := do
  return { name := ← strField j "name" ctx, tag := ← natField j "tag" ctx,
           size := ← natField j "size" ctx, usize := ← natField j "usize" ctx,
           ssize := ← natField j "ssize" ctx }

def infoField (j : Json) (ctx : String) : D CtorInfo := do ctorInfo (← field j "info" ctx) s!"{ctx}.info"

/-- A canonical decimal: digits without leading zeros. -/
def decimal (s : String) (ctx : String) : D Nat := do
  let ok := !s.isEmpty && s.all Char.isDigit && (s == "0" || !s.startsWith "0")
  if !ok then throw s!"{ctx}: numeric literal {s.quote} is not a canonical decimal"
  return s.toNat!

def lit (j : Json) (ctx : String) : D Lit := do
  match ← variant j ctx with
  | ("num", v) => return .num (← decimal (← str v ctx) ctx)
  | ("str", v) => return .str (← str v ctx)
  | (k, _) => throw s!"{ctx}: unknown literal `{k}`"

def expr (j : Json) (ctx : String) : D Expr := do
  let (k, v) ← variant j ctx
  let c := s!"{ctx}.{k}"
  match k with
  | "ctor" => return .ctor (← infoField v c) (← args v "args" c)
  | "reset" => return .reset (← natField v "fields" c) (← natField v "var" c)
  | "reuse" =>
    return .reuse (← natField v "var" c) (← infoField v c) (← boolField v "update_header" c)
      (← args v "args" c)
  | "proj" => return .proj (← natField v "index" c) (← natField v "var" c)
  | "uproj" => return .uproj (← natField v "index" c) (← natField v "var" c)
  | "sproj" => return .sproj (← natField v "fields" c) (← natField v "offset" c) (← natField v "var" c)
  | "fap" => return .fap (← strField v "function" c) (← args v "args" c)
  | "pap" => return .pap (← strField v "function" c) (← args v "args" c)
  | "ap" => return .ap (← natField v "var" c) (← args v "args" c)
  | "box" => return .box (← tyField v "ty" c) (← natField v "var" c)
  | "unbox" => return .unbox (← natField v "var" c)
  | "lit" => return .lit (← lit v c)
  | "is_shared" => return .isShared (← natField v "var" c)
  | _ => throw s!"{ctx}: unknown expression `{k}`"

def param (j : Json) (ctx : String) : D Param := do
  return { var := ← natField j "var" ctx, ty := ← tyField j "ty" ctx, borrow := ← boolField j "borrow" ctx }

def params (j : Json) (k ctx : String) : D (List Param) := do
  list (← field j k ctx) s!"{ctx}.{k}" (param · s!"{ctx}.{k}")

mutual

partial def block (j : Json) (ctx : String) : D Block := do
  let stmts ← list (← field j "stmts" ctx) ctx (stmt · ctx)
  return .mk stmts (← terminator (← field j "terminator" ctx) ctx)

partial def stmt (j : Json) (ctx : String) : D Stmt := do
  let (k, v) ← variant j ctx
  let c := s!"{ctx}.{k}"
  match k with
  | "let" => return .bind (← natField v "var" c) (← tyField v "ty" c) (← expr (← field v "expr" c) c)
  | "join" => return .join (← natField v "id" c) (← params v "params" c) (← block (← field v "body" c) c)
  | "set" => return .set (← natField v "var" c) (← natField v "index" c) (← arg (← field v "arg" c) c)
  | "set_tag" => return .setTag (← natField v "var" c) (← natField v "tag" c)
  | "uset" => return .uset (← natField v "var" c) (← natField v "index" c) (← natField v "value" c)
  | "sset" =>
    return .sset (← natField v "var" c) (← natField v "index" c) (← natField v "offset" c)
      (← natField v "value" c) (← tyField v "ty" c)
  | "inc" =>
    return .inc (← natField v "var" c) (← natField v "count" c) (← boolField v "checked" c)
      (← boolField v "persistent" c)
  | "dec" =>
    return .dec (← natField v "var" c) (← natField v "count" c) (← boolField v "checked" c)
      (← boolField v "persistent" c)
  | "del" => return .del (← natField v "var" c)
  | _ => throw s!"{ctx}: unknown statement `{k}`"

partial def terminator (j : Json) (ctx : String) : D Terminator := do
  let (k, v) ← variant j ctx
  let c := s!"{ctx}.{k}"
  match k with
  | "case" =>
    return .case (← strField v "type_name" c) (← natField v "var" c) (← tyField v "var_ty" c)
      (← list (← field v "alts" c) c (alt · c))
  | "ret" => return .ret (← arg (← field v "arg" c) c)
  | "jmp" => return .jmp (← natField v "id" c) (← args v "args" c)
  | "unreachable" => pure .unreachable
  | _ => throw s!"{ctx}: unknown terminator `{k}`"

partial def alt (j : Json) (ctx : String) : D Alt := do
  let (k, v) ← variant j ctx
  let c := s!"{ctx}.{k}"
  match k with
  | "ctor" => return .ctor (← infoField v c) (← block (← field v "body" c) c)
  | "default" => return .default (← block (← field v "body" c) c)
  | _ => throw s!"{ctx}: unknown alternative `{k}`"

end

def externEntry (j : Json) (ctx : String) : D ExternEntry := do
  let (k, v) ← variant j ctx
  let c := s!"{ctx}.{k}"
  match k with
  | "adhoc" => return .adhoc (← strField v "backend" c)
  | "inline" => return .inline (← strField v "backend" c) (← strField v "pattern" c)
  | "standard" => return .standard (← strField v "backend" c) (← strField v "symbol" c)
  | "opaque" => pure .opaque
  | _ => throw s!"{ctx}: unknown extern entry `{k}`"

def optStr (j : Json) (ctx : String) : D (Option String) :=
  match j with
  | .null => pure none
  | _ => some <$> str j ctx

def body (j : Json) (ctx : String) : D Body := do
  let (k, v) ← variant j ctx
  let c := s!"{ctx}.{k}"
  match k with
  | "function" => return .function (← block (← field v "block" c) c)
  | "extern" =>
    return .extern (← list (← field v "entries" c) c (externEntry · c))
      (← externEntry (← field v "selected" c) c) (← optStr (← field v "exported_by" c) c)
  | _ => throw s!"{ctx}: unknown body `{k}`"

def decl (j : Json) : D Decl := do
  let name ← strField j "name" "declaration"
  let ctx := s!"declaration {name}"
  return { name, module := ← strField j "module" ctx, origin := ← optStr (← field j "origin" ctx) ctx,
           params := ← params j "params" ctx, result := ← tyField j "result" ctx,
           body := ← body (← field j "body" ctx) ctx }

def initializer (j : Json) (ctx : String) : D Initializer := do
  let (k, v) ← variant j ctx
  match k with
  | "io" => return .io (← str v ctx)
  | "value" => return .value (← strField v "decl" ctx) (← strField v "init_fn" ctx)
  | _ => throw s!"{ctx}: unknown initializer `{k}`"

def module (j : Json) : D Module := do
  let name ← strField j "name" "module"
  let ctx := s!"module {name}"
  return { name, imports := ← list (← field j "imports" ctx) ctx (str · ctx),
           initializers := ← list (← field j "initializers" ctx) ctx (initializer · ctx) }

def entryPoint (j : Json) : D (Option EntryPoint) := do
  match j with
  | .null => pure none
  | _ =>
    let ctx := "entry_point"
    return some { decl := ← strField j "declaration" ctx, takesArgs := ← boolField j "takes_args" ctx,
                  returnsExitCode := ← boolField j "returns_exit_code" ctx }

/-- Decodes the document the conformance runner writes for each program. -/
def program (j : Json) : D Program := do
  let p ← field j "program" "document"
  let v ← natField p "bir_version" "program"
  if v != birVersion then
    throw s!"the program is Bridge IR version {v}; this semantics reads version {birVersion}"
  let modules ← list (← field p "modules" "program") "program.modules" module
  let decls ← (← arr (← field p "declarations" "program") "program.declarations").mapM decl
  let mut table : Std.HashMap String Decl := {}
  for d in decls do
    if table.contains d.name then throw s!"declaration {d.name} is defined twice"
    table := table.insert d.name d
  let mut exports : Std.HashMap String String := {}
  for e in ← arr (← field j "runtime_exports" "document") "runtime_exports" do
    exports := exports.insert (← strField e "symbol" "runtime export") (← strField e "declaration" "runtime export")
  let initValues := modules.foldl (fun acc mod => mod.initializers.foldl (fun acc i =>
    match i with
    | .value d _ => acc.insert d
    | .io _ => acc) acc) {}
  return { leanVersion := ← strField j "lean_version" "document", modules, decls := table, exports, initValues,
           entry := ← entryPoint (← field j "entry_point" "document") }

def parse (text : String) : D Program := do
  match Lean.Json.parse text with
  | .ok j => program j
  | .error e => throw s!"the document is not JSON: {e}"

end BridgeIR.Json
