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
) !std.process.RunResult {
    var child = try std.process.spawn(io, .{
        .argv = argv,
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

pub fn createTempWorkspace(
    gpa: Allocator,
    io: Io,
    tmp_root_opt: ?[]const u8,
) ![]u8 {
    const tmp_root = resolveTmpRoot(tmp_root_opt);
    var attempt: usize = 0;
    while (attempt < MAX_TEMP_DIR_RETRIES) : (attempt += 1) {
        var rand_bytes: [RANDOM_SUFFIX_BYTES]u8 = undefined;
        io.random(&rand_bytes);
        const hex = std.fmt.bytesToHex(rand_bytes, .lower);
        const leaf = try gpa.print("ziguard-run-{s}", .{hex});
        defer gpa.free(leaf);
        const dir_path = try std.fs.path.join(gpa, &.{ tmp_root, leaf });
        errdefer gpa.free(dir_path);

        const status = Io.Dir.cwd().createDirPathStatus(
            io,
            dir_path,
            TEMP_DIR_MODE,
        ) catch {
            gpa.free(dir_path);
            continue;
        };
        if (status == .created) return dir_path;
        gpa.free(dir_path);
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

pub fn pickDiagSnippet(stderr: []const u8, stdout: []const u8) []const u8 {
    const raw = if (stderr.len > 0) stderr else stdout;
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    const cap: usize = @min(trimmed.len, MAX_DIAG_SNIPPET_BYTES);
    return trimmed[0..cap];
}

test "pickDiagSnippet and resolveTmpRoot handle edge cases" {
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
    try std.testing.expectEqualStrings("/tmp", resolveTmpRoot("bad\x00dir"));
    try std.testing.expectEqualStrings("/var/tmp", resolveTmpRoot("/var/tmp/"));
    try std.testing.expectEqualStrings("/", resolveTmpRoot("/"));
}

test {
    std.testing.refAllDecls(@This());
}
