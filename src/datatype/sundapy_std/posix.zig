const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn toI64(d: Dynamic) i64 {
    return switch (d.value) {
        .i64_type => |v| v,
        else => 0,
    };
}

pub fn getpid() i64 {
    return @intCast(std.os.linux.getpid());
}

pub fn getppid() i64 {
    return @intCast(std.os.linux.getppid());
}

pub fn getuid() i64 {
    return @intCast(std.os.linux.getuid());
}

pub fn getgid() i64 {
    return @intCast(std.os.linux.getgid());
}

pub fn sync() void {
    _ = std.os.linux.sync();
}

pub fn abort() noreturn {
    std.process.abort();
}

pub fn close(fd_arg: anytype) void {
    const fd: i32 = @intCast(toI64(Dynamic.fromAny(fd_arg)));
    _ = std.os.linux.close(fd);
}

pub fn unlink(path_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (p.len >= buf.len) return error.ValueError;
    @memcpy(buf[0..p.len], p);
    buf[p.len] = 0;
    const rc = std.os.linux.unlink(@ptrCast(&buf));
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub fn rmdir(path_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (p.len >= buf.len) return error.ValueError;
    @memcpy(buf[0..p.len], p);
    buf[p.len] = 0;
    const rc = std.os.linux.rmdir(@ptrCast(&buf));
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub fn mkdir(path_arg: anytype, mode_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    const mode: u32 = @intCast(toI64(Dynamic.fromAny(mode_arg)));
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (p.len >= buf.len) return error.ValueError;
    @memcpy(buf[0..p.len], p);
    buf[p.len] = 0;
    const rc = std.os.linux.mkdir(@ptrCast(&buf), mode);
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub fn rename(src_arg: anytype, dst_arg: anytype) anyerror!void {
    const src = toSlice(Dynamic.fromAny(src_arg));
    const dst = toSlice(Dynamic.fromAny(dst_arg));
    var s_buf: [std.fs.max_path_bytes]u8 = undefined;
    var d_buf: [std.fs.max_path_bytes]u8 = undefined;
    if (src.len >= s_buf.len or dst.len >= d_buf.len) return error.ValueError;
    @memcpy(s_buf[0..src.len], src); s_buf[src.len] = 0;
    @memcpy(d_buf[0..dst.len], dst); d_buf[dst.len] = 0;
    const rc = std.os.linux.rename(@ptrCast(&s_buf), @ptrCast(&d_buf));
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub fn pipe() Dynamic {
    var fds: [2]i32 = undefined;
    const rc = std.os.linux.pipe(&fds);
    const alloc = std.heap.c_allocator;
    if (@as(isize, @bitCast(rc)) == 0) {
        return Dynamic.initTuple(alloc, &[_]Dynamic{ Dynamic.initInt(fds[0]), Dynamic.initInt(fds[1]) });
    }
    return Dynamic.initTuple(alloc, &[_]Dynamic{ Dynamic.initInt(-1), Dynamic.initInt(-1) });
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "getpid")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getpid()); } }.f } };
    if (std.mem.eql(u8, attr, "getppid")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getppid()); } }.f } };
    if (std.mem.eql(u8, attr, "getuid")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getuid()); } }.f } };
    if (std.mem.eql(u8, attr, "getgid")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getgid()); } }.f } };
    if (std.mem.eql(u8, attr, "sync")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { sync(); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "pipe")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return pipe(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
