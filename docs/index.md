# ziguard documentation

This directory contains the reference documentation, examples walkthrough,
architecture notes, and contributor standards for ziguard—a standalone Bounded
Model Checker (BMC) for Zig powered by `zig build-obj -ofmt=c` and the C
Bounded Model Checker (CBMC).

For a high-level introduction, prerequisites, and quick-start commands, start
with [`README.md`](../README.md).

## Documentation guides

| Guide | Audience | Summary |
| --- | --- | --- |
| [Usage and CLI reference](usage.md) | Users and integrators | Writing `proof_*` harnesses, core primitives (`any` including tagged unions, `assume`, `assert`, `cover`), convenience helpers (`anyRange`, `anySlice`), allocator verification (`CheckedAllocator`), Command-Line Interface (CLI) flags and exit codes, JavaScript Object Notation (JSON) output, and `build.zig` integration via `ziguard.addVerifyStep`. |
| [Examples walkthrough](examples.md) | New users | Progressive tour of alignment bugs, runtime safety hooks, bounded loops, reachability checks, rich Zig types, tagged unions, allocator verification, and the standalone `examples/showcase/` Zig package. |
| [Architecture and technical details](architecture.md) | Maintainers and auditors | Seven-stage verification pipeline, all 28 Zig runtime safety panic hooks, `shim/cbmc.h` design, target layout and byte-order matching, source mapping, security hardening, repository layout, formal self-verification proofs, and self-test invariants. |
| [Development and review standards](development.md) | Contributors | Priority hierarchy, structural and formatting rules, idiomatic Zig standards, memory ownership discipline, security mandates, documentation style, and pre-commit verification gates. |

## Where to start

- **New to ziguard**: run the quick-start commands in
  [`README.md`](../README.md), then step through
  [Examples walkthrough](examples.md).
- **Adopting ziguard in a Zig project**: follow
  [Usage and CLI reference](usage.md) and inspect the copy-pasteable package
  layout in [`examples/showcase/README.md`](../examples/showcase/README.md).
- **Auditing soundness or extending ziguard**: read
  [Architecture and technical details](architecture.md) and
  [Development and review standards](development.md).

## Additional repository documentation

| File | Contents |
| --- | --- |
| [`README.md`](../README.md) | Project overview, prerequisites, quick start, contributing pointers, and legal notice. |
| [`examples/README.md`](../examples/README.md) | Quick reference for running the guided tour under `examples/`. |
| [`examples/showcase/README.md`](../examples/showcase/README.md) | Standalone Zig consumer package guide. |
| [`proofs/README.md`](../proofs/README.md) | Inventory of ziguard's formal self-verification proofs and Trusted Computing Base (TCB). |
| [`tests/README.md`](../tests/README.md) | Drift-prevention, CLI, hardening, consumer, and examples integration test suites. |
| [`LICENSE.md`](../LICENSE.md) | Full MIT License text. |
| [`CONTRIBUTING.md`](../CONTRIBUTING.md) | Contributor checklist and pre-commit verification gates. |
| [`CONTRIBUTORS.md`](../CONTRIBUTORS.md) | Copyright holders and stewardship details. |
| [`SECURITY.md`](../SECURITY.md) | Private vulnerability and soundness disclosure policy. |
