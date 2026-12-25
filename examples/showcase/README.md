# ziguard standalone showcase project

This directory is a complete, offline Zig `0.17.0` package demonstrating how an
external project adopts ziguard using `build.zig.zon` and
`ziguard.addVerifyStep`. See [`docs/examples.md`](../../docs/examples.md) and
[`docs/usage.md`](../../docs/usage.md) for the full documentation.

## Project layout

| Path | Role |
| --- | --- |
| `build.zig.zon` | Declares `ziguard` as a dependency via `.path = "../.."`. |
| `build.zig` | Wires `build`, `run`, `test`, and multi-target `verify` steps (`host` and `riscv64-freestanding`) from a single `Layout` struct. |
| `src/range_alloc.zig` | Production address-range library with co-located unit tests (power-of-two alignment, half-open overlap, checked splitting, and saturating bounds). |
| `src/main.zig` | Runnable Command-Line Interface (CLI) demo using Zig `0.17.0` `std.process.Init` and `std.Io.File.Writer`. |
| `proofs/range_alloc.zig` | Formal proof harness directly importing `@import("range_alloc")` so the compiler enforces zero drift between proof and production code. |
| `proofs/buggy_demo.zig` | Documented negative demo catching an intentional off-by-one overlap bug with a mapped `.zig:line:col` counterexample. |

## Running the showcase

Execute every standard Zig workflow directly inside `examples/showcase/`:

```bash
cd examples/showcase
zig build
zig build run
zig build test
zig build verify
```

`zig build verify` runs `proofs/range_alloc.zig` on both the native host
target and `riscv64-freestanding`, proving overflow freedom, alignment
minimality, split non-overlap, overlap symmetry, and 100% `ziguard.cover`
reachability. Use `zig build verify-host -- --json` or
`zig build verify-riscv -- --json` to forward CLI flags to a single target.

## Running the negative bug demo

From the repository root (`cd ../..`), run the root `ziguard` binary against
`proofs/buggy_demo.zig` to inspect how ziguard reports a subtle half-open
boundary bug (`<=` instead of `<`):

```bash
./zig-out/bin/ziguard verify \
  --dep range_alloc=examples/showcase/src/range_alloc.zig \
  examples/showcase/proofs/buggy_demo.zig
```

The command exits with status `1`, points directly to the failing
`ziguard.assert` in `examples/showcase/proofs/buggy_demo.zig`, and prints
concrete counterexample values for `region` and `offset`.

## Copying this pattern into another project

1. Add `ziguard` to `build.zig.zon` (local path or pinned URL hash).
2. Import `@import("ziguard")` in `build.zig` and pass production modules in
   `VerifyOptions.imports`.
3. Declare `pub const panic = ziguard.panic;` in each proof file and import your
   production module directly with `@import("<name>")`.
4. Add `ziguard.cover(...)` goals for every expected branch so over-constrained
   assumptions fail loudly in Continuous Integration (CI).
