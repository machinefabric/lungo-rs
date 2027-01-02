//! The operations `lungo.h` does inline, each beside the runtime's own of the same name.

use lungo_runtime::registry::Ty;
use lungo_runtime::{Obj, intrinsics as rt};

/// An operation on numbers, whose arguments and result are passed as their bits.
pub struct Check {
    pub name: &'static str,
    pub params: &'static [Ty],
    pub result: Ty,
    pub inline: fn(&[u64]) -> u64,
    pub runtime: fn(&[u64]) -> u64,
}

pub trait Bits {
    fn of(bits: u64) -> Self;
    fn bits(self) -> u64;
}

macro_rules! integers {
    ($($t:ty)*) => {$(
        impl Bits for $t {
            fn of(bits: u64) -> Self {
                bits as $t
            }
            fn bits(self) -> u64 {
                self as u64
            }
        }
    )*};
}
integers!(u8 u16 u32 u64 usize);

impl Bits for f64 {
    fn of(bits: u64) -> Self {
        f64::from_bits(bits)
    }
    fn bits(self) -> u64 {
        self.to_bits()
    }
}

impl Bits for f32 {
    fn of(bits: u64) -> Self {
        f32::from_bits(bits as u32)
    }
    fn bits(self) -> u64 {
        self.to_bits() as u64
    }
}

impl Bits for Obj {
    fn of(bits: u64) -> Self {
        Obj::from_raw(bits as usize as *mut _)
    }
    fn bits(self) -> u64 {
        self.addr() as u64
    }
}

include!(concat!(env!("OUT_DIR"), "/inline.rs"));

// `fused` and `fast`: operations on floats, one after the other, as two sets of flags compile them.
include!(concat!(env!("OUT_DIR"), "/floats.rs"));
