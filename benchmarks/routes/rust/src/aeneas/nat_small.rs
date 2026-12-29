//! The Collatz steps of every number up to a bound.

fn steps(mut n: u64) -> u64 {
    let mut acc = 0;
    while n > 1 {
        if n % 2 == 0 {
            n = n / 2;
        } else {
            n = 3 * n + 1;
        }
        acc += 1;
    }
    acc
}

pub fn run(n: u64) -> u64 {
    let mut acc = 0;
    let mut i = n;
    while i > 0 {
        acc += steps(i);
        i -= 1;
    }
    acc
}
