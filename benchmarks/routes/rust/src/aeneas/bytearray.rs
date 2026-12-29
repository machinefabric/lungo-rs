//! A buffer filled byte by byte, changed in place, and hashed.

pub fn run(n: usize) -> (usize, u64) {
    let mut b: Vec<u8> = Vec::with_capacity(n);
    let mut s = 1u64;
    let mut i = 0;
    while i < n {
        b.push((s >> 56) as u8);
        s = s.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        i += 1;
    }
    while i > 0 {
        i -= 1;
        b[i] = b[i] ^ (i as u8);
    }
    let mut h = 14695981039346656037u64;
    while i < b.len() {
        h = (h ^ (b[i] as u64)).wrapping_mul(1099511628211);
        i += 1;
    }
    (b.len(), h)
}
