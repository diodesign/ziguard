//! Source file index and Zig container-qualified function resolver.
//!
//! Tracks indexed `.zig` files (root harness + `--dep` modules), their AST
//! function line spans, and stem/caller-hint disambiguation for source mapping.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const discover = @import("../discover.zig");
pub const imports = @import("imports.zig");

// Caps stem-collision candidates collected per C comment before
// disambiguation; more than 8 identical module/function stems is unexpected.
const MAX_CANDIDATE_MATCHES: usize = 8;

pub const IndexedFile = struct {
    stem: []u8,
    dep_name: ?[]u8,
    is_root: bool,
    file_path: []u8,
    source: [:0]u8,
    functions: std.ArrayList(discover.FnDeclInfo),

    pub fn deinit(self: *IndexedFile, gpa: Allocator) void {
        gpa.free(self.stem);
        if (self.dep_name) |d| gpa.free(d);
        gpa.free(self.file_path);
        gpa.free(self.source);
        for (self.functions.items) |*f| f.deinit(gpa);
        self.functions.deinit(gpa);
    }
};

pub const SourceIndex = struct {
    files: std.ArrayList(IndexedFile) = .empty,

    pub fn deinit(self: *SourceIndex, gpa: Allocator) void {
        for (self.files.items) |*f| f.deinit(gpa);
        self.files.deinit(gpa);
    }

    pub fn addFile(
        self: *SourceIndex,
        gpa: Allocator,
        io: Io,
        dep_name: ?[]const u8,
        is_root: bool,
        file_path: []const u8,
    ) !void {
        const src = try discover.readSourceFileZ(gpa, io, file_path);
        const start_idx = self.files.items.len;
        try self.addSource(gpa, dep_name, is_root, file_path, src);
        try imports.indexRelativeSubmodules(
            self,
            gpa,
            io,
            file_path,
            start_idx,
        );
    }

    pub fn hasFilePath(self: *const SourceIndex, path: []const u8) bool {
        for (self.files.items) |f| {
            if (std.mem.eql(u8, f.file_path, path)) return true;
        }
        return false;
    }

    /// Takes ownership of `owned_source` and frees it on error.
    pub fn addSource(
        self: *SourceIndex,
        gpa: Allocator,
        dep_name: ?[]const u8,
        is_root: bool,
        file_path: []const u8,
        owned_source: [:0]u8,
    ) !void {
        return self.addSourceWithStem(
            gpa,
            stemFromPath(file_path),
            dep_name,
            is_root,
            file_path,
            owned_source,
        );
    }

    /// Takes ownership of `owned_source` and frees it on error.
    pub fn addSourceWithStem(
        self: *SourceIndex,
        gpa: Allocator,
        stem_str: []const u8,
        dep_name: ?[]const u8,
        is_root: bool,
        file_path: []const u8,
        owned_source: [:0]u8,
    ) !void {
        errdefer gpa.free(owned_source);

        const stem = try gpa.dupe(u8, stem_str);
        errdefer gpa.free(stem);
        const dup_dep: ?[]u8 = if (dep_name) |d| try gpa.dupe(u8, d) else null;
        errdefer if (dup_dep) |d| gpa.free(d);
        const path_dup = try gpa.dupe(u8, file_path);
        errdefer gpa.free(path_dup);

        var funcs = try discover.indexFileFunctions(gpa, owned_source);
        errdefer {
            for (funcs.items) |*f| f.deinit(gpa);
            funcs.deinit(gpa);
        }

        try self.files.append(gpa, .{
            .stem = stem,
            .dep_name = dup_dep,
            .is_root = is_root,
            .file_path = path_dup,
            .source = owned_source,
            .functions = funcs,
        });
    }
};

pub const ResolvedFn = struct {
    file: *const IndexedFile,
    decl_line: usize,
    end_line: usize,
};

pub fn stemFromPath(file_path: []const u8) []const u8 {
    const base = std.fs.path.basename(file_path);
    if (std.mem.endsWith(u8, base, ".zig")) {
        return base[0 .. base.len - 4];
    }
    return base;
}

pub fn resolveZigFunction(
    index: *const SourceIndex,
    comment: []const u8,
    rel_line: usize,
    caller_hint: ?[]const u8,
) ?ResolvedFn {
    var matches: [MAX_CANDIDATE_MATCHES]ResolvedFn = undefined;
    var match_count: usize = 0;
    var matched_qual_fn: []const u8 = "";

    for (index.files.items) |*file| {
        const suffix = stripMatchingModulePrefix(file, comment) orelse continue;
        var qual_fn = suffix;
        if (std.mem.indexOf(u8, qual_fn, "__func_")) |pos| {
            qual_fn = qual_fn[0..pos];
        }
        for (file.functions.items) |f| {
            if (!std.mem.eql(u8, f.qualified_name, qual_fn)) continue;
            if (match_count < matches.len) {
                matches[match_count] = .{
                    .file = file,
                    .decl_line = f.decl_line,
                    .end_line = f.end_line,
                };
                match_count += 1;
                matched_qual_fn = qual_fn;
            }
        }
    }

    if (match_count == 0) return null;
    if (match_count == 1) return matches[0];

    return disambiguateMatches(
        matches[0..match_count],
        matched_qual_fn,
        rel_line,
        caller_hint,
    );
}

fn stripMatchingModulePrefix(
    file: *const IndexedFile,
    comment: []const u8,
) ?[]const u8 {
    if (stripPrefixDot(comment, file.stem, false)) |rest| return rest;
    if (file.dep_name) |d| {
        if (stripPrefixDot(comment, d, false)) |rest| return rest;
    }
    return stripPrefixDot(comment, file.stem, true);
}

fn stripPrefixDot(
    comment: []const u8,
    prefix: []const u8,
    normalize: bool,
) ?[]const u8 {
    if (prefix.len == 0 or comment.len <= prefix.len + 1) return null;
    if (comment[prefix.len] != '.') return null;
    const head = comment[0..prefix.len];
    const ok = if (normalize)
        normalizedStemEql(prefix, head)
    else
        std.mem.eql(u8, prefix, head);
    return if (ok) comment[prefix.len + 1 ..] else null;
}

fn disambiguateMatches(
    matches: []const ResolvedFn,
    qual_fn: []const u8,
    rel_line: usize,
    caller_hint: ?[]const u8,
) ?ResolvedFn {
    // Prefer candidates whose function span actually contains `abs_line`.
    var span_hit: ?ResolvedFn = null;
    var span_count: usize = 0;
    for (matches) |m| {
        const abs = m.decl_line +| (rel_line -| 1);
        if (abs >= m.decl_line and abs <= m.end_line) {
            span_hit = m;
            span_count += 1;
        }
    }
    if (span_count == 1) return span_hit;

    // Use caller source-line hint (`dep.fn(`) to separate `--dep` vs root.
    if (caller_hint) |hint| {
        var dep_hit: ?ResolvedFn = null;
        var dep_count: usize = 0;
        var root_hit: ?ResolvedFn = null;
        var root_count: usize = 0;
        for (matches) |m| {
            if (m.file.dep_name) |dep| {
                if (hintContainsQualifiedCall(hint, dep, qual_fn)) {
                    dep_hit = m;
                    dep_count += 1;
                }
            } else if (m.file.is_root) {
                root_hit = m;
                root_count += 1;
            }
        }
        if (dep_count == 1) return dep_hit;
        if (dep_count == 0 and root_count == 1) return root_hit;
    }

    // Refuse to guess when multiple files remain indistinguishable.
    return null;
}

fn hintContainsQualifiedCall(
    hint: []const u8,
    dep: []const u8,
    qual_fn: []const u8,
) bool {
    var start: usize = 0;
    while (std.mem.indexOfPos(u8, hint, start, dep)) |pos| {
        const after_dep = pos + dep.len;
        if (after_dep < hint.len and hint[after_dep] == '.') {
            const rest = hint[after_dep + 1 ..];
            if (std.mem.startsWith(u8, rest, qual_fn)) return true;
        }
        start = pos + 1;
    }
    return false;
}

fn normalizedStemEql(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |ca, cb| {
        const na: u8 = if (ca == '-' or ca == '.') '_' else ca;
        const nb: u8 = if (cb == '-' or cb == '.') '_' else cb;
        if (na != nb) return false;
    }
    return true;
}

pub fn lookupSnippetByPath(
    index: *const SourceIndex,
    file_path: []const u8,
    line_num: usize,
) []const u8 {
    for (index.files.items) |*f| {
        if (std.mem.eql(u8, f.file_path, file_path) or
            std.mem.eql(
                u8,
                std.fs.path.basename(f.file_path),
                std.fs.path.basename(file_path),
            ))
        {
            return getSourceLine(f.source, line_num);
        }
    }
    return "";
}

fn isSourceLineTrimByte(ch: u8) bool {
    return ch == ' ' or ch == '\t' or ch == '\r';
}

fn trimSourceLine(line: []const u8) []const u8 {
    var start: usize = 0;
    while (start < line.len and isSourceLineTrimByte(line[start])) {
        start += 1;
    }
    var end: usize = line.len;
    while (end > start and isSourceLineTrimByte(line[end - 1])) {
        end -= 1;
    }
    return line[start..end];
}

pub fn getSourceLine(source: []const u8, one_based_line: usize) []const u8 {
    if (one_based_line == 0) return "";
    var cur: usize = 1;
    var start: usize = 0;
    for (source, 0..) |ch, i| {
        if (ch == '\n') {
            if (cur == one_based_line) {
                return trimSourceLine(source[start..i]);
            }
            cur += 1;
            start = i + 1;
        }
    }
    if (cur == one_based_line) {
        return trimSourceLine(source[start..]);
    }
    return "";
}

test "resolveZigFunction disambiguates root vs dep stem collision via hint" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        var idx: SourceIndex = .{};
        defer idx.deinit(gpa);

        const root_src = try gpa.dupeSentinel(
            u8,
            \\fn helper(x: u8) u8 {
            \\    return x;
            \\}
        ,
            0,
        );
        try idx.addSource(gpa, null, true, "proofs/math.zig", root_src);

        const dep_src = try gpa.dupeSentinel(
            u8,
            \\pub fn helper(x: u8) u8 {
            \\    return x + 10;
            \\}
        ,
            0,
        );
        try idx.addSource(gpa, "math", false, "src/math.zig", dep_src);

        const dep_hit = resolveZigFunction(
            &idx,
            "math.helper",
            2,
            "_ = math.helper(x);",
        ).?;
        try std.testing.expectEqualStrings(
            "src/math.zig",
            dep_hit.file.file_path,
        );

        const root_hit = resolveZigFunction(
            &idx,
            "math.helper",
            2,
            "_ = helper(x);",
        ).?;
        try std.testing.expectEqualStrings(
            "proofs/math.zig",
            root_hit.file.file_path,
        );

        // Without a caller hint, ambiguous stem collisions return null.
        try std.testing.expect(
            resolveZigFunction(&idx, "math.helper", 2, null) == null,
        );

        // Dotted filenames (e.g. v1.2.proof.zig) match full stem prefix.
        const dotted_src = try gpa.dupeSentinel(
            u8,
            \\pub export fn proof_bug() void {
            \\    unreachable;
            \\}
        ,
            0,
        );
        try idx.addSource(gpa, null, true, "v1.2.proof.zig", dotted_src);
        const dotted_hit = resolveZigFunction(
            &idx,
            "v1.2.proof.proof_bug",
            2,
            null,
        ).?;
        try std.testing.expectEqualStrings(
            "v1.2.proof.zig",
            dotted_hit.file.file_path,
        );
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("imports.zig");
}
