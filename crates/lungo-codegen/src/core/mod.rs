//! What every backend shares: extern resolution, naming, layout fingerprints, the source writer,
//! and error codes.

pub mod assurance;
pub mod closures;
pub mod codes;
pub mod constants;
pub mod exports;
pub mod externs;
pub mod fingerprint;
#[cfg(test)]
pub mod fixture;
pub mod interface;
pub mod model;
pub mod names;
pub mod naming;
pub mod writer;
