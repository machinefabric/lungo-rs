//! Constants that need no evaluation.
//!
//! A declaration without parameters is a constant, evaluated on first use. Most are a string, a
//! small number or a function as a value, whose object can be laid out when the program is compiled.

use lungo_bir::{Arg, Block, Expr, IrType, Literal, Stmt, Terminator};

/// A constant to lay out in the program.
#[derive(Debug, PartialEq)]
pub enum Laid<'a> {
    /// A number of a fixed width, in decimal.
    Number(&'a str),
    /// A small natural number or a constructor without fields, as the scalar it is on every platform.
    Scalar(u32),
    /// A `UInt32` as an object: a scalar only where a pointer has room for it.
    Uint32(u32),
    Text(&'a str),
    /// A declaration as a closure that fixes no argument.
    Function(&'a str),
}

/// What the body `block` of a constant lays out, or `None` if it is to be evaluated.
pub fn laid_out(block: &Block) -> Option<Laid<'_>> {
    let Terminator::Ret { arg: Arg::Var(result) } = block.terminator else { return None };
    // The largest scalar where a pointer has 32 bits.
    let small = |n: &str| n.parse::<u32>().ok().filter(|n| *n <= u32::MAX >> 1);
    match block.stmts.as_slice() {
        [Stmt::Let { var, ty, expr }] if *var == result => match expr {
            Expr::Lit(Literal::Str(s)) => Some(Laid::Text(s)),
            Expr::Lit(Literal::Num(_)) if matches!(ty, IrType::Float | IrType::Float32) => None,
            Expr::Lit(Literal::Num(n)) if ty.is_scalar() && n.parse::<u64>().is_ok() => Some(Laid::Number(n)),
            Expr::Lit(Literal::Num(n)) => small(n).map(Laid::Scalar),
            Expr::Ctor { info, .. } if info.is_scalar() => Some(Laid::Scalar(info.tag)),
            Expr::Pap { function, args } if args.is_empty() => Some(Laid::Function(function)),
            _ => None,
        },
        [
            Stmt::Let { var: number, expr: Expr::Lit(Literal::Num(n)), .. },
            Stmt::Let { var, expr: Expr::Box { ty, var: boxed }, .. },
        ] if *var == result && boxed == number => match ty {
            IrType::Uint8 | IrType::Uint16 => small(n).map(Laid::Scalar),
            IrType::Uint32 => n.parse().ok().map(Laid::Uint32),
            _ => None,
        },
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use lungo_bir::CtorInfo;

    fn lets(stmts: Vec<(IrType, Expr)>) -> Block {
        let last = stmts.len() as u32;
        let stmts = stmts.into_iter().zip(1..).map(|((ty, expr), var)| Stmt::Let { var, ty, expr }).collect();
        Block { stmts, terminator: Terminator::Ret { arg: Arg::Var(last) } }
    }

    fn number(n: &str) -> Expr {
        Expr::Lit(Literal::Num(n.into()))
    }

    /// TEST0436: constants whose value is the same on every platform are laid out, others evaluated
    #[test]
    fn test0436_constants_with_a_known_value_are_laid_out() {
        use IrType::*;
        let info = |size| CtorInfo { name: "c".into(), tag: 3, size, usize: 0, ssize: 0 };
        let boxed = |ty, n: &str| lets(vec![(ty, number(n)), (Tobject, Expr::Box { ty, var: 1 })]);
        let pap = |args| lets(vec![(Object, Expr::Pap { function: "f".into(), args })]);
        for (block, want) in [
            (lets(vec![(Object, Expr::Lit(Literal::Str("é".into())))]), Some(Laid::Text("é"))),
            (lets(vec![(Uint64, number("18446744073709551615"))]), Some(Laid::Number("18446744073709551615"))),
            (lets(vec![(Tobject, number("2147483647"))]), Some(Laid::Scalar(2147483647))),
            // Beyond a scalar of 32 bits.
            (lets(vec![(Tobject, number("2147483648"))]), None),
            (lets(vec![(Float, number("1"))]), None),
            (lets(vec![(Tagged, Expr::Ctor { info: info(0), args: vec![] })]), Some(Laid::Scalar(3))),
            (lets(vec![(Object, Expr::Ctor { info: info(1), args: vec![Arg::Erased] })]), None),
            (pap(vec![]), Some(Laid::Function("f"))),
            (pap(vec![Arg::Erased]), None),
            (boxed(Uint8, "255"), Some(Laid::Scalar(255))),
            (boxed(Uint32, "4294967295"), Some(Laid::Uint32(4294967295))),
            (boxed(Uint64, "1"), None),
            (lets(vec![(Object, Expr::Fap { function: "f".into(), args: vec![] })]), None),
        ] {
            assert_eq!(laid_out(&block), want, "{block:?}");
        }
        // A value computed beside the one returned.
        let mut block = lets(vec![(Uint8, number("1")), (Uint8, number("2"))]);
        block.terminator = Terminator::Ret { arg: Arg::Var(1) };
        assert_eq!(laid_out(&block), None);
    }
}
