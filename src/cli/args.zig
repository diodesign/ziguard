//! Strict CLI argument and flag parser for ziguard.
//!
//! Uses `enum` + `std.meta.stringToEnum` + `switch` for all command, flag,
//! and optimization-mode dispatch with explicit bounds validation.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const DEFAULT_TIMEOUT_SECS: u32 = 60;
pub const MAX_TIMEOUT_SECS: u32 = 3600;
pub const MAX_UNWIND: u32 = 1_000_000;
pub const MAX_OBJECT_BITS: u32 = 32;
pub const MAX_DEPS: usize = 128;
pub const MAX_INPUTS: usize = 512;

pub const Command = enum {
    verify,
    list,
    version,
    help,
    @"--help",
    @"-h",
    @"--version",
    @"-V",
};

/// Only safety-checked optimization modes are permitted so Zig runtime safety
/// checks (overflow, null unwrap, slice bounds, unreachable) are never
/// silently stripped during formal verification.
pub const Optimize = enum {
    Debug,
    ReleaseSafe,

    pub fn zigFlag(self: Optimize) []const u8 {
        return switch (self) {
            .Debug => "-ODebug",
            .ReleaseSafe => "-OReleaseSafe",
        };
    }
};

pub const Flag = enum {
    @"--unwind",
    @"--target",
    @"--optimize",
    @"--timeout",
    @"--cover",
    @"--no-cover",
    @"--allow-no-cover",
    @"--object-bits",
    @"--filter",
    @"--dep",
    @"--zig-lib",
    @"--shim",
    @"--ziguard-lib",
    @"--json",
    @"--verbose",
    @"--help",
    @"-h",
};

pub const DepSpec = struct {
    name: []const u8,
    path: []const u8,
};

pub const Action = enum {
    verify,
    list,
    version,
    help,
};

pub const ParsedArgs = struct {
    action: Action = .help,
    inputs: std.ArrayList([]const u8) = .empty,
    deps: std.ArrayList(DepSpec) = .empty,
    unwind: ?u32 = null,
    target: ?[]const u8 = null,
    optimize: Optimize = .Debug,
    timeout_secs: u32 = DEFAULT_TIMEOUT_SECS,
    cover: bool = true,
    allow_no_cover: bool = false,
    object_bits: ?u32 = null,
    filter: ?[]const u8 = null,
    zig_lib: ?[]const u8 = null,
    shim_path: ?[]const u8 = null,
    ziguard_lib: ?[]const u8 = null,
    json: bool = false,
    verbose: bool = false,

    pub fn deinit(self: *ParsedArgs, gpa: Allocator) void {
        self.inputs.deinit(gpa);
        self.deps.deinit(gpa);
    }
};

pub const ParseError = error{
    UnknownCommand,
    UnknownFlag,
    InvalidFlagForCommand,
    MissingFlagValue,
    InvalidInteger,
    OutOfRange,
    InvalidOptimizeMode,
    InvalidDepSpec,
    ReservedDepName,
    InvalidPathValue,
    MissingInput,
    TooManyInputs,
    TooManyDeps,
    OutOfMemory,
};

pub fn parse(gpa: Allocator, argv: []const []const u8) ParseError!ParsedArgs {
    var result: ParsedArgs = .{};
    errdefer result.deinit(gpa);

    if (argv.len <= 1) {
        result.action = .help;
        return result;
    }

    const cmd = std.meta.stringToEnum(Command, argv[1]) orelse
        return error.UnknownCommand;

    switch (cmd) {
        .help, .@"--help", .@"-h" => {
            result.action = .help;
            return result;
        },
        .version, .@"--version", .@"-V" => {
            result.action = .version;
            return result;
        },
        .verify => result.action = .verify,
        .list => result.action = .list,
    }

    var idx: usize = 2;
    var positional_only = false;
    while (idx < argv.len) : (idx += 1) {
        const arg = argv[idx];
        if (!positional_only and std.mem.eql(u8, arg, "--")) {
            positional_only = true;
            continue;
        }
        if (!positional_only and arg.len > 0 and arg[0] == '-') {
            const flag = std.meta.stringToEnum(Flag, arg) orelse
                return error.UnknownFlag;
            try applyFlag(gpa, &result, flag, argv, &idx);
            if (result.action == .help) return result;
            continue;
        }
        try validatePathArg(arg);
        if (result.inputs.items.len >= MAX_INPUTS) {
            return error.TooManyInputs;
        }
        try result.inputs.append(gpa, arg);
    }

    if (result.inputs.items.len == 0) return error.MissingInput;
    return result;
}

fn isListFlag(flag: Flag) bool {
    return switch (flag) {
        .@"--filter", .@"--json", .@"--help", .@"-h" => true,
        else => false,
    };
}

fn applyFlag(
    gpa: Allocator,
    out: *ParsedArgs,
    flag: Flag,
    argv: []const []const u8,
    idx: *usize,
) ParseError!void {
    if (out.action == .list and !isListFlag(flag)) {
        return error.InvalidFlagForCommand;
    }
    switch (flag) {
        .@"--help", .@"-h" => out.action = .help,
        .@"--cover" => out.cover = true,
        .@"--no-cover" => out.cover = false,
        .@"--allow-no-cover" => out.allow_no_cover = true,
        .@"--json" => out.json = true,
        .@"--verbose" => out.verbose = true,
        .@"--unwind" => {
            const raw = try nextValue(argv, idx);
            out.unwind = try parseBoundedU32(raw, 1, MAX_UNWIND);
        },
        .@"--timeout" => {
            const raw = try nextValue(argv, idx);
            out.timeout_secs = try parseBoundedU32(raw, 1, MAX_TIMEOUT_SECS);
        },
        .@"--object-bits" => {
            const raw = try nextValue(argv, idx);
            out.object_bits = try parseBoundedU32(raw, 1, MAX_OBJECT_BITS);
        },
        .@"--optimize" => {
            const raw = try nextValue(argv, idx);
            out.optimize = std.meta.stringToEnum(Optimize, raw) orelse
                return error.InvalidOptimizeMode;
        },
        .@"--target" => {
            const raw = try nextValue(argv, idx);
            try validateNonFlagValue(raw);
            out.target = raw;
        },
        .@"--filter" => {
            const raw = try nextValue(argv, idx);
            if (raw.len == 0) return error.MissingFlagValue;
            out.filter = raw;
        },
        .@"--zig-lib" => {
            const raw = try nextValue(argv, idx);
            try validatePathArg(raw);
            out.zig_lib = raw;
        },
        .@"--shim" => {
            const raw = try nextValue(argv, idx);
            try validatePathArg(raw);
            out.shim_path = raw;
        },
        .@"--ziguard-lib" => {
            const raw = try nextValue(argv, idx);
            try validatePathArg(raw);
            out.ziguard_lib = raw;
        },
        .@"--dep" => {
            const raw = try nextValue(argv, idx);
            const dep = try parseDepSpec(raw);
            if (out.deps.items.len >= MAX_DEPS) return error.TooManyDeps;
            try out.deps.append(gpa, dep);
        },
    }
}

fn nextValue(argv: []const []const u8, idx: *usize) ParseError![]const u8 {
    if (idx.* + 1 >= argv.len) return error.MissingFlagValue;
    idx.* += 1;
    return argv[idx.*];
}

pub fn parseBoundedU32(
    raw: []const u8,
    min_val: u32,
    max_val: u32,
) ParseError!u32 {
    const val = std.fmt.parseInt(u32, raw, 10) catch
        return error.InvalidInteger;
    if (val < min_val or val > max_val) return error.OutOfRange;
    return val;
}

fn findByte(slice: []const u8, needle: u8) ?usize {
    for (slice, 0..) |ch, i| {
        if (ch == needle) return i;
    }
    return null;
}

pub fn validateNonFlagValue(val: []const u8) ParseError!void {
    if (val.len == 0 or val[0] == '-') return error.InvalidPathValue;
    if (findByte(val, 0) != null) {
        return error.InvalidPathValue;
    }
}

pub fn validatePathArg(val: []const u8) ParseError!void {
    if (val.len == 0) return error.InvalidPathValue;
    if (findByte(val, 0) != null) {
        return error.InvalidPathValue;
    }
}

pub fn parseDepSpec(raw: []const u8) ParseError!DepSpec {
    const eq_idx = findByte(raw, '=') orelse
        return error.InvalidDepSpec;
    const name = raw[0..eq_idx];
    const path = raw[eq_idx + 1 ..];
    if (!isValidZigIdent(name)) return error.InvalidDepSpec;
    if (isReservedModuleName(name)) return error.ReservedDepName;
    try validateNonFlagValue(path);
    return .{ .name = name, .path = path };
}

pub fn isValidZigIdent(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name, 0..) |ch, i| {
        const is_alpha = (ch >= 'a' and ch <= 'z') or
            (ch >= 'A' and ch <= 'Z') or ch == '_';
        const is_digit = ch >= '0' and ch <= '9';
        if (i == 0 and !is_alpha) return false;
        if (i > 0 and !is_alpha and !is_digit) return false;
    }
    return true;
}

const ReservedModule = enum { root, ziguard, std, builtin };

pub fn isReservedModuleName(name: []const u8) bool {
    return std.meta.stringToEnum(ReservedModule, name) != null;
}

pub fn errorMessage(err: ParseError) []const u8 {
    return switch (err) {
        error.UnknownCommand => "unknown command " ++
            "(use: verify, list, version, help)",
        error.UnknownFlag => "unknown CLI flag (run 'ziguard help' for usage)",
        error.InvalidFlagForCommand => "flag is only valid for 'verify' " ++
            "('list' accepts --filter, --json, -h/--help)",
        error.MissingFlagValue => "missing required value for CLI flag",
        error.InvalidInteger => "expected a positive integer value",
        error.OutOfRange => "numeric flag value is outside allowed bounds",
        error.InvalidOptimizeMode => "optimize must be Debug or " ++
            "ReleaseSafe (ReleaseFast/ReleaseSmall strip safety checks)",
        error.InvalidDepSpec => "expected --dep <ident>=<path> " ++
            "with a valid Zig module name",
        error.ReservedDepName => "module name cannot be reserved " ++
            "('root', 'ziguard', 'std', 'builtin')",
        error.InvalidPathValue => "invalid empty or NUL-containing " ++
            "path/value argument",
        error.MissingInput => "at least one .zig file or directory " ++
            "input is required",
        error.TooManyInputs => "exceeded maximum number of input paths",
        error.TooManyDeps => "exceeded maximum number of --dep modules",
        error.OutOfMemory => "out of memory while parsing arguments",
    };
}

test "parse verify command with flags and deps has zero leaks" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        const argv = [_][]const u8{
            "ziguard",
            "verify",
            "--unwind",
            "12",
            "--target",
            "riscv64-freestanding",
            "--optimize",
            "ReleaseSafe",
            "--timeout",
            "45",
            "--object-bits",
            "10",
            "--filter",
            "align",
            "--dep",
            "math=src/math.zig",
            "--allow-no-cover",
            "--json",
            "--verbose",
            "examples/alignment/fixed.zig",
        };
        var parsed = try parse(gpa, &argv);
        defer parsed.deinit(gpa);

        try std.testing.expectEqual(Action.verify, parsed.action);
        try std.testing.expectEqual(@as(?u32, 12), parsed.unwind);
        try std.testing.expectEqualStrings(
            "riscv64-freestanding",
            parsed.target.?,
        );
        try std.testing.expectEqual(Optimize.ReleaseSafe, parsed.optimize);
        try std.testing.expectEqual(@as(u32, 45), parsed.timeout_secs);
        try std.testing.expectEqual(@as(?u32, 10), parsed.object_bits);
        try std.testing.expectEqualStrings("align", parsed.filter.?);
        try std.testing.expect(parsed.cover);
        try std.testing.expect(parsed.allow_no_cover);
        try std.testing.expect(parsed.json);
        try std.testing.expect(parsed.verbose);
        try std.testing.expectEqual(@as(usize, 1), parsed.deps.items.len);
        try std.testing.expectEqualStrings("math", parsed.deps.items[0].name);
        try std.testing.expectEqualStrings(
            "src/math.zig",
            parsed.deps.items[0].path,
        );
        try std.testing.expectEqual(@as(usize, 1), parsed.inputs.items.len);
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test "parse rejects unsafe optimize modes, bad flags, and reserved deps" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        try std.testing.expectError(
            error.UnknownCommand,
            parse(gpa, &.{ "ziguard", "bogus" }),
        );
        try std.testing.expectError(
            error.UnknownFlag,
            parse(gpa, &.{ "ziguard", "verify", "--nope", "a.zig" }),
        );
        try std.testing.expectError(
            error.InvalidOptimizeMode,
            parse(
                gpa,
                &.{ "ziguard", "verify", "--optimize", "ReleaseFast", "a.zig" },
            ),
        );
        try std.testing.expectError(
            error.InvalidOptimizeMode,
            parse(gpa, &.{
                "ziguard",
                "verify",
                "--optimize",
                "ReleaseSmall",
                "a.zig",
            }),
        );
        try std.testing.expectError(
            error.OutOfRange,
            parse(gpa, &.{ "ziguard", "verify", "--unwind", "0", "a.zig" }),
        );
        try std.testing.expectError(
            error.OutOfRange,
            parse(gpa, &.{ "ziguard", "verify", "--timeout", "9999", "a.zig" }),
        );
        try std.testing.expectError(
            error.ReservedDepName,
            parse(
                gpa,
                &.{ "ziguard", "verify", "--dep", "ziguard=x.zig", "a.zig" },
            ),
        );
        try std.testing.expectError(
            error.InvalidDepSpec,
            parse(
                gpa,
                &.{ "ziguard", "verify", "--dep", "1bad=x.zig", "a.zig" },
            ),
        );
        try std.testing.expectError(
            error.InvalidPathValue,
            parse(
                gpa,
                &.{ "ziguard", "verify", "--dep", "foo=-evil.zig", "a.zig" },
            ),
        );
        try std.testing.expectError(
            error.MissingInput,
            parse(gpa, &.{ "ziguard", "verify" }),
        );
        try std.testing.expectError(
            error.InvalidFlagForCommand,
            parse(gpa, &.{ "ziguard", "list", "--unwind", "4", "a.zig" }),
        );
        var list_ok = try parse(
            gpa,
            &.{ "ziguard", "list", "--filter", "x", "--json", "a.zig" },
        );
        defer list_ok.deinit(gpa);
        try std.testing.expectEqual(Action.list, list_ok.action);
        try std.testing.expect(list_ok.json);
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
}
