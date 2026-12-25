//! AST-based Zig proof harness discovery and container-qualified function
//! indexing.
//!
//! Uses Zig 0.17.0's `std.zig.Ast` parser so comments, string literals,
//! non-exported functions, and parameterized functions are never mistaken for
//! `pub export fn proof_*()` harnesses, and nested methods preserve container
//! qualification (e.g. `Alpha.check` vs `Beta.check`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Ast = std.zig.Ast;

pub const PROOF_PREFIX = "proof_";
pub const MAX_SOURCE_BYTES: usize = 16 * 1024 * 1024;
pub const MAX_DISCOVERED_FILES: usize = 4096;
pub const MAX_HARNESSES_PER_FILE: usize = 1024;
pub const MAX_INDEXED_FUNCTIONS: usize = 8192;
const MAX_WALK_ENTRIES_MULTIPLIER: usize = 8;
const MAX_CONTAINER_DEPTH: usize = 32;

pub const Harness = struct {
    file_path: []u8,
    name: []u8,
    decl_line: usize,

    pub fn deinit(self: *Harness, gpa: Allocator) void {
        gpa.free(self.file_path);
        gpa.free(self.name);
    }
};

pub const FnDeclInfo = struct {
    qualified_name: []u8,
    decl_line: usize,
    end_line: usize,

    pub fn deinit(self: *FnDeclInfo, gpa: Allocator) void {
        gpa.free(self.qualified_name);
    }
};

pub const DiscoverDiag = struct {
    failed_path: ?[]u8 = null,

    pub fn deinit(self: *DiscoverDiag, gpa: Allocator) void {
        if (self.failed_path) |p| gpa.free(p);
        self.failed_path = null;
    }

    fn record(self: *DiscoverDiag, gpa: Allocator, path: []const u8) void {
        if (self.failed_path) |old| gpa.free(old);
        self.failed_path = gpa.dupe(u8, path) catch null;
    }
};

pub fn discoverHarnesses(
    gpa: Allocator,
    io: Io,
    inputs: []const []const u8,
    filter: ?[]const u8,
    diag: ?*DiscoverDiag,
) !std.ArrayList(Harness) {
    var files: std.ArrayList([]u8) = .empty;
    defer {
        for (files.items) |f| gpa.free(f);
        files.deinit(gpa);
    }

    for (inputs) |input| {
        collectZigFiles(gpa, io, input, &files) catch |err| {
            if (diag) |d| d.record(gpa, input);
            return err;
        };
    }

    std.mem.sort([]u8, files.items, {}, compareStrings);
    dedupSortedStrings(gpa, &files);

    var harnesses: std.ArrayList(Harness) = .empty;
    errdefer {
        for (harnesses.items) |*h| h.deinit(gpa);
        harnesses.deinit(gpa);
    }

    for (files.items) |file_path| {
        const src = readSourceFileZ(gpa, io, file_path) catch |err| {
            if (diag) |d| d.record(gpa, file_path);
            return err;
        };
        defer gpa.free(src);
        extractHarnessesFromSource(
            gpa,
            file_path,
            src,
            filter,
            &harnesses,
        ) catch |err| {
            if (diag) |d| d.record(gpa, file_path);
            return err;
        };
    }

    return harnesses;
}

pub fn readSourceFileZ(
    gpa: Allocator,
    io: Io,
    file_path: []const u8,
) ![:0]u8 {
    const raw = Io.Dir.cwd().readFileAlloc(
        io,
        file_path,
        gpa,
        .limited(MAX_SOURCE_BYTES),
    ) catch |err| switch (err) {
        error.StreamTooLong => return error.SourceTooLarge,
        else => return err,
    };
    defer gpa.free(raw);
    return try gpa.dupeSentinel(u8, raw, 0);
}

pub fn extractHarnessesFromSource(
    gpa: Allocator,
    file_path: []const u8,
    source: [:0]const u8,
    filter: ?[]const u8,
    out: *std.ArrayList(Harness),
) !void {
    var tree = try Ast.parse(gpa, source, .{ .mode = .zig });
    defer tree.deinit(gpa);
    if (tree.errors.len > 0) return error.SyntaxError;

    const decls = tree.rootDecls();
    var count: usize = 0;
    var proto_buf: [1]Ast.Node.Index = undefined;
    for (decls) |decl| {
        if (tree.nodeTag(decl) != .fn_decl) continue;
        const proto = tree.fullFnProto(&proto_buf, decl) orelse continue;
        if (!isExportedProofProto(&tree, proto)) continue;

        const name_tok = proto.name_token orelse continue;
        const name = tree.tokenSlice(name_tok);
        if (filter) |substr| {
            if (std.mem.indexOf(u8, name, substr) == null) continue;
        }
        if (count >= MAX_HARNESSES_PER_FILE) return error.TooManyHarnesses;
        count += 1;

        const loc = tree.tokenLocation(0, proto.ast.fn_token);
        const dup_file = try gpa.dupe(u8, file_path);
        errdefer gpa.free(dup_file);
        const dup_name = try gpa.dupe(u8, name);
        errdefer gpa.free(dup_name);

        try out.append(gpa, .{
            .file_path = dup_file,
            .name = dup_name,
            .decl_line = loc.line + 1,
        });
    }
}

fn isExportedProofProto(tree: *const Ast, proto: Ast.full.FnProto) bool {
    if (proto.visib_token == null) return false;
    const ext_tok = proto.extern_export_inline_token orelse return false;
    if (tree.tokenTag(ext_tok) != .keyword_export) return false;
    if (proto.ast.params.len != 0) return false;
    const name_tok = proto.name_token orelse return false;
    const name = tree.tokenSlice(name_tok);
    return std.mem.startsWith(u8, name, PROOF_PREFIX) and
        name.len > PROOF_PREFIX.len;
}

/// Indexes functions in `source` with enclosing container qualification
/// (`fn` or `Type.method`) and exact 1-based `[decl_line, end_line]` spans.
pub fn indexFileFunctions(
    gpa: Allocator,
    source: [:0]const u8,
) !std.ArrayList(FnDeclInfo) {
    var tree = try Ast.parse(gpa, source, .{ .mode = .zig });
    defer tree.deinit(gpa);

    var funcs: std.ArrayList(FnDeclInfo) = .empty;
    errdefer {
        for (funcs.items) |*f| f.deinit(gpa);
        funcs.deinit(gpa);
    }

    var prefix: std.ArrayList([]const u8) = .empty;
    defer prefix.deinit(gpa);

    try walkContainerMembers(gpa, &tree, tree.rootDecls(), &prefix, &funcs, 0);
    return funcs;
}

fn walkContainerMembers(
    gpa: Allocator,
    tree: *const Ast,
    members: []const Ast.Node.Index,
    prefix: *std.ArrayList([]const u8),
    out: *std.ArrayList(FnDeclInfo),
    depth: usize,
) !void {
    if (depth >= MAX_CONTAINER_DEPTH) return;
    var proto_buf: [1]Ast.Node.Index = undefined;
    var container_buf: [2]Ast.Node.Index = undefined;

    for (members) |member| {
        if (out.items.len >= MAX_INDEXED_FUNCTIONS) return;
        const tag = tree.nodeTag(member);
        if (tag == .fn_decl) {
            const proto = tree.fullFnProto(&proto_buf, member) orelse continue;
            const name_tok = proto.name_token orelse continue;
            const fn_name = tree.tokenSlice(name_tok);
            const qual = try joinQualifiedName(gpa, prefix.items, fn_name);
            errdefer gpa.free(qual);

            const start_loc = tree.tokenLocation(0, proto.ast.fn_token);
            const last_tok = tree.lastToken(member);
            const end_loc = tree.tokenLocation(0, last_tok);

            try out.append(gpa, .{
                .qualified_name = qual,
                .decl_line = start_loc.line + 1,
                .end_line = end_loc.line + 1,
            });
            continue;
        }

        if (tree.fullVarDecl(member)) |vd| {
            const init_node = vd.ast.init_node.unwrap() orelse continue;
            const container = tree.fullContainerDecl(
                &container_buf,
                init_node,
            ) orelse continue;
            const name_tok = vd.ast.mut_token + 1;
            const type_name = tree.tokenSlice(name_tok);
            try prefix.append(gpa, type_name);
            defer _ = prefix.pop();
            try walkContainerMembers(
                gpa,
                tree,
                container.ast.members,
                prefix,
                out,
                depth + 1,
            );
        }
    }
}

fn joinQualifiedName(
    gpa: Allocator,
    prefix: []const []const u8,
    fn_name: []const u8,
) ![]u8 {
    if (prefix.len == 0) return try gpa.dupe(u8, fn_name);
    var total_len: usize = fn_name.len;
    for (prefix) |seg| {
        total_len = try std.math.add(usize, total_len, seg.len + 1);
    }
    var buf = try gpa.alloc(u8, total_len);
    var pos: usize = 0;
    for (prefix) |seg| {
        @memcpy(buf[pos .. pos + seg.len], seg);
        pos += seg.len;
        buf[pos] = '.';
        pos += 1;
    }
    @memcpy(buf[pos .. pos + fn_name.len], fn_name);
    return buf;
}

fn collectZigFiles(
    gpa: Allocator,
    io: Io,
    input: []const u8,
    out: *std.ArrayList([]u8),
) !void {
    const stat = try Io.Dir.cwd().statFile(io, input, .{});
    switch (stat.kind) {
        .file => {
            if (!std.mem.endsWith(u8, input, ".zig")) {
                return error.InvalidZigPath;
            }
            if (out.items.len >= MAX_DISCOVERED_FILES) {
                return error.TooManyFiles;
            }
            const norm = try normalizePathAlloc(gpa, input);
            errdefer gpa.free(norm);
            try out.append(gpa, norm);
        },
        .directory => {
            var dir = try Io.Dir.cwd().openDir(io, input, .{ .iterate = true });
            defer dir.close(io);
            var walker = try dir.walk(gpa);
            defer walker.deinit();

            const norm_input = try normalizePathAlloc(gpa, input);
            defer gpa.free(norm_input);

            const walk_limit = MAX_DISCOVERED_FILES *
                MAX_WALK_ENTRIES_MULTIPLIER;
            var visited: usize = 0;
            while (try walker.next(io)) |entry| {
                if (hasHiddenComponent(entry.path)) continue;
                visited += 1;
                if (visited > walk_limit) return error.TooManyFiles;
                if (entry.kind != .file) continue;
                if (!std.mem.endsWith(u8, entry.path, ".zig")) continue;
                if (out.items.len >= MAX_DISCOVERED_FILES) {
                    return error.TooManyFiles;
                }
                const joined = if (std.mem.eql(u8, norm_input, "."))
                    try gpa.dupe(u8, entry.path)
                else
                    try std.fs.path.join(gpa, &.{ norm_input, entry.path });
                errdefer gpa.free(joined);
                try out.append(gpa, joined);
            }
        },
        else => return error.InvalidZigPath,
    }
}

fn normalizePathAlloc(gpa: Allocator, path: []const u8) ![]u8 {
    const is_abs = path.len > 0 and path[0] == '/';
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    if (is_abs) try out.append(gpa, '/');

    var segs = std.mem.tokenizeScalar(u8, path, '/');
    var first = true;
    while (segs.next()) |seg| {
        if (std.mem.eql(u8, seg, ".")) continue;
        if (!first) try out.append(gpa, '/');
        try out.appendSlice(gpa, seg);
        first = false;
    }
    if (out.items.len == 0) try out.append(gpa, '.');
    return try out.toOwnedSlice(gpa);
}

fn hasHiddenComponent(rel_path: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, rel_path, "/\\");
    while (it.next()) |seg| {
        if (seg.len > 0 and seg[0] == '.') return true;
    }
    return false;
}

fn compareStrings(_: void, a: []u8, b: []u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

fn dedupSortedStrings(gpa: Allocator, list: *std.ArrayList([]u8)) void {
    if (list.items.len < 2) return;
    var write_idx: usize = 1;
    for (1..list.items.len) |read_idx| {
        if (std.mem.eql(u8, list.items[read_idx], list.items[write_idx - 1])) {
            gpa.free(list.items[read_idx]);
        } else {
            list.items[write_idx] = list.items[read_idx];
            write_idx += 1;
        }
    }
    list.items.len = write_idx;
}

test "AST discovery ignores comments, strings, non-export, and args" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        const src: [:0]const u8 =
            \\// pub export fn proof_in_comment() void {}
            \\const fake = "pub export fn proof_in_string() void {}";
            \\pub fn proof_not_exported() void {}
            \\export fn proof_not_pub() void {}
            \\pub export fn proof_with_param(x: u32) void { _ = x; }
            \\pub export fn helper_not_proof() void {}
            \\pub export fn proof_() void {}
            \\pub export fn proof_real_one() void {}
            \\pub export fn proof_real_two() void {}
        ;

        var found: std.ArrayList(Harness) = .empty;
        defer {
            for (found.items) |*h| h.deinit(gpa);
            found.deinit(gpa);
        }

        try extractHarnessesFromSource(gpa, "sample.zig", src, null, &found);
        try std.testing.expectEqual(@as(usize, 2), found.items.len);
        try std.testing.expectEqualStrings(
            "proof_real_one",
            found.items[0].name,
        );
        try std.testing.expectEqual(@as(usize, 8), found.items[0].decl_line);
        try std.testing.expectEqualStrings(
            "proof_real_two",
            found.items[1].name,
        );
        try std.testing.expectEqual(@as(usize, 9), found.items[1].decl_line);

        var filtered: std.ArrayList(Harness) = .empty;
        defer {
            for (filtered.items) |*h| h.deinit(gpa);
            filtered.deinit(gpa);
        }
        try extractHarnessesFromSource(
            gpa,
            "sample.zig",
            src,
            "two",
            &filtered,
        );
        try std.testing.expectEqual(@as(usize, 1), filtered.items.len);
        try std.testing.expectEqualStrings(
            "proof_real_two",
            filtered.items[0].name,
        );
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test "indexFileFunctions preserves container qualification and line spans" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        const src: [:0]const u8 =
            \\pub fn alignUp(a: u64) u64 {
            \\    return a;
            \\}
            \\const Alpha = struct {
            \\    pub fn check(x: u32) u32 {
            \\        return x;
            \\    }
            \\};
            \\const Beta = struct {
            \\    pub fn check(x: u32) u32 {
            \\        return x + 1;
            \\    }
            \\};
        ;

        var funcs = try indexFileFunctions(gpa, src);
        defer {
            for (funcs.items) |*f| f.deinit(gpa);
            funcs.deinit(gpa);
        }

        try std.testing.expectEqual(@as(usize, 3), funcs.items.len);
        try std.testing.expectEqualStrings(
            "alignUp",
            funcs.items[0].qualified_name,
        );
        try std.testing.expectEqual(@as(usize, 1), funcs.items[0].decl_line);
        try std.testing.expectEqual(@as(usize, 3), funcs.items[0].end_line);
        try std.testing.expectEqualStrings(
            "Alpha.check",
            funcs.items[1].qualified_name,
        );
        try std.testing.expectEqual(@as(usize, 5), funcs.items[1].decl_line);
        try std.testing.expectEqualStrings(
            "Beta.check",
            funcs.items[2].qualified_name,
        );
        try std.testing.expectEqual(@as(usize, 10), funcs.items[2].decl_line);

        const p1 = try normalizePathAlloc(gpa, "././dir//./foo.zig");
        defer gpa.free(p1);
        try std.testing.expectEqualStrings("dir/foo.zig", p1);
        const p2 = try normalizePathAlloc(gpa, "/tmp//a/./b.zig");
        defer gpa.free(p2);
        try std.testing.expectEqualStrings("/tmp/a/b.zig", p2);
        const p3 = try normalizePathAlloc(gpa, "./");
        defer gpa.free(p3);
        try std.testing.expectEqualStrings(".", p3);
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
}
