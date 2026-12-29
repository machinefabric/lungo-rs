//! A table of functions, chains composed from it, and calls of them.

fn table(k: u64) -> Vec<Box<dyn Fn(u64) -> u64>> {
    let mut fs: Vec<Box<dyn Fn(u64) -> u64>> = Vec::new();
    let mut i = 0u64;
    while i < 16 {
        let c = i + k;
        if i % 4 == 0 {
            fs.push(Box::new(move |x| x.wrapping_add(c)));
        } else if i % 4 == 1 {
            fs.push(Box::new(move |x| x.wrapping_mul(c.wrapping_mul(2).wrapping_add(1))));
        } else if i % 4 == 2 {
            fs.push(Box::new(move |x| x ^ (c << 7)));
        } else {
            fs.push(Box::new(move |x| (x >> 3).wrapping_add(c)));
        }
        i += 1;
    }
    fs
}

fn compose(fs: Vec<Box<dyn Fn(u64) -> u64>>) -> Box<dyn Fn(u64) -> u64> {
    let mut all: Box<dyn Fn(u64) -> u64> = Box::new(|x| x);
    for g in fs {
        let f = all;
        all = Box::new(move |x| g(f(x)));
    }
    all
}

pub fn run(n: u64) -> u64 {
    let mut x = 1u64;
    let mut left = n;
    while left > 0 {
        left -= 1;
        x = compose(table(left))(x);
    }
    x
}
