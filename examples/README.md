# zkani guided examples tour

This directory provides a progressive tour of every verification capability in
zkani, culminating in a standalone Zig `0.17.0` package under
[`showcase/`](showcase/README.md) that adopts zkani via `build.zig.zon` and
`zkani.addVerifyStep`.

## Capability matrix

| Topic | File | Expected result | Capability demonstrated |
| --- | --- | --- | --- |
| Alignment | `alignment/align_up_buggy.zig` | Fail (`integer overflow`) | Automatic `u64` overflow catch + `.zig:line:col` counterexample (`addr`, `alignment`). |
| Alignment | `alignment/align_up_fixed.zig` | Pass (`3/3 cover`) | Overflow-safe `?u64` arithmetic with full branch reachability. |
| Safety hooks | `safety/bounds_and_panics.zig` | Pass (`6/6 cover`) | Checked slice parsing, safe division, guarded null unwrap, and `unreachable` elimination. |
| Safety hooks | `safety/bounds_buggy.zig` | Fail (`index out of bounds`) | Off-by-one slice indexing caught automatically by `zkani.panic.outOfBounds`. |
| Bounded loops | `loops/ring_buffer.zig` | Pass (`--unwind 10`), Fail (`--unwind 3`) | First-In First-Out (FIFO) ring buffer invariants and loud C Bounded Model Checker (CBMC) unwinding assertions. |
| Reachability | `reachability/vacuous_buggy.zig` | Fail (`0/1 cover`) | Contradictory `zkani.assume` caught loudly by default `--cover cover` checking. |
| Reachability | `reachability/reachable_branches.zig` | Pass (`6/6 cover`) | Finite state-machine safety invariants with 100% branch reachability. |
| Rich Zig types | `structures/page_entry.zig` | Pass (`8/8 cover`) | `packed struct(u64)`, `extern struct`, exhaustive and non-exhaustive enums, backing-array slices, and Not-a-Number (NaN)-safe `f32`/`f64` math. |
| Full project | `showcase/` | Pass (`host` + `riscv64-freestanding`) | Standalone Zig `0.17.0` package adopting zkani with `--dep` imports and a negative demo proof. |

## Running the tour

Build the Command-Line Interface (CLI) binary first from the repository root:

```bash
zig build
```

List every discovered `pub export fn proof_*()` harness using Zig's Abstract
Syntax Tree (AST) parser:

```bash
./zig-out/bin/zkani list examples/
```

Run every must-pass tour example via the top-level build step:

```bash
zig build verify-examples
```

### Inspecting individual examples

1. **Overflow detection and mapped counterexamples**:
   ```bash
   # Fails loudly with mapped `.zig:line:col` and concrete `addr`/`alignment`:
   ./zig-out/bin/zkani verify examples/alignment/align_up_buggy.zig

   # Passes with 3/3 `zkani.cover` goals satisfied:
   ./zig-out/bin/zkani verify examples/alignment/align_up_fixed.zig
   ```

2. **Automatic Zig runtime safety hooks (`zkani.panic`)**:
   ```bash
   # Passes with 6/6 `zkani.cover` goals satisfied:
   ./zig-out/bin/zkani verify examples/safety/bounds_and_panics.zig

   # Fails loudly on `Zig panic: index out of bounds` with concrete `used`:
   ./zig-out/bin/zkani verify examples/safety/bounds_buggy.zig
   ```

3. **Bounded loops and `--unwinding-assertions`**:
   ```bash
   # Fails loudly on `unwinding assertion loop` because drain needs up to 8:
   ./zig-out/bin/zkani verify --unwind 3 examples/loops/ring_buffer.zig

   # Passes with 4/4 `zkani.cover` goals satisfied:
   ./zig-out/bin/zkani verify --unwind 10 examples/loops/ring_buffer.zig
   ```

4. **Anti-drift reachability (`zkani.cover`)**:
   ```bash
   # Fails loudly on `unreachable cover goals: 0/1 satisfied`:
   ./zig-out/bin/zkani verify examples/reachability/vacuous_buggy.zig

   # Passes with 6/6 state-machine reachability goals satisfied:
   ./zig-out/bin/zkani verify examples/reachability/reachable_branches.zig
   ```

5. **Rich Zig types, bitfields, and floating-point safety**:
   ```bash
   # Passes on native host or freestanding targets, and emits JavaScript Object
   # Notation (JSON) on demand:
   ./zig-out/bin/zkani verify --json examples/structures/page_entry.zig
   ./zig-out/bin/zkani verify --target riscv64-freestanding \
     examples/structures/page_entry.zig
   ```

## Adopting zkani in your own Zig project

Read [`showcase/README.md`](showcase/README.md) for a complete, offline
copy-pasteable Zig `0.17.0` package showing `build.zig.zon`, `build.zig`,
unit tests, cross-target verification, and compiler-enforced `--dep` imports.
