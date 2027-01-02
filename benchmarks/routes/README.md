# Other routes to verified code

The benchmark programs again, written for other ways to a program one can prove things of, and in
Rust as one writes it otherwise. `--set routes` measures them beside native Lean and lungo:

```sh
cargo run --release -p bench-harness -- all --set routes --rounds 7 --extra-rounds 7 --cpu 2 --out results
```

It also needs `ocamlopt` with zarith, `dafny` and `dotnet` on the `PATH`.

| Side | What it is |
|---|---|
| `rust-aeneas` | `rust/src/aeneas`: Rust in the part of the language Aeneas translates |
| `rust-idiomatic` | `rust/src/idiomatic`: the standard library's sort, maps and strings, num-bigint and serde_json, for the programs one would write differently |
| `ocaml` | `ocaml/bench.ml`: what Rocq extracts to. Written by hand in that shape, not extracted |
| `dafny` | `dafny/Bench.dfy`: verified by Dafny and compiled to C# |

`rust-aeneas-mimalloc` and `rust-idiomatic-mimalloc` are the same Rust with mimalloc as its
allocator, for the programs that allocate much: Lean brings mimalloc, and Rust uses the system's
unless told otherwise. `dafny-bounded` is `nat_small` on a bounded `newtype`, which Dafny compiles
to a machine integer; its `nat` is a big integer. They run in the rounds `--extra-rounds` counts.

The speed of the first is that of the Rust itself; Aeneas adds nothing to the program. The same
holds for the other verifiers of Rust that leave the program as it is.

`matmul`, `loopstate`, `hashmap`, `sieve`, `interp`, `churn` and `kept` are written in Lean alone: here
they run natively and through lungo's Rust and C.

## Which programs Aeneas accepts

Each file in `rust/src/aeneas` stands alone, so that it can be given to Charon and Aeneas:

```sh
charon rustc --preset=aeneas --dest-file rbmap.llbc -- --crate-type lib --edition 2024 rust/src/aeneas/rbmap.rs
aeneas -backend lean -dest out rbmap.llbc
```

With Aeneas nightly-2026.12.29-f06cd91:

| Program | Answer |
|---|---|
| `nbody` | refused: no floating point |
| `closures` | refused: "Dynamic trait types are not supported yet" (`Box<dyn Fn>`) |
| `nat_big` | not written: it needs a library of big numbers that Aeneas translates |
| `rbmap_shared`, `deriv` | accepted, with `Rc` and its operations as axioms |
| `array_shared` | accepted, with the panic of a remainder by zero as an axiom |
| the others | accepted |

Accepted means translated to Lean without an error. The translation was not compiled, and nothing
is proved of it here.

## Where the sides differ

- `nat_small`, `rbmap` and the other programs that count in `Nat` do so in `u64` in Rust and in
  `int` of 63 bits in OCaml, which overflow where Lean's and Dafny's numbers grow.
- `strings` and `json` work on bytes in Rust for Aeneas and in Dafny, and on the language's own
  strings elsewhere.
- In `rust-idiomatic`, `rbmap` is a B-tree (`BTreeMap`), `qsort` is `sort_unstable`, and `json` is
  serde_json.
- `deriv` compares the name of a variable in Lean, OCaml and Dafny, and a number in Rust.
- Dafny 4.11 has no floating point, so it has no `nbody`. In `closures` it folds the table by a
  recursive function.
- .NET's starting and its compiling at run time are in Dafny's times; `empty` shows the first.
- `const_fold` has a smaller size in this set (`routes` in `programs.toml`): at the other one Dafny's
  C# recurses past the stack of 4 GiB.
- Every process may use 4 GiB of stack, since some languages build a long list by recursion.
