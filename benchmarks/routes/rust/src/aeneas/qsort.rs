//! A vector sorted in place.

fn fill(n: usize) -> Vec<u32> {
    let mut a = Vec::with_capacity(n);
    let mut s = 42u32;
    let mut i = 0;
    while i < n {
        a.push(s);
        s = s.wrapping_mul(1664525).wrapping_add(1013904223);
        i += 1;
    }
    a
}

fn swap(a: &mut Vec<u32>, i: usize, j: usize) {
    let x = a[i];
    a[i] = a[j];
    a[j] = x;
}

fn partition(a: &mut Vec<u32>, lo: usize, hi: usize) -> usize {
    let pivot = a[hi];
    let mut i = lo;
    let mut j = lo;
    while j < hi {
        if a[j] < pivot {
            swap(a, i, j);
            i += 1;
        }
        j += 1;
    }
    swap(a, i, hi);
    i
}

fn sort(a: &mut Vec<u32>, lo: usize, hi: usize) {
    if lo < hi {
        let mid = (lo + hi) / 2;
        if a[mid] < a[lo] {
            swap(a, lo, mid);
        }
        if a[hi] < a[lo] {
            swap(a, lo, hi);
        }
        if a[mid] < a[hi] {
            swap(a, mid, hi);
        }
        let m = partition(a, lo, hi);
        sort(a, lo, if m == 0 { 0 } else { m - 1 });
        sort(a, m + 1, hi);
    }
}

pub fn run(n: usize) -> (bool, u64) {
    let mut a = fill(n);
    if n > 0 {
        sort(&mut a, 0, n - 1);
    }
    let mut ordered = true;
    let mut hash = 7u64;
    let mut i = 0;
    while i < n {
        if i + 1 < n && a[i] > a[i + 1] {
            ordered = false;
        }
        hash = hash.wrapping_mul(31).wrapping_add(a[i] as u64);
        i += 1;
    }
    (ordered, hash)
}
