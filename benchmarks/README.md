# Runtime benchmarks

How fast programs compiled by lungo run beside the same programs compiled by Lean itself. One
Lake project (`lean/`) is built by Lake with Lean's C backend and runtime, and by lungo's Rust
and C backends; `boundary/` measures a call from Rust into Lean and from Lean into Rust.

## Run them

You need Linux, the Lean release `lean/lean-toolchain` pins (installed with elan), clang and
Rust. In this folder:

```sh
cargo run --release -p bench-harness -- all --cpu 2 --out results
```

It builds every side, checks that every side prints what native Lean prints, and measures.
`--set routes` compares lungo with other ways to a program one can prove things of instead
([routes](routes/README.md)). `build`, `check` and `measure` do one step; `--only rbmap,json` takes some programs,
`--rounds N` sets the repetitions (11), and `--extra-rounds N` those of the released lungo and of
the exchanged allocators (5).

For numbers worth quoting, let nothing else run on the machine, keep it on mains power, and give
`--cpu` a core whose sibling thread is idle too. A run is made again, up to three times, when
anything else used more than 3 % (`--core-percent N`) of either thread of that core, or its clock
fell more than 5 % below the usual one of that program on that side. A run that never met this is
in the raw results and not in the tables. `--minutes N` ends the measuring before a round that
would not fit.

## Read the results

| File | What it holds |
|---|---|
| `tables.md` | the tables: median, least and most seconds, times native, peak memory |
| `runs.jsonl` | every run: time, processor time, peak memory, clock, temperature, load, output, what else ran on its core, and whether it counts |
| `rounds.jsonl` | every round: the load, clock and temperature before it, and the other processes at work during it |
| `boundary.jsonl` | every measurement of a call, in nanoseconds |
| `environment.json` | the machine, the versions and the build settings |
| `Cargo.lock` | the version of every crate built |

Times are of the whole process, so `empty` shows what starting costs. Peak memory is the
operating system's figure for the process. The sides take turns within every round, and each
round starts with another one.

## Change them

A program is a module in `lean/Bench`, a `lean_exe` in `lean/lakefile.toml`, and a size in
`programs.toml` at which its fastest side takes about a second. It takes its size from the
command line and prints a checksum of everything it computed. `allocator = true` also measures it
with the allocators exchanged: lungo on mimalloc, and Lean's runtime on the system's allocator
(`native/system-allocator.c`).

`LUNGO_BENCH_BY_FUNCTION=1` in the environment of a build compiles the programs without
[the whole-program stage](https://machinefabric.com/lungo/docs/explanation/whole-program), each function as
Lean compiled it.
