/*
 * zkani_cbmc_shim.h — Minimal, sound CBMC 6.8.0 compatibility shim for
 * Zig 0.17.0 C backend (`zig build-obj -ofmt=c`) output.
 *
 * Inject via `goto-cc -include shim/zkani_cbmc_shim.h -I <zig-lib-dir> ...`
 * (Note: CBMC 6.8.0's `cbmc --include` option parser has a bug where `(include)`
 * lacks an argument specifier, so use `goto-cc -include` or a wrapper `.c` file
 * that includes this header before the generated Zig C file. Also note that
 * `goto-cc` does not define `__CPROVER__` during preprocessing, so these
 * definitions are intentionally not gated on `#ifdef __CPROVER__`.)
 *
 * Proof harnesses should declare `pub const panic = zkani.panic;` in their root
 * file so every Zig runtime safety check routes directly to a specific
 * `zkani_panic_*` CBMC assertion (`__CPROVER_assert(0, "Zig panic: ...")` +
 * `__CPROVER_assume(0)`) without pulling in hosted `std.debug.defaultPanic`
 * (ELF/DWARF unwinding, `std.Io.Threaded`, or formatted-panic writer loops).
 *
 * Every definition below is strictly required by an observed CBMC 6.8.0
 * incompatibility with Zig 0.17.0 `-ofmt=c` / `zig.h` output, and never weakens
 * or bypasses any safety check.
 */
#ifndef ZKANI_CBMC_SHIM_H
#define ZKANI_CBMC_SHIM_H

#include <stdbool.h>
#include <stdint.h>

/*
 * 1. CBMC built-in verification primitives.
 *    Explicit prototypes prevent implicit-declaration warnings when compiling
 *    via `goto-cc -include`.
 */
void __CPROVER_assume(__CPROVER_bool);
void __CPROVER_assert(__CPROVER_bool, const char *);

/*
 * 2. `__CPROVER_cover` compatibility:
 *    (a) Zig emits `zig_extern void zig_e___CPROVER_cover(bool a0)
 *        zig_mangled(..., "__CPROVER_cover");`. Without a prior declaration
 *        taking `__CPROVER_bool`, CBMC 6.8.0 `--cover cover` aborts with an
 *        invariant violation (`std_expr.h:2463 not_exprt: is_boolean()`)
 *        because C `_Bool` is an 8-bit `c_bool`, not CBMC's 1-bit boolean type.
 *    (b) In normal verification mode (without `--cover cover`), CBMC does not
 *        synthesize a body for `__CPROVER_cover`, causing a spurious
 *        `no-body.__CPROVER_cover: FAILURE`. Providing an empty body satisfies
 *        normal verification while `--cover cover` still instruments every
 *        call site independently.
 */
void __CPROVER_cover(__CPROVER_bool cond) { (void)cond; }

/*
 * 3. `zig_trap()` (`zig.h` -> `__builtin_trap()`):
 *    Zig's runtime safety panics (integer overflow, out-of-bounds, division by
 *    zero, null unwrap, unreachable, `@panic`) terminate by calling `zig_trap()`,
 *    which `zig.h` expands to `__builtin_trap()`. CBMC 6.8.0 has no built-in
 *    body for `__builtin_trap()`, failing with `no-body.__builtin_trap` instead
 *    of a semantic assertion. Routing `__builtin_trap()` to a helper that
 *    asserts false and then assumes false (matching `zig_noreturn`) turns every
 *    reachable Zig panic into an explicit CBMC assertion failure without
 *    introducing a `do { ... } while (0)` loop into CBMC's loop table.
 */
static inline void zkani_trap(void) {
    __CPROVER_assert(0, "Zig runtime safety check failed (zig_trap)");
    __CPROVER_assume(0);
}
#define __builtin_trap() zkani_trap()

/*
 * 4. `zig_return_address()` (`zig.h` -> `__builtin_extract_return_addr(
 *    __builtin_return_address(0))`):
 *    Zig's `std.debug.FullPanic` calls `zig_return_address()` on panic paths
 *    before invoking `defaultPanic`. CBMC 6.8.0 has no bodies for these two
 *    GCC builtins, producing `no-body` failures. Returning `(void *)0` matches
 *    `zig.h`'s own non-GNU fallback (`#define zig_return_address() 0`).
 */
#define __builtin_return_address(level) ((void *)0)
#define __builtin_extract_return_addr(addr) (addr)

/*
 * 5. `zkani.panic` Zig 0.17.0 runtime safety panic hooks:
 *    Each Zig safety check in `zkani.panic` routes directly to a dedicated
 *    helper below that emits `__CPROVER_assert(0, "<specific reason>")`
 *    followed by `__CPROVER_assume(0)`. Using dedicated `void` helpers (with
 *    Zig's `noreturn` panic methods ending in `@setRuntimeSafety(false);
 *    unreachable;`) avoids:
 *      - Zig's hosted `defaultPanic` / `FullPanic` formatting & DWARF loops,
 *      - Zig's string-literal struct lowering (which triggers CBMC's
 *        `get_string_constant: expected string constant`),
 *      - C `noreturn` return-path warnings under `goto-cc -Wall -Wextra`, and
 *      - Zig inserting redundant `noreturnReturned()` calls after extern calls.
 */
#define ZKANI_DEFINE_PANIC(name, msg)     \
    void zkani_panic_##name(void) {       \
        __CPROVER_assert(0, msg);         \
        __CPROVER_assume(0);              \
    }

ZKANI_DEFINE_PANIC(call, "Zig panic: @panic")
ZKANI_DEFINE_PANIC(sentinel_mismatch, "Zig panic: sentinel mismatch")
ZKANI_DEFINE_PANIC(unwrap_error, "Zig panic: unwrap error")
ZKANI_DEFINE_PANIC(out_of_bounds, "Zig panic: index out of bounds")
ZKANI_DEFINE_PANIC(start_greater_than_end, "Zig panic: start index is larger than end index")
ZKANI_DEFINE_PANIC(inactive_union_field, "Zig panic: access of inactive union field")
ZKANI_DEFINE_PANIC(slice_cast_len_remainder, "Zig panic: slice length does not divide evenly")
ZKANI_DEFINE_PANIC(reached_unreachable, "Zig panic: reached unreachable")
ZKANI_DEFINE_PANIC(unwrap_null, "Zig panic: unwrap null")
ZKANI_DEFINE_PANIC(cast_to_null, "Zig panic: cast causes pointer to be null")
ZKANI_DEFINE_PANIC(incorrect_alignment, "Zig panic: incorrect alignment")
ZKANI_DEFINE_PANIC(invalid_error_code, "Zig panic: invalid error code")
ZKANI_DEFINE_PANIC(unexpected_error_code, "Zig panic: unexpected error code")
ZKANI_DEFINE_PANIC(integer_out_of_bounds, "Zig panic: integer out of bounds")
ZKANI_DEFINE_PANIC(integer_overflow, "Zig panic: integer overflow")
ZKANI_DEFINE_PANIC(shl_overflow, "Zig panic: left shift overflow")
ZKANI_DEFINE_PANIC(shr_overflow, "Zig panic: right shift overflow")
ZKANI_DEFINE_PANIC(divide_by_zero, "Zig panic: division by zero")
ZKANI_DEFINE_PANIC(exact_division_remainder, "Zig panic: exact division remainder")
ZKANI_DEFINE_PANIC(integer_part_out_of_bounds, "Zig panic: float to integer out of bounds")
ZKANI_DEFINE_PANIC(corrupt_switch, "Zig panic: switch on corrupt value")
ZKANI_DEFINE_PANIC(shift_rhs_too_big, "Zig panic: shift amount too large")
ZKANI_DEFINE_PANIC(invalid_enum_value, "Zig panic: invalid enum value")
ZKANI_DEFINE_PANIC(for_len_mismatch, "Zig panic: for loop length mismatch")
ZKANI_DEFINE_PANIC(copy_len_mismatch, "Zig panic: copy length mismatch")
ZKANI_DEFINE_PANIC(memcpy_alias, "Zig panic: @memcpy arguments alias")
ZKANI_DEFINE_PANIC(noreturn_returned, "Zig panic: noreturn function returned")
ZKANI_DEFINE_PANIC(load_uninstantiable_type, "Zig panic: load uninstantiable type")

#undef ZKANI_DEFINE_PANIC

/*
 * 6. `zkani.assert(cond, msg)` bridge:
 *    Zig's C backend emits every string literal as a `static const struct`
 *    array and passes `((uint8_t const *)&__anon_N)` rather than a C string
 *    literal AST node. Passing that directly to `__CPROVER_assert` aborts CBMC
 *    6.8.0 with `goto_convert.cpp:2107 get_string_constant: expected string
 *    constant`. This wrapper invokes `__CPROVER_assert` with a C string literal
 *    and leaves `msg_ptr`/`msg_len` undereferenced so string literals, empty
 *    slices, and runtime `[]const u8` slices never trigger spurious
 *    `--pointer-check` or `--bounds-check` failures.
 */
void zkani_assert(bool cond, const uint8_t *msg_ptr, uintptr_t msg_len) {
    (void)msg_ptr;
    (void)msg_len;
    __CPROVER_assert(cond != 0, "zkani.assert failed");
}

#endif /* ZKANI_CBMC_SHIM_H */
