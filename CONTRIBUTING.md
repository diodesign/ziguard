# Contributing to ziguard

Thank you for your interest in contributing to ziguard. All code, tests,
proofs, and documentation follow the engineering, soundness, and style rules in
[`docs/development.md`](docs/development.md).

## Before opening a pull request

1. Read [`docs/development.md`](docs/development.md) for priority rules
   (**Safety > Security > Soundness > Correctness > Maintainability**),
   structural limits (`<= 80` columns, `<= 500` lines per source or script
   file), idiomatic Zig requirements, and documentation guidelines.
2. Back every new verification check or bug class with both a **must-pass**
   proof (including `ziguard.cover` reachability) and a **must-fail** proof.
3. Run all four pre-commit verification gates locally:
   - Formatting and hygiene:
     `zig fmt --check build.zig build.zig.zon src examples proofs tests`
   - Native unit tests (`std.heap.SafeAllocator` zero-leak checks):
     `zig build && zig build test --summary all`
   - Drift-prevention, Command-Line Interface (CLI), and examples integration
     suites: `zig build self-test`
   - Tour examples and formal self-verification proofs:
     `zig build verify`
4. Keep documentation synchronized with any CLI, Application Programming
   Interface (API), or soundness change in the same pull request.

## Licensing and contributor notice

By submitting a contribution to ziguard, you agree that your contribution is
licensed under the [MIT License](LICENSE.md). New contributors are welcome to
add themselves to [`CONTRIBUTORS.md`](CONTRIBUTORS.md).

## Reporting security or soundness issues

Please don't open a public issue for security vulnerabilities or silent
false-pass soundness defects. Follow [`SECURITY.md`](SECURITY.md) for
responsible disclosure.
