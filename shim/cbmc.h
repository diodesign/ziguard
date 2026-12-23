/*
 * cbmc.h - Minimal, sound CBMC 6.8.0 compatibility shim for
 * Zig 0.17.0 C backend (`zig build-obj -ofmt=c`) output.
 *
 * Inject via `goto-cc -include shim/cbmc.h -I <zig-lib-dir> ...`.
 * CBMC 6.8.0's `cbmc --include` parser lacks an argument specifier, so pass
 * this header to `goto-cc -include`. Because `goto-cc` does not define
 * `__CPROVER__` during preprocessing, definitions below are intentionally not
 * gated on `#ifdef __CPROVER__`.
 *
 * Proof harnesses should declare `pub const panic = ziguard.panic;` in their
 * root file so every Zig runtime safety check routes directly to a specific
 * `ziguard_panic_*` CBMC assertion (`__CPROVER_assert(0, "Zig panic: ...")` +
 * `__CPROVER_assume(0)`) without pulling in hosted `std.debug.defaultPanic`.
 *
 * Every definition below addresses an observed CBMC 6.8.0 incompatibility with
 * Zig 0.17.0 `-ofmt=c` / `zig.h` output and never weakens any safety check.
 */
#ifndef ZIGUARD_CBMC_H
#define ZIGUARD_CBMC_H

#include <stdbool.h>
#include <stdint.h>

/*
 * 0. Compile-time target layout guards:
 *    When ziguard invokes `goto-cc`, it passes the resolved Zig target's
 *    pointer width, C `long` width, and byte order via `-DZIGUARD_EXPECT_*`.
 *    These static assertions fail compilation immediately if the host C
 *    preprocessor or `goto-cc` data model diverges from Zig's target layout.
 */
#ifdef ZIGUARD_EXPECT_PTR_BITS
_Static_assert(
    sizeof(void *) * 8 == ZIGUARD_EXPECT_PTR_BITS &&
        sizeof(uintptr_t) * 8 == ZIGUARD_EXPECT_PTR_BITS,
    "ziguard target layout mismatch: pointer/uintptr_t width");
#endif
#ifdef ZIGUARD_EXPECT_LONG_BITS
_Static_assert(
    sizeof(long) * 8 == ZIGUARD_EXPECT_LONG_BITS,
    "ziguard target layout mismatch: C long width");
#endif
#ifdef ZIGUARD_EXPECT_BIG_ENDIAN
#if defined(__BYTE_ORDER__) && defined(__ORDER_BIG_ENDIAN__) && \
    defined(__ORDER_LITTLE_ENDIAN__)
_Static_assert(
    ((__BYTE_ORDER__ == __ORDER_BIG_ENDIAN__) ? 1 : 0) ==
        ZIGUARD_EXPECT_BIG_ENDIAN,
    "ziguard target layout mismatch: byte order (endianness)");
#elif defined(_MSC_VER)
_Static_assert(
    0 == ZIGUARD_EXPECT_BIG_ENDIAN,
    "ziguard target layout mismatch: MSVC targets are little-endian");
#else
#error "ziguard cannot verify target endianness without __BYTE_ORDER__"
#endif
#endif

/*
 * 1. CBMC built-in verification primitives.
 *    Explicit prototypes prevent implicit-declaration warnings when compiling
 *    via `goto-cc -include`.
 */
void __CPROVER_assume(__CPROVER_bool);
void __CPROVER_assert(__CPROVER_bool, const char *);

/*
 * 2. `__CPROVER_cover` compatibility:
 *    (a) Zig emits `zig_extern void zig_e___CPROVER_cover(bool a0) ...`.
 *        Without a prior declaration taking `__CPROVER_bool`, CBMC 6.8.0
 *        `--cover cover` aborts (`not_exprt: is_boolean()`) because C `_Bool`
 *        is an 8-bit `c_bool`, not CBMC's 1-bit boolean type.
 *    (b) In normal verification mode (without `--cover cover`), CBMC does not
 *        synthesize a body for `__CPROVER_cover`, causing a spurious
 *        `no-body.__CPROVER_cover: FAILURE`. Providing an empty body satisfies
 *        normal verification while `--cover cover` still instruments every
 *        call site independently.
 *    (c) This definition MUST remain external (non-static) so `goto-cc` does
 *        not module-scope it in multi-TU builds and hide cross-TU cover goals.
 */
void __CPROVER_cover(__CPROVER_bool cond) { (void)cond; }

/*
 * 3. `zig_trap()` (`zig.h` -> `__builtin_trap()`):
 *    Zig runtime safety panics terminate by calling `zig_trap()`, which
 *    expands to `__builtin_trap()`. CBMC 6.8.0 has no built-in body for
 *    `__builtin_trap()`, failing with `no-body.__builtin_trap`. Routing it to
 *    an assertion + assume turns every reachable trap into an explicit CBMC
 *    failure without introducing a `do { ... } while (0)` loop.
 */
static inline void ziguard_trap(void) {
    __CPROVER_assert(0, "Zig runtime safety check failed (zig_trap)");
    __CPROVER_assume(0);
}
#define __builtin_trap() ziguard_trap()

/*
 * 4. `zig_return_address()` (`zig.h` -> `__builtin_extract_return_addr(
 *    __builtin_return_address(0))`):
 *    CBMC 6.8.0 lacks bodies for these GCC builtins. Returning `(void *)0`
 *    matches `zig.h`'s own non-GNU fallback (`#define zig_return_address() 0`).
 */
#define __builtin_return_address(level) ((void *)0)
#define __builtin_extract_return_addr(addr) (addr)

/*
 * 5. `ziguard.panic` Zig 0.17.0 runtime safety panic hooks:
 *    Each Zig safety check in `ziguard.panic` routes directly to a dedicated
 *    `static inline` helper below that emits `__CPROVER_assert(0, msg)`
 *    followed by `__CPROVER_assume(0)`. Using `static inline` prevents
 *    duplicate-symbol link errors in multi-TU `goto-cc` builds while keeping
 *    zero warnings under `goto-cc -Wall -Wextra`.
 */
#define ZIGUARD_DEFINE_PANIC(name, msg)         \
    static inline void ziguard_panic_##name(void) { \
        __CPROVER_assert(0, msg);             \
        __CPROVER_assume(0);                  \
    }

ZIGUARD_DEFINE_PANIC(call, "Zig panic: @panic")
ZIGUARD_DEFINE_PANIC(sentinel_mismatch, "Zig panic: sentinel mismatch")
ZIGUARD_DEFINE_PANIC(unwrap_error, "Zig panic: unwrap error")
ZIGUARD_DEFINE_PANIC(out_of_bounds, "Zig panic: index out of bounds")
ZIGUARD_DEFINE_PANIC(
    start_greater_than_end,
    "Zig panic: start index is larger than end index")
ZIGUARD_DEFINE_PANIC(
    inactive_union_field,
    "Zig panic: access of inactive union field")
ZIGUARD_DEFINE_PANIC(
    slice_cast_len_remainder,
    "Zig panic: slice length does not divide evenly")
ZIGUARD_DEFINE_PANIC(reached_unreachable, "Zig panic: reached unreachable")
ZIGUARD_DEFINE_PANIC(unwrap_null, "Zig panic: unwrap null")
ZIGUARD_DEFINE_PANIC(cast_to_null, "Zig panic: cast causes pointer to be null")
ZIGUARD_DEFINE_PANIC(incorrect_alignment, "Zig panic: incorrect alignment")
ZIGUARD_DEFINE_PANIC(invalid_error_code, "Zig panic: invalid error code")
ZIGUARD_DEFINE_PANIC(unexpected_error_code, "Zig panic: unexpected error code")
ZIGUARD_DEFINE_PANIC(integer_out_of_bounds, "Zig panic: integer out of bounds")
ZIGUARD_DEFINE_PANIC(integer_overflow, "Zig panic: integer overflow")
ZIGUARD_DEFINE_PANIC(shl_overflow, "Zig panic: left shift overflow")
ZIGUARD_DEFINE_PANIC(shr_overflow, "Zig panic: right shift overflow")
ZIGUARD_DEFINE_PANIC(divide_by_zero, "Zig panic: division by zero")
ZIGUARD_DEFINE_PANIC(
    exact_division_remainder,
    "Zig panic: exact division remainder")
ZIGUARD_DEFINE_PANIC(
    integer_part_out_of_bounds,
    "Zig panic: float to integer out of bounds")
ZIGUARD_DEFINE_PANIC(corrupt_switch, "Zig panic: switch on corrupt value")
ZIGUARD_DEFINE_PANIC(shift_rhs_too_big, "Zig panic: shift amount too large")
ZIGUARD_DEFINE_PANIC(invalid_enum_value, "Zig panic: invalid enum value")
ZIGUARD_DEFINE_PANIC(for_len_mismatch, "Zig panic: for loop length mismatch")
ZIGUARD_DEFINE_PANIC(copy_len_mismatch, "Zig panic: copy length mismatch")
ZIGUARD_DEFINE_PANIC(memcpy_alias, "Zig panic: @memcpy arguments alias")
ZIGUARD_DEFINE_PANIC(noreturn_returned, "Zig panic: noreturn function returned")
ZIGUARD_DEFINE_PANIC(
    load_uninstantiable_type,
    "Zig panic: load uninstantiable type")

#undef ZIGUARD_DEFINE_PANIC

/*
 * 6. `ziguard.assert(cond, msg)` bridge:
 *    Zig's C backend emits string literals as `static const struct` arrays and
 *    passes `((uint8_t const *)&__anon_N)` rather than a C string literal AST
 *    node, which aborts CBMC 6.8.0 (`get_string_constant: expected string
 *    constant`). This `static inline` wrapper invokes `__CPROVER_assert` with
 *    a C string literal and leaves `msg_ptr`/`msg_len` undereferenced.
 */
static inline void ziguard_assert(
    bool cond,
    const uint8_t *msg_ptr,
    uintptr_t msg_len) {
    (void)msg_ptr;
    (void)msg_len;
    __CPROVER_assert(cond != 0, "ziguard.assert failed");
}

#endif /* ZIGUARD_CBMC_H */
