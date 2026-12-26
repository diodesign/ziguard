# ziguard self-verification proofs

ziguard uses itself to formally verify its own security- and soundness-critical
production code. Every proof harness in this directory imports the real Zig
modules under `src/cli/` directly via `--dep` so the compiler enforces zero
drift between the proofs and the shipped Command-Line Interface (CLI). For the
broader architecture overview, see
[`docs/architecture.md`](../docs/architecture.md).

## Running the self-verification suite

Run all self-verification proofs from the repository root:

```bash
zig build verify-self
```

Run both the guided tour examples and the self-verification suite together:

```bash
zig build verify
```

## Formal guarantees proven

| Proof file | Production module(s) verified | Key invariants proven |
| --- | --- | --- |
| `proofs/args.zig` | `src/cli/args.zig` | `parseDepSpec` never panics on bounded symbolic buffers, rejects reserved module names (`root`, `ziguard`, `std`, `builtin`), validates every byte of Zig identifiers, and blocks leading-`-` flag-injection paths and NUL bytes. `Optimize.zigFlag()` can never emit `-OReleaseFast` or `-OReleaseSmall`, and `parseBoundedU32`, `validatePathArg`, and `validateNonFlagValue` enforce exact bounds. |
| `proofs/compile.zig` | `src/cli/pipeline/c_scan.zig` (via `compile.zig`) | `sanitizeStemInto` never panics, clamps inputs longer than `64` bytes cleanly, and emits `1..64` bytes strictly inside `[A-Za-z0-9_-]` (ruling out `/`, `\`, `.`, NUL, and shell metacharacters). `parseZigEnvLibDir` returns non-empty, in-bounds, quote-free `.lib_dir` slices, `detectBloatSymbol` lexes C strings, character literals, and comments without hiding hosted-panic bloat markers, and `detectInlineAsm` rejects inline assembly while permitting only exact `std.atomic.spinLoopHint()` no-op hints. |
| `proofs/source_map.zig` | `src/cli/source_map.zig`, `src/cli/source_map/index.zig`, `src/cli/counterexample.zig` | `stemFromPath`, `getSourceLine` (including `0`, `maxInt(usize)`, and Carriage-Return Line-Feed (CRLF) lines), `parseRelLineCol`, exact saturating `computeAbsoluteLine`, `stripZigMangledSuffix`, `lineAssignsLhs`, `lhsFieldSuffix`, `isPaddingLhs`, and `isCbmcSsaValue` never panic, overflow, underflow, or index out of bounds on arbitrary symbolic inputs. |
| `proofs/verdict.zig` | `src/cli/pipeline/verdict.zig`, `src/cli/pipeline/process.zig`, `src/cli/pipeline/target.zig`, `src/cli/cbmc/trace.zig` | `termExitedZero` returns `true` if and only if the process exited cleanly with status `0`. `classifyVerdict` never returns `.passed` on any verification failure, `no-body` failure, tool error, non-zero exit, unsatisfied cover goal, or disallowed zero-goal cover, while 100% `ziguard.cover` proves every pass and fail outcome is reachable. `isNoiseLhs` never panics and filters internal `__CPROVER_` and `goto_symex$` symbols. `classifyLayout` and `checkHostCompat` classify LP64/LLP64/ILP32 layouts faithfully and reject every pointer-width, C-data-model, and byte-order mismatch. |

## Trusted Computing Base (TCB)

Bounded Model Checking (BMC) proves exact mathematical properties over the
modeled domain. Unit and integration tests validate the remaining TCB:

- **Bounded input lengths**: Symbolic byte-buffer proofs (`args.zig`,
  `compile.zig`, `source_map.zig`, and `isNoiseLhs`) check all
  possible byte values up to explicit buffer lengths with explicit `--unwind`
  bounds enforced by C Bounded Model Checker (CBMC) `--unwinding-assertions`.
- **Dynamic parsers and Operating System (OS) Input/Output (I/O)**:
  `std.heap.SafeAllocator` and `FailingAllocator` unit tests (`zig build test`)
  plus end-to-end tests (`zig build self-test`) validate `std.zig.Ast`,
  `std.json`, subprocess spawning (`std.process.spawn`), and filesystem
  operations.
- **External toolchain binaries**: The 75-case drift-prevention suite in
  `tests/cases.json` continuously audits `zig build-obj -ofmt=c`, `goto-cc`,
  `cbmc`, and `shim/cbmc.h`. See
  [`docs/architecture.md`](../docs/architecture.md) for known upstream Zig
  `-ofmt=c` limitations (`@enumFromInt`, `@errorCast`, and cross-buffer
  `@memcpy`).
