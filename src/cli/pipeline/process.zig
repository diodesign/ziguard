//! Bounded subprocess execution and ephemeral temp workspace helpers.
//!
//! Invokes external binaries strictly via argv arrays (`std.process.spawn`)
//! with zero shell invocation, wall-clock deadline enforcement, `SIGKILL`
//! escalation so children blocked in pipe writes cannot deadlock on `SIGTERM`,
//! owner-only `0o700` ephemeral directories, and bounded output capture.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const MAX_TOOL_STDOUT_BYTES: usize = 64 * 1024 * 1024;
pub const MAX_TOOL_STDERR_BYTES: usize = 4 * 1024 * 1024;
const PIPE_FILL_CHUNK_BYTES: usize = 4096;
const MAX_TEMP_DIR_RETRIES: usize = 16;
const RANDOM_SUFFIX_BYTES: usize = 8;
const MAX_DIAG_SNIPPET_BYTES: usize = 512;
const TEMP_DIR_MODE: Io.Dir.Permissions = .fromMode(0o700);

pub fn runTool(
    gpa: Allocator,
    io: Io,
    argv: []const []const u8,
    timeout_secs: u32,
    child_env: ?*const std.process.Environ.Map,
) !std.process.RunResult {
    var child = try std.process.spawn(io, .{
        .argv = argv,
        .environ_map = child_env,
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    });
    defer forceKillAndReap(io, &child);

    var multi_buf: Io.File.MultiReader.Buffer(2) = undefined;
    var multi_reader: Io.File.MultiReader = undefined;
    multi_reader.init(
        gpa,
        io,
        multi_buf.toStreams(),
        &.{ child.stdout.?, child.stderr.? },
    );
    defer multi_reader.deinit();

    const deadline: Io.Timeout = .{
        .deadline = Io.Clock.Timestamp.now(io, .awake).addDuration(.{
            .raw = .fromSeconds(@intCast(timeout_secs)),
            .clock = .awake,
        }),
    };

    const stdout_reader = multi_reader.reader(0);
    const stderr_reader = multi_reader.reader(1);

    while (multi_reader.fill(PIPE_FILL_CHUNK_BYTES, deadline)) |_| {
        if (stdout_reader.buffered().len > MAX_TOOL_STDOUT_BYTES) {
            return error.StreamTooLong;
        }
        if (stderr_reader.buffered().len > MAX_TOOL_STDERR_BYTES) {
            return error.StreamTooLong;
        }
    } else |err| switch (err) {
        error.EndOfStream => {},
        else => |e| return e,
    }

    try multi_reader.checkAnyError();

    const term = try child.wait(io);

    const stdout_slice = try multi_reader.toOwnedSlice(0);
    errdefer gpa.free(stdout_slice);
    const stderr_slice = try multi_reader.toOwnedSlice(1);
    errdefer gpa.free(stderr_slice);

    return .{
        .stdout = stdout_slice,
        .stderr = stderr_slice,
        .term = term,
    };
}

fn forceKillAndReap(io: Io, child: *std.process.Child) void {
    const pid = child.id orelse return;
    if (builtin.target.os.tag != .windows and builtin.target.os.tag != .wasi) {
        // CBMC installs a SIGTERM handler and can block forever in pipe writes
        // once the parent stops reading; escalate to SIGKILL before wait4.
        std.posix.kill(pid, std.posix.SIG.KILL) catch |err| switch (err) {
            error.ProcessNotFound => {},
            else => std.debug.print(
                "ziguard warning: SIGKILL failed: {s}\n",
                .{@errorName(err)},
            ),
        };
    }
    child.kill(io);
}

pub fn resolveTmpRoot(raw: ?[]const u8) []const u8 {
    const val = raw orelse return "/tmp";
    if (val.len == 0) return "/tmp";
    for (val) |ch| {
        if (ch == 0) return "/tmp";
    }
    var end = val.len;
    while (end > 1 and val[end - 1] == '/') {
        end -= 1;
    }
    return val[0..end];
}

pub fn makeChildEnv(
    gpa: Allocator,
    base_env: *const std.process.Environ.Map,
    tmp_dir: []const u8,
) !std.process.Environ.Map {
    var env = try base_env.clone(gpa);
    errdefer env.deinit();
    try env.put("TMPDIR", tmp_dir);
    return env;
}

pub fn formatToolSpawnError(
    gpa: Allocator,
    tool: []const u8,
    hint: []const u8,
    err: anyerror,
) ![]u8 {
    if (err == error.FileNotFound) {
        return try gpa.print(
            "required tool '{s}' not found in PATH ({s})",
            .{ tool, hint },
        );
    }
    return try gpa.print("failed to run {s}: {s}", .{ tool, @errorName(err) });
}

pub fn createTempWorkspace(
    gpa: Allocator,
    io: Io,
    tmp_root_opt: ?[]const u8,
) ![]u8 {
    const tmp_root = resolveTmpRoot(tmp_root_opt);
    var parent = Io.Dir.cwd().openDir(io, tmp_root, .{}) catch
        return error.TempDirCreationFailed;
    defer parent.close(io);

    var attempt: usize = 0;
    while (attempt < MAX_TEMP_DIR_RETRIES) : (attempt += 1) {
        var rand_bytes: [RANDOM_SUFFIX_BYTES]u8 = undefined;
        io.random(&rand_bytes);
        const hex = std.fmt.bytesToHex(rand_bytes, .lower);
        const leaf = try gpa.print("ziguard-run-{s}", .{hex});
        defer gpa.free(leaf);
        const dir_path = try std.fs.path.join(gpa, &.{ tmp_root, leaf });

        parent.createDir(io, leaf, TEMP_DIR_MODE) catch |err| {
            gpa.free(dir_path);
            if (err == error.PathAlreadyExists) continue;
            return error.TempDirCreationFailed;
        };
        return dir_path;
    }
    return error.TempDirCreationFailed;
}

pub fn cleanupTempWorkspace(io: Io, tmp_dir: []const u8) void {
    Io.Dir.cwd().deleteTree(io, tmp_dir) catch |err| {
        std.debug.print(
            "ziguard warning: failed to remove temp dir '{s}': {s}\n",
            .{ tmp_dir, @errorName(err) },
        );
    };
}

pub fn termExitedZero(term: std.process.Child.Term) bool {
    return termExitCode(term) == 0;
}

pub fn termExitCode(term: std.process.Child.Term) ?u8 {
    return switch (term) {
        .exited => |code| code,
        else => null,
    };
}

/// Truncates `slice` to at most `max_bytes` without splitting a multi-byte
/// UTF-8 codepoint boundary.
pub fn truncateUtf8(slice: []const u8, max_bytes: usize) []const u8 {
    if (slice.len <= max_bytes) return slice;
    var end: usize = max_bytes;
    if (end > 0 and (slice[end] & 0xc0) == 0x80) {
        var backed: usize = 0;
        while (end > 0 and backed < 3 and
            (slice[end - 1] & 0xc0) == 0x80)
        {
            end -= 1;
            backed += 1;
        }
        if (end > 0 and (slice[end - 1] & 0xc0) == 0xc0) {
            end -= 1;
        }
    }
    return slice[0..end];
}

pub fn sanitizeUtf8Alloc(gpa: Allocator, bytes: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, bytes.len);

    var i: usize = 0;
    while (i < bytes.len) {
        const seq_len = std.unicode.utf8ByteSequenceLength(bytes[i]) catch {
            try out.append(gpa, '?');
            i += 1;
            continue;
        };
        if (i + seq_len <= bytes.len) {
            if (std.unicode.utf8Decode(bytes[i .. i + seq_len])) |_| {
                try out.appendSlice(gpa, bytes[i .. i + seq_len]);
                i += seq_len;
                continue;
            } else |_| {}
        }
        try out.append(gpa, '?');
        i += 1;
    }
    return try out.toOwnedSlice(gpa);
}

pub fn sanitizeUtf8(
    gpa: Allocator,
    owned: *std.ArrayList([]u8),
    bytes: []const u8,
) ![]const u8 {
    if (std.unicode.utf8ValidateSlice(bytes)) return bytes;
    const clean = try sanitizeUtf8Alloc(gpa, bytes);
    errdefer gpa.free(clean);
    try owned.append(gpa, clean);
    return clean;
}

pub fn pickDiagSnippet(stderr: []const u8, stdout: []const u8) []const u8 {
    const raw = if (stderr.len > 0) stderr else stdout;
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    return truncateUtf8(trimmed, MAX_DIAG_SNIPPET_BYTES);
}

test "pickDiagSnippet, UTF-8 helpers, and temp workspace safety" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        const io = std.testing.io;

        try std.testing.expectEqualStrings(
            "err",
            pickDiagSnippet("  err \n", "out"),
        );
        try std.testing.expectEqualStrings(
            "out",
            pickDiagSnippet("", "  out  "),
        );
        try std.testing.expectEqualStrings("/tmp", resolveTmpRoot(null));
        try std.testing.expectEqualStrings("/tmp", resolveTmpRoot(""));
        try std.testing.expectEqualStrings(
            "/tmp",
            resolveTmpRoot("bad\x00dir"),
        );
        try std.testing.expectEqualStrings(
            "/var/tmp",
            resolveTmpRoot("/var/tmp/"),
        );
        try std.testing.expectEqualStrings("/", resolveTmpRoot("/"));

        try std.testing.expectEqualStrings("a", truncateUtf8("a\xc3\xa9", 2));
        try std.testing.expectEqualStrings(
            "a\xc3\xa9",
            truncateUtf8("a\xc3\xa9b", 3),
        );
        try std.testing.expectEqualStrings(
            "a",
            truncateUtf8("a\xf0\x9f\x98\x80", 4),
        );
        try std.testing.expectEqualStrings(
            "",
            truncateUtf8("\xf0\x9f\x98\x80", 2),
        );

        const clean = try sanitizeUtf8Alloc(gpa, "caf\xc3\xa9\xff!\xc3");
        defer gpa.free(clean);
        try std.testing.expectEqualStrings("caf\xc3\xa9?!?", clean);
        try std.testing.expect(std.unicode.utf8ValidateSlice(clean));

        const missing_msg = try formatToolSpawnError(
            gpa,
            "cbmc",
            "install CBMC >= 6.8.0",
            error.FileNotFound,
        );
        defer gpa.free(missing_msg);
        try std.testing.expectEqualStrings(
            "required tool 'cbmc' not found in PATH (install CBMC >= 6.8.0)",
            missing_msg,
        );

        const missing_root = "/tmp/ziguard-nonexistent-parent-9f31a2/sub";
        try std.testing.expectError(
            error.TempDirCreationFailed,
            createTempWorkspace(gpa, io, missing_root),
        );
        try std.testing.expectError(
            error.FileNotFound,
            Io.Dir.cwd().statFile(
                io,
                "/tmp/ziguard-nonexistent-parent-9f31a2",
                .{},
            ),
        );
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
}
