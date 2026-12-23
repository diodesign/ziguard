# zkani Self-Test Suite

Drift-prevention formal verification self-tests exercising `zkani.panic`
(Zig 0.17.0 runtime safety hooks), `zkani.any`, `zkani.assume`, `zkani.assert`,
`zkani.cover`, and CBMC 6.8.0 end-to-end (`zig build-obj -ofmt=c` ->
`goto-cc -Wall -Wextra` -> `cbmc --json-ui`).

## Running the Suite

```bash
# Run the full CBMC drift-prevention self-test suite directly:
./tests/run_self_tests.sh

# Or via the Zig build step:
zig build self-test

# Run native Zig comptime/unit tests (panic interface conformance & primitives):
zig build test
```

All temporary `.c` and `.goto` build artifacts are written to an ephemeral
directory under `/tmp/zkani-batch2-selftest-*` and removed on exit, leaving the
repository clean.

## Anti-Drift Enforcement Rules

`tests/run_self_tests.sh` enforces the following invariants on every run:

1. **Zero compiler warnings**: every generated C file compiled with
   `goto-cc -Wall -Wextra -include shim/zkani_cbmc_shim.h` must emit 0 warnings.
2. **Zero hosted panic bloat**: generated C must never pull in
   `debug_defaultPanic`, `Io_Threaded`, or `Dwarf_` symbols on either the
   default host target or `-target x86_64-freestanding`.
3. **Specific failure matching (must-fail cases)**: every must-fail verification
   harness must exit `10` (never a compile error, timeout, or `no-body` failure)
   and fail exclusively on its expected CBMC property/panic description.
4. **Loud `--cover cover` enforcement**: CBMC 6.8.0 exits `0` on
   `--cover cover` even when goals are `FAILED` (or when 0 goals exist). The
   runner parses `--json-ui` with `--drop-unused-functions` (isolating sibling
   harnesses in multi-proof files while still enforcing `zkani.cover` inside
   called helper functions) and fails loudly if `totalGoals == 0` or any goal
   is unsatisfied.
5. **Bounded execution**: every `cbmc` invocation is wrapped in `timeout 60`.

## Test Categories

| File | Coverage |
| --- | --- |
| `tests/integer_overflow.zig` | Unsigned overflow (`must-fail`), signed overflow (`must-fail`), overflow-safe checked arithmetic (`must-pass` + cover). |
| `tests/slice_bounds.zig` | Out-of-bounds slice indexing (`must-fail`), `start > end` sub-slicing (`must-fail`), bounds-checked slice access (`must-pass` + cover). |
| `tests/runtime_panics.zig` | Null optional unwrap, `unreachable`, division by zero, `@panic`, and `std.debug.assert` — each with both `must-fail` (asserting exact panic reason) and guarded `must-pass` (+ cover) proofs. |
| `tests/cover_reachability.zig` | Contradictory `assume` (`must-fail` cover), `zkani.cover(false)` (`must-fail` cover), unreachable branch (`must-fail` cover), unreachable `zkani.cover` inside a called helper (`must-fail` cover), zero-goal cover rejection (`must-fail` cover), and multi-harness reachable branches with helper cover (`must-pass` + 100% cover). |
| `tests/unwind_bounds.zig` | Bounded loop verified with insufficient `--unwind 4` (`must-fail` on CBMC `unwinding assertion loop`) and sufficient `--unwind 10` (`must-pass` with `--unwinding-assertions` + cover). |
| `tests/pointers_and_structs.zig` | Backing arrays (`zkani.any([N]T)`) with pointers/slices, regular/`packed`/`extern` structs, optionals, exhaustive/non-exhaustive enums, a 1024-variant exhaustive enum (`@setEvalBranchQuota` + `@fromBackingInt`), broken struct invariant (`must-fail`), and OOB pointer/slice write (`must-fail`). |
| `examples/align_up_buggy.zig` & `examples/align_up_fixed.zig` | Batch 1 regressions verified on both default host target and `-target x86_64-freestanding` (plus freestanding spot-checks of `div_by_zero` and `oob_index`). |
