# Usage and CLI reference

This guide covers writing ziguard proof harnesses, using the verification
primitives, invoking the `ziguard` Command-Line Interface (CLI), parsing
JavaScript Object Notation (JSON) reports, and gating downstream builds with
`build.zig`.

## Prerequisites

Install these tools in `PATH` on the host build machine:

- Zig `0.17.0` or higher (`zig`)
- C Bounded Model Checker (CBMC) `6.8.0` or newer (`cbmc` and `goto-cc`)
- Host C compiler (`gcc` or `clang`, used by `goto-cc`'s C preprocessor)
- Python 3 and `bash` (only for running `zig build self-test`)

Build the `ziguard` CLI binary and install its bundled assets
(`zig-out/share/ziguard/`):

```bash
zig build
```

## Writing a proof harness

Export zero-argument `proof_*` functions (`pub export fn proof_<name>() void`)
and bind `pub const panic = ziguard.panic;` in the root proof file:

```zig
const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

pub export fn proof_checked_add() void {
    const a = ziguard.any(u32);
    const b = ziguard.any(u32);
    const sum, const ov = @addWithOverflow(a, b);
    if (ov == 0) {
        ziguard.assert(sum >= a, "non-overflowing sum is monotonic");
    }
    ziguard.cover(ov == 0);
    ziguard.cover(ov != 0);
}
```

### Core primitives

Import `@import("ziguard")` to access four verification primitives and the
`panic` namespace:

- `ziguard.any(comptime T: type) T`: returns an unconstrained symbolic value
  of type `T`. Supported types include `void`, `bool`, signed and unsigned
  integers of any bit width (`i8`..`i256`+, `u8`..`u256`+, `isize`, `usize`,
  and arbitrary-width integers such as `u1`, `u3`, `i7`, `u12`, `u24`),
  IEEE-754 `f32` and `f64`, exhaustive and non-exhaustive enums, arrays
  `[N]E` (including sentinels), structs (regular, `packed`, `extern`, and
  tuples, skipping `comptime` fields), optionals `?E`, and tagged unions
  (`union(enum)`, `union(enum(Int))`, `union(ExplicitEnum)`, and
  `union(NonExhaustiveEnum)`). For tagged unions, `ziguard.any` recursively
  populates inhabited payload fields, skips `noreturn` fields, selects strictly
  among declared inhabited variants without emitting invalid unnamed tags, and
  rejects untagged (`union`, `extern union`, `packed union`) and uninhabited
  (`union(enum) {}` or all-`noreturn`) unions at compile time. Raw pointers and
  slices are rejected at compile time because unconstrained addresses are
  unsound; construct a fixed-size backing array with `ziguard.any([N]E)` or
  `ziguard.anySlice(&backing)` instead.
- `ziguard.assume(cond: bool)`: constrains symbolic execution to paths where
  `cond` holds.
- `ziguard.assert(cond: bool, msg: []const u8)`: proves `cond` holds on every
  reachable path. String literal messages surface directly in failure reports
  alongside the mapped `.zig` `file:line:col` and source line.
- `ziguard.cover(cond: bool)`: registers an independent CBMC reachability goal
  at the call site. `ziguard verify` enforces that at least one `cover` goal
  exists and every goal is reachable unless you pass `--allow-no-cover` or
  `--no-cover`. Place `ziguard.cover` calls *after* all `ziguard.assume`
  preconditions (for example, on postconditions) so an unreachable assumption
  later in the function cannot hide behind an earlier `cover`.
- `pub const panic = ziguard.panic;`: wires all 28 Zig runtime safety panic
  hooks directly to CBMC assertions without pulling in hosted formatting or
  Debugging With Attributed Record Formats (DWARF) unwinding bloat (see the
  known Zig `-ofmt=c` limitations section below).

Arrays with length greater than `64` populate elements via a runtime `for`
loop inside `ziguard.any([N]E)` and require `--unwind >= len + 1` when CBMC's
unwinding assertions are active.

### Convenience helpers

ziguard provides two convenience helpers built on `ziguard.any`:

- `ziguard.anyRange(comptime T: type, min: T, max: T) T`: returns a symbolic
  integer of type `T` in the inclusive range `[min, max]`. Both bounds may be
  compile-time or runtime (symbolic) values, and full signed or unsigned ranges
  (including `minInt`..`maxInt` and zero-bit integers) work without overflow.
  Only integer types are accepted; floating-point and non-integer types are
  rejected at compile time because Not-a-Number (NaN) and signed zeros break
  ordering (use `ziguard.assume(std.math.isFinite(x))` explicitly for finite
  floats). If `min > max`, `anyRange` fails loudly via a CBMC assertion
  (`ziguard.anyRange: min must be <= max`) at the caller's `.zig:line:col`
  instead of emitting a vacuous assumption.
- `ziguard.anySlice(backing: anytype) []Elem`: populates a caller-owned mutable
  backing array (`*[N]Elem`, including over-aligned pointers) in place with
  symbolic elements and returns a prefix slice `backing[0..len]` with symbolic
  length `0 <= len <= N`. Requiring caller-owned storage guarantees the
  returned slice never dangles. By-value arrays, `const`, `volatile`, or
  `allowzero` pointers, sentinel-terminated arrays, and under-aligned backing
  pointers are rejected at compile time. Arrays with `N == 0` return
  `backing[0..0]` with zero symbolic calls; `1 <= N <= 64` unrolls via
  `inline for` (zero runtime loops); `N > 64` uses a runtime `for` loop and
  requires `--unwind >= N + 1` when unwinding assertions are active.

```zig
const Command = union(enum) {
    noop: void,
    set_limit: u16,
};

pub export fn proof_command_and_slice() void {
    const cmd = ziguard.any(Command);
    const step = ziguard.anyRange(u8, 1, 8);
    var backing: [8]u8 = undefined;
    const payload = ziguard.anySlice(&backing);

    ziguard.assert(step >= 1 and step <= 8, "step stays within [1, 8]");
    ziguard.assert(payload.len <= backing.len, "slice stays in backing array");
    ziguard.cover(cmd == .noop and payload.len == 0);
    ziguard.cover(cmd == .set_limit and payload.len > 0);
}
```

## Verifying allocator use

ziguard supports a two-tier strategy for proving heap-allocating Zig code
free of Out-Of-Memory (OOM) mishandling, leaks, and allocator contract bugs:

| Tier | Allocator | Best for | What it checks |
| --- | --- | --- | --- |
| Tier 1 | `std.heap.FixedBufferAllocator` | Zero-overhead baseline proofs | Bounds, alignment, and capacity OOM. Only reclaims Last-In First-Out (LIFO) tail frees; does not catch leaks, double frees, wrong-size frees, or `usize` overflow on huge sizes. |
| Tier 2 | `ziguard.CheckedAllocator(max_live)` | OOM, leak, and allocator contract proofs | Leaks, double frees, unowned or interior frees, wrong-length or wrong-alignment frees and resizes, resize of freed pointers, zero-length raw alloc/resize, `max_live` overflow, and overflow-safe OOM fault injection. |

### `ziguard.CheckedAllocator(max_live)`

`ziguard.CheckedAllocator(comptime max_live: usize)` (with `max_live` in
`1..64`) is a pure-Zig, single-buffer allocator that tracks up to `max_live`
simultaneously live allocations using unrolled `inline for` loops (adding zero
runtime loops to your proof). Configure it with `ziguard.AllocatorOptions`:

- `oom: ziguard.OomMode = .capacity_only`:
  - `.capacity_only`: fails only when the backing buffer runs out of capacity
    or requested size arithmetic overflows `usize`.
  - `.nondet`: nondeterministically fails any allocation (and in-place
    `resize`/`remap` growth) via `ziguard.any(bool)` to explore every OOM
    recovery path.
  - `.fail_after: usize`: fails once `alloc_attempts >= limit` (`0` fails the
    first allocation, `1` allows one and fails the second). Pass a symbolic
    `ziguard.anyRange(usize, 0, k)` for linear single-cutoff OOM proofs on
    memory-constrained hosts instead of exponential `.nondet` branching.
- `nondet_resize_fail: bool = false`: when `true`, `resize`/`remap` growth may
  nondeterministically decline in-place growth even under `.capacity_only` or
  `.fail_after`, exercising `Allocator.realloc` relocation paths.

Always pair `init` immediately with `defer ca.assertNoLeaks();` so early OOM
or error returns (`catch return`) never skip leak detection. Use
`ca.liveCount()` and `ca.liveBytes()` to assert intermediate allocation counts
and live byte totals. Injected OOM and capacity or overflow OOM are evaluated
before checking `max_live`; exhausting `max_live` while buffer capacity remains
fails loudly (`ziguard.CheckedAllocator: max_live exceeded`) rather than
masquerading as OOM.

```zig
fn allocatePair(
    gpa: std.mem.Allocator,
    ca: *const ziguard.CheckedAllocator(4),
) error{OutOfMemory}!void {
    const first = try gpa.alloc(u8, 8);
    errdefer gpa.free(first);

    const second = try gpa.alloc(u8, 8);
    defer gpa.free(second);
    defer gpa.free(first);

    ziguard.assert(ca.liveBytes() == 16, "two 8-byte blocks are live");
    ziguard.cover(ca.liveCount() == 2);
}

pub export fn proof_oom_cleanup() void {
    var buf: [64]u8 align(8) = undefined;
    var ca = ziguard.CheckedAllocator(4).init(&buf, .{ .oom = .nondet });
    defer ca.assertNoLeaks();

    if (allocatePair(ca.allocator(), &ca)) |_| {
        ziguard.cover(ca.liveCount() == 0);
    } else |_| {
        ziguard.cover(ca.liveCount() == 0);
    }
}
```

### Sizing buffers and solver bounds

- **Monotonic bump index**: `CheckedAllocator` never rewinds its bump offset on
  `free` or shrink, so freed addresses are never reissued (making double-free
  detection immune to address-reuse errors). Size `buffer` for the *total*
  bytes allocated across the proof path (not only peak live bytes), plus
  alignment padding headroom. Align stack buffers (`align(8)` or `align(16)`)
  for predictable byte budgets across host and freestanding targets.
- **Relocating `realloc`**: reserve at least one extra `max_live` slot when
  verifying `Allocator.realloc`, because relocation holds both the old and new
  allocations simultaneously while copying.
- **Object table and memory limits**: if a multi-proof file with allocators
  approaches CBMC's default 256-object limit (such as
  `examples/allocators/checked.zig`), pass `--object-bits 10`. On
  memory-constrained hosts, run build verification targets sequentially with
  `zig build verify -j1` or `zig build self-test -j1`.

### Use-after-free boundary

`CheckedAllocator` loudly catches allocator Application Programming Interface
(API) Use-After-Free (UAF) violations (`free`, `resize`, or `remap` on an
already-freed pointer, even after its ledger slot is reused). Because all
allocations live inside one caller-owned backing buffer (a single CBMC object,
which keeps `Allocator.realloc` relocation copies same-object safe under
`--pointer-check`), raw dangling pointer dereferences after `free` are not
caught by CBMC `--pointer-check` in this single-buffer model. Complement
`CheckedAllocator` proofs with native `zig build test` unit tests running under
`std.heap.SafeAllocator`.

### Standard-library allocator caveats

- **Avoid `std.testing.FailingAllocator` in CBMC harnesses**: it pulls in
  `std.Io.Threaded` and triggers ziguard's bloat detector (`bloat_error`). Use
  `ziguard.CheckedAllocator` with `.oom = .nondet` or
  `.oom = .{ .fail_after = ... }` instead.
- **Avoid cross-object `@memcpy` in `Allocator.dupe` and `ArrayList`**:
  `Allocator.dupe` (copying from an external buffer into an allocated block)
  and `std.ArrayList.empty` / `std.ArrayList.initCapacity` trigger Zig
  `-ofmt=c`'s cross-object `@memcpy` `same object violation` under CBMC
  `--pointer-check`. Copy disjoint buffers with `@memmove` or
  `std.mem.copyForwards`, and use `std.ArrayList.initBuffer` with
  `appendBounded` for fixed-capacity lists.
- **`ArrayList` growth step**: dynamic `std.ArrayList` growth adds
  `cache_line / @sizeOf(T)` elements per growth step, which can rapidly
  exhaust compact verification buffers.

## CLI reference

Run `ziguard help` to print usage from the installed binary.

### Commands

```bash
ziguard verify [options] [--] <file-or-dir>...
ziguard list [--filter <substr>] [--json] [--] <file-or-dir>...
ziguard version   # aliases: --version, -V
ziguard help      # aliases: --help, -h
```

Use `--` to terminate flag parsing when an input filename starts with `-`.
`ziguard list` accepts only `--filter`, `--json`, and `-h`/`--help`; passing
`verify`-only flags to `list` exits with status `2`.

Common invocations:

```bash
# Discover proof_* harnesses using Zig's Abstract Syntax Tree (AST) parser:
ziguard list examples/

# Verify a file or directory with an explicit loop bound and target:
ziguard verify --unwind 16 --target riscv64-freestanding proofs/

# Verify a harness importing a production module and emit JSON:
ziguard verify --dep math=src/math.zig --json proofs/math_proof.zig
```

### Options

| Flag | Default | Description |
| --- | --- | --- |
| `--unwind <N>` | unset | Set CBMC loop unwind bound (`1..1000000`). CBMC enforces `--unwinding-assertions` on every run. |
| `--target <triple>` | native host | Explicit Zig compilation target triple (for example `riscv64-freestanding` or `x86_64-freestanding`). Must match the host `goto-cc` C preprocessor data model and byte order. |
| `--optimize <mode>` | `Debug` | Zig optimization mode (`Debug` or `ReleaseSafe`). `ReleaseFast` and `ReleaseSmall` are rejected because they strip Zig runtime safety checks. |
| `--timeout <sec>` | `60` | Wall-clock timeout in seconds per CBMC invocation (`1..3600`). |
| `--cover` | enabled | Enforce CBMC `--drop-unused-functions --cover cover` reachability checks. |
| `--no-cover` | disabled | Skip the CBMC reachability pass. |
| `--allow-no-cover` | disabled | Permit harnesses with `0` `ziguard.cover` goals without failing. |
| `--object-bits <N>` | CBMC default | Pass `--object-bits <N>` (`1..32`) to CBMC (useful for wide types such as `u256` or large harnesses). |
| `--filter <substr>` | unset | Run or list only `proof_*` functions whose names contain `<substr>`. |
| `--dep <name>=<path>` | none | Repeatable production Zig module import exposed via `@import("<name>")` (up to `128` modules; reserves `root`, `ziguard`, `std`, and `builtin`). Sibling `--dep` modules can import one another for diamond dependency graphs. |
| `--zig-lib <dir>` | `zig env` | Override Zig's standard library directory containing `zig.h`. |
| `--shim <path>` | bundled | Override the path to `shim/cbmc.h`. |
| `--ziguard-lib <path>` | bundled | Override the path to `src/lib.zig`. |
| `--json` | disabled | Emit machine-readable JSON output for `verify` or `list`. |
| `--verbose` | disabled | Include raw C trace variables alongside mapped Zig counterexample variables on failure. |
| `-h`, `--help` | — | Display CLI help and exit `0`. |

### Exit codes

- `0`: every discovered harness passed safety verification (and reachability
  checks when `--cover` is active), or `list` / `version` / `help` succeeded
  (`ziguard list` exits `0` even when zero harnesses match).
- `1`: at least one harness failed verification, failed coverage, hit a
  compile/bloat/target-layout/tool/timeout/output-limit error, or zero
  `proof_*` harnesses were found during `verify`.
- `2`: invalid CLI command, unknown flag, `verify`-only flag passed to `list`,
  missing input paths, invalid `--dep` specification, out-of-range integer, or
  forbidden `--optimize` mode.

### JSON report format

Passing `--json` to `ziguard list` emits a JSON array of discovered harnesses:
`[{ "file", "function", "line" }]`.

Passing `--json` to `ziguard verify` emits an object with top-level `version`,
`passed`, `failed`, `total`, and a `results` array. Each result entry records:

- `file`, `function`, `status`, and `reason`
- `location` (`file`, `line`, `column`, `source_line`) or `null`
- `counterexample` (list of `{ "name", "value" }` bindings)
- `properties_checked`
- `cover` (`checked`, `covered`, `total`, `unsatisfied`)

Possible `status` values are `pass`, `fail`, `cover_fail`, `no_body_error`,
`bloat_error`, `compile_error`, `timeout`, `output_limit`, and `tool_error`.

When `--json` is set and CLI argument parsing, harness discovery (such as a
Zig syntax error), or workspace setup fails before verification runs, ziguard
still emits valid JSON on `stdout` containing `"version"` and `"error"` (plus
zeroed counts and an empty `"results"` array for `verify`).

## Integrating with `build.zig`

Fetch ziguard into your project's `build.zig.zon` from a release archive or
git URL (or reference a local checkout with `.path = "../ziguard"`):

```bash
zig fetch --save git+https://github.com/diodesign/ziguard#v26.2.0
```

Then import `@import("ziguard")` in `build.zig` and wire proofs into
Continuous Integration (CI) with `ziguard.addVerifyStep` (returning
`*std.Build.Step`) or `ziguard.addVerifyRun` (returning `*std.Build.Step.Run`):

```zig
const std = @import("std");
const ziguard = @import("ziguard");

pub fn build(b: *std.Build) void {
    // Do not pass a cross-compiled `.target` here: the `ziguard` CLI binary
    // must run on the host build machine. Pass cross targets in
    // `VerifyOptions.target` below.
    const ziguard_dep = b.dependency("ziguard", .{});
    const verify = ziguard.addVerifyStep(b, ziguard_dep, .{
        .root_source_file = b.path("proofs/math_proof.zig"),
        .imports = &.{
            .{ .name = "math", .source_file = b.path("src/math.zig") },
        },
        .target = "riscv64-freestanding",
        .unwind = 16,
    });
    b.step("verify", "Run formal verification proofs").dependOn(verify);
}
```

### `VerifyOptions` fields

| Field | Type | Default | Role |
| --- | --- | --- | --- |
| `root_source_file` | `?std.Build.LazyPath` | `null` | Single proof file or directory passed to `ziguard verify`. |
| `root_source_files` | `[]const std.Build.LazyPath` | `&.{}` | Multiple proof files or directories verified in one step. |
| `imports` | `[]const ModuleImport` | `&.{}` | Production Zig modules passed via `--dep <name>=<source_file>`. |
| `extra_inputs` | `[]const std.Build.LazyPath` | `&.{}` | Additional files tracked for Zig build cache invalidation (such as relative `@import` submodules). |
| `unwind` | `?u32` | `null` | Passes `--unwind <N>`. |
| `target` | `?[]const u8` | `null` | Passes `--target <triple>`. |
| `optimize` | `?[]const u8` | `null` | Passes `--optimize <mode>` (`Debug` or `ReleaseSafe`). |
| `timeout_secs` | `?u32` | `null` | Passes `--timeout <sec>`. |
| `object_bits` | `?u32` | `null` | Passes `--object-bits <N>`. |
| `cover` | `bool` | `true` | Passes `--no-cover` when set to `false`. |
| `allow_no_cover` | `bool` | `false` | Passes `--allow-no-cover` when set to `true`. |
| `filter` | `?[]const u8` | `null` | Passes `--filter <substr>`. |
| `json` | `bool` | `false` | Passes `--json`. |
| `verbose` | `bool` | `false` | Passes `--verbose`. |
| `passthru_args` | `bool` | `true` | Forwards `zig build verify -- <args>` to `ziguard`. |

## Scaling to large projects and 16-32 GiB hosts

Large systems projects (such as bare-metal hypervisors or kernels) can verify
production modules directly without duplicating logic or exhausting RAM on
16-32 GiB workstations:

- **Pass build options via `VerifyOptions.imports`**: `std.Build.Step.Options`
  exposes `options.getOutput()`, which is a `std.Build.LazyPath`. Wire it as
  `.{ .name = "config", .source_file = config_opts.getOutput() }` in
  `VerifyOptions.imports`, and list transitive relative `@import` submodules in
  `VerifyOptions.extra_inputs` for accurate build-cache invalidation.
- **Mock bare-metal `extern` symbols and inline `asm` in Zig**: ziguard
  rejects inline assembly loudly because CBMC skips inline asm side effects and
  havocs outputs. Gate hardware Control and Status Register (CSR) and
  Memory-Mapped I/O (MMIO) paths behind a comptime flag (such as
  `is_mock_hw = builtin.is_test or config.formal_verify`), guard the production
  entry point with a `comptime` `@compileError` if `formal_verify` is enabled
  outside tests, and satisfy `extern fn` / `extern const` linker symbols with
  type-checked Zig `@export` mocks rather than untyped C stubs.
- **Schedule proofs within 16-32 GiB RAM via Zig's `Step.max_rss`**: create one
  `ziguard.addVerifyRun(...)` step per proof file (or heavy `--filter` slice).
  Measure each step's peak Resident Set Size (RSS) once with
  `zig build verify-<name> --summary all`, set
  `run.step.max_rss = measured_bytes * 3 / 2` on the returned
  `*std.Build.Step.Run`, and invoke `zig build verify --maxrss 10G` on 16 GiB
  hosts (or `--maxrss 24G` on 32 GiB hosts). Zig packs independent steps up to
  the memory budget and fails any step whose peak exceeds its declared cap. Use
  `zig build verify -j1` as a strict single-process fallback.
- **Atomics, `secureZero`, and `undefined` semantics**: `std.atomic.Value`,
  `std.atomic.spinLoopHint()`, and `std.crypto.secureZero` verify cleanly with
  no shim additions. Atomics are modeled sequentially (no multi-thread
  interleavings or weak-memory reorderings). In both `Debug` and `ReleaseSafe`,
  Zig `-ofmt=c` fills `undefined` locals with concrete `0xaa` bytes rather than
  symbolic values; initialize symbolic state explicitly with `ziguard.any`.

## Known Zig `-ofmt=c` limitations

Because ziguard relies on the stock Zig C backend (`-ofmt=c`, tested on Zig
`0.17.0` and higher) and CBMC `6.8.0` with `--pointer-check` enabled, three
upstream behaviors apply:

- **`@enumFromInt` and `@errorCast`**: Zig's `-ofmt=c` backend omits the
  runtime safety checks for `@enumFromInt` (`invalidEnumValue`) and narrowing
  `@errorCast` (`unexpectedErrorCode`) in both `Debug` and `ReleaseSafe`.
  Validate integer-to-enum conversions explicitly (for example via
  `std.enums.fromInt` or an exhaustive `switch`) and match error sets
  explicitly when verifying untrusted inputs.
- **Cross-buffer `@memcpy`**: Zig's `-ofmt=c` backend emits its `@memcpy`
  alias check using raw pointer relational comparisons (`>=`) across distinct
  objects, which violates ISO C11 6.5.8p5 under CBMC `--pointer-check` and
  fails with `same object violation`. Use `@memmove` or `std.mem.copyForwards`
  for disjoint buffers; ziguard keeps `--pointer-check` enabled to catch null
  and dangling pointers and appends an actionable hint when this occurs.
- **`@setRuntimeSafety(false)` with `unreachable`**: disabling runtime safety
  lowers `unreachable` to `__builtin_unreachable()`, which CBMC treats as
  `__CPROVER_assume(0)` rather than a failing assertion.

---

Next: [Examples walkthrough](examples.md) ·
[Architecture and technical details](architecture.md) ·
[Development standards](development.md) ·
[Documentation index](index.md)
