# ziguard guided examples tour

This directory provides a progressive tour of every verification capability in
ziguard, culminating in a standalone Zig `0.17.0` package under
[`showcase/`](showcase/README.md) that adopts ziguard via `build.zig.zon` and
`ziguard.addVerifyStep`. For the complete guided walkthrough, see
[`docs/examples.md`](../docs/examples.md).

## Capability matrix

| Topic | File | Expected result | Capability demonstrated |
| --- | --- | --- | --- |
| Alignment | `alignment/buggy.zig` | Fail (`integer overflow`) | Automatic `u64` overflow catch + `.zig:line:col` counterexample (`addr`, `alignment`). |
| Alignment | `alignment/fixed.zig` | Pass (`3/3 cover`) | Overflow-safe `?u64` arithmetic with full branch reachability. |
| Safety hooks | `safety/checked.zig` | Pass (`6/6 cover`) | Checked slice parsing, safe division, guarded null unwrap, and `unreachable` elimination. |
| Safety hooks | `safety/buggy.zig` | Fail (`index out of bounds`) | Off-by-one slice indexing caught automatically by `ziguard.panic.outOfBounds`. |
| Bounded loops | `loops/ring_buffer.zig` | Pass (`--unwind 10`), Fail (`--unwind 3`) | First-In First-Out (FIFO) ring buffer invariants and loud C Bounded Model Checker (CBMC) unwinding assertions. |
| Reachability | `reachability/vacuous.zig` | Fail (`0/1 cover`) | Contradictory `ziguard.assume` caught loudly by default `--cover cover` checking. |
| Reachability | `reachability/branches.zig` | Pass (`6/6 cover`) | Finite state-machine safety invariants with 100% branch reachability. |
| Rich Zig types | `structures/page_entry.zig` | Pass (`8/8 cover`) | `packed struct(u64)`, `extern struct`, exhaustive and non-exhaustive enums, backing-array slices, and Not-a-Number (NaN)-safe `f32`/`f64` math. |
| Full project | `showcase/` | Pass (`host` + `riscv64-freestanding`) | Standalone Zig `0.17.0` package adopting ziguard with `--dep` imports and a negative demo proof. |

## Running the tour

Build the Command-Line Interface (CLI) binary first from the repository root:

```bash
zig build
```

List every discovered `pub export fn proof_*()` harness using Zig's Abstract
Syntax Tree (AST) parser:

```bash
./zig-out/bin/ziguard list examples/
```

Run every must-pass tour example via the top-level build step:

```bash
zig build verify-examples
```

### Inspecting individual examples

1. **Overflow detection and mapped counterexamples**:
   ```bash
   # Fails loudly with mapped `.zig:line:col` and concrete `addr`/`alignment`:
   ./zig-out/bin/ziguard verify examples/alignment/buggy.zig

   # Passes with 3/3 `ziguard.cover` goals satisfied:
   ./zig-out/bin/ziguard verify examples/alignment/fixed.zig
   ```

2. **Automatic Zig runtime safety hooks (`ziguard.panic`)**:
   ```bash
   # Passes with 6/6 `ziguard.cover` goals satisfied:
   ./zig-out/bin/ziguard verify examples/safety/checked.zig

   # Fails loudly on `Zig panic: index out of bounds` with concrete `used`:
   ./zig-out/bin/ziguard verify examples/safety/buggy.zig
   ```

3. **Bounded loops and `--unwinding-assertions`**:
   ```bash
   # Fails loudly on `unwinding assertion loop` because drain needs up to 8:
   ./zig-out/bin/ziguard verify --unwind 3 examples/loops/ring_buffer.zig

   # Passes with 4/4 `ziguard.cover` goals satisfied:
   ./zig-out/bin/ziguard verify --unwind 10 examples/loops/ring_buffer.zig
   ```

4. **Anti-drift reachability (`ziguard.cover`)**:
   ```bash
   # Fails loudly on `unreachable cover goals: 0/1 satisfied`:
   ./zig-out/bin/ziguard verify examples/reachability/vacuous.zig

   # Passes with 6/6 state-machine reachability goals satisfied:
   ./zig-out/bin/ziguard verify examples/reachability/branches.zig
   ```

5. **Rich Zig types, bitfields, and floating-point safety**:
   ```bash
   # Passes on native host or freestanding targets, and emits JavaScript Object
   # Notation (JSON) on demand:
   ./zig-out/bin/ziguard verify --json examples/structures/page_entry.zig
   ./zig-out/bin/ziguard verify --target riscv64-freestanding \
     examples/structures/page_entry.zig
   ```

## Adopting ziguard in your own Zig project

Read [`showcase/README.md`](showcase/README.md) for a complete, offline
copy-pasteable Zig `0.17.0` package showing `build.zig.zon`, `build.zig`,
unit tests, cross-target verification, and compiler-enforced `--dep` imports.
