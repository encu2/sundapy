const std = @import("std");

pub const ZigEnvError = error{
    ZigNotFound,
    InvalidVersion,
};

/// The Zig release series the generated code and embedded runtime target.
/// Generated code uses 0.17-only language/std APIs (struct-of-arrays `@typeInfo`,
/// `std.lang`, `-O small|fast|safe`, no `@cImport`), so older/newer series are rejected.
pub const required_series = "0.17.";
pub const required_display = "0.17.x (0.17.1 or newer patch)";

/// Verifies the presence of Zig 0.17.x in PATH,
/// or falls back to .cache/zig-bin-dev/zig.
/// Returns the path to the valid Zig executable or an error.
pub fn resolveZigCompiler(allocator: std.mem.Allocator, io: std.Io) ![]const u8 {
    // 1. Try checking global PATH first
    if (checkVersion(allocator, io, "zig")) {
        return "zig";
    }

    // 2. Fallback to local cache binary
    const local_zig = ".cache/zig-bin-dev/zig";
    if (checkVersion(allocator, io, local_zig)) {
        return local_zig;
    }

    // If we reach here, neither PATH nor cache has the correct Zig version
    std.debug.print("Error: Zig compiler {s} is required but not found.\n", .{required_display});
    std.debug.print("Please install Zig {s} globally, or ensure it exists at {s}\n", .{ required_display, local_zig });
    return ZigEnvError.ZigNotFound;
}

fn checkVersion(allocator: std.mem.Allocator, io: std.Io, zig_path: []const u8) bool {
    const res = std.process.run(allocator, io, .{
        .argv = &[_][]const u8{ zig_path, "version" },
    }) catch return false;
    defer allocator.free(res.stdout);
    defer allocator.free(res.stderr);

    if (res.term != .exited or res.term.exited != 0) return false;

    // Accept "0.17.x" releases and "0.17.x-dev..." builds.
    return std.mem.startsWith(u8, res.stdout, required_series);
}
