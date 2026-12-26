# ziguard

_I really, really, really wanna zig and ziguard_

ziguard is a formal verification tool for Zig that mathematically proves
your code holds its guarantees across all inputs.

Specifically, it is a standalone Bounded Model Checker (BMC) powered by
`zig build-obj -ofmt=c` and the C Bounded Model Checker (CBMC).

This branch (`devel`) tracks the `26.1` (`26.1.0`) beta development series
leading toward the `27.0` stable release. For the latest stable release
(`26.0.0`), see the `stable` branch or GitHub Releases.

## Overview

ziguard verifies Zig functions symbolically across all reachable inputs rather
than sampling test cases. Proof harnesses import production Zig modules
directly, route Zig runtime safety checks straight to CBMC assertions, enforce
reachability so contradictory assumptions fail loudly, and map failing checks
and concrete counterexamples back to original `.zig` `file:line:col` locations
with zero manual C translation.

For more information, see [the documentation](docs/index.md), which includes:

- [**Usage and Command-Line Interface (CLI) reference**](docs/usage.md):
  writing proof harnesses, core primitives (`any` including tagged unions,
  `assume`, `assert`, `cover`), convenience helpers (`anyRange`, `anySlice`),
  allocator verification (`CheckedAllocator`), CLI flags, JavaScript Object
  Notation (JSON) output, and `build.zig` integration
  (`ziguard.addVerifyStep`).
- [**Examples walkthrough**](docs/examples.md): progressive tour of alignment,
  runtime safety hooks, bounded loops, reachability, rich Zig types, tagged
  unions, allocator verification, and the standalone
  [`examples/showcase/`](examples/showcase/README.md) package.
- [**Architecture and technical details**](docs/architecture.md): verification
  pipeline, minimal CBMC shim, all 28 Zig panic hooks, target layout matching,
  source mapping, repository layout, self-verification proofs, and self-test
  suites.
- [**Development and review standards**](docs/development.md): engineering,
  security, soundness, and documentation rules for contributors.

## Quick start

The following instructions show you how to build and verify the example
programs and proofs provided with ziguard.

### Prerequisites

Install these tools in `PATH` on the host build machine:

- Zig `0.17.0` or higher (`zig`)
- CBMC `6.8.0` or newer (`cbmc` and `goto-cc`)
- Host C compiler (`gcc` or `clang`, used by `goto-cc`'s C preprocessor)
- Python 3 and `bash` (only for `zig build self-test`)

### Build and verify

1. Build the `ziguard` CLI and run unit tests:
   ```bash
   zig build && zig build test --summary all
   ```
2. Run all must-pass tour examples and ziguard's own self-verification proofs:
   ```bash
   zig build verify
   ```
   You can also run the tour examples (`zig build verify-examples`) or
   self-verification proofs (`zig build verify-self`) individually. Pass `-j1`
   on memory-constrained hosts to run CBMC invocations sequentially.
3. Run the CLI against the buggy alignment example to inspect a mapped
   counterexample:
   ```bash
   ./zig-out/bin/ziguard verify examples/alignment/buggy.zig
   ```
4. Run the drift-prevention, CLI, and examples integration test suites:
   ```bash
   zig build self-test
   ```
   Pass `-j1` (`zig build self-test -j1`) on memory-constrained hosts.

See [Usage and CLI reference](docs/usage.md) to write your own proof harness
or integrate `ziguard.addVerifyStep` into another Zig project, and follow the
[Examples walkthrough](docs/examples.md) to explore every verification feature.

## Contributing

Read [`CONTRIBUTING.md`](CONTRIBUTING.md) and
[`docs/development.md`](docs/development.md) before modifying code, tests, or
documentation. Report security or silent false-pass soundness issues privately
via [`SECURITY.md`](SECURITY.md). See
[`docs/architecture.md`](docs/architecture.md),
[`tests/README.md`](tests/README.md), and
[`proofs/README.md`](proofs/README.md) for details on the verification
pipeline, self-test suites, and formal self-verification proofs.

## Legal

Unless otherwise stated, ziguard source code and provided binaries are
distributed under the terms of the MIT License. See [`LICENSE.md`](LICENSE.md)
for the full text and [`CONTRIBUTORS.md`](CONTRIBUTORS.md) for the list of
copyright holders.

All product names, logos, brands, trademarks, and registered trademarks are
property of their respective owners. Company, product, and service names used
in this repository are for identification purposes only and do not imply
endorsement.
