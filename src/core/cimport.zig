//! C header import lowering for Zig 0.17+.
//!
//! Zig 0.17.0 removed the `@cImport` / `@cInclude` builtins (C translation moved to the
//! external `translate-c` package / `zig translate-c` subcommand). SundaPy's
//! `import "header.h" as name` used to emit `@cImport`, so instead we now run
//! `zig translate-c` once per header at transpile time and emit a plain `@import`
//! of the translated Zig file.
const std = @import("std");
const compiler_check = @import("compiler_check.zig");

/// Directory (relative to `.cache/src/`) that holds translated C headers.
pub const out_subdir = "__cimport";

var mutex: std.Io.Mutex = .init;
var done: std.StringHashMapUnmanaged(void) = .empty;

/// Deterministic module stem for a header path, e.g. "tests/fixtures/lib.h" -> "tests_fixtures_lib_h".
/// Caller owns the returned slice.
pub fn moduleStem(allocator: std.mem.Allocator, header: []const u8) ![]u8 {
    const out = try allocator.dupe(u8, header);
    for (out) |*c| {
        if (!std.ascii.isAlphanumeric(c.*)) c.* = '_';
    }
    return out;
}

/// Translates `header` (as written in the Python import) into `.cache/src/__cimport/<stem>.zig`.
/// `importer_dir` is the directory of the importing `.py` file; it is added to the include path
/// together with the project root, matching the old `@cInclude` + `-I .` behaviour.
/// Thread-safe and idempotent per header for the lifetime of the process.
pub fn translateHeader(allocator: std.mem.Allocator, io: std.Io, header: []const u8, importer_dir: []const u8) !void {
    const stem = try moduleStem(allocator, header);
    defer allocator.free(stem);

    try mutex.lock(io);
    defer mutex.unlock(io);
    if (done.contains(stem)) return;

    const cwd = std.Io.Dir.cwd();
    const dir = ".cache/src/" ++ out_subdir;
    cwd.createDirPath(io, dir) catch {};

    // Wrapper header reproduces `@cInclude("x")`, which expanded to `#include <x>`.
    const wrapper_path = try std.fmt.allocPrint(allocator, "{s}/{s}.h", .{ dir, stem });
    defer allocator.free(wrapper_path);
    const wrapper_src = try std.fmt.allocPrint(allocator, "#include <{s}>\n", .{header});
    defer allocator.free(wrapper_src);
    try cwd.writeFile(io, .{ .sub_path = wrapper_path, .data = wrapper_src });

    const zig_bin = try compiler_check.resolveZigCompiler(allocator, io);
    const inc_importer = try std.fmt.allocPrint(allocator, "-I{s}", .{if (importer_dir.len == 0) "." else importer_dir});
    defer allocator.free(inc_importer);
    const header_dir = std.fs.path.dirname(header) orelse ".";
    const inc_header = try std.fmt.allocPrint(allocator, "-I{s}", .{header_dir});
    defer allocator.free(inc_header);

    const compiler = @import("compiler.zig");
    var argv = std.ArrayList([]const u8).empty;
    defer argv.deinit(allocator);
    try argv.appendSlice(allocator, &[_][]const u8{
        zig_bin, "translate-c", wrapper_path, "-lc", "-I.", inc_importer, inc_header,
    });
    if (compiler.target_triple) |triple| {
        try argv.appendSlice(allocator, &[_][]const u8{ "-target", triple });
    }
    try argv.appendSlice(allocator, &[_][]const u8{
        "--cache-dir", ".cache/zig_cache", "--global-cache-dir", ".cache/zig_global_cache",
    });

    const res = try std.process.run(allocator, io, .{
        .argv = argv.items,
    });
    defer allocator.free(res.stdout);
    defer allocator.free(res.stderr);

    if (res.term != .exited or res.term.exited != 0) {
        std.debug.print("error: failed to translate C header \"{s}\" (zig translate-c):\n{s}\n", .{ header, res.stderr });
        return error.CHeaderTranslationFailed;
    }

    const out_path = try std.fmt.allocPrint(allocator, "{s}/{s}.zig", .{ dir, stem });
    defer allocator.free(out_path);
    try cwd.writeFile(io, .{ .sub_path = out_path, .data = res.stdout });

    try done.put(std.heap.page_allocator, try std.heap.page_allocator.dupe(u8, stem), {});
}
