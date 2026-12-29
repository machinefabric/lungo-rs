//! Text as UTF-8 bytes: written, taken apart at the spaces, read character by character, joined.

fn write_number(out: &mut Vec<u8>, n: u64) {
    if n >= 10 {
        write_number(out, n / 10);
    }
    out.push(48u8 + (n % 10) as u8);
}

fn write(n: u64) -> Vec<u8> {
    let mut out = Vec::new();
    let mut left = n;
    while left > 0 {
        left -= 1;
        write_number(&mut out, left * 7919 % 100003);
        out.push(32);
        if left % 3 == 0 {
            // é
            out.push(195);
            out.push(169);
        }
    }
    out
}

fn split(text: &Vec<u8>) -> Vec<Vec<u8>> {
    let mut words = Vec::new();
    let mut word = Vec::new();
    let mut i = 0;
    while i < text.len() {
        if text[i] == 32 {
            words.push(word);
            word = Vec::new();
        } else {
            word.push(text[i]);
        }
        i += 1;
    }
    words.push(word);
    words
}

/// The character at `i` of valid UTF-8, and how many bytes it takes.
fn decode(text: &Vec<u8>, i: usize) -> (u32, usize) {
    let a = text[i] as u32;
    if a < 128 {
        (a, 1)
    } else if a < 224 {
        (((a & 31) << 6) | (text[i + 1] as u32 & 63), 2)
    } else if a < 240 {
        (((a & 15) << 12) | ((text[i + 1] as u32 & 63) << 6) | (text[i + 2] as u32 & 63), 3)
    } else {
        let high = ((a & 7) << 18) | ((text[i + 1] as u32 & 63) << 12);
        (high | ((text[i + 2] as u32 & 63) << 6) | (text[i + 3] as u32 & 63), 4)
    }
}

/// The number a word writes, or else its length in characters.
fn value(word: &Vec<u8>) -> u64 {
    let (mut number, mut digits, mut length) = (0u64, true, 0u64);
    let mut i = 0;
    while i < word.len() {
        let (c, bytes) = decode(word, i);
        if c >= 48 && c <= 57 {
            if digits {
                number = number * 10 + (c - 48) as u64;
            }
        } else {
            digits = false;
        }
        length += 1;
        i += bytes;
    }
    if digits && length > 0 { number } else { length }
}

pub fn run(n: u64) -> (usize, u64, u64, usize, u64) {
    let text = write(n);
    let words = split(&text);
    let mut sum = 0u64;
    let mut joined: Vec<u8> = Vec::new();
    let mut i = 0;
    while i < words.len() {
        sum += value(&words[i]);
        if i > 0 {
            joined.push(45);
        }
        let mut j = 0;
        while j < words[i].len() {
            joined.push(words[i][j]);
            j += 1;
        }
        i += 1;
    }
    let mut hash = 7u64;
    let mut i = 0;
    while i < text.len() {
        let (c, bytes) = decode(&text, i);
        hash = hash.wrapping_mul(31).wrapping_add(c as u64);
        i += bytes;
    }
    let mut dashes = 0u64;
    let mut i = 0;
    while i < joined.len() {
        let (c, bytes) = decode(&joined, i);
        if c == 45 {
            dashes += 1;
        }
        i += bytes;
    }
    (words.len(), sum, hash, joined.len(), dashes)
}
