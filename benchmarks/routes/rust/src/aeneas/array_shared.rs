//! A vector somebody else still holds: every version changed is a copy.

pub fn run(n: usize) -> u64 {
    let mut base: Vec<u64> = Vec::with_capacity(1000);
    let mut k = 0u64;
    while k < 1000 {
        base.push(k);
        k += 1;
    }
    let mut acc = 1u64;
    let mut left = n;
    while left > 0 {
        left -= 1;
        let i = left % 1000;
        let mut changed = base.clone();
        changed[i] = acc % 1000;
        acc = (acc * 31 + changed[i] + changed[(i + 1) % 1000] + base[i]) % 1000000007;
    }
    acc
}
