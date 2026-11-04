const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const os = @import("os.zig");
const posixpath = @import("posixpath.zig");

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn copyfile(src_arg: anytype, dst_arg: anytype) anyerror!Dynamic {
    const src = toSlice(Dynamic.fromAny(src_arg));
    const dst = toSlice(Dynamic.fromAny(dst_arg));
    const alloc = std.heap.c_allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var cwd = std.Io.Dir.cwd();

    const data = cwd.readFileAlloc(io, src, alloc, @enumFromInt(256 * 1024 * 1024)) catch return error.OSError;
    defer alloc.free(data);
    cwd.writeFile(io, .{ .sub_path = dst, .data = data }) catch return error.OSError;
    return Dynamic.initStr(dst);
}

pub fn copy(src_arg: anytype, dst_arg: anytype) anyerror!Dynamic {
    const dst = toSlice(Dynamic.fromAny(dst_arg));
    if (posixpath.isdir(Dynamic.initStr(dst))) {
        const base = posixpath.basename(Dynamic.fromAny(src_arg));
        const combined = posixpath.join2(dst, toSlice(base));
        return copyfile(src_arg, combined);
    }
    return copyfile(src_arg, dst_arg);
}

pub const copy2 = copy;

pub fn rmtree(path_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    const alloc = std.heap.c_allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var cwd = std.Io.Dir.cwd();
    cwd.deleteTree(io, p) catch return error.OSError;
}

pub fn move(src_arg: anytype, dst_arg: anytype) anyerror!Dynamic {
    try os.rename(src_arg, dst_arg);
    return Dynamic.fromAny(dst_arg);
}

pub fn which(cmd_arg: anytype) Dynamic {
    const cmd = toSlice(Dynamic.fromAny(cmd_arg));
    if (cmd.len == 0) return Dynamic.initNone();
    if (std.mem.indexOfScalar(u8, cmd, '/') != null) {
        if (posixpath.isfile(Dynamic.initStr(cmd))) return Dynamic.initStr(cmd);
        return Dynamic.initNone();
    }
    const path_env_raw = std.c.getenv("PATH");
    const path_env = if (path_env_raw) |pe| std.mem.span(pe) else "/bin:/usr/bin";
    const alloc = std.heap.c_allocator;
    var it = std.mem.splitScalar(u8, path_env, ':');
    while (it.next()) |dir| {
        if (dir.len == 0) continue;
        const candidate = std.fmt.allocPrint(alloc, "{s}/{s}", .{ dir, cmd }) catch continue;
        defer alloc.free(candidate);
        if (posixpath.isfile(Dynamic.initStr(candidate))) {
            return Dynamic.initStr(alloc.dupe(u8, candidate) catch unreachable);
        }
    }
    return Dynamic.initNone();
}

pub fn disk_usage(path_arg: anytype) Dynamic {
    _ = path_arg;
    const alloc = std.heap.c_allocator;
    return Dynamic.initTuple(alloc, &[_]Dynamic{
        Dynamic.initInt(1000000000000),
        Dynamic.initInt(500000000000),
        Dynamic.initInt(500000000000),
    });
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "copyfile")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return copyfile(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "copy")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return copy(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "copy2")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return copy2(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "rmtree")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { try rmtree(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "move")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return move(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "which")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return which(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "disk_usage")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return disk_usage(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
