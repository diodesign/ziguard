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
  tuples, skipping `comptime` fields), and optionals `?E`. Raw pointers and
  slices are rejected at compile time because unconstrained addresses are
  unsound; construct a fixed-size backing array with `ziguard.any([N]E)` and
  slice or point into it instead.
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
zig fetch --save <ziguard-release-tarball-or-git-url>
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
