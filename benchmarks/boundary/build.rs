use lungo_build::Mode;

fn main() -> lungo_build::Result<()> {
    for (name, mode) in [("pure", Mode::PureRust), ("oracle", Mode::LeanOracle)] {
        lungo_build::configure()
            .mode(mode)
            .name(name)
            .rust_extern("bench_host_scalar", "crate::host::scalar")
            .rust_extern("bench_host_structure", format!("crate::host::{name}_structure"))
            .rust_extern("bench_host_array", "crate::host::array")
            .rust_extern("bench_host_bytes", "crate::host::bytes")
            .compile_lean("lean")?;
    }
    Ok(())
}
