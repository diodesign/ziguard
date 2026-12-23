//! AST-based relative `@import("...zig")` discovery for source mapping.
//!
//! Collects relative `.zig` imports within a module root so CBMC failures
//! inside helper or production submodules map back to their exact `.zig`
//! file and line rather than falling back to the caller.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Ast = std.zig.Ast;
const discover = @import("../discover.zig");

pub const MAX_IMPORTS_PER_FILE: usize = 128;
pub const MAX_INDEXED_FILES: usize = 256;
const MAX_PATH_COMPONENTS: usize = 64;

/// Extracts unique relative `*.zig` import specifiers from `source` using
/// Zig's AST parser so comments and non-`@import` string literals are ignored.
pub fn extractRelativeZigImports(
    gpa: Allocator,
    source: [:0]const u8,
) !std.ArrayList([]u8) {
    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |s| gpa.free(s);
        out.deinit(gpa);
    }

    var tree = try Ast.parse(gpa, source, .{ .mode = .zig });
    defer tree.deinit(gpa);

    var param_buf: [2]Ast.Node.Index = undefined;
    for (0..tree.nodes.len) |raw_idx| {
        if (out.items.len >= MAX_IMPORTS_PER_FILE) break;
        const node: Ast.Node.Index = @fromBackingInt(@intCast(raw_idx));
        const params = tree.builtinCallParams(&param_buf, node) orelse continue;
        if (params.len != 1) continue;

        const builtin_tok = tree.nodeMainToken(node);
        if (!std.mem.eql(u8, tree.tokenSlice(builtin_tok), "@import")) {
            continue;
        }
        const arg = params[0];
        if (tree.nodeTag(arg) != .string_literal) continue;

        const raw_lit = tree.tokenSlice(tree.nodeMainToken(arg));
        if (raw_lit.len < 6 or raw_lit[0] != '"' or
            raw_lit[raw_lit.len - 1] != '"')
        {
            continue;
        }
        const spec = raw_lit[1 .. raw_lit.len - 1];
        if (!isValidRelZigSpec(spec)) continue;
        if (containsString(out.items, spec)) continue;

        const dup = try gpa.dupe(u8, spec);
        errdefer gpa.free(dup);
        try out.append(gpa, dup);
    }

    return out;
}

fn isValidRelZigSpec(spec: []const u8) bool {
    if (!std.mem.endsWith(u8, spec, ".zig")) return false;
    if (spec.len <= 4) return false;
    if (spec[0] == '/' or spec[0] == '\\') return false;
    for (spec) |ch| {
        if (ch == 0 or ch == '\\') return false;
    }
    return true;
}

fn containsString(list: []const []u8, needle: []const u8) bool {
    for (list) |item| {
        if (std.mem.eql(u8, item, needle)) return true;
    }
    return false;
}

/// Resolves `spec` relative to `base_rel_dir` inside a module root, returning
/// a normalized `/`-separated path or `null` if it escapes the module root.
pub fn normalizeModuleRelPath(
    gpa: Allocator,
    base_rel_dir: []const u8,
    spec: []const u8,
) !?[]u8 {
    var comps: [MAX_PATH_COMPONENTS][]const u8 = undefined;
    var count: usize = 0;

    var base_it = std.mem.tokenizeScalar(u8, base_rel_dir, '/');
    while (base_it.next()) |seg| {
        if (std.mem.eql(u8, seg, ".")) continue;
        if (count >= MAX_PATH_COMPONENTS) return null;
        comps[count] = seg;
        count += 1;
    }

    var spec_it = std.mem.tokenizeScalar(u8, spec, '/');
    while (spec_it.next()) |seg| {
        if (std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) {
            if (count == 0) return null;
            count -= 1;
            continue;
        }
        if (count >= MAX_PATH_COMPONENTS) return null;
        comps[count] = seg;
        count += 1;
    }

    if (count == 0) return null;
    return try std.mem.join(gpa, "/", comps[0..count]);
}

/// Converts a normalized module-relative `.zig` path (e.g. `sub/helper.zig`)
/// into Zig's C-backend module comment stem (e.g. `sub.helper`).
pub fn stemFromModuleRelPath(gpa: Allocator, mod_rel: []const u8) ![]u8 {
    const trimmed = if (std.mem.endsWith(u8, mod_rel, ".zig"))
        mod_rel[0 .. mod_rel.len - 4]
    else
        mod_rel;
    const out = try gpa.dupe(u8, trimmed);
    for (out) |*ch| {
        if (ch.* == '/' or ch.* == '\\') ch.* = '.';
    }
    return out;
}

/// Breadth-first traverses relative `@import("...zig")` edges from
/// `entry_index` inside `source_index` and registers each reachable submodule
/// under its Zig C-backend comment stem (e.g. `sub.helper`).
pub fn indexRelativeSubmodules(
    source_index: anytype,
    gpa: Allocator,
    io: Io,
    entry_file: []const u8,
    entry_index: usize,
) !void {
    const WorkItem = struct {
        file_idx: usize,
        mod_rel_dir: []u8,
    };
    var queue: std.ArrayList(WorkItem) = .empty;
    defer {
        for (queue.items) |w| gpa.free(w.mod_rel_dir);
        queue.deinit(gpa);
    }

    const root_dir = std.fs.path.dirname(entry_file);
    const init_rel = try gpa.dupe(u8, "");
    errdefer gpa.free(init_rel);
    try queue.append(gpa, .{
        .file_idx = entry_index,
        .mod_rel_dir = init_rel,
    });

    var head: usize = 0;
    while (head < queue.items.len and
        source_index.files.items.len < MAX_INDEXED_FILES) : (head += 1)
    {
        const cur_idx = queue.items[head].file_idx;
        const cur_dir = queue.items[head].mod_rel_dir;
        var rel_specs = try extractRelativeZigImports(
            gpa,
            source_index.files.items[cur_idx].source,
        );
        defer {
            for (rel_specs.items) |s| gpa.free(s);
            rel_specs.deinit(gpa);
        }

        for (rel_specs.items) |spec| {
            if (source_index.files.items.len >= MAX_INDEXED_FILES) break;
            const mod_rel = try normalizeModuleRelPath(
                gpa,
                cur_dir,
                spec,
            ) orelse continue;
            defer gpa.free(mod_rel);

            const full_path = if (root_dir) |dir|
                try std.fs.path.join(gpa, &.{ dir, mod_rel })
            else
                try gpa.dupe(u8, mod_rel);
            defer gpa.free(full_path);

            if (source_index.hasFilePath(full_path)) continue;

            const sub_src = discover.readSourceFileZ(
                gpa,
                io,
                full_path,
            ) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => continue,
            };
            const sub_stem = stemFromModuleRelPath(gpa, mod_rel) catch |err| {
                gpa.free(sub_src);
                return err;
            };
            defer gpa.free(sub_stem);

            const new_idx = source_index.files.items.len;
            try source_index.addSourceWithStem(
                gpa,
                sub_stem,
                null,
                false,
                full_path,
                sub_src,
            );
            const next_dir = try gpa.dupe(
                u8,
                std.fs.path.dirname(mod_rel) orelse "",
            );
            errdefer gpa.free(next_dir);
            try queue.append(gpa, .{
                .file_idx = new_idx,
                .mod_rel_dir = next_dir,
            });
        }
    }
}

test "extractRelativeZigImports and path normalization have zero leaks" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        const src: [:0]const u8 =
            \\const std = @import("std");
            \\const ziguard = @import("ziguard");
            \\// const ignored = @import("commented.zig");
            \\const a = @import("sub/helper.zig");
            \\const b = @import("sub/helper.zig");
            \\const c = @import("../sibling.zig");
            \\const s = "@import(\"literal.zig\")";
        ;

        var found = try extractRelativeZigImports(gpa, src);
        defer {
            for (found.items) |p| gpa.free(p);
            found.deinit(gpa);
        }
        try std.testing.expectEqual(@as(usize, 2), found.items.len);
        try std.testing.expectEqualStrings("sub/helper.zig", found.items[0]);
        try std.testing.expectEqualStrings("../sibling.zig", found.items[1]);

        const norm = (try normalizeModuleRelPath(
            gpa,
            "sub",
            "../other/leaf.zig",
        )).?;
        defer gpa.free(norm);
        try std.testing.expectEqualStrings("other/leaf.zig", norm);

        const stem = try stemFromModuleRelPath(gpa, norm);
        defer gpa.free(stem);
        try std.testing.expectEqualStrings("other.leaf", stem);

        try std.testing.expect(
            (try normalizeModuleRelPath(gpa, "sub", "../../escape.zig")) ==
                null,
        );
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
}
