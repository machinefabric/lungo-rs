//! Symbolic derivatives. A derivative holds parts of what it was made from, so expressions are shared.

use std::rc::Rc;

pub enum Expr {
    Val(i64),
    Var(u32),
    Add(Rc<Expr>, Rc<Expr>),
    Mul(Rc<Expr>, Rc<Expr>),
    Pow(Rc<Expr>, Rc<Expr>),
    Ln(Rc<Expr>),
}

use Expr::{Add, Ln, Mul, Pow, Val, Var};

fn val(n: i64) -> Rc<Expr> {
    Rc::new(Val(n))
}

fn pown(n: i64, a: i64) -> i64 {
    let mut acc = 1;
    let mut left = n;
    while left > 0 {
        acc = acc * a;
        left -= 1;
    }
    acc
}

fn add(f: &Rc<Expr>, g: &Rc<Expr>) -> Rc<Expr> {
    match (&**f, &**g) {
        (Val(n), Val(m)) => val(*n + *m),
        (Val(0), _) => g.clone(),
        (_, Val(0)) => f.clone(),
        (_, Val(_)) => add(g, f),
        (Val(n), Add(a, b)) => match &**a {
            Val(m) => add(&val(*n + *m), b),
            _ => Rc::new(Add(f.clone(), g.clone())),
        },
        (Add(a, b), Add(c, d)) => match &**c {
            Val(_) => add(c, &add(f, d)),
            _ => add(a, &add(b, g)),
        },
        (_, Add(c, d)) => match &**c {
            Val(_) => add(c, &add(f, d)),
            _ => Rc::new(Add(f.clone(), g.clone())),
        },
        (Add(a, b), _) => add(a, &add(b, g)),
        _ => Rc::new(Add(f.clone(), g.clone())),
    }
}

fn mul(f: &Rc<Expr>, g: &Rc<Expr>) -> Rc<Expr> {
    match (&**f, &**g) {
        (Val(n), Val(m)) => val(*n * *m),
        (Val(0), _) => val(0),
        (_, Val(0)) => val(0),
        (Val(1), _) => g.clone(),
        (_, Val(1)) => f.clone(),
        (_, Val(_)) => mul(g, f),
        (Val(n), Mul(a, b)) => match &**a {
            Val(m) => mul(&val(*n * *m), b),
            _ => Rc::new(Mul(f.clone(), g.clone())),
        },
        (Mul(a, b), Mul(c, d)) => match &**c {
            Val(_) => mul(c, &mul(f, d)),
            _ => mul(a, &mul(b, g)),
        },
        (_, Mul(c, d)) => match &**c {
            Val(_) => mul(c, &mul(f, d)),
            _ => Rc::new(Mul(f.clone(), g.clone())),
        },
        (Mul(a, b), _) => mul(a, &mul(b, g)),
        _ => Rc::new(Mul(f.clone(), g.clone())),
    }
}

fn pow(f: &Rc<Expr>, g: &Rc<Expr>) -> Rc<Expr> {
    match (&**f, &**g) {
        (Val(m), Val(n)) => val(pown(*n, *m)),
        (_, Val(0)) => val(1),
        (_, Val(1)) => f.clone(),
        (Val(0), _) => val(0),
        _ => Rc::new(Pow(f.clone(), g.clone())),
    }
}

fn ln(f: &Rc<Expr>) -> Rc<Expr> {
    match &**f {
        Val(1) => val(0),
        _ => Rc::new(Ln(f.clone())),
    }
}

fn d(x: u32, e: &Rc<Expr>) -> Rc<Expr> {
    match &**e {
        Val(_) => val(0),
        Var(y) => val(if x == *y { 1 } else { 0 }),
        Add(f, g) => add(&d(x, f), &d(x, g)),
        Mul(f, g) => add(&mul(f, &d(x, g)), &mul(g, &d(x, f))),
        Pow(f, g) => {
            let left = mul(&mul(g, &d(x, f)), &pow(f, &val(-1)));
            let right = mul(&ln(f), &d(x, g));
            mul(&pow(f, g), &add(&left, &right))
        }
        Ln(f) => mul(&d(x, f), &pow(f, &val(-1))),
    }
}

fn count(e: &Expr) -> u64 {
    match e {
        Val(_) => 1,
        Var(_) => 1,
        Add(f, g) => count(f) + count(g),
        Mul(f, g) => count(f) + count(g),
        Pow(f, g) => count(f) + count(g),
        Ln(f) => count(f),
    }
}

/// The sizes of the first `n` derivatives of `x ^ x`, the first one first.
pub fn run(n: u32) -> Vec<u64> {
    let x = Rc::new(Var(0));
    let mut f = Rc::new(Pow(x.clone(), x));
    let mut sizes = Vec::new();
    let mut left = n;
    while left > 0 {
        f = d(0, &f);
        sizes.push(count(&f));
        left -= 1;
    }
    sizes
}
