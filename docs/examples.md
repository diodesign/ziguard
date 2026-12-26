# Examples walkthrough

The `examples/` directory provides a progressive tour of every verification
capability in ziguard, culminating in a complete standalone Zig package under
`examples/showcase/` that adopts ziguard via `build.zig.zon` and
`ziguard.addVerifyStep`.

## Capability matrix

| Topic | File | Expected result | Capability demonstrated |
| --- | --- | --- | --- |
| Alignment | `examples/alignment/buggy.zig` | Fail (`integer overflow`) | Automatic `u64` overflow catch + `.zig:line:col` counterexample (`addr`, `alignment`). |
| Alignment | `examples/alignment/fixed.zig` | Pass (`3/3 cover`) | Overflow-safe `?u64` arithmetic with full branch reachability. |
| Safety hooks | `examples/safety/checked.zig` | Pass (`6/6 cover`) | Checked slice parsing, safe division, guarded null unwrap, and `unreachable` elimination. |
| Safety hooks | `examples/safety/buggy.zig` | Fail (`index out of bounds`) | Off-by-one slice indexing caught automatically by `ziguard.panic.outOfBounds`. |
| Bounded loops | `examples/loops/ring_buffer.zig` | Pass (`--unwind 10`), Fail (`--unwind 3`) | First-In First-Out (FIFO) ring buffer invariants and loud C Bounded Model Checker (CBMC) unwinding assertions. |
| Reachability | `examples/reachability/vacuous.zig` | Fail (`0/1 cover`) | Contradictory `ziguard.assume` caught loudly by default `--cover cover` checking. |
| Reachability | `examples/reachability/branches.zig` | Pass (`6/6 cover`) | Finite state-machine safety invariants with 100% branch reachability. |
| Rich Zig types | `examples/structures/page_entry.zig` | Pass (`8/8 cover`) | `packed struct(u64)`, `extern struct`, exhaustive and non-exhaustive enums, backing-array slices, and Not-a-Number (NaN)-safe `f32`/`f64` math. |
| Tagged unions | `examples/unions/commands.zig` | Pass (`9/9 cover`) | Explicit and non-exhaustive tagged unions via `ziguard.any`, `ziguard.anyRange`, and `ziguard.anySlice`. |
| Tagged unions | `examples/unions/buggy.zig` | Fail (`inactive union field`) | Unchecked inactive tagged-union field read caught by `ziguard.panic.inactiveUnionField`. |
| Allocators | `examples/allocators/checked.zig` | Pass (`8/8 cover`, `--object-bits 10`) | `std.heap.FixedBufferAllocator` + `ArrayList.initBuffer` and `ziguard.CheckedAllocator` with `.nondet` Out-Of-Memory (OOM), `errdefer`, non-Last-In First-Out (LIFO) frees, and `realloc`. |
| Allocators | `examples/allocators/buggy.zig` | Fail (`memory leak detected`) | Missing `errdefer` on an OOM path caught loudly by `defer ca.assertNoLeaks()`. |
| Full project | `examples/showcase/` | Pass (`host` + `riscv64-freestanding`) | Standalone Zig package adopting ziguard with `--dep` imports and a negative demo proof. |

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

Run every must-pass tour example and the showcase proof suite via the
top-level build step (add `-j1` on memory-constrained hosts to run CBMC
invocations sequentially):

```bash
zig build verify-examples
```

## Guided walkthrough

### 1. Overflow detection and mapped counterexamples

`examples/alignment/buggy.zig` implements power-of-two `alignUp(addr,
alignment)` as `(addr + (alignment - 1)) & ~(alignment - 1)`. Near
`std.math.maxInt(u64)`, the addition overflows `u64` and triggers
`ziguard.panic.integerOverflow`.

`examples/alignment/fixed.zig` replaces the raw addition with
`@addWithOverflow`, returns `?u64`, proves monotonicity, alignment,
minimality, and completeness of the `null` branch, and verifies 3/3 reachability
goals (already aligned, rounded up, and overflow returning `null`).

```bash
# Fails loudly with mapped `.zig:line:col` and concrete `addr`/`alignment`:
./zig-out/bin/ziguard verify examples/alignment/buggy.zig

# Passes with 3/3 `ziguard.cover` goals satisfied:
./zig-out/bin/ziguard verify examples/alignment/fixed.zig
```

### 2. Automatic Zig runtime safety hooks (`ziguard.panic`)

`examples/safety/checked.zig` exercises four runtime safety categories in one
harness: bounds-checked big-endian header parsing (`parseHeaderTag`),
division-by-zero prevention (`safeAverage`), guarded optional unwrapping
(`unwrapOrDefault`), and proven-dead `unreachable` branches (`priorityWeight`),
passing with 6/6 `ziguard.cover` goals.

`examples/safety/buggy.zig` contains a classic off-by-one bug in
`readTailByte`: it guards `used == 0 or used > buf.len` and then indexes
`buf[used]` instead of `buf[used - 1]`. When `used == buf.len`, CBMC catches
`Zig panic: index out of bounds` automatically and prints the concrete `used`
counterexample.

```bash
# Passes with 6/6 `ziguard.cover` goals satisfied:
./zig-out/bin/ziguard verify examples/safety/checked.zig

# Fails loudly on `Zig panic: index out of bounds` with concrete `used`:
./zig-out/bin/ziguard verify examples/safety/buggy.zig
```

### 3. Bounded loops and `--unwinding-assertions`

`examples/loops/ring_buffer.zig` verifies a fixed-capacity 8-byte FIFO
`RingBuffer` (`push`, `pop`, and `drainSum`) from an arbitrary valid starting
state (`head < 8`, `count <= 8`).

Because `drainSum` loops up to 8 times, `--unwind 3` triggers CBMC's
`unwinding assertion loop` failure loudly instead of issuing a silent partial
pass. Raising the bound to `--unwind 10` verifies all loop paths and 4/4
`ziguard.cover` goals.

```bash
# Fails loudly on `unwinding assertion loop` because drain needs up to 8:
./zig-out/bin/ziguard verify --unwind 3 examples/loops/ring_buffer.zig

# Passes with 4/4 `ziguard.cover` goals satisfied:
./zig-out/bin/ziguard verify --unwind 10 examples/loops/ring_buffer.zig
```

### 4. Anti-drift reachability (`ziguard.cover`)

`examples/reachability/vacuous.zig` constrains a symbolic `threshold: u32`
with contradictory assumptions (`threshold > 100` and `threshold < 50`).
Safety checks alone would pass vacuously because no execution path reaches the
assertion; ziguard's default `--cover` pass catches `unreachable cover goals:
0/1 satisfied` and points to line `20`.

`examples/reachability/branches.zig` verifies a 4-state (`idle`, `active`,
`draining`, `faulted`) deterministic state machine across all `(State, Event)`
pairs, proving safety invariants while confirming 6/6 target states and
recovery transitions are reachable.

```bash
# Fails loudly on `unreachable cover goals: 0/1 satisfied`:
./zig-out/bin/ziguard verify examples/reachability/vacuous.zig

# Passes with 6/6 state-machine reachability goals satisfied:
./zig-out/bin/ziguard verify examples/reachability/branches.zig
```

### 5. Rich Zig types, bitfields, and floating-point safety

`examples/structures/page_entry.zig` verifies systems-level Zig data types
together in one harness:

- `packed struct(u64)` bitfield round-trips (`PageEntry`)
- Non-exhaustive wire protocol enums (`PacketKind`) and C-Application Binary
  Interface (ABI) `extern struct` headers (`FrameHeader`)
- Backing-array slice checksums (`frameChecksum`)
- NaN-safe IEEE-754 `f32` and `f64` clamping (`clampUnitF32`, `clampRangeF64`)

```bash
# Passes on native host or freestanding targets, and emits JavaScript Object
# Notation (JSON) on demand:
./zig-out/bin/ziguard verify --json examples/structures/page_entry.zig
./zig-out/bin/ziguard verify --target riscv64-freestanding \
  examples/structures/page_entry.zig
```

### 6. Tagged unions and convenience helpers

`examples/unions/commands.zig` exercises `ziguard.any` on tagged unions
alongside the `ziguard.anyRange` and `ziguard.anySlice` convenience helpers in
`proof_tagged_unions_and_helpers`:

- Explicit `union(CommandKind)` payloads covering `void`, scalar, and nested
  struct variants
- Non-exhaustive `union(OpenTag)` selecting strictly among declared variants
- Inclusive integer bounds via `ziguard.anyRange` and caller-owned `[8]u8`
  variable-length slices via `ziguard.anySlice`

`examples/unions/buggy.zig` (`proof_inactive_union_field_buggy`) reads an
inactive union payload (`return msg.ready;` at line `17`) without checking the
active tag; CBMC catches `Zig panic: access of inactive union field` with a
mapped `.zig:line:col`.

```bash
# Passes loop-free on host and freestanding targets with 9/9 `ziguard.cover`:
./zig-out/bin/ziguard verify examples/unions/commands.zig
./zig-out/bin/ziguard verify --target riscv64-freestanding \
  examples/unions/commands.zig

# Fails loudly at line 17 on `Zig panic: access of inactive union field`:
./zig-out/bin/ziguard verify examples/unions/buggy.zig
```

### 7. Allocator-use verification (OOM, leaks, and `FixedBufferAllocator`)

`examples/allocators/checked.zig` demonstrates both allocator verification
tiers in one file (`8/8` `ziguard.cover` goals total: `4/4` per proof).
Because both allocator proofs share one translation unit, pass
`--object-bits 10` on the command line:

- `proof_fixed_buffer_allocator`: Tier 1 baseline using stock
  `std.heap.FixedBufferAllocator` paired with `std.ArrayList.initBuffer` and
  `appendBounded` (`4/4` cover goals).
- `proof_checked_allocator_oom_and_leaks`: Tier 2 `ziguard.CheckedAllocator(4)`
  with `.oom = .nondet`, `defer ca.assertNoLeaks()`, `errdefer` cleanup,
  non-LIFO frees, `realloc`, `liveCount()`, and `liveBytes()` (`4/4` cover
  goals).

`examples/allocators/buggy.zig` (`proof_allocator_leak_on_oom`) omits
`errdefer` before a second allocation under `.oom = .nondet`; when the second
allocation fails, `defer ca.assertNoLeaks();` at line `28` catches
`ziguard.assert failed: ziguard.CheckedAllocator: memory leak detected`.

```bash
# Passes on host and freestanding targets with 8/8 `ziguard.cover` goals:
./zig-out/bin/ziguard verify --object-bits 10 \
  examples/allocators/checked.zig
./zig-out/bin/ziguard verify --object-bits 10 \
  --target riscv64-freestanding examples/allocators/checked.zig

# Fails loudly at line 28 on `ziguard.CheckedAllocator: memory leak detected`:
./zig-out/bin/ziguard verify examples/allocators/buggy.zig
```

## Standalone showcase project (`examples/showcase/`)

`examples/showcase/` is a complete, offline Zig package demonstrating how an
external project adopts ziguard using `build.zig.zon` and
`ziguard.addVerifyStep`.

### Project layout

| Path | Role |
| --- | --- |
| `examples/showcase/build.zig.zon` | Declares `ziguard` as a dependency via `.path = "../.."`. |
| `examples/showcase/build.zig` | Wires `build`, `run`, `test`, and multi-target `verify` steps (`host` and `riscv64-freestanding`) from a single `Layout` struct. |
| `examples/showcase/src/range_alloc.zig` | Production address-range library with co-located unit tests (power-of-two alignment, half-open overlap, checked splitting, and saturating bounds). |
| `examples/showcase/src/main.zig` | Runnable CLI demo using `std.process.Init` and `std.Io.File.Writer`. |
| `examples/showcase/proofs/range_alloc.zig` | Formal proof harness directly importing `@import("range_alloc")` so the compiler enforces zero drift between proof and production code. |
| `examples/showcase/proofs/buggy_demo.zig` | Documented negative demo catching an intentional off-by-one overlap bug with a mapped `.zig:line:col` counterexample. |

### Running the showcase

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
reachability.

### Running the negative overlap demo

Run the root `ziguard` binary against `proofs/buggy_demo.zig` to inspect how
ziguard reports a subtle half-open boundary bug (`<=` instead of `<` on
exclusive endpoints):

```bash
./zig-out/bin/ziguard verify \
  --dep range_alloc=examples/showcase/src/range_alloc.zig \
  examples/showcase/proofs/buggy_demo.zig
```

The command exits with status `1`, reports
`ziguard.assert failed: adjacent split ranges must not overlap`, points
directly to the failing `ziguard.assert` in
`examples/showcase/proofs/buggy_demo.zig`, and prints concrete counterexample
values for `region` and `offset`.

### Adopting this pattern in your own project

1. Add `ziguard` to `build.zig.zon` (local path or pinned URL hash).
2. Import `@import("ziguard")` in `build.zig` and pass production modules in
   `VerifyOptions.imports`.
3. Declare `pub const panic = ziguard.panic;` in each proof file and import
   your production module directly with `@import("<name>")`.
4. Add `ziguard.cover(...)` goals for every expected branch so
   over-constrained assumptions fail loudly in Continuous Integration (CI).

---

Next: [Architecture and technical details](architecture.md) ·
[Usage and CLI reference](usage.md) ·
[Development standards](development.md) ·
[Documentation index](index.md)
