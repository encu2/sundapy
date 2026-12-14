const std = @import("std");
const builder = @import("builder.zig");
const compiler = @import("../core/compiler.zig");
const template = @import("transpile_template.zig");

// ============================================================================
// `--transpile` Exporter: Generates a Clean, Self-Contained Zig Project
// Layout (root dir wrapped in `.zig-transpile/` by default):
//   .zig-transpile/
//   ├── build.zig        (standard Zig 0.17 build graph: `zig build` / `zig build run`)
//   ├── build.zig.zon    (standard Zig 0.17 package manifest with CRC32 fingerprint)
//   └── src/
//       ├── main.zig     (clean entry calling <entry>.__sundapy_module_init())
//       ├── <entry>.zig  (slim, 1:1 readable transpiled Zig code)
//       └── ...          (ONLY reachable local, stdlib, cimport & datatype deps)
// ============================================================================

fn normalizeRelPath(allocator: std.mem.Allocator, base_dir: []const u8, imp: []const u8) !?[]u8 {
    if (imp.len == 0 or imp[0] == '/') return null;
    if (!std.mem.endsWith(u8, imp, ".zig")) return null;
    var parts: std.ArrayList([]const u8) = .empty;
    defer parts.deinit(allocator);

    if (base_dir.len > 0 and !std.mem.eql(u8, base_dir, ".")) {
        var bit = std.mem.splitScalar(u8, base_dir, '/');
        while (bit.next()) |seg| {
            if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
            try parts.append(allocator, seg);
        }
    }
    var iit = std.mem.splitScalar(u8, imp, '/');
    while (iit.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) {
            if (parts.items.len == 0) return null;
            _ = parts.pop();
        } else try parts.append(allocator, seg);
    }
    if (parts.items.len == 0) return null;
    return try std.mem.join(allocator, "/", parts.items);
}

fn isInCommentOrString(prefix: []const u8) bool {
    var quote: u8 = 0;
    var i: usize = 0;
    while (i < prefix.len) : (i += 1) {
        const c = prefix[i];
        if (quote != 0) {
            if (c == '\\' and i + 1 < prefix.len) i += 1 else if (c == quote) quote = 0;
        } else if (i + 1 < prefix.len and ((c == '/' and prefix[i + 1] == '/') or (c == '\\' and prefix[i + 1] == '\\'))) {
            return true;
        } else if (c == '"' or c == '\'') quote = c;
    }
    return quote != 0;
}

pub fn isUnsafeOutDirSyntax(allocator: std.mem.Allocator, out_dir: []const u8) !bool {
    if (out_dir.len == 0 or std.mem.indexOfScalar(u8, out_dir, 0) != null) return true;
    var parts: std.ArrayList([]const u8) = .empty;
    defer parts.deinit(allocator);
    var it = std.mem.splitScalar(u8, out_dir, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) { if (parts.items.len > 0) _ = parts.pop(); } else try parts.append(allocator, seg);
    }
    return parts.items.len == 0;
}

fn isUnsafeOutDir(allocator: std.mem.Allocator, io: std.Io, out_dir: []const u8) !bool {
    if (try isUnsafeOutDirSyntax(allocator, out_dir)) return true;
    const cwd = std.Io.Dir.cwd();
    const real_cwd = cwd.realPathFileAlloc(io, ".", allocator) catch return false;
    defer allocator.free(real_cwd);
    const real_out = cwd.realPathFileAlloc(io, out_dir, allocator) catch return false;
    defer allocator.free(real_out);
    if (std.mem.eql(u8, real_out, "/") or std.mem.eql(u8, real_out, real_cwd)) return true;
    if (std.mem.startsWith(u8, real_cwd, real_out) and real_cwd.len > real_out.len and real_cwd[real_out.len] == '/') return true;
    return false;
}

fn copyLocalCIncludes(allocator: std.mem.Allocator, io: std.Io, src_dir: []const u8, content: []const u8, dest_root: []const u8, seen: *std.StringHashMap(void)) !usize {
    const cwd = std.Io.Dir.cwd();
    var added: usize = 0;
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, content, pos, "#include")) |idx| {
        pos = idx + "#include".len;
        while (pos < content.len and (content[pos] == ' ' or content[pos] == '\t')) : (pos += 1) {}
        if (pos >= content.len or content[pos] != '"') continue;
        const start = pos + 1;
        const end = std.mem.indexOfScalarPos(u8, content, start, '"') orelse break;
        pos = end + 1;
        const inc = content[start..end];
        if (inc.len == 0 or inc[0] == '/' or std.mem.indexOf(u8, inc, "..") != null or std.mem.indexOfScalar(u8, inc, '\n') != null) continue;
        if (seen.contains(inc)) continue;
        const cand = if (src_dir.len > 0 and !std.mem.eql(u8, src_dir, "."))
            try std.fmt.allocPrint(allocator, "{s}/{s}", .{ src_dir, inc })
        else
            try allocator.dupe(u8, inc);
        defer allocator.free(cand);
        const hdata = cwd.readFileAlloc(io, cand, allocator, @enumFromInt(8 * 1024 * 1024)) catch
            (cwd.readFileAlloc(io, inc, allocator, @enumFromInt(8 * 1024 * 1024)) catch continue);
        defer allocator.free(hdata);
        try seen.put(try allocator.dupe(u8, inc), {});
        const dst = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dest_root, inc });
        defer allocator.free(dst);
        if (std.fs.path.dirname(dst)) |pdir| cwd.createDirPath(io, pdir) catch {};
        try cwd.writeFile(io, .{ .sub_path = dst, .data = hdata });
        added += 1;
        const sub_dir = std.fs.path.dirname(cand) orelse src_dir;
        added += try copyLocalCIncludes(allocator, io, sub_dir, hdata, dest_root, seen);
    }
    return added;
}

fn scanZigDirectivePaths(
    allocator: std.mem.Allocator,
    src: []const u8,
    base_dir: []const u8,
    directive: []const u8,
    only_zig: bool,
    queue: *std.ArrayList([]u8),
    seen: *std.StringHashMap(void),
) !void {
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, src, pos, directive)) |idx| {
        const line_start = if (std.mem.lastIndexOfScalar(u8, src[0..idx], '\n')) |nl| nl + 1 else 0;
        if (isInCommentOrString(src[line_start..idx])) {
            pos = idx + directive.len;
            continue;
        }
        const start = idx + directive.len;
        const end = std.mem.indexOfPos(u8, src, start, "\")") orelse break;
        const target = src[start..end];
        pos = end + 2;
        if (std.mem.indexOfScalar(u8, target, '\n') != null) continue;
        if (only_zig and !std.mem.endsWith(u8, target, ".zig")) continue;
        if (!only_zig and target.len == 0) continue;

        const rel_opt = if (only_zig)
            try normalizeRelPath(allocator, base_dir, target)
        else blk: {
            if (target[0] == '/' or std.mem.indexOf(u8, target, "..") != null) break :blk null;
            break :blk if (base_dir.len > 0 and !std.mem.eql(u8, base_dir, "."))
                try std.fmt.allocPrint(allocator, "{s}/{s}", .{ base_dir, target })
            else
                try allocator.dupe(u8, target);
        };
        const rel = rel_opt orelse continue;
        if (seen.contains(rel)) {
            allocator.free(rel);
            continue;
        }
        try seen.put(rel, {});
        try queue.append(allocator, rel);
    }
}

pub fn exportZigProject(
    allocator: std.mem.Allocator,
    io: std.Io,
    entry_stem: []const u8,
    out_dir: []const u8,
    opts: builder.BuildOptions,
) !void {
    if (try isUnsafeOutDir(allocator, io, out_dir)) {
        return error.InvalidOutputDirectory;
    }
    const cwd = std.Io.Dir.cwd();
    try builder.extractEmbeddedDatatype(allocator, io);

    const src_dir = try std.fmt.allocPrint(allocator, "{s}/src", .{out_dir});
    defer allocator.free(src_dir);
    cwd.deleteTree(io, src_dir) catch {};
    try cwd.createDirPath(io, src_dir);

    // 1. Write clean launcher (avoid colliding with user's `main.py` -> `src/main.zig`)
    const launcher_name: []const u8 = if (std.mem.eql(u8, entry_stem, "main")) "__entry.zig" else "main.zig";
    const main_src = try template.buildEntryMain(allocator, entry_stem, opts);
    defer allocator.free(main_src);
    const main_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ src_dir, launcher_name });
    defer allocator.free(main_path);
    try cwd.writeFile(io, .{ .sub_path = main_path, .data = main_src });

    // 2. Iterative BFS over reachable `@import("*.zig")` and `@embedFile(...)` starting from launcher
    var seen = std.StringHashMap(void).init(allocator);
    defer {
        var kit = seen.keyIterator();
        while (kit.next()) |k| allocator.free(k.*);
        seen.deinit();
    }
    var queue: std.ArrayList([]u8) = .empty;
    defer queue.deinit(allocator);
    try scanZigDirectivePaths(allocator, main_src, "", "@import(\"", true, &queue, &seen);

    var copied_count: usize = 1; // main.zig
    var q_idx: usize = 0;
    while (q_idx < queue.items.len) : (q_idx += 1) {
        const rel = queue.items[q_idx];
        const cache_path = try std.fmt.allocPrint(allocator, ".cache/src/{s}", .{rel});
        defer allocator.free(cache_path);
        const content = cwd.readFileAlloc(io, cache_path, allocator, @enumFromInt(16 * 1024 * 1024)) catch continue;
        defer allocator.free(content);

        const dest_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ src_dir, rel });
        defer allocator.free(dest_path);
        if (std.fs.path.dirname(dest_path)) |pdir| cwd.createDirPath(io, pdir) catch {};
        try cwd.writeFile(io, .{ .sub_path = dest_path, .data = content });
        copied_count += 1;

        if (std.mem.endsWith(u8, rel, ".zig")) {
            const base_dir = std.fs.path.dirname(rel) orelse "";
            try scanZigDirectivePaths(allocator, content, base_dir, "@import(\"", true, &queue, &seen);
            try scanZigDirectivePaths(allocator, content, base_dir, "@embedFile(\"", false, &queue, &seen);
        }
    }

    // 3. Copy any linked C source files & referenced local headers into <out_dir>/src/c_src/
    var c_copies: std.ArrayList([]const u8) = .empty;
    defer {
        for (c_copies.items) |p| allocator.free(p);
        c_copies.deinit(allocator);
    }
    var hdr_seen = std.StringHashMap(void).init(allocator);
    defer {
        var hit = hdr_seen.keyIterator();
        while (hit.next()) |k| allocator.free(k.*);
        hdr_seen.deinit();
    }
    const c_dest_root = try std.fmt.allocPrint(allocator, "{s}/src/c_src", .{out_dir});
    defer allocator.free(c_dest_root);
    for (compiler.global_c_source_files.items, 0..) |cf, ci| {
        const c_data = cwd.readFileAlloc(io, cf, allocator, @enumFromInt(16 * 1024 * 1024)) catch continue;
        defer allocator.free(c_data);
        const c_base = std.fs.path.basename(cf);
        var rel_c = try std.fmt.allocPrint(allocator, "src/c_src/{s}", .{c_base});
        for (c_copies.items) |prev| if (std.mem.eql(u8, prev, rel_c)) {
            allocator.free(rel_c);
            rel_c = try std.fmt.allocPrint(allocator, "src/c_src/{d}_{s}", .{ ci, c_base });
            break;
        };
        const full_c = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ out_dir, rel_c });
        defer allocator.free(full_c);
        if (std.fs.path.dirname(full_c)) |pdir| cwd.createDirPath(io, pdir) catch {};
        try cwd.writeFile(io, .{ .sub_path = full_c, .data = c_data });
        try c_copies.append(allocator, rel_c);
        copied_count += 1;
        copied_count += try copyLocalCIncludes(allocator, io, std.fs.path.dirname(cf) orelse ".", c_data, c_dest_root, &hdr_seen);
    }

    // 4. Write standard Zig 0.17 build.zig & build.zig.zon (clean standalone template)
    const bin_name = try template.sanitizeBinName(allocator, entry_stem);
    defer allocator.free(bin_name);
    const build_zig = try template.buildProjectBuildZig(allocator, bin_name, launcher_name, opts, c_copies.items);
    defer allocator.free(build_zig);
    const build_path = try std.fmt.allocPrint(allocator, "{s}/build.zig", .{out_dir});
    defer allocator.free(build_path);
    try cwd.writeFile(io, .{ .sub_path = build_path, .data = build_zig });

    const build_zon = try template.buildProjectBuildZigZon(allocator, bin_name);
    defer allocator.free(build_zon);
    const zon_path = try std.fmt.allocPrint(allocator, "{s}/build.zig.zon", .{out_dir});
    defer allocator.free(zon_path);
    try cwd.writeFile(io, .{ .sub_path = zon_path, .data = build_zon });

    std.debug.print(
        "TRANSPILE MODE: Clean Zig project generated in '{s}/' ({d} file(s) under {s}/src/).\n" ++
            "  Edit : {s}/src/{s}.zig\n" ++
            "  Build: cd {s} && zig build\n" ++
            "  Run  : cd {s} && zig build run\n",
        .{ out_dir, copied_count, out_dir, out_dir, entry_stem, out_dir, out_dir },
    );
}

test "normalizeRelPath resolves parent dirs and rejects escapes" {
    _ = template;
    const a = std.testing.allocator;
    const p1 = (try normalizeRelPath(a, "pkg/sub", "../sibling.zig")).?;
    defer a.free(p1);
    try std.testing.expectEqualStrings("pkg/sibling.zig", p1);

    const p2 = (try normalizeRelPath(a, "datatype", "rt_strict_ops.zig")).?;
    defer a.free(p2);
    try std.testing.expectEqualStrings("datatype/rt_strict_ops.zig", p2);

    try std.testing.expect((try normalizeRelPath(a, "pkg", "../../escape.zig")) == null);
    try std.testing.expect((try normalizeRelPath(a, "", "std")) == null);

    try std.testing.expect(try isUnsafeOutDirSyntax(a, ""));
    try std.testing.expect(try isUnsafeOutDirSyntax(a, "/"));
    try std.testing.expect(try isUnsafeOutDirSyntax(a, "."));
    try std.testing.expect(try isUnsafeOutDirSyntax(a, "./"));
    try std.testing.expect(try isUnsafeOutDirSyntax(a, ".//"));
    try std.testing.expect(try isUnsafeOutDirSyntax(a, ".."));
    try std.testing.expect(try isUnsafeOutDirSyntax(a, "foo/.."));
    try std.testing.expect(!(try isUnsafeOutDirSyntax(a, ".zig-transpile")));
    try std.testing.expect(!(try isUnsafeOutDirSyntax(a, "./out_dir")));
    try std.testing.expect(!isInCommentOrString("const u = \"https://x\"; const m = "));
    try std.testing.expect(isInCommentOrString("const x = 1; // comment "));
    try std.testing.expect(isInCommentOrString("const s = \"inside string "));
}
