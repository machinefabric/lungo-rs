//! The red-black map of the Lean program, its nodes taken apart and put together by value.

pub enum Color {
    Red,
    Black,
}

pub enum Tree {
    Leaf,
    Node(Color, Box<Tree>, u64, bool, Box<Tree>),
}

use Color::{Black, Red};
use Tree::{Leaf, Node};

fn node(color: Color, left: Tree, key: u64, value: bool, right: Tree) -> Tree {
    Node(color, Box::new(left), key, value, Box::new(right))
}

fn is_red(tree: &Tree) -> bool {
    match tree {
        Node(Red, _, _, _, _) => true,
        _ => false,
    }
}

/// `n` is the new left child of `kv`, `t` the right one.
fn balance1(kv: u64, vv: bool, t: Tree, n: Tree) -> Tree {
    match n {
        Leaf => Leaf,
        Node(_, l, ky, vy, r) => match *l {
            Node(Red, ll, kx, vx, lr) => node(Red, Node(Black, ll, kx, vx, lr), ky, vy, node(Black, *r, kv, vv, t)),
            l => match *r {
                Node(Red, rl, kx, vx, rr) => {
                    node(Red, node(Black, l, ky, vy, *rl), kx, vx, node(Black, *rr, kv, vv, t))
                }
                r => node(Black, node(Red, l, ky, vy, r), kv, vv, t),
            },
        },
    }
}

/// `t` is the left child of `kv`, `n` the new right one.
fn balance2(t: Tree, kv: u64, vv: bool, n: Tree) -> Tree {
    match n {
        Leaf => Leaf,
        Node(_, l, ky, vy, r) => match *l {
            Node(Red, ll, kx, vx, lr) => node(Red, node(Black, t, kv, vv, *ll), kx, vx, node(Black, *lr, ky, vy, *r)),
            l => match *r {
                Node(Red, rl, kx, vx, rr) => node(Red, node(Black, t, kv, vv, l), ky, vy, Node(Black, rl, kx, vx, rr)),
                r => node(Black, t, kv, vv, node(Red, l, ky, vy, r)),
            },
        },
    }
}

fn ins(tree: Tree, kx: u64, vx: bool) -> Tree {
    match tree {
        Leaf => node(Red, Leaf, kx, vx, Leaf),
        Node(Red, a, ky, vy, b) => {
            if kx < ky {
                Node(Red, Box::new(ins(*a, kx, vx)), ky, vy, b)
            } else if ky < kx {
                Node(Red, a, ky, vy, Box::new(ins(*b, kx, vx)))
            } else {
                Node(Red, a, kx, vx, b)
            }
        }
        Node(Black, a, ky, vy, b) => {
            if kx < ky {
                if is_red(&a) {
                    balance1(ky, vy, *b, ins(*a, kx, vx))
                } else {
                    Node(Black, Box::new(ins(*a, kx, vx)), ky, vy, b)
                }
            } else if ky < kx {
                if is_red(&b) {
                    balance2(*a, ky, vy, ins(*b, kx, vx))
                } else {
                    Node(Black, a, ky, vy, Box::new(ins(*b, kx, vx)))
                }
            } else {
                Node(Black, a, kx, vx, b)
            }
        }
    }
}

fn set_black(tree: Tree) -> Tree {
    match tree {
        Node(_, l, k, v, r) => Node(Black, l, k, v, r),
        Leaf => Leaf,
    }
}

fn insert(tree: Tree, key: u64, value: bool) -> Tree {
    if is_red(&tree) { set_black(ins(tree, key, value)) } else { ins(tree, key, value) }
}

fn count(tree: &Tree, acc: u64) -> u64 {
    match tree {
        Leaf => acc,
        Node(_, l, _, v, r) => {
            let one = if *v { 1 } else { 0 };
            let acc = count(l, acc) + one;
            count(r, acc)
        }
    }
}

fn hash(tree: &Tree, acc: u64) -> u64 {
    match tree {
        Leaf => acc,
        Node(_, l, k, _, r) => {
            let acc = hash(l, acc);
            hash(r, (acc * 31 + *k) % 1000000007)
        }
    }
}

pub fn run(n: u64) -> (u64, u64) {
    let mut tree = Leaf;
    let mut i = n;
    while i > 0 {
        i -= 1;
        tree = insert(tree, (i * 7919 + 13) % 1000003, i % 10 == 0);
    }
    (count(&tree, 0), hash(&tree, 0))
}
