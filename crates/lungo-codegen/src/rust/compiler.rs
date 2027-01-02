//! The compiler layer: a mechanical translation of every BIR declaration into Rust.
//!
//! The translation mirrors Lean's own C emitter instruction by instruction:
//!
//! * variables become `let` bindings of their runtime representation (`Obj` or a scalar);
//! * a join point becomes a labeled block: the code that may jump to it runs inside the block,
//!   a jump assigns the join point's parameters and breaks out, and the join point's body
//!   follows the block;
//! * a self tail call reassigns the parameters and restarts the function's loop, as Lean's
//!   `goto _start` does;
//! * reference counting, constructor layout, boxing, and closure operations call the runtime
//!   primitives with the same names as `lean.h`;
//! * references are counted with a check for a scalar also where Lean's compiler knows an object,
//!   since a boxed number is one in Lean's runtime and often a scalar in lungo's;
//! * nullary declarations are persistent constants, laid out in the program where their value is
//!   known and evaluated on first use otherwise.

use super::syntax::{byte_string, string, word_offset};
use crate::core::closures::{check_closure, takes_arg_array};
use crate::core::constants::{Laid, laid_out};
use crate::core::externs::{ExternPlan, Implementation};
use crate::core::names::mangle;
use crate::core::writer::Writer;
use crate::{CodegenError, SourceIndex};
use lungo_bir::{Alt, Arg, Block, Body, CtorInfo, Declaration, Expr, IrType, Literal, Param, Stmt, Terminator};
use lungo_runtime::releases::ToolchainConstant;
use std::collections::HashMap;

pub const RT: &str = "rt";

/// The Rust type representing values of IR type `ty`.
pub fn rust_type(ty: IrType) -> &'static str {
    match ty {
        IrType::Float => "f64",
        IrType::Float32 => "f32",
        IrType::Uint8 => "u8",
        IrType::Uint16 => "u16",
        IrType::Uint32 => "u32",
        IrType::Uint64 => "u64",
        IrType::Usize => "usize",
        IrType::Erased | IrType::Object | IrType::Tobject | IrType::Tagged | IrType::Void => "Obj",
    }
}

/// Parameters that appear in the Rust signature: `void` (the `IO` world token) is omitted, as
/// in Lean's C emitter.
pub fn rust_params(params: &[Param]) -> Vec<&Param> {
    params.iter().filter(|p| p.ty != IrType::Void).collect()
}

pub struct Emitter<'a> {
    pub decls: HashMap<&'a str, &'a Declaration>,
    pub externs: &'a ExternPlan,
    pub sources: &'a SourceIndex,
    /// Declarations whose value is set by a module initializer.
    pub init_values: HashMap<&'a str, &'a str>,
}

impl<'a> Emitter<'a> {
    fn decl(&self, name: &str) -> Result<&'a Declaration, CodegenError> {
        self.decls
            .get(name)
            .copied()
            .ok_or_else(|| CodegenError::internal(format!("reference to unknown declaration {name:?}")))
    }

    /// Emits the Rust items for `decl`.
    pub fn declaration(&self, w: &mut Writer, decl: &'a Declaration) -> Result<(), CodegenError> {
        let m = mangle(&decl.name);
        let origin = decl.origin.as_deref().unwrap_or(&decl.name);
        w.line(format!("// Lean: {}", decl.name));
        if origin != decl.name {
            w.line(format!("// Compiled from: {origin}"));
        }
        if let Some(src) = self.sources.describe(origin) {
            w.line(format!("// Source: {src}"));
        }
        if let Some(init_fn) = self.init_values.get(decl.name.as_str()) {
            return self.init_value(w, decl, &m, init_fn);
        }
        match &decl.body {
            Body::Extern { .. } => self.extern_wrapper(w, decl, &m),
            Body::Function { block } => {
                if decl.params.is_empty() {
                    self.constant(w, decl, &m, block)
                } else {
                    self.function(w, decl, &m, block)
                }
            }
        }
    }

    fn init_value(&self, w: &mut Writer, decl: &Declaration, m: &str, init_fn: &str) -> Result<(), CodegenError> {
        if !decl.params.is_empty() {
            return Err(CodegenError::adapter(&decl.name, format!("`[init {init_fn}]` declaration has parameters")));
        }
        let lean = string(&decl.name);
        if decl.result.is_scalar() {
            let t = rust_type(decl.result);
            w.line(format!("pub(crate) static I_{m}: {RT}::InitCell<{t}> = {RT}::InitCell::new({lean});"));
            w.line("#[inline]");
            w.open(format!("pub(crate) unsafe fn {m}() -> {t} {{"));
            w.line(format!("I_{m}.get()"));
        } else {
            w.line(format!("pub(crate) static I_{m}: {RT}::InitObj = {RT}::InitObj::new({lean});"));
            w.line("#[inline]");
            w.open(format!("pub(crate) unsafe fn {m}() -> Obj {{"));
            w.line(format!("I_{m}.get_obj()"));
        }
        w.close("}");
        w.line("");
        Ok(())
    }

    fn extern_wrapper(&self, w: &mut Writer, decl: &Declaration, m: &str) -> Result<(), CodegenError> {
        let call = self.externs.call(decl, &|n| self.decls.get(n).copied())?;
        let params = rust_params(&decl.params);
        let sig: Vec<String> = params.iter().map(|p| format!("x_{}: {}", p.var, rust_type(p.ty))).collect();
        let args: Vec<String> = call.args.iter().map(|v| format!("x_{v}")).collect();
        let value = match &call.implementation {
            Implementation::Lean(implementation) => format!("{}({})", mangle(implementation), args.join(", ")),
            Implementation::Intrinsic(intrinsic) => {
                format!("{RT}::intrinsics::{}({})", intrinsic.function, args.join(", "))
            }
            Implementation::Toolchain(constant) => match constant {
                ToolchainConstant::Nat(n) => format!("{RT}::lean_box({n})"),
                ToolchainConstant::Bool(b) => format!("{}u8", u8::from(*b)),
                ToolchainConstant::String(s) => format!("{RT}::lean_mk_string({})", string(s)),
            },
            Implementation::Application => format!("a_{m}({})", args.join(", ")),
        };
        w.line("#[inline(always)]");
        w.open(format!("pub(crate) unsafe extern \"C\" fn {m}({}) -> {} {{", sig.join(", "), rust_type(decl.result)));
        for v in &call.retain {
            w.line(format!("{RT}::lean_inc(x_{v});"));
        }
        w.line(format!("let r: {} = {value};", rust_type(decl.result)));
        for v in &call.release {
            w.line(format!("{RT}::lean_dec(x_{v});"));
        }
        w.line("r");
        w.close("}");
        w.line("");
        Ok(())
    }

    fn constant(&self, w: &mut Writer, decl: &'a Declaration, m: &str, block: &'a Block) -> Result<(), CodegenError> {
        let t = rust_type(decl.result);
        if let Some(laid) = laid_out(block) {
            let value = match laid {
                Laid::Number(n) => format!("{n}{t}"),
                Laid::Scalar(n) => format!("{RT}::lean_box({n})"),
                Laid::Uint32(n) => {
                    w.line(format!("static C_{m}: {RT}::StaticUint32 = {RT}::StaticUint32::new({n});"));
                    format!("C_{m}.get()")
                }
                Laid::Text(s) => {
                    let bytes = [s.as_bytes(), b"\0"].concat();
                    w.line(format!(
                        "static C_{m}: {RT}::StaticString<{}> = {RT}::StaticString::new({}, {});",
                        bytes.len(),
                        byte_string(&bytes),
                        s.chars().count()
                    ));
                    format!("C_{m}.get()")
                }
                Laid::Function(function) => {
                    let callee = self.decl(function)?;
                    check_closure(decl, callee)?;
                    w.line(format!(
                        "static C_{m}: {RT}::StaticClosure = {RT}::StaticClosure::new({} as *const (), {});",
                        mangle(function),
                        callee.params.len()
                    ));
                    format!("C_{m}.get()")
                }
            };
            w.line("#[inline(always)]");
            w.open(format!("pub(crate) unsafe fn {m}() -> {t} {{"));
            w.line(value);
            w.close("}");
            w.line("");
            return Ok(());
        }
        if decl.result.is_scalar() {
            w.line(format!("static C_{m}: {RT}::LazyScalar<{t}> = {RT}::LazyScalar::new();"));
        } else {
            w.line(format!("static C_{m}: {RT}::LazyObj = {RT}::LazyObj::new();"));
        }
        w.open(format!("unsafe fn {m}__init() -> {t} {{"));
        let mut f = FnCtx::new(self, decl, false);
        f.block(w, block)?;
        w.close("}");
        w.line("#[inline]");
        w.open(format!("pub(crate) unsafe fn {m}() -> {t} {{"));
        w.line(format!("C_{m}.get({m}__init)"));
        w.close("}");
        w.line("");
        Ok(())
    }

    fn function(&self, w: &mut Writer, decl: &'a Declaration, m: &str, block: &'a Block) -> Result<(), CodegenError> {
        let params = rust_params(&decl.params);
        let array = takes_arg_array(decl);
        if array && params.len() != decl.params.len() {
            return Err(CodegenError::adapter(&decl.name, "boxed declaration with `void` parameters"));
        }
        let tail = has_self_tail_call(&decl.name, block);
        let ret = rust_type(decl.result);
        if array {
            w.open(format!("pub(crate) unsafe extern \"C\" fn {m}(args: *mut Obj) -> {ret} {{"));
            for (i, p) in params.iter().enumerate() {
                let kw = if tail { "let mut" } else { "let" };
                w.line(format!("{kw} x_{}: Obj = *args.add({i});", p.var));
            }
        } else {
            let sig: Vec<String> = params
                .iter()
                .map(|p| {
                    let kw = if tail { "mut " } else { "" };
                    format!("{kw}x_{}: {}", p.var, rust_type(p.ty))
                })
                .collect();
            w.open(format!("pub(crate) unsafe extern \"C\" fn {m}({}) -> {ret} {{", sig.join(", ")));
        }
        let mut f = FnCtx::new(self, decl, tail);
        if tail {
            w.open("'tail: loop {");
            f.block(w, block)?;
            w.close("}");
        } else {
            f.block(w, block)?;
        }
        w.close("}");
        w.line("");
        Ok(())
    }

    /// The Rust expression calling declaration `callee` with IR arguments `args`.
    pub fn call(
        &self,
        callee: &Declaration,
        args: &[Arg],
        arg: &dyn Fn(&Arg) -> String,
    ) -> Result<String, CodegenError> {
        if callee.params.len() != args.len() {
            return Err(CodegenError::internal(format!("{} applied to {} arguments", callee.name, args.len())));
        }
        let m = mangle(&callee.name);
        if takes_arg_array(callee) {
            let items: Vec<String> = args.iter().map(arg).collect();
            return Ok(format!("{m}([{}].as_mut_ptr())", items.join(", ")));
        }
        let items: Vec<String> =
            callee.params.iter().zip(args).filter(|(p, _)| p.ty != IrType::Void).map(|(_, a)| arg(a)).collect();
        Ok(format!("{m}({})", items.join(", ")))
    }
}

fn has_self_tail_call(name: &str, block: &Block) -> bool {
    fn visit(name: &str, block: &Block) -> bool {
        for (i, s) in block.stmts.iter().enumerate() {
            match s {
                Stmt::Join { body, .. } => {
                    if visit(name, body) {
                        return true;
                    }
                }
                Stmt::Let { var, expr: Expr::Fap { function, .. }, .. }
                    if function == name
                        && i + 1 == block.stmts.len()
                        && block.terminator == (Terminator::Ret { arg: Arg::Var(*var) }) =>
                {
                    return true;
                }
                _ => {}
            }
        }
        if let Terminator::Case { alts, .. } = &block.terminator {
            return alts.iter().any(|a| visit(name, a.body()));
        }
        false
    }
    visit(name, block)
}

struct FnCtx<'e, 'a> {
    e: &'e Emitter<'a>,
    decl: &'a Declaration,
    tail: bool,
    /// Parameters of each join point in scope.
    joins: HashMap<u32, &'a [Param]>,
    vars: HashMap<u32, IrType>,
    /// The number of object fields of each variable whose constructor is known, in the alternatives
    /// of a case on it.
    fields: HashMap<u32, u32>,
}

impl<'e, 'a> FnCtx<'e, 'a> {
    fn new(e: &'e Emitter<'a>, decl: &'a Declaration, tail: bool) -> Self {
        let vars = decl.params.iter().map(|p| (p.var, p.ty)).collect();
        FnCtx { e, decl, tail, joins: HashMap::new(), vars, fields: HashMap::new() }
    }

    fn arg(&self, a: &Arg) -> String {
        match a {
            Arg::Var(v) => format!("x_{v}"),
            Arg::Erased => format!("{RT}::lean_box(0)"),
        }
    }

    fn block(&mut self, w: &mut Writer, block: &'a Block) -> Result<(), CodegenError> {
        self.stmts(w, &block.stmts, &block.terminator)
    }

    fn stmts(&mut self, w: &mut Writer, stmts: &'a [Stmt], term: &'a Terminator) -> Result<(), CodegenError> {
        for (i, stmt) in stmts.iter().enumerate() {
            match stmt {
                Stmt::Join { id, params, body } => {
                    for p in params {
                        w.line(format!("let mut x_{}: {};", p.var, rust_type(p.ty)));
                        self.vars.insert(p.var, p.ty);
                    }
                    w.open(format!("'b{id}: {{"));
                    self.joins.insert(*id, params);
                    self.stmts(w, &stmts[i + 1..], term)?;
                    w.close("}");
                    self.joins.remove(id);
                    return self.block(w, body);
                }
                Stmt::Let { var, expr: Expr::Fap { function, args }, .. }
                    if self.tail
                        && *function == self.decl.name
                        && i + 1 == stmts.len()
                        && *term == (Terminator::Ret { arg: Arg::Var(*var) }) =>
                {
                    return self.tail_call(w, args);
                }
                Stmt::Let { var, ty, expr } => {
                    self.let_(w, *var, *ty, expr)?;
                    self.vars.insert(*var, *ty);
                }
                Stmt::Set { var, index, arg } => {
                    w.line(format!("{RT}::lean_ctor_set(x_{var}, {index}, {});", self.arg(arg)))
                }
                Stmt::SetTag { var, tag } => w.line(format!("{RT}::lean_ctor_set_tag(x_{var}, {tag});")),
                Stmt::Uset { var, index, value } => {
                    w.line(format!("{RT}::lean_ctor_set_usize(x_{var}, {index}, x_{value});"))
                }
                Stmt::Sset { var, index, offset, value, ty } => {
                    let setter = scalar_accessor(*ty, "set")?;
                    w.line(format!("{RT}::{setter}(x_{var}, {}, x_{value});", scalar_offset(*index, *offset)));
                }
                Stmt::Inc { var, count, persistent, .. } => {
                    if !persistent {
                        let f = match count {
                            1 => format!("lean_inc(x_{var})"),
                            _ => format!("lean_inc_n(x_{var}, {count})"),
                        };
                        w.line(format!("{RT}::{f};"));
                    }
                }
                Stmt::Dec { var, count, persistent, .. } => {
                    if *count != 1 {
                        return Err(CodegenError::adapter(&self.decl.name, "decrement by more than one"));
                    }
                    if !persistent {
                        match self.fields.get(var) {
                            Some(n) => w.line(format!("{RT}::lean_dec_ref_known(x_{var}, {n});")),
                            None => w.line(format!("{RT}::lean_dec(x_{var});")),
                        }
                    }
                }
                Stmt::Del { var } => w.line(format!("{RT}::lean_del_object(x_{var});")),
            }
        }
        self.terminator(w, term)
    }

    fn tail_call(&mut self, w: &mut Writer, args: &[Arg]) -> Result<(), CodegenError> {
        let params: Vec<&Param> = rust_params(&self.decl.params);
        let args: Vec<&Arg> =
            self.decl.params.iter().zip(args).filter(|(p, _)| p.ty != IrType::Void).map(|(_, a)| a).collect();
        // Evaluate every argument before assigning any parameter.
        for (i, (p, a)) in params.iter().zip(&args).enumerate() {
            w.line(format!("let t_{i}: {} = {};", rust_type(p.ty), self.arg(a)));
        }
        for (i, p) in params.iter().enumerate() {
            w.line(format!("x_{} = t_{i};", p.var));
        }
        w.line("continue 'tail;");
        Ok(())
    }

    fn let_(&mut self, w: &mut Writer, var: u32, ty: IrType, expr: &'a Expr) -> Result<(), CodegenError> {
        let t = rust_type(ty);
        let x = format!("x_{var}");
        match expr {
            Expr::Ctor { info, args } => {
                if info.is_scalar() {
                    w.line(format!("let {x}: Obj = {RT}::lean_box({});", info.tag));
                } else {
                    w.line(format!("let {x}: Obj = {};", alloc_ctor(info)));
                    for (i, a) in args.iter().enumerate() {
                        w.line(format!("{RT}::lean_ctor_set({x}, {i}, {});", self.arg(a)));
                    }
                }
            }
            Expr::Reset { fields, var: y } => {
                w.open(format!("let {x}: Obj = if {RT}::lean_is_exclusive(x_{y}) {{"));
                for i in 0..*fields {
                    w.line(format!("{RT}::lean_ctor_release(x_{y}, {i});"));
                }
                w.line(format!("x_{y}"));
                w.dedent();
                w.open("} else {");
                w.line(format!("{RT}::lean_dec_ref(x_{y});"));
                w.line(format!("{RT}::lean_box(0)"));
                w.close("};");
            }
            Expr::Reuse { var: y, info, update_header, args } => {
                w.open(format!("let {x}: Obj = if {RT}::lean_is_scalar(x_{y}) {{"));
                w.line(alloc_ctor(info));
                w.dedent();
                w.open("} else {");
                if *update_header {
                    w.line(format!("{RT}::lean_ctor_set_tag(x_{y}, {});", info.tag));
                }
                w.line(format!("x_{y}"));
                w.close("};");
                for (i, a) in args.iter().enumerate() {
                    w.line(format!("{RT}::lean_ctor_set({x}, {i}, {});", self.arg(a)));
                }
            }
            Expr::Proj { index, var: y } => w.line(format!("let {x}: Obj = {RT}::lean_ctor_get(x_{y}, {index});")),
            Expr::Uproj { index, var: y } => {
                w.line(format!("let {x}: usize = {RT}::lean_ctor_get_usize(x_{y}, {index});"))
            }
            Expr::Sproj { fields, offset, var: y } => {
                let getter = scalar_accessor(ty, "get")?;
                w.line(format!("let {x}: {t} = {RT}::{getter}(x_{y}, {});", scalar_offset(*fields, *offset)));
            }
            Expr::Fap { function, args } => {
                let callee = self.e.decl(function)?;
                let call = self.e.call(callee, args, &|a| self.arg(a))?;
                w.line(format!("let {x}: {t} = {call};"));
            }
            Expr::Pap { function, args } => {
                let callee = self.e.decl(function)?;
                check_closure(self.decl, callee)?;
                w.line(format!(
                    "let {x}: Obj = {RT}::lean_alloc_closure({} as *const (), {}, {});",
                    mangle(function),
                    callee.params.len(),
                    args.len()
                ));
                for (i, a) in args.iter().enumerate() {
                    w.line(format!("{RT}::lean_closure_set({x}, {i}, {});", self.arg(a)));
                }
            }
            Expr::Ap { var: f, args } => {
                let items: Vec<String> = args.iter().map(|a| self.arg(a)).collect();
                if args.len() <= 16 {
                    w.line(format!("let {x}: Obj = {RT}::lean_apply_{}(x_{f}, {});", args.len(), items.join(", ")));
                } else {
                    w.line(format!("let {x}: Obj = {RT}::lean_apply_m(x_{f}, &[{}]);", items.join(", ")));
                }
            }
            Expr::Box { ty: boxed, var: y } => {
                let e = match boxed {
                    IrType::Usize => format!("{RT}::lean_box_usize(x_{y})"),
                    IrType::Uint32 => format!("{RT}::lean_box_uint32(x_{y})"),
                    IrType::Uint64 => format!("{RT}::lean_box_uint64(x_{y})"),
                    IrType::Float => format!("{RT}::lean_box_float(x_{y})"),
                    IrType::Float32 => format!("{RT}::lean_box_float32(x_{y})"),
                    IrType::Uint8 | IrType::Uint16 => format!("{RT}::lean_box(x_{y} as usize)"),
                    other => {
                        return Err(CodegenError::adapter(
                            &self.decl.name,
                            format!("box of non-scalar type {}", other.name()),
                        ));
                    }
                };
                w.line(format!("let {x}: Obj = {e};"));
            }
            Expr::Unbox { var: y } => {
                let e = match ty {
                    IrType::Usize => format!("{RT}::lean_unbox_usize(x_{y})"),
                    IrType::Uint32 => format!("{RT}::lean_unbox_uint32(x_{y})"),
                    IrType::Uint64 => format!("{RT}::lean_unbox_uint64(x_{y})"),
                    IrType::Float => format!("{RT}::lean_unbox_float(x_{y})"),
                    IrType::Float32 => format!("{RT}::lean_unbox_float32(x_{y})"),
                    IrType::Uint8 | IrType::Uint16 => format!("{RT}::lean_unbox(x_{y}) as {t}"),
                    other => {
                        return Err(CodegenError::adapter(
                            &self.decl.name,
                            format!("unbox into non-scalar type {}", other.name()),
                        ));
                    }
                };
                w.line(format!("let {x}: {t} = {e};"));
            }
            Expr::Lit(Literal::Num(n)) => {
                if ty.is_scalar() {
                    let suffix = rust_type(ty);
                    if ty == IrType::Float || ty == IrType::Float32 {
                        return Err(CodegenError::adapter(&self.decl.name, "numeric literal of floating-point type"));
                    }
                    w.line(format!("let {x}: {t} = {n}{suffix};"));
                } else {
                    let small = n.len() < 10 || n.parse::<u64>().is_ok_and(|v| v < (1u64 << 32));
                    if small {
                        w.line(format!("let {x}: Obj = {RT}::nat::lean_usize_to_nat({n});"));
                    } else {
                        w.line(format!("let {x}: Obj = {RT}::nat::lean_cstr_to_nat({});", string(n)));
                    }
                }
            }
            Expr::Lit(Literal::Str(s)) => {
                w.line(format!(
                    "let {x}: Obj = {RT}::lean_mk_string_unchecked({}, {});",
                    byte_string(s.as_bytes()),
                    s.chars().count()
                ));
            }
            Expr::IsShared { var: y } => {
                w.line(format!("let {x}: u8 = (!{RT}::lean_is_exclusive(x_{y})) as u8;"));
            }
        }
        Ok(())
    }

    fn terminator(&mut self, w: &mut Writer, term: &'a Terminator) -> Result<(), CodegenError> {
        match term {
            Terminator::Ret { arg } => {
                let _ = self.decl;
                w.line(format!("return {};", self.arg(arg)));
            }
            Terminator::Jmp { id, args } => {
                let params = self.joins.get(id).copied().ok_or_else(|| {
                    CodegenError::internal(format!("jump to block_{id} outside its scope in {}", self.decl.name))
                })?;
                for (p, a) in params.iter().zip(args) {
                    w.line(format!("x_{} = {};", p.var, self.arg(a)));
                }
                w.line(format!("break 'b{id};"));
            }
            Terminator::Unreachable => w.line(format!("{RT}::lean_internal_panic_unreachable();")),
            Terminator::Case { var, alts, .. } => {
                let var_ty = self.vars.get(var).copied().ok_or_else(|| {
                    CodegenError::internal(format!("case on unknown variable x_{var} in {}", self.decl.name))
                })?;
                let scrutinee =
                    if var_ty.is_scalar() { format!("x_{var}") } else { format!("{RT}::lean_obj_tag(x_{var})") };
                w.open(format!("match {scrutinee} {{"));
                // As Lean's emitter does, the last alternative covers every remaining tag when no
                // default alternative is present.
                let last = alts.len() - 1;
                for (i, alt) in alts.iter().enumerate() {
                    let pattern = match alt {
                        Alt::Ctor { info, .. } if i != last => info.tag.to_string(),
                        _ => "_".to_owned(),
                    };
                    w.open(format!("{pattern} => {{"));
                    let saved = (self.vars.clone(), self.fields.clone());
                    if let Alt::Ctor { info, .. } = alt
                        && !var_ty.is_scalar()
                        && !info.is_scalar()
                    {
                        self.fields.insert(*var, info.size);
                    }
                    self.block(w, alt.body())?;
                    (self.vars, self.fields) = saved;
                    w.close("}");
                }
                w.close("}");
            }
        }
        Ok(())
    }
}

fn alloc_ctor(info: &CtorInfo) -> String {
    format!("{RT}::lean_alloc_ctor({}, {}, {})", info.tag, info.size, word_offset(info.usize, info.ssize))
}

fn scalar_offset(fields: u32, offset: u32) -> String {
    word_offset(fields, offset)
}

fn scalar_accessor(ty: IrType, op: &str) -> Result<String, CodegenError> {
    let kind = match ty {
        IrType::Uint8 => "uint8",
        IrType::Uint16 => "uint16",
        IrType::Uint32 => "uint32",
        IrType::Uint64 => "uint64",
        IrType::Float => "float",
        IrType::Float32 => "float32",
        other => {
            return Err(CodegenError::internal(format!("scalar field access at type {}", other.name())));
        }
    };
    Ok(format!("lean_ctor_{op}_{kind}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The lines of the function of one parameter `x_1` with the body `block` that hold `what`.
    fn lines_with(what: &str, block: Block) -> Vec<String> {
        let param = Param { var: 1, ty: IrType::Tobject, borrow: false };
        let (name, module, result) = ("f".to_owned(), "M".to_owned(), IrType::Tagged);
        let decl =
            Declaration { name, module, origin: None, params: vec![param], result, body: Body::Function { block } };
        let (externs, sources) = (ExternPlan::default(), SourceIndex::new(&[], ""));
        let e = Emitter { decls: HashMap::new(), externs: &externs, sources: &sources, init_values: HashMap::new() };
        let mut w = Writer::new();
        e.declaration(&mut w, &decl).expect("a valid declaration");
        w.finish().lines().filter(|l| l.contains(what)).map(|l| l.trim().to_owned()).collect()
    }

    /// TEST0444: references are counted with a check for a scalar also where Lean's compiler knows an
    /// object, since a boxed number is a scalar here wherever it can be
    #[test]
    fn test0444_references_are_counted_with_a_check_for_a_scalar() {
        let inc = |count| Stmt::Inc { var: 1, count, checked: false, persistent: false };
        let dec = Stmt::Dec { var: 1, count: 1, checked: false, persistent: false };
        let block = Block { stmts: vec![inc(1), inc(3), dec], terminator: Terminator::Ret { arg: Arg::Erased } };
        let expected =
            ["rt::lean_inc(x_1);", "rt::lean_inc_n(x_1, 3);", "rt::lean_dec(x_1);", "return rt::lean_box(0);"];
        assert_eq!(lines_with("rt::lean_", block), expected);
    }

    /// TEST0438: in the alternative of a constructor its object is freed with that constructor's
    /// fields, and elsewhere as any object
    #[test]
    fn test0438_an_object_is_freed_with_the_fields_of_its_constructor() {
        let ctor = |tag, size| CtorInfo { name: format!("c{tag}"), tag, size, usize: 1, ssize: 0 };
        let free = || Block {
            stmts: vec![Stmt::Dec { var: 1, count: 1, checked: true, persistent: false }],
            terminator: Terminator::Ret { arg: Arg::Erased },
        };
        let case = |alts| Terminator::Case { type_name: "T".into(), var: 1, var_ty: IrType::Tobject, alts };
        let inner = Block { stmts: vec![], terminator: case(vec![Alt::Default { body: free() }]) };
        let block = Block {
            stmts: vec![],
            terminator: case(vec![
                Alt::Ctor { info: ctor(0, 2), body: free() },
                Alt::Ctor { info: ctor(1, 0), body: free() },
                Alt::Ctor { info: CtorInfo { usize: 0, ..ctor(2, 0) }, body: free() },
                Alt::Default { body: free() },
            ]),
        };
        // The second has a scalar field only, the third is a scalar itself.
        let known = |n| format!("rt::lean_dec_ref_known(x_1, {n});");
        let any = "rt::lean_dec(x_1);".to_owned();
        assert_eq!(lines_with("lean_dec", block), [known(2), known(0), any.clone(), any.clone()]);
        assert_eq!(lines_with("lean_dec", inner), [any]);
    }
}
