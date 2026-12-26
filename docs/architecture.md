# Architecture and technical details

This document explains how ziguard lowers Zig proofs (requiring Zig `0.17.0` or
higher) to the C Bounded Model Checker (CBMC), enforces anti-drift soundness
guarantees, maps failures back to `.zig` sources, and verifies its own
codebase.

## Verification pipeline

Running `ziguard verify` executes seven deterministic stages inside an
isolated, owner-only (`0o700`) temporary directory under `$TMPDIR` (defaulting
to `/tmp`) that is always removed on exit:

1. **Abstract Syntax Tree (AST) harness discovery** (`src/cli/discover.zig`):
   parses input `.zig` files with Zig's `std.zig.Ast` to locate top-level
   zero-argument `pub export fn proof_*()` functions, ignoring comments,
   string literals, non-exported functions, and parameterized functions.
2. **Target layout resolution** (`src/cli/pipeline/target.zig`): resolves the
   explicit `--target` triple (or native host triple) via `std.Target.Query`,
   classifies its C data model (`LP64`, `LLP64`, or `ILP32`) and byte order,
   and rejects any target whose layout disagrees with the host `goto-cc` C
   preprocessor before compilation begins.
3. **Zig C backend emission** (`src/cli/pipeline/compile.zig`): compiles each
   unique root file once with `zig build-obj -ofmt=c -fno-valgrind -target
   <triple>` in a safety-checked mode (`-ODebug` or `-OReleaseSafe`), wiring
   `--dep` graphs and placing `--cache-dir` inside the ephemeral temporary
   workspace. Disabling Valgrind instrumentation avoids inline-assembly client
   requests emitted inside `std.mem` helpers on Linux `Debug` builds.
4. **Hosted panic bloat and inline-assembly scan**
   (`src/cli/pipeline/c_scan.zig`): lexes the emitted C (tracking string
   literals, char literals, `//`, and `/* ... */` comments), fails loudly with
   `bloat_error` if hosted `debug_defaultPanic`, `Io_Threaded`, or
   `debug_Dwarf_` markers appear, and fails loudly with `compile_error` if any
   inline assembly statement appears outside the exact zero-operand,
   zero-clobber CPU hints emitted by `std.atomic.spinLoopHint()`.
5. **GOTO binary lowering** (`src/cli/pipeline/compile.zig`): invokes
   `goto-cc -Wall -Wextra` with explicit layout flags (`--64`/`--32`,
   `--little-endian`/`--big-endian`, `-DZIGUARD_EXPECT_*`), `-I<zig-lib-dir>`,
   and `-include shim/cbmc.h`.
6. **Safety verification and reachability passes** (`src/cli/pipeline.zig`,
   `src/cli/pipeline/cover.zig`, `src/cli/pipeline/verdict.zig`): runs `cbmc`
   with `--json-ui`, explicit data-model/endianness flags, and strict safety
   checks; if safety verification passes and `--cover` is active, runs a
   second `cbmc --drop-unused-functions --cover cover` reachability pass.
7. **Source mapping and reporting** (`src/cli/source_map.zig`,
   `src/cli/counterexample.zig`, `src/cli/report.zig`): maps C failure lines,
   custom `ziguard.assert` messages, unsatisfied cover goals, and concrete
   counterexample bindings back to original `.zig` `file:line:col` coordinates
   for human or JavaScript Object Notation (JSON) output.

## Anti-drift and soundness guarantees

### Zig runtime safety hooks (`src/lib/panic.zig`)

On hosted targets (such as `x86_64-linux`), `std.debug.defaultPanic` pulls in
Executable and Linkable Format (ELF) and Debugging With Attributed Record
Formats (DWARF) unwinding, `std.Io.Threaded`, formatting loops, and allocator
machinery on every Zig safety check, causing C bloat and CBMC timeouts.
Setting `pub const panic = ziguard.panic;` wires all 28 Zig runtime safety
panic hooks (`call`, `sentinelMismatch`, `unwrapError`, `outOfBounds`,
`startGreaterThanEnd`, `inactiveUnionField`, `sliceCastLenRemainder`,
`reachedUnreachable`, `unwrapNull`, `castToNull`, `incorrectAlignment`,
`invalidErrorCode`, `unexpectedErrorCode`, `integerOutOfBounds`,
`integerOverflow`, `shlOverflow`, `shrOverflow`, `divideByZero`,
`exactDivisionRemainder`, `integerPartOutOfBounds`, `corruptSwitch`,
`shiftRhsTooBig`, `invalidEnumValue`, `forLenMismatch`, `copyLenMismatch`,
`memcpyAlias`, `noreturnReturned`, and `loadUninstantiableType`) directly to
loop-free `ziguard_panic_*` assertions with zero formatting overhead. Any
check that Zig's `-ofmt=c` backend emits routes straight to its corresponding
CBMC assertion (see [Trusted Computing Base (TCB) boundaries](#tcb-boundaries)
for upstream Zig `-ofmt=c` omissions).

A compile-time reflection unit test in `src/lib/panic.zig` asserts exact
1-to-1 parity with `std.debug.no_panic` and `std.debug.simple_panic`.

### Minimal CBMC compatibility shim (`shim/cbmc.h`)

`shim/cbmc.h` is injected via `goto-cc -include` and contains only sound,
documented bridges for observed CBMC `6.8.0` / Zig `zig.h` incompatibilities:

- **Compile-time layout guards**: `_Static_assert` checks gated on
  `ZIGUARD_EXPECT_PTR_BITS`, `ZIGUARD_EXPECT_LONG_BITS`, and
  `ZIGUARD_EXPECT_BIG_ENDIAN` verify `sizeof(void *)`, `sizeof(uintptr_t)`,
  `sizeof(long)`, and `__BYTE_ORDER__` match Zig's resolved target.
- **CBMC built-ins**: explicit prototypes for `__CPROVER_assume` and
  `__CPROVER_assert`, plus an external (non-`static`) `__CPROVER_cover`
  definition taking `__CPROVER_bool` so normal verification does not raise
  `no-body.__CPROVER_cover` while `--cover cover` still instruments every
  call site across translation units.
- **Trap and return-address bridges**: maps `__builtin_trap()` (`zig_trap()`)
  to `__CPROVER_assert(0, ...)` + `__CPROVER_assume(0)`, and maps
  `__builtin_return_address` / `__builtin_extract_return_addr` to
  `((void *)0)` matching `zig.h`'s own non-GNU fallback.
- **Panic and assert helpers**: `static inline` `ziguard_panic_*` helpers for
  all 28 panic hooks and `ziguard_assert(cond, msg_ptr, msg_len)` (which
  supplies a C string literal to `__CPROVER_assert` without dereferencing Zig
  slice metadata).

### Strict CBMC flags and matched target layouts

Every safety verification run invokes `cbmc` with:

- Explicit target layout flags (`--64`/`--32`, `--LP64`/`--LLP64`/`--ILP32`,
  `--little-endian`/`--big-endian`) matching `zig build-obj -ofmt=c -target`
  and `goto-cc`
- `--bounds-check`, `--pointer-check`, `--signed-overflow-check`,
  `--div-by-zero-check`, `--unwinding-assertions`, and `--json-ui`

The verdict classifier (`src/cli/pipeline/verdict.zig`) returns `pass` if and
only if CBMC exits `0`, reports `cProverStatus == "success"`, has `0` failed
properties, has `0` `no-body` failures, has no CBMC `ERROR` messages, and
(when `--cover` is enabled) satisfies 100% of at least one `ziguard.cover`
goal (`totalGoals > 0` unless `--allow-no-cover` is set). Any failing
unwinding assertion, `no-body` check, timeout, or incompatible
cross-Application Binary Interface (ABI) / cross-endianness target fails
loudly.

### Source mapping and counterexample diagnostics

`src/cli/source_map.zig`, `src/cli/source_map/index.zig`, and
`src/cli/source_map/imports.zig` map CBMC trace locations back to original
`.zig` `file:line:col` coordinates:

- Supports both C `#line <N> "<file>"` directives and Zig `-ofmt=c`
  function/relative comments (`/* module.func */`, `/* module.Type.method */`,
  `/* rel_line:col */`, and `/* inline:... */`).
- Recursively indexes relative `@import("...zig")` submodules via
  `std.zig.Ast` so failures inside nested production modules map to the leaf
  `.zig` file instead of the caller.
- Disambiguates root-versus-`--dep` stem collisions using AST function line
  spans and caller source-line hints, refusing to guess when ambiguous.
- Retains both the early prefix and failing tail of long CBMC traces
  (`src/cli/cbmc/trace.zig`), correlates `/* dbg_var_val:<name> */` and
  `/* dbg_var_ptr:<name> */` comments with Zig variable names, and recovers
  string literal messages passed to `ziguard.assert(cond, msg)` from emitted
  `__anon_N` constants (`src/cli/counterexample.zig`).

### Security hardening

- **Zero shell invocation**: spawns `zig`, `goto-cc`, and `cbmc` strictly via
  argv arrays (`std.process.spawn`).
- **Asset hijack defense**: resolves bundled `shim/cbmc.h` and `src/lib.zig`
  strictly relative to the executable's install layout (`../share/ziguard/`
  before build-tree fallbacks), never allowing Current Working Directory (CWD)
  or shared parent files to shadow them.
- **Bounded execution**: enforces wall-clock deadlines with `SIGKILL`
  escalation (preventing `SIGTERM`-ignoring CBMC runs from deadlocking on full
  pipes) and caps captured `stdout` (`64 MiB`) and `stderr` (`4 MiB`).

## Repository layout

| Path | Role |
| --- | --- |
| `src/lib.zig`, `src/lib/panic.zig`, `src/lib/allocator.zig` | Core primitives (`any`, `assume`, `assert`, `cover`), convenience helpers (`anyRange`, `anySlice`), 28-method Zig panic namespace, and `CheckedAllocator`. |
| `src/cli.zig`, `src/cli/` | Modular Command-Line Interface (CLI) driver (`args`, `discover`, `pipeline`, `pipeline/compile`, `pipeline/assets`, `pipeline/c_scan`, `pipeline/cover`, `pipeline/process`, `pipeline/target`, `pipeline/verdict`, `cbmc`, `cbmc/trace`, `source_map`, `source_map/index`, `source_map/imports`, `counterexample`, `counterexample/assert_msg`, `report`). |
| `shim/cbmc.h` | Minimal sound CBMC compatibility header injected via `goto-cc -include`. |
| `examples/` | Guided tour covering alignment, runtime safety, bounded loops, reachability, rich Zig types, tagged unions, allocator verification, and the standalone `examples/showcase/` Zig package. |
| `proofs/` | Formal self-verification proofs verifying ziguard's own `src/cli/` argument parser, stem sanitizer, bloat/inline-asm detectors, source mapper, counterexample helpers, target layout checker, and anti-drift verdict classifier. |
| `tests/` | Declarative 75-case CBMC drift-prevention suite (`cases.json`, `runner.py`, `run.sh`), CLI/hardening/release/downstream integration tests (`cli.py`, `hardening.py`, `release_checks.py`, `consumer.py`), and examples/showcase integration tests (`examples.py`). |
| `docs/` | Project documentation (`index.md`, `usage.md`, `examples.md`, `architecture.md`, `development.md`). |

## Formal self-verification and Trusted Computing Base (TCB)

ziguard formally verifies its own security- and soundness-critical production
code under `proofs/` (`zig build verify-self`), importing `src/cli/` directly
via `--dep`:

| Proof file | Production module(s) verified | Key invariants proven |
| --- | --- | --- |
| `proofs/args.zig` | `src/cli/args.zig` | `parseDepSpec` never panics on bounded symbolic buffers, rejects reserved module names (`root`, `ziguard`, `std`, `builtin`), validates every Zig identifier byte, and blocks leading-`-` flag injection and NUL bytes. `Optimize.zigFlag()` can never emit `-OReleaseFast` or `-OReleaseSmall`, and `parseBoundedU32`, `validatePathArg`, and `validateNonFlagValue` enforce exact bounds. |
| `proofs/compile.zig` | `src/cli/pipeline/c_scan.zig` (via `compile.zig`) | `sanitizeStemInto` never panics, clamps inputs longer than `64` bytes cleanly, and emits `1..64` bytes strictly inside `[A-Za-z0-9_-]`. `parseZigEnvLibDir` returns non-empty, in-bounds, quote-free `.lib_dir` slices, `detectBloatSymbol` lexes C strings, character literals, and comments without hiding hosted-panic bloat markers, and `detectInlineAsm` rejects inline assembly while permitting only exact `std.atomic.spinLoopHint()` no-op hints. |
| `proofs/source_map.zig` | `src/cli/source_map.zig`, `src/cli/source_map/index.zig`, `src/cli/counterexample.zig` | `stemFromPath`, `getSourceLine` (including `0`, `maxInt(usize)`, and Carriage-Return Line-Feed (CRLF) lines), `parseRelLineCol`, exact saturating `computeAbsoluteLine`, `stripZigMangledSuffix`, `lineAssignsLhs`, `lhsFieldSuffix`, `isPaddingLhs`, and `isCbmcSsaValue` never panic, overflow, underflow, or index out of bounds on arbitrary symbolic inputs. |
| `proofs/verdict.zig` | `src/cli/pipeline/verdict.zig`, `src/cli/pipeline/process.zig`, `src/cli/pipeline/target.zig`, `src/cli/cbmc/trace.zig` | `termExitedZero` returns `true` if and only if the process exited cleanly with status `0`. `classifyVerdict` never returns `.passed` on any verification failure, `no-body` failure, tool error, non-zero exit, unsatisfied cover goal, or disallowed zero-goal cover, with 100% `ziguard.cover` reachability. `isNoiseLhs` never panics and filters internal `__CPROVER_` and `goto_symex$` symbols. `classifyLayout` and `checkHostCompat` classify `LP64`/`LLP64`/`ILP32` layouts faithfully and reject every pointer-width, C-data-model, and byte-order mismatch. |

### TCB boundaries

- **Bounded input lengths**: symbolic byte-buffer proofs check all possible
  byte values up to explicit buffer lengths with `--unwinding-assertions`.
- **Dynamic parsers and Operating System (OS) Input/Output (I/O)**: unit tests
  under `std.heap.SafeAllocator` and `FailingAllocator` (`zig build test`)
  plus end-to-end integration tests (`zig build self-test`) validate
  `std.zig.Ast`, `std.json`, `std.process.spawn`, and filesystem operations.
- **External toolchain binaries and C-backend gap**: ziguard verifies the C
  emitted by `zig build-obj -ofmt=c` in `Debug` or `ReleaseSafe`, not the
  shipped Low Level Virtual Machine (LLVM) machine binary, and relies on
  CBMC's Boolean Satisfiability (SAT) solver backend. The 75-case
  drift-prevention suite in `tests/cases.json` continuously audits
  `zig build-obj -ofmt=c`, `goto-cc`, `cbmc`, and `shim/cbmc.h`. See
  [`SECURITY.md`](../SECURITY.md) for verification scope and non-certification
  terms.
- **Inline assembly, atomics, and `undefined` fill**: CBMC skips inline
  assembly side effects and havocs outputs, so `c_scan.zig` rejects all inline
  assembly except the exact zero-operand, zero-clobber CPU hints emitted by
  `std.atomic.spinLoopHint()`. Atomic operations (`std.atomic.Value`) are
  modeled sequentially without multi-thread interleavings or weak-memory
  reordering. In both `Debug` and `ReleaseSafe`, Zig `-ofmt=c` fills
  `undefined` locals with concrete `0xaa` bytes rather than symbolic values.
- **`CheckedAllocator` single-buffer model and Use-After-Free (UAF) boundary**:
  `src/lib/allocator.zig` is pure Zig with zero additions to `shim/cbmc.h`.
  All allocations reside in one caller-owned backing buffer (a single CBMC
  object) with a strictly monotonic bump index, keeping `Allocator.realloc`
  relocation copies same-object safe under `--pointer-check` and making
  double-free, unowned-pointer, wrong-length, wrong-alignment, and allocator
  Application Programming Interface (API) UAF checks sound without address
  reuse. Because allocations share one CBMC object, raw dangling pointer
  dereferences after `free` are not caught by CBMC `--pointer-check`;
  complement allocator proofs with native `std.heap.SafeAllocator` unit tests.
- **Known upstream Zig `-ofmt=c` limitations**:
  - Zig's C backend omits runtime safety checks for `@enumFromInt`
    (`invalidEnumValue`) and narrowing `@errorCast` (`unexpectedErrorCode`) in
    both `Debug` and `ReleaseSafe`, even though both panic hooks are wired in
    `ziguard.panic`. Use explicit validation (`std.enums.fromInt` / `switch`)
    when verifying untrusted tags or error sets.
  - Zig's C backend emits cross-object pointer `>=` comparisons for its
    `@memcpy` alias check, causing CBMC `--pointer-check` to reject valid
    disjoint cross-buffer `@memcpy` calls (including `Allocator.dupe`,
    `std.ArrayList.empty`, and `std.ArrayList.initCapacity`) with
    `same object violation`. ziguard keeps `--pointer-check` enabled for null
    and dangling pointer soundness, emits an actionable diagnostic hint on
    `@memcpy` lines, and recommends `@memmove` or `std.mem.copyForwards` for
    disjoint buffers and `std.ArrayList.initBuffer` with `appendBounded` for
    fixed-capacity lists.
  - Inside `@setRuntimeSafety(false)`, `unreachable` lowers to
    `__builtin_unreachable()`, which CBMC treats as an assumption rather than
    a trap.

## Self-test and integration suites

Run `zig build self-test` (or `zig build self-test -j1` on memory-constrained
hosts) to execute all three verification suites:

- **Drift-prevention self-tests** (`tests/run.sh`, `tests/runner.py`,
  `tests/cases.json`): 75 must-pass and must-fail harnesses covering checked
  integer overflow, slice Out-Of-Bounds (OOB) and `start > end`, null optional
  unwrap, `unreachable`, division by zero, `@panic`, `std.debug.assert`,
  narrowing `@intCast`, null C pointer dereference, `@ptrFromInt`
  cast-to-null, dangling stack pointers, vacuous `assume` / unreachable
  `cover` / zero-goal rejection, insufficient versus sufficient `--unwind`,
  allocator contracts (`std.heap.FixedBufferAllocator` and
  `ziguard.CheckedAllocator` Out-Of-Memory (OOM), leaks, double-free,
  unowned/wrong-length/wrong-alignment free, zero-length raw alloc/resize,
  `max_live`, and resize of freed pointers), tagged unions (all forms,
  `noreturn` skipping, inactive-field panic, and unreachable variant cover),
  `ziguard.anyRange`, `ziguard.anySlice`, and atomic operations with
  `std.crypto.secureZero`. Enforces zero `goto-cc -Wall -Wextra` warnings,
  zero hosted panic bloat, exact failure matching with non-empty
  counterexample traces, loud `--cover` checks, and `timeout 60`.
- **CLI, hardening, and downstream consumer tests** (`tests/cli.py`,
  `tests/hardening.py`, `tests/consumer.py`): verifies CLI output, `--json`
  schema, mapped counterexamples, `@compileError` rejections and exact
  diagnostic messages for `CheckedAllocator`, tagged unions, `anyRange`, and
  `anySlice`, relative `@import` mapping, CWD and parent prefix shim-hijack
  defense, bloat detection, target layout rejection, diamond `--dep` graphs,
  `--object-bits`, runaway-trace termination, zero temp-directory leaks,
  installed `src/lib/allocator.zig` bundling, and an external Zig package
  adopting `ziguard.addVerifyStep`.
- **Examples and showcase integration tests** (`tests/examples.py`): verifies
  every tour example (must-pass and must-fail) and runs `zig build`,
  `zig build run`, `zig build test`, `zig build verify`, and the negative
  overlap demo inside `examples/showcase/`.

---

Next: [Usage and CLI reference](usage.md) ·
[Examples walkthrough](examples.md) ·
[Development standards](development.md) ·
[Documentation index](index.md)
