const std = @import("std");
const builtin = @import("builtin");
const builder = @import("builder.zig");
const compiler = @import("../core/compiler.zig");

// ============================================================================
// Standard Zig 0.17 Project Template Generators for `sundapy --transpile`
// Generates: build.zig, build.zig.zon, and src/main.zig (or src/__entry.zig)
// ============================================================================

pub fn sanitizeBinName(allocator: std.mem.Allocator, stem: []const u8) ![]u8 {
    const base = std.fs.path.basename(stem);
    var out = try allocator.alloc(u8, if (base.len > 0) base.len else 3);
    if (base.len == 0) {
        @memcpy(out, "app");
        return out;
    }
    for (base, 0..) |c, i| {
        out[i] = if (std.ascii.isAlphanumeric(c) or c == '_' or c == '-') c else '_';
    }
    return out;
}

fn isZigKeyword(s: []const u8) bool {
    const kws = [_][]const u8{
        "align",    "allowzero", "and",        "anyframe",  "anytype",  "asm",      "async",
        "await",    "break",     "catch",      "comptime",  "const",    "continue", "defer",
        "else",     "enum",      "errdefer",   "error",     "export",   "extern",   "fn",
        "for",      "if",        "inline",     "linksection", "noalias", "noinline", "nosuspend",
        "opaque",   "or",        "orelse",     "packed",    "pub",      "resume",   "return",
        "struct",   "suspend",   "switch",     "test",      "threadlocal", "try",   "union",
        "unreachable", "var",    "volatile",   "while",     "_",
    };
    for (kws) |kw| if (std.mem.eql(u8, s, kw)) return true;
    return false;
}

pub fn sanitizePkgName(allocator: std.mem.Allocator, stem: []const u8) ![]u8 {
    const base = std.fs.path.basename(stem);
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    for (base) |c| {
        if (std.ascii.isAlphabetic(c)) {
            try buf.append(allocator, std.ascii.toLower(c));
        } else if (std.ascii.isDigit(c) or c == '_') {
            try buf.append(allocator, c);
        } else {
            try buf.append(allocator, '_');
        }
    }
    if (buf.items.len == 0) {
        try buf.appendSlice(allocator, "app");
        return buf.toOwnedSlice(allocator);
    }
    if (std.ascii.isDigit(buf.items[0]) or isZigKeyword(buf.items)) {
        try buf.insertSlice(allocator, 0, "pkg_");
    }
    if (buf.items.len > 32) buf.items.len = 32;
    return buf.toOwnedSlice(allocator);
}

/// Zig 0.14–0.17 package fingerprint: `(crc32(name) << 32) | id`, where `id in [1, 0xfffffffe]`.
pub fn computePkgFingerprint(pkg_name: []const u8) u64 {
    const crc: u32 = std.hash.Crc32.hash(pkg_name);
    const raw_id: u32 = @truncate(std.hash.Wyhash.hash(0x5375_6e64_6150_7900, pkg_name));
    const id: u32 = if (raw_id == 0 or raw_id == 0xffff_ffff) 1 else raw_id;
    return (@as(u64, crc) << 32) | @as(u64, id);
}

pub fn buildProjectBuildZigZon(allocator: std.mem.Allocator, bin_name: []const u8) ![]u8 {
    const pkg_name = try sanitizePkgName(allocator, bin_name);
    defer allocator.free(pkg_name);
    const fp = computePkgFingerprint(pkg_name);
    return std.fmt.allocPrint(allocator,
        \\.{{
        \\    .name = .{s},
        \\    .version = "0.1.0",
        \\    .fingerprint = 0x{x:0>16},
        \\    .minimum_zig_version = "{s}",
        \\    .dependencies = .{{}},
        \\    .paths = .{{
        \\        "build.zig",
        \\        "build.zig.zon",
        \\        "src",
        \\    }},
        \\}}
        \\
    , .{ pkg_name, fp, builtin.zig_version_string });
}

pub fn buildEntryMain(allocator: std.mem.Allocator, stem: []const u8, opts: builder.BuildOptions) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.print(allocator, "const std = @import(\"std\");\nconst script = @import(\"{s}.zig\");\n", .{stem});
    if (compiler.global_uses_c_abi) {
        try out.appendSlice(allocator, "const sundapyBridge = @import(\"datatype/python_abi.zig\").sundapyBridge;\n");
    }
    if (opts.is_no_panic) {
        try out.appendSlice(allocator, "pub const panic = std.debug.FullPanic(struct { fn f(msg: []const u8, ret_addr: ?usize) noreturn { _ = msg; _ = ret_addr; while (true) {} } }.f);\n");
    }
    try out.appendSlice(allocator, if (opts.is_no_panic) "\npub fn main() u8 {\n" else "\npub fn main() !void {\n");
    if (compiler.global_uses_strict_print) {
        try out.appendSlice(allocator, "    defer @import(\"datatype/rt_strict_ops.zig\")._sundapy_strict_flush();\n");
    }
    if (compiler.global_uses_dynamic) {
        try out.appendSlice(allocator, "    defer { const _dyn = @import(\"datatype/dynamic.zig\"); if (comptime @hasDecl(_dyn, \"flushStdout\")) _dyn.flushStdout(); if (comptime @hasDecl(_dyn, \"flushStderr\")) _dyn.flushStderr(); }\n");
    }
    if (compiler.global_uses_c_abi) {
        if (compiler.global_uses_threads) {
            try out.appendSlice(allocator, "    sundapyBridge.setMultithreaded(true);\n");
        }
        try out.appendSlice(allocator, "    defer sundapyBridge.deinit();\n");
    }
    if (opts.is_no_panic) {
        try out.appendSlice(allocator, "    script.__sundapy_module_init() catch return 1;\n    return 0;\n}\n");
    } else {
        try out.appendSlice(allocator, "    try script.__sundapy_module_init();\n}\n");
    }
    return out.toOwnedSlice(allocator);
}

pub fn buildProjectBuildZig(
    allocator: std.mem.Allocator,
    bin_name: []const u8,
    launcher_name: []const u8,
    opts: builder.BuildOptions,
    c_copies: []const []const u8,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    const requires_libc = compiler.global_uses_c_abi or
        compiler.global_link_libs.items.len > 0 or
        c_copies.len > 0;
    const link_libc = !opts.is_no_libc or requires_libc;
    const opt_default = opts.optModeStr();

    try out.print(allocator,
        \\const std = @import("std");
        \\
        \\pub fn build(b: *std.Build) void {{
        \\    const target = b.standardTargetOptions(.{{}});
        \\    const optimize = b.option(std.lang.Optimize, "optimize", "Optimization mode") orelse .{s};
        \\    const strip = b.option(bool, "strip", "Strip debug symbols") orelse (optimize != .debug);
        \\
        \\    const root_mod = b.createModule(.{{
        \\        .root_source_file = b.path("src/{s}"),
        \\        .target = target,
        \\        .optimize = optimize,
        \\        .strip = strip,
        \\        .link_libc = {s},
        \\    }});
        \\
    , .{ opt_default, launcher_name, if (link_libc) "true" else "false" });

    for (compiler.global_link_libs.items) |lib| {
        try out.print(allocator, "    root_mod.linkSystemLibrary(\"{s}\", .{{}});\n", .{lib});
    }
    if (c_copies.len > 0) {
        try out.appendSlice(allocator, "    root_mod.addIncludePath(b.path(\"src/c_src\"));\n");
    }
    for (c_copies) |cf| {
        try out.print(allocator, "    root_mod.addCSourceFile(.{{ .file = b.path(\"{s}\") }});\n", .{cf});
    }

    try out.print(allocator,
        \\
        \\    const exe = b.addExecutable(.{{
        \\        .name = "{s}",
        \\        .root_module = root_mod,
        \\    }});
        \\    b.installArtifact(exe);
        \\
        \\    const run_step = b.step("run", "Run the transpiled executable");
        \\    const run_cmd = b.addRunArtifact(exe);
        \\    run_cmd.step.dependOn(b.getInstallStep());
        \\    run_cmd.addPassthruArgs();
        \\    run_step.dependOn(&run_cmd.step);
        \\}}
        \\
    , .{bin_name});
    return out.toOwnedSlice(allocator);
}

test "build.zig.zon package name sanitization and CRC32 fingerprint" {
    const a = std.testing.allocator;
    const n1 = try sanitizePkgName(a, "hello-world");
    defer a.free(n1);
    try std.testing.expectEqualStrings("hello_world", n1);

    const n2 = try sanitizePkgName(a, "123app");
    defer a.free(n2);
    try std.testing.expectEqualStrings("pkg_123app", n2);

    const n3 = try sanitizePkgName(a, "test");
    defer a.free(n3);
    try std.testing.expectEqualStrings("pkg_test", n3);

    const fp = computePkgFingerprint("hello_world");
    try std.testing.expectEqual(std.hash.Crc32.hash("hello_world"), @as(u32, @truncate(fp >> 32)));
    const id: u32 = @truncate(fp);
    try std.testing.expect(id != 0 and id != 0xffff_ffff);

    const zon = try buildProjectBuildZigZon(a, "hello-world");
    defer a.free(zon);
    try std.testing.expect(std.mem.indexOf(u8, zon, ".name = .hello_world,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zon, ".fingerprint = 0x") != null);
    try std.testing.expect(std.mem.indexOf(u8, zon, "\"build.zig.zon\"") != null);
}
