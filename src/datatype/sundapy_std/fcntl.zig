const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

pub const F_DUPFD: i64 = 0;
pub const F_GETFD: i64 = 1;
pub const F_SETFD: i64 = 2;
pub const F_GETFL: i64 = 3;
pub const F_SETFL: i64 = 4;
pub const F_GETLK: i64 = 5;
pub const F_SETLK: i64 = 6;
pub const F_SETLKW: i64 = 7;
pub const F_SETOWN: i64 = 8;
pub const F_GETOWN: i64 = 9;
pub const F_DUPFD_CLOEXEC: i64 = 1030;

pub const FD_CLOEXEC: i64 = 1;

pub const LOCK_SH: i64 = 1;
pub const LOCK_EX: i64 = 2;
pub const LOCK_NB: i64 = 4;
pub const LOCK_UN: i64 = 8;

pub const F_RDLCK: i64 = 0;
pub const F_WRLCK: i64 = 1;
pub const F_UNLCK: i64 = 2;

const KernelFlock = extern struct {
    l_type: i16,
    l_whence: i16,
    l_start: i64,
    l_len: i64,
    l_pid: i32 = 0,
};

inline fn asI64(d: Dynamic) !i64 {
    return switch (d.value) {
        .i64_type => |v| v, .i32_type => |v| v, .i16_type => |v| v, .i8_type => |v| v,
        .u64_type => |v| if (v <= std.math.maxInt(i64)) @intCast(v) else error.Overflow,
        .u32_type => |v| v, .u16_type => |v| v, .u8_type => |v| v,
        .bool_type => |v| if (v) 1 else 0,
        else => error.TypeError,
    };
}

fn extractFd(alloc: std.mem.Allocator, obj: Dynamic) !i32 {
    if (asI64(obj)) |v| {
        if (v < 0 or v > std.math.maxInt(i32)) return error.ValueError;
        return @intCast(v);
    } else |_| {}
    const f_attr = obj.builtin_getattr("fileno");
    if (!f_attr.isNone() and f_attr.isFunction()) {
        const v = try asI64(try f_attr.builtin_call(alloc, &.{}, null));
        if (v < 0 or v > std.math.maxInt(i32)) return error.ValueError;
        return @intCast(v);
    }
    const fd_attr = obj.builtin_getattr("fd");
    if (!fd_attr.isNone()) {
        const v = try asI64(fd_attr);
        if (v < 0 or v > std.math.maxInt(i32)) return error.ValueError;
        return @intCast(v);
    }
    return error.TypeError;
}

fn fn_fcntl(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const fd = try extractFd(alloc, args[0]);
    const cmd_i = try asI64(args[1]);
    if (cmd_i < std.math.minInt(i32) or cmd_i > std.math.maxInt(i32)) return error.ValueError;
    const cmd: i32 = @intCast(cmd_i);
    const arg_d = if (args.len > 2) args[2] else Dynamic.initInt(0);

    if (arg_d.value == .bytes_type or arg_d.value == .str_type) {
        const raw = if (arg_d.value == .bytes_type) arg_d.value.bytes_type else arg_d.value.str_type;
        if (raw.len > 1024) return error.ValueError;
        var buf: [1024]u8 align(8) = @splat(0);
        @memcpy(buf[0..raw.len], raw);
        while (true) {
            const rc = @as(isize, @bitCast(linux.fcntl(fd, cmd, @intFromPtr(&buf))));
            if (rc < 0) { if (-rc == 4) continue; return error.OSError; }
            break;
        }
        const out = try alloc.dupe(u8, buf[0..raw.len]);
        return Dynamic{ .value = .{ .bytes_type = out } };
    }

    const arg_i = try asI64(arg_d);
    if (arg_i < std.math.minInt(isize) or arg_i > std.math.maxInt(isize)) return error.ValueError;
    const arg_val: usize = @bitCast(@as(isize, @intCast(arg_i)));
    while (true) {
        const s_rc = @as(isize, @bitCast(linux.fcntl(fd, cmd, arg_val)));
        if (s_rc < 0) { if (-s_rc == 4) continue; return error.OSError; }
        return Dynamic.initInt(@intCast(s_rc));
    }
}

fn fn_ioctl(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const fd = try extractFd(alloc, args[0]);
    const req: u32 = @truncate(@as(u64, @bitCast(try asI64(args[1]))));
    const arg_d = if (args.len > 2) args[2] else Dynamic.initInt(0);
    const mutate = if (args.len > 3) args[3].toBool() else true;

    if (arg_d.value == .bytearray_type and mutate) {
        const items = arg_d.value.bytearray_type.list.items;
        if (items.len == 0) return error.ValueError;
        const rc = linux.ioctl(fd, req, @intFromPtr(items.ptr));
        const s_rc = @as(isize, @bitCast(rc));
        if (s_rc < 0) return error.OSError;
        return Dynamic.initInt(@intCast(s_rc));
    }

    if (arg_d.value == .bytes_type or arg_d.value == .str_type or arg_d.value == .bytearray_type) {
        const raw: []const u8 = switch (arg_d.value) {
            .bytes_type => |b| b,
            .str_type => |s| s,
            .bytearray_type => |ba| ba.list.items,
            else => unreachable,
        };
        if (raw.len > 1024) return error.ValueError;
        var buf: [1024]u8 align(8) = @splat(0);
        @memcpy(buf[0..raw.len], raw);
        const rc = linux.ioctl(fd, req, @intFromPtr(&buf));
        if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
        const out = try alloc.dupe(u8, buf[0..raw.len]);
        return Dynamic{ .value = .{ .bytes_type = out } };
    }

    const arg_i = try asI64(arg_d);
    if (arg_i < std.math.minInt(isize) or arg_i > std.math.maxInt(isize)) return error.ValueError;
    const arg_val: usize = @bitCast(@as(isize, @intCast(arg_i)));
    const rc = linux.ioctl(fd, req, arg_val);
    const s_rc = @as(isize, @bitCast(rc));
    if (s_rc < 0) return error.OSError;
    return Dynamic.initInt(@intCast(s_rc));
}

fn fn_flock(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const fd = try extractFd(alloc, args[0]);
    const op_i = try asI64(args[1]);
    if (op_i < std.math.minInt(i32) or op_i > std.math.maxInt(i32)) return error.ValueError;
    const op: i32 = @intCast(op_i);
    while (true) {
        const rc = @as(isize, @bitCast(linux.flock(fd, op)));
        if (rc < 0) {
            if (-rc == 4) continue;
            return error.OSError;
        }
        return Dynamic.initNone();
    }
}

fn fn_lockf(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const fd = try extractFd(alloc, args[0]);
    const cmd = try asI64(args[1]);
    const len_v = if (args.len > 2) try asI64(args[2]) else 0;
    const start_v = if (args.len > 3) try asI64(args[3]) else 0;
    const w_i = if (args.len > 4) try asI64(args[4]) else 0;
    if (w_i < 0 or w_i > 2) return error.ValueError;
    const whence_v: i16 = @intCast(w_i);

    const base_op = cmd & ~LOCK_NB;
    const l_type: i16 = switch (base_op) {
        LOCK_UN => @intCast(F_UNLCK),
        LOCK_SH => @intCast(F_RDLCK),
        LOCK_EX => @intCast(F_WRLCK),
        else => return error.ValueError,
    };
    const fcntl_cmd: i32 = if (base_op == LOCK_UN or (cmd & LOCK_NB) != 0) @intCast(F_SETLK) else @intCast(F_SETLKW);

    var fl = KernelFlock{
        .l_type = l_type,
        .l_whence = whence_v,
        .l_start = start_v,
        .l_len = len_v,
    };
    while (true) {
        const rc = @as(isize, @bitCast(linux.fcntl(fd, fcntl_cmd, @intFromPtr(&fl))));
        if (rc < 0) {
            if (-rc == 4 and fcntl_cmd == @as(i32, @intCast(F_SETLKW))) continue;
            return error.OSError;
        }
        return Dynamic.initNone();
    }
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "fcntl")) return Dynamic{ .value = .{ .func_type_slice = fn_fcntl } };
    if (std.mem.eql(u8, attr, "ioctl")) return Dynamic{ .value = .{ .func_type_slice = fn_ioctl } };
    if (std.mem.eql(u8, attr, "flock")) return Dynamic{ .value = .{ .func_type_slice = fn_flock } };
    if (std.mem.eql(u8, attr, "lockf")) return Dynamic{ .value = .{ .func_type_slice = fn_lockf } };
    if (std.mem.eql(u8, attr, "F_DUPFD")) return Dynamic.initInt(F_DUPFD);
    if (std.mem.eql(u8, attr, "F_DUPFD_CLOEXEC")) return Dynamic.initInt(F_DUPFD_CLOEXEC);
    if (std.mem.eql(u8, attr, "F_GETFD")) return Dynamic.initInt(F_GETFD);
    if (std.mem.eql(u8, attr, "F_SETFD")) return Dynamic.initInt(F_SETFD);
    if (std.mem.eql(u8, attr, "F_GETFL")) return Dynamic.initInt(F_GETFL);
    if (std.mem.eql(u8, attr, "F_SETFL")) return Dynamic.initInt(F_SETFL);
    if (std.mem.eql(u8, attr, "F_GETLK")) return Dynamic.initInt(F_GETLK);
    if (std.mem.eql(u8, attr, "F_SETLK")) return Dynamic.initInt(F_SETLK);
    if (std.mem.eql(u8, attr, "F_SETLKW")) return Dynamic.initInt(F_SETLKW);
    if (std.mem.eql(u8, attr, "F_SETOWN")) return Dynamic.initInt(F_SETOWN);
    if (std.mem.eql(u8, attr, "F_GETOWN")) return Dynamic.initInt(F_GETOWN);
    if (std.mem.eql(u8, attr, "FD_CLOEXEC")) return Dynamic.initInt(FD_CLOEXEC);
    if (std.mem.eql(u8, attr, "LOCK_SH")) return Dynamic.initInt(LOCK_SH);
    if (std.mem.eql(u8, attr, "LOCK_EX")) return Dynamic.initInt(LOCK_EX);
    if (std.mem.eql(u8, attr, "LOCK_NB")) return Dynamic.initInt(LOCK_NB);
    if (std.mem.eql(u8, attr, "LOCK_UN")) return Dynamic.initInt(LOCK_UN);
    if (std.mem.eql(u8, attr, "F_RDLCK")) return Dynamic.initInt(F_RDLCK);
    if (std.mem.eql(u8, attr, "F_WRLCK")) return Dynamic.initInt(F_WRLCK);
    if (std.mem.eql(u8, attr, "F_UNLCK")) return Dynamic.initInt(F_UNLCK);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
