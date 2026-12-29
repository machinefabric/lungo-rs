//! The red-black map with old versions kept: nodes are shared, and an insertion copies its path.

use std::rc::Rc;

#[derive(Clone, Copy)]
pub enum Color {
    Red,
    Black,
}

pub enum Tree {
    Leaf,
    Node(Color, Rc<Tree>, u64, bool, Rc<Tree>),
}

pub enum List {
    Nil,
    Cons(Rc<Tree>, Box<List>),
}

use Color::{Black, Red};
use Tree::{Leaf, Node};

fn node(color: Color, left: Rc<Tree>, key: u64, value: bool, right: Rc<Tree>) -> Rc<Tree> {
    Rc::new(Node(color, left, key, value, right))
}

fn is_red(tree: &Tree) -> bool {
    match tree {
        Node(Red, _, _, _, _) => true,
        _ => false,
    }
}

fn balance1(kv: u64, vv: bool, t: &Rc<Tree>, n: &Rc<Tree>) -> Rc<Tree> {
    match &**n {
        Leaf => n.clone(),
        Node(_, l, ky, vy, r) => match (&**l, &**r) {
            (Node(Red, ll, kx, vx, lr), _) => node(
                Red,
                node(Black, ll.clone(), *kx, *vx, lr.clone()),
                *ky,
                *vy,
                node(Black, r.clone(), kv, vv, t.clone()),
            ),
            (_, Node(Red, rl, kx, vx, rr)) => node(
                Red,
                node(Black, l.clone(), *ky, *vy, rl.clone()),
                *kx,
                *vx,
                node(Black, rr.clone(), kv, vv, t.clone()),
            ),
            _ => node(Black, node(Red, l.clone(), *ky, *vy, r.clone()), kv, vv, t.clone()),
        },
    }
}

fn balance2(t: &Rc<Tree>, kv: u64, vv: bool, n: &Rc<Tree>) -> Rc<Tree> {
    match &**n {
        Leaf => n.clone(),
        Node(_, l, ky, vy, r) => match (&**l, &**r) {
            (Node(Red, ll, kx, vx, lr), _) => node(
                Red,
                node(Black, t.clone(), kv, vv, ll.clone()),
                *kx,
                *vx,
                node(Black, lr.clone(), *ky, *vy, r.clone()),
            ),
            (_, Node(Red, rl, kx, vx, rr)) => node(
                Red,
                node(Black, t.clone(), kv, vv, l.clone()),
                *ky,
                *vy,
                node(Black, rl.clone(), *kx, *vx, rr.clone()),
            ),
            _ => node(Black, t.clone(), kv, vv, node(Red, l.clone(), *ky, *vy, r.clone())),
        },
    }
}

fn ins(tree: &Rc<Tree>, kx: u64, vx: bool) -> Rc<Tree> {
    match &**tree {
        Leaf => node(Red, tree.clone(), kx, vx, tree.clone()),
        Node(color, a, ky, vy, b) => {
            let black = match color {
                Black => true,
                Red => false,
            };
            if kx < *ky {
                let new = ins(a, kx, vx);
                if black && is_red(a) { balance1(*ky, *vy, b, &new) } else { node(*color, new, *ky, *vy, b.clone()) }
            } else if *ky < kx {
                let new = ins(b, kx, vx);
                if black && is_red(b) { balance2(a, *ky, *vy, &new) } else { node(*color, a.clone(), *ky, *vy, new) }
            } else {
                node(*color, a.clone(), kx, vx, b.clone())
            }
        }
    }
}

fn insert(tree: &Rc<Tree>, key: u64, value: bool) -> Rc<Tree> {
    let new = ins(tree, key, value);
    if is_red(tree) {
        match &*new {
            Node(_, l, k, v, r) => node(Black, l.clone(), *k, *v, r.clone()),
            Leaf => new.clone(),
        }
    } else {
        new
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

fn leftmost(tree: &Tree, key: u64) -> u64 {
    match tree {
        Leaf => key,
        Node(_, l, k, _, _) => leftmost(l, *k),
    }
}

/// Lets a list go one element after the other.
fn release(list: List) {
    match list {
        List::Nil => (),
        List::Cons(_, more) => release(*more),
    }
}

pub fn run(n: u64) -> (u64, u64, u64) {
    let mut tree = Rc::new(Leaf);
    let mut kept = List::Nil;
    let mut i = n;
    while i > 0 {
        i -= 1;
        tree = insert(&tree, (i * 7919 + 13) % 1000003, i % 10 == 0);
        if i % 5 == 0 {
            kept = List::Cons(tree.clone(), Box::new(kept));
        }
    }
    kept = List::Cons(tree.clone(), Box::new(kept));
    let (mut length, mut firsts) = (0u64, 0u64);
    let mut rest = &kept;
    while let List::Cons(tree, more) = rest {
        length += 1;
        firsts = (firsts * 31 + leftmost(tree, 0)) % 1000000007;
        rest = &**more;
    }
    let last = hash(&tree, 0);
    release(kept);
    (length, last, firsts)
}
