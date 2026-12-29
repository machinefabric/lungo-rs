//! Many short-lived complete trees beside one that lives throughout.

pub enum Tree {
    Leaf(u64),
    Node(Box<Tree>, Box<Tree>),
}

fn make(seed: u64, depth: u32) -> Tree {
    if depth == 0 {
        Tree::Leaf(seed)
    } else {
        let left = make(seed.wrapping_mul(2), depth - 1);
        let right = make(seed.wrapping_mul(2).wrapping_add(1), depth - 1);
        Tree::Node(Box::new(left), Box::new(right))
    }
}

fn check(tree: &Tree) -> u64 {
    match tree {
        Tree::Leaf(value) => *value,
        Tree::Node(left, right) => check(left).wrapping_mul(31) ^ check(right).wrapping_add(0x9E3779B97F4A7C15),
    }
}

fn rounds(depth: u32, count: u64) -> u64 {
    let mut acc = 0u64;
    let mut k = count;
    while k > 0 {
        k -= 1;
        let tree = make(k, depth);
        acc = acc.wrapping_mul(17).wrapping_add(check(&tree));
    }
    acc
}

pub fn run(n: u32) -> (Vec<u64>, u64) {
    let long = make(1, n);
    let mut totals = Vec::new();
    let mut depth = 0u32;
    while depth <= n {
        totals.push(rounds(depth, 1u64 << (n - depth + 3)));
        depth += 4;
    }
    (totals, check(&long))
}
