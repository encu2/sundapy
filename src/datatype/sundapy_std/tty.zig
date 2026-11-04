const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const TCSANOW: i64 = 0;
pub const TCSADRAIN: i64 = 1;
pub const TCSAFLUSH: i64 = 2;

// Indices in Python termios list
pub const IFLAG: usize = 0;
pub const OFLAG: usize = 1;
pub const CFLAG: usize = 2;
pub const LFLAG: usize = 3;
pub const ISPEED: usize = 4;
pub const OSPEED: usize = 5;
pub const CC: usize = 6;

// Termios bitmasks
const TCGETS: u32 = 0x5401;
const TCSETS: u32 = 0x5402;
const TCSETSW: u32 = 0x5403;
const TCSETSF: u32 = 0x5404;

const BRKINT: u32 = 0o000002;
const ICRNL: u32 = 0o000400;
const INPCK: u32 = 0o000020;
const ISTRIP: u32 = 0o000040;
const IXON: u32 = 0o002000;
const OPOST: u32 = 0o000001;
const CSIZE: u32 = 0o000060;
const CS8: u32 = 0o000060;
const PARENB: u32 = 0o000400;
const ECHO: u32 = 0o000010;
const ICANON: u32 = 0o000002;
const IEXTEN: u32 = 0o100000;
const ISIG: u32 = 0o000001;
const VMIN: usize = 6;
const VTIME: usize = 5;

// Linux termios struct layout
const Termios = extern struct {
    c_iflag: u32 = 0,
    c_oflag: u32 = 0,
    c_cflag: u32 = 0,
    c_lflag: u32 = 0,
    c_line: u8 = 0,
    c_cc: [32]u8 = [_]u8{0} ** 32,
    c_ispeed: u32 = 0,
    c_ospeed: u32 = 0,
};

fn getTermios(fd: i32, tio: *Termios) bool {
    const rc = std.os.linux.ioctl(fd, TCGETS, @intFromPtr(tio));
    return rc == 0;
}

fn setTermios(fd: i32, when: i64, tio: *const Termios) bool {
    const req: u32 = switch (when) {
        0 => TCSETS,
        1 => TCSETSW,
        else => TCSETSF,
    };
    const rc = std.os.linux.ioctl(fd, req, @intFromPtr(tio));
    return rc == 0;
}


pub fn setraw(fd_arg: anytype, when_arg: anytype) void {
    const fd_d = Dynamic.fromAny(fd_arg);
    const when_d = Dynamic.fromAny(when_arg);
    const fd: i32 = @intCast(fd_d.toInt());
    const when = when_d.toInt();

    var tio: Termios = .{};
    if (!getTermios(fd, &tio)) return;

    tio.c_iflag &= ~(BRKINT | ICRNL | INPCK | ISTRIP | IXON);
    tio.c_oflag &= ~(OPOST);
    tio.c_cflag &= ~(CSIZE | PARENB);
    tio.c_cflag |= CS8;
    tio.c_lflag &= ~(ECHO | ICANON | IEXTEN | ISIG);
    tio.c_cc[VMIN] = 1;
    tio.c_cc[VTIME] = 0;

    _ = setTermios(fd, when, &tio);
}

pub fn setcbreak(fd_arg: anytype, when_arg: anytype) void {
    const fd_d = Dynamic.fromAny(fd_arg);
    const when_d = Dynamic.fromAny(when_arg);
    const fd: i32 = @intCast(fd_d.toInt());
    const when = when_d.toInt();

    var tio: Termios = .{};
    if (!getTermios(fd, &tio)) return;

    tio.c_lflag &= ~(ECHO | ICANON);
    tio.c_cc[VMIN] = 1;
    tio.c_cc[VTIME] = 0;

    _ = setTermios(fd, when, &tio);
}

fn dyn_setraw(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const when = if (args.len > 1) args[1] else Dynamic.initInt(TCSAFLUSH);
    setraw(args[0], when);
    return Dynamic.initNone();
}

fn dyn_setcbreak(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const when = if (args.len > 1) args[1] else Dynamic.initInt(TCSAFLUSH);
    setcbreak(args[0], when);
    return Dynamic.initNone();
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "setraw")) return Dynamic{ .value = .{ .func_type_slice = dyn_setraw } };
    if (std.mem.eql(u8, attr, "setcbreak")) return Dynamic{ .value = .{ .func_type_slice = dyn_setcbreak } };
    if (std.mem.eql(u8, attr, "TCSANOW")) return Dynamic.initInt(TCSANOW);
    if (std.mem.eql(u8, attr, "TCSADRAIN")) return Dynamic.initInt(TCSADRAIN);
    if (std.mem.eql(u8, attr, "TCSAFLUSH")) return Dynamic.initInt(TCSAFLUSH);
    if (std.mem.eql(u8, attr, "IFLAG")) return Dynamic.initInt(@intCast(IFLAG));
    if (std.mem.eql(u8, attr, "OFLAG")) return Dynamic.initInt(@intCast(OFLAG));
    if (std.mem.eql(u8, attr, "CFLAG")) return Dynamic.initInt(@intCast(CFLAG));
    if (std.mem.eql(u8, attr, "LFLAG")) return Dynamic.initInt(@intCast(LFLAG));
    if (std.mem.eql(u8, attr, "ISPEED")) return Dynamic.initInt(@intCast(ISPEED));
    if (std.mem.eql(u8, attr, "OSPEED")) return Dynamic.initInt(@intCast(OSPEED));
    if (std.mem.eql(u8, attr, "CC")) return Dynamic.initInt(@intCast(CC));
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
