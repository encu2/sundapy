const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

pub const STDIN_FILENO: i64 = 0;
pub const STDOUT_FILENO: i64 = 1;
pub const STDERR_FILENO: i64 = 2;
pub const CHILD: i64 = 0;

const TIOCGPTN: u32 = 0x80045430;
const TIOCSPTLCK: u32 = 0x40045431;
const TIOCSCTTY: u32 = 0x540E;

fn openPtyPair() !struct { master: i32, slave: i32 } {
    const m_rc = linux.openat(linux.AT.FDCWD, "/dev/ptmx", .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(m_rc)) < 0) return error.OSError;
    const master_fd: i32 = @intCast(m_rc);
    errdefer _ = linux.close(master_fd);

    var zero: c_int = 0;
    const unl_rc = linux.ioctl(master_fd, TIOCSPTLCK, @intFromPtr(&zero));
    if (@as(isize, @bitCast(unl_rc)) < 0) return error.OSError;

    var pty_num: c_uint = 0;
    const ptn_rc = linux.ioctl(master_fd, TIOCGPTN, @intFromPtr(&pty_num));
    if (@as(isize, @bitCast(ptn_rc)) < 0) return error.OSError;

    var path_buf: [32]u8 = undefined;
    const path_z = std.mem.printSentinel(&path_buf, "/dev/pts/{d}", .{pty_num}, 0) catch return error.OSError;
    const s_rc = linux.openat(linux.AT.FDCWD, path_z.ptr, .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(s_rc)) < 0) return error.OSError;
    const slave_fd: i32 = @intCast(s_rc);

    return .{ .master = master_fd, .slave = slave_fd };
}

fn fn_openpty(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const pair = try openPtyPair();
    const items = [_]Dynamic{ Dynamic.initInt(pair.master), Dynamic.initInt(pair.slave) };
    return Dynamic.initTuple(alloc, &items);
}

fn fn_fork(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const pair = try openPtyPair();
    const fork_rc = linux.fork();
    const pid = @as(isize, @bitCast(fork_rc));
    if (pid < 0) {
        _ = linux.close(pair.master);
        _ = linux.close(pair.slave);
        return error.OSError;
    }
    if (pid == 0) {
        _ = linux.close(pair.master);
        _ = linux.setsid();
        _ = linux.ioctl(pair.slave, TIOCSCTTY, 0);
        _ = linux.dup2(pair.slave, 0);
        _ = linux.dup2(pair.slave, 1);
        _ = linux.dup2(pair.slave, 2);
        if (pair.slave > 2) _ = linux.close(pair.slave);
        const child_items = [_]Dynamic{ Dynamic.initInt(0), Dynamic.initInt(-1) };
        return Dynamic.initTuple(alloc, &child_items);
    }
    _ = linux.close(pair.slave);
    const parent_items = [_]Dynamic{ Dynamic.initInt(@intCast(pid)), Dynamic.initInt(pair.master) };
    return Dynamic.initTuple(alloc, &parent_items);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "openpty")) return Dynamic{ .value = .{ .func_type_slice = fn_openpty } };
    if (std.mem.eql(u8, attr, "fork")) return Dynamic{ .value = .{ .func_type_slice = fn_fork } };
    if (std.mem.eql(u8, attr, "STDIN_FILENO")) return Dynamic.initInt(STDIN_FILENO);
    if (std.mem.eql(u8, attr, "STDOUT_FILENO")) return Dynamic.initInt(STDOUT_FILENO);
    if (std.mem.eql(u8, attr, "STDERR_FILENO")) return Dynamic.initInt(STDERR_FILENO);
    if (std.mem.eql(u8, attr, "CHILD")) return Dynamic.initInt(CHILD);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
