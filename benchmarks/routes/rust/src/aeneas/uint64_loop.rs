//! xorshift64* and a rotate-multiply mix.

pub fn run(n: u64) -> u64 {
    let mut s = 88172645463325252u64;
    let mut h = 14695981039346656037u64;
    let mut left = n;
    while left > 0 {
        left -= 1;
        s = s ^ (s >> 12);
        s = s ^ (s << 25);
        s = s ^ (s >> 27);
        h = (h ^ s.wrapping_mul(2685821657736338717)).wrapping_mul(1099511628211);
        h = (h << 23) | (h >> 41);
    }
    h
}
