# Security and soundness policy

ziguard is a formal verification tool. A silent false pass, where a buggy Zig
program passes `ziguard verify` without failing, is treated as a high-severity
security defect alongside traditional memory, command-injection, and
supply-chain vulnerabilities.

## Supported versions

| Version | Supported |
| --- | --- |
| `26.0.x` (`stable`) | Yes |
| `26.1.x` (`devel`, beta) | Best effort |

## Reporting a vulnerability

Report security vulnerabilities and silent false-pass soundness bugs privately
by email to project founder Chris Williams at
[chrisw@diosix.org](mailto:chrisw@diosix.org).

Include:

- A minimal Zig reproduction harness and exact `ziguard` command line
- Your `zig version`, `cbmc --version`, `goto-cc --version`, and host target
- Expected versus observed exit code, output, or proof verdict

Please allow time to investigate and prepare a fix before public disclosure.

## Scope

In-scope reports include:

- **Soundness bugs**: silent false passes, weakened C Bounded Model Checker
  (CBMC) flags, missed Zig runtime safety hooks (excluding documented upstream
  Zig `-ofmt=c` backend omissions in
  [`docs/architecture.md`](docs/architecture.md)), target Application Binary
  Interface (ABI) or byte-order mismatches, or unsound `shim/cbmc.h` polyfills.
- **CLI and pipeline security**: command injection, Current Working Directory
  (CWD) or parent-directory shim/library shadowing, unsafe temporary directory
  creation, symlink/path traversal, or unbounded resource consumption.
