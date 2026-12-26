# Security and soundness policy

ziguard is a Bounded Model Checker (BMC) for Zig. The ziguard project treats a
silent false pass, where a buggy Zig program passes `ziguard verify`, as a
high-severity security bug, alongside memory-safety, command-injection, and
supply-chain vulnerabilities.

This policy explains how the project handles reports. It is not a contract,
warranty, or Service Level Agreement (SLA), and it does not modify
[`LICENSE.md`](LICENSE.md). ziguard is provided "as is", without warranty of
any kind, as stated in [`LICENSE.md`](LICENSE.md).

## What "supported" means

A supported release series can receive security and soundness fixes as patch
releases, on a best-effort basis and at the maintainers' discretion. Support
means only that. It does not promise a response time, a fix, a backport, user
assistance, or continued maintenance.

| Release series | Branch | Supported |
| --- | --- | --- |
| Latest stable series (`YY.even.x`) | `stable` | Yes: best-effort patch releases only |
| Earlier stable series | `stable` tags | No (End of Life (EOL)) |
| Beta series (`YY.odd.x`) | `devel` | No patch releases; fixes land as normal commits |
| Unreleased commits, forks, and modified builds | Any | No |

When a new stable series ships, the previous stable series reaches EOL and
stops being supported. See [`docs/development.md`](docs/development.md) for the
Calendar Versioning (CalVer) scheme.

## Verification results

A passing `ziguard verify` run means the C Bounded Model Checker (CBMC) found
no failing check in the C code that Zig generated for your proof harness,
within your loop bounds and assumptions. It is not a certification, an audit,
or a guarantee that your software is free of defects. You are responsible for
your harnesses and for how you use the results. See
[`docs/architecture.md`](docs/architecture.md) for the Trusted Computing Base
(TCB) and known limitations.

## Scope

Report these privately:

- **Soundness bugs**: silent false passes, weakened CBMC flags, missing or
  miswired Zig runtime safety hooks, target Application Binary Interface (ABI)
  or byte-order mismatches, wrong verdicts, or unsound logic in `shim/cbmc.h`
  or `src/lib/`.
- **Command-Line Interface (CLI) and pipeline security**: command or argument
  injection, shim or library shadowing from the current or parent directory,
  unsafe temporary directory handling, symlink or path traversal, or bypasses
  of ziguard's own output caps or timeout.

These are out of scope for private reporting:

- **Spurious failures**, such as false counterexamples or rejected valid code.
  They fail loudly, so open a public issue.
- **Documented limitations** in [`docs/architecture.md`](docs/architecture.md),
  unless you find a new way for one to cause a silent false pass.
- **Upstream bugs** in Zig, CBMC, or the host C toolchain. Report them
  upstream, and tell us privately if a ziguard check could catch them.
- **Proof harness mistakes**, such as over-restrictive `ziguard.assume` calls,
  `--no-cover`, or missing assertions.
- **Solver cost**: memory use, slow solving, or timeouts from large proofs.

## Reporting a vulnerability

Email project founder Chris Williams at
[chrisw@diosix.org](mailto:chrisw@diosix.org) instead of opening a public
issue. Include:

- A minimal Zig reproduction harness and exact `ziguard` command line
- Your `zig version`, `cbmc --version`, `goto-cc --version`, and host target
- Expected versus observed exit code, output, or proof verdict

Maintainers handle reports on a best-effort basis. There is no guaranteed
response time, fix, or advisory, and no bug bounty. Please allow reasonable
time for a fix before public disclosure.
