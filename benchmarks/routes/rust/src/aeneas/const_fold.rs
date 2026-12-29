//! Constant folding: a tree built, reassociated and folded by value.

#![allow(dead_code)] // The number of a variable is never read, here as in the Lean program.

pub enum Expr {
    Var(u64),
    Val(u64),
    Add(Box<Expr>, Box<Expr>),
    Mul(Box<Expr>, Box<Expr>),
}

use Expr::{Add, Mul, Val, Var};

fn mk(n: u32, v: u64) -> Expr {
    if n == 0 {
        if v == 0 { Var(1) } else { Val(v) }
    } else {
        let left = mk(n - 1, v + 1);
        let right = mk(n - 1, if v == 0 { 0 } else { v - 1 });
        Add(Box::new(left), Box::new(right))
    }
}

fn append_add(a: Expr, c: Expr) -> Expr {
    match a {
        Add(a, b) => Add(a, Box::new(append_add(*b, c))),
        a => Add(Box::new(a), Box::new(c)),
    }
}

fn append_mul(a: Expr, c: Expr) -> Expr {
    match a {
        Mul(a, b) => Mul(a, Box::new(append_mul(*b, c))),
        a => Mul(Box::new(a), Box::new(c)),
    }
}

fn reassoc(e: Expr) -> Expr {
    match e {
        Add(a, b) => {
            let a = reassoc(*a);
            append_add(a, reassoc(*b))
        }
        Mul(a, b) => {
            let a = reassoc(*a);
            append_mul(a, reassoc(*b))
        }
        e => e,
    }
}

fn fold(e: Expr) -> Expr {
    match e {
        Add(a, b) => {
            let a = fold(*a);
            let b = fold(*b);
            match (a, b) {
                (Val(x), Val(y)) => Val(x + y),
                (Val(x), Add(e, f)) => match (*e, *f) {
                    (e, Val(y)) => Add(Box::new(Val(x + y)), Box::new(e)),
                    (Val(y), f) => Add(Box::new(Val(x + y)), Box::new(f)),
                    (e, f) => Add(Box::new(Val(x)), Box::new(Add(Box::new(e), Box::new(f)))),
                },
                (a, b) => Add(Box::new(a), Box::new(b)),
            }
        }
        Mul(a, b) => {
            let a = fold(*a);
            let b = fold(*b);
            match (a, b) {
                (Val(x), Val(y)) => Val(x * y),
                (Val(x), Mul(e, f)) => match (*e, *f) {
                    (e, Val(y)) => Mul(Box::new(Val(x * y)), Box::new(e)),
                    (Val(y), f) => Mul(Box::new(Val(x * y)), Box::new(f)),
                    (e, f) => Mul(Box::new(Val(x)), Box::new(Mul(Box::new(e), Box::new(f)))),
                },
                (a, b) => Mul(Box::new(a), Box::new(b)),
            }
        }
        e => e,
    }
}

fn eval(e: &Expr) -> u64 {
    match e {
        Var(_) => 0,
        Val(v) => *v,
        Add(a, b) => eval(a) + eval(b),
        Mul(a, b) => eval(a) * eval(b),
    }
}

pub fn run(n: u32) -> (u64, u64) {
    let e = mk(n, 1);
    let before = eval(&e);
    let after = eval(&fold(reassoc(e)));
    (before, after)
}
