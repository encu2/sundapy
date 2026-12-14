const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

pub const TCSANOW: i64 = 0;
pub const TCSADRAIN: i64 = 1;
pub const TCSAFLUSH: i64 = 2;

pub const TCIFLUSH: i64 = 0;
pub const TCOFLUSH: i64 = 1;
pub const TCIOFLUSH: i64 = 2;

pub const TCOOFF: i64 = 0;
pub const TCOON: i64 = 1;
pub const TCIOFF: i64 = 2;
pub const TCION: i64 = 3;

pub const IGNBRK: i64 = 0o000001;
pub const BRKINT: i64 = 0o000002;
pub const IGNPAR: i64 = 0o000004;
pub const PARMRK: i64 = 0o000010;
pub const INPCK: i64 = 0o000020;
pub const ISTRIP: i64 = 0o000040;
pub const INLCR: i64 = 0o000100;
pub const IGNCR: i64 = 0o000200;
pub const ICRNL: i64 = 0o000400;
pub const IUCLC: i64 = 0o001000;
pub const IXON: i64 = 0o002000;
pub const IXANY: i64 = 0o004000;
pub const IXOFF: i64 = 0o010000;
pub const IMAXBEL: i64 = 0o020000;
pub const IUTF8: i64 = 0o040000;

pub const OPOST: i64 = 0o000001;
pub const ONLCR: i64 = 0o000004;
pub const OCRNL: i64 = 0o000010;
pub const ONOCR: i64 = 0o000020;
pub const ONLRET: i64 = 0o000040;

pub const CSIZE: i64 = 0o000060;
pub const CS5: i64 = 0o000000;
pub const CS6: i64 = 0o000020;
pub const CS7: i64 = 0o000040;
pub const CS8: i64 = 0o000060;
pub const CSTOPB: i64 = 0o000100;
pub const CREAD: i64 = 0o000200;
pub const PARENB: i64 = 0o000400;
pub const PARODD: i64 = 0o001000;
pub const HUPCL: i64 = 0o002000;
pub const CLOCAL: i64 = 0o004000;
pub const CBAUD: i64 = 0o010017;

pub const ISIG: i64 = 0o000001;
pub const ICANON: i64 = 0o000002;
pub const ECHO: i64 = 0o000010;
pub const ECHOE: i64 = 0o000020;
pub const ECHOK: i64 = 0o000040;
pub const ECHONL: i64 = 0o000100;
pub const NOFLSH: i64 = 0o000200;
pub const TOSTOP: i64 = 0o000400;
pub const IEXTEN: i64 = 0o100000;

pub const B0: i64 = 0o000000;
pub const B50: i64 = 0o000001;
pub const B75: i64 = 0o000002;
pub const B110: i64 = 0o000003;
pub const B134: i64 = 0o000004;
pub const B150: i64 = 0o000005;
pub const B200: i64 = 0o000006;
pub const B300: i64 = 0o000007;
pub const B600: i64 = 0o000010;
pub const B1200: i64 = 0o000011;
pub const B1800: i64 = 0o000012;
pub const B2400: i64 = 0o000013;
pub const B4800: i64 = 0o000014;
pub const B9600: i64 = 0o000015;
pub const B19200: i64 = 0o000016;
pub const B38400: i64 = 0o000017;
pub const B57600: i64 = 0o010001;
pub const B115200: i64 = 0o010002;
pub const B230400: i64 = 0o010003;

pub const VINTR: i64 = 0;
pub const VQUIT: i64 = 1;
pub const VERASE: i64 = 2;
pub const VKILL: i64 = 3;
pub const VEOF: i64 = 4;
pub const VTIME: i64 = 5;
pub const VMIN: i64 = 6;
pub const VSWTC: i64 = 7;
pub const VSTART: i64 = 8;
pub const VSTOP: i64 = 9;
pub const VSUSP: i64 = 10;
pub const VEOL: i64 = 11;
pub const NCCS: i64 = 32;

const TCGETS: u32 = 0x5401;
const TCSETS: u32 = 0x5402;
const TCSETSW: u32 = 0x5403;
const TCSETSF: u32 = 0x5404;
const TCSBRK: u32 = 0x5409;
const TCXONC: u32 = 0x540A;
const TCFLSH: u32 = 0x540B;

const KernelTermios = extern struct {
    c_iflag: u32 = 0,
    c_oflag: u32 = 0,
    c_cflag: u32 = 0,
    c_lflag: u32 = 0,
    c_line: u8 = 0,
    c_cc: [32]u8 = @splat(0),
    c_ispeed: u32 = 0,
    c_ospeed: u32 = 0,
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

fn fn_tcgetattr(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const fd = try extractFd(alloc, args[0]);
    var t = KernelTermios{};
    const rc = linux.ioctl(fd, TCGETS, @intFromPtr(&t));
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;

    const ispd: u32 = if (t.c_ispeed != 0) t.c_ispeed else (t.c_cflag & 0o10017);
    const ospd: u32 = if (t.c_ospeed != 0) t.c_ospeed else (t.c_cflag & 0o10017);
    const raw_mode = (t.c_lflag & @as(u32, @intCast(ICANON))) == 0;

    var cc_list = std.ArrayList(Dynamic).empty;
    try cc_list.ensureTotalCapacity(alloc, 32);
    for (t.c_cc, 0..) |b, idx| {
        if (raw_mode and (idx == 5 or idx == 6)) {
            try cc_list.append(alloc, Dynamic.initInt(b));
        } else {
            const one = try alloc.dupe(u8, &[_]u8{b});
            try cc_list.append(alloc, Dynamic{ .value = .{ .bytes_type = one } });
        }
    }

    var out = std.ArrayList(Dynamic).empty;
    try out.ensureTotalCapacity(alloc, 7);
    try out.append(alloc, Dynamic.initInt(t.c_iflag));
    try out.append(alloc, Dynamic.initInt(t.c_oflag));
    try out.append(alloc, Dynamic.initInt(t.c_cflag));
    try out.append(alloc, Dynamic.initInt(t.c_lflag));
    try out.append(alloc, Dynamic.initInt(ispd));
    try out.append(alloc, Dynamic.initInt(ospd));
    try out.append(alloc, Dynamic.initList(cc_list));
    return Dynamic.initList(out);
}

fn fn_tcsetattr(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 3) return error.TypeError;
    const fd = try extractFd(alloc, args[0]);
    const when = try asI64(args[1]);
    const req: u32 = switch (when) {
        TCSANOW => TCSETS,
        TCSADRAIN => TCSETSW,
        TCSAFLUSH => TCSETSF,
        else => return error.ValueError,
    };
    const attrs = args[2];
    if (attrs.len() != 7) return error.TypeError;

    var t = KernelTermios{};
    const get_rc = linux.ioctl(fd, TCGETS, @intFromPtr(&t));
    if (@as(isize, @bitCast(get_rc)) < 0) return error.OSError;
    t.c_iflag = @truncate(@as(u64, @bitCast(try asI64(attrs.getItem(0)))));
    t.c_oflag = @truncate(@as(u64, @bitCast(try asI64(attrs.getItem(1)))));
    t.c_cflag = @truncate(@as(u64, @bitCast(try asI64(attrs.getItem(2)))));
    t.c_lflag = @truncate(@as(u64, @bitCast(try asI64(attrs.getItem(3)))));
    const ispd: u32 = @truncate(@as(u64, @bitCast(try asI64(attrs.getItem(4)))));
    const ospd: u32 = @truncate(@as(u64, @bitCast(try asI64(attrs.getItem(5)))));
    t.c_ispeed = ispd;
    t.c_ospeed = ospd;
    if (ospd != 0) t.c_cflag = (t.c_cflag & ~@as(u32, 0o10017)) | (ospd & 0o10017);

    const cc = attrs.getItem(6);
    const cc_n = @min(cc.len(), 32);
    for (0..cc_n) |i| {
        const item = cc.getItem(i);
        if (asI64(item)) |iv| {
            if (iv < 0 or iv > 255) return error.ValueError;
            t.c_cc[i] = @intCast(iv);
        } else |_| {
            const s: []const u8 = switch (item.value) {
                .bytes_type => |b| b,
                .str_type => |st| st,
                else => return error.TypeError,
            };
            if (s.len != 1) return error.TypeError;
            t.c_cc[i] = s[0];
        }
    }

    const rc = linux.ioctl(fd, req, @intFromPtr(&t));
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
    return Dynamic.initNone();
}

fn fn_tcsendbreak(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const fd = try extractFd(alloc, args[0]);
    const dur = try asI64(args[1]);
    if (dur < 0 or dur > std.math.maxInt(isize)) return error.ValueError;
    const rc = linux.ioctl(fd, if (dur > 0) @as(u32, 0x5425) else TCSBRK, if (dur > 0) @as(usize, @intCast(dur)) else 0);
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
    return Dynamic.initNone();
}

fn fn_tcdrain(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const fd = try extractFd(alloc, args[0]);
    while (true) {
        const rc = @as(isize, @bitCast(linux.ioctl(fd, TCSBRK, 1)));
        if (rc < 0) { if (-rc == 4) continue; return error.OSError; }
        break;
    }
    return Dynamic.initNone();
}

fn fn_tcflush(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const fd = try extractFd(alloc, args[0]);
    const q = try asI64(args[1]);
    if (q < std.math.minInt(isize) or q > std.math.maxInt(isize)) return error.ValueError;
    const rc = linux.ioctl(fd, TCFLSH, @as(usize, @bitCast(@as(isize, @intCast(q)))));
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
    return Dynamic.initNone();
}

fn fn_tcflow(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const fd = try extractFd(alloc, args[0]);
    const act = try asI64(args[1]);
    if (act < std.math.minInt(isize) or act > std.math.maxInt(isize)) return error.ValueError;
    const rc = linux.ioctl(fd, TCXONC, @as(usize, @bitCast(@as(isize, @intCast(act)))));
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
    return Dynamic.initNone();
}

const ConstPair = struct { k: []const u8, v: i64 };
const CONSTS = [_]ConstPair{
    .{ .k = "TCSANOW", .v = TCSANOW }, .{ .k = "TCSADRAIN", .v = TCSADRAIN }, .{ .k = "TCSAFLUSH", .v = TCSAFLUSH },
    .{ .k = "TCIFLUSH", .v = TCIFLUSH }, .{ .k = "TCOFLUSH", .v = TCOFLUSH }, .{ .k = "TCIOFLUSH", .v = TCIOFLUSH },
    .{ .k = "TCOOFF", .v = TCOOFF }, .{ .k = "TCOON", .v = TCOON }, .{ .k = "TCIOFF", .v = TCIOFF }, .{ .k = "TCION", .v = TCION },
    .{ .k = "IGNBRK", .v = IGNBRK }, .{ .k = "BRKINT", .v = BRKINT }, .{ .k = "IGNPAR", .v = IGNPAR }, .{ .k = "PARMRK", .v = PARMRK },
    .{ .k = "INPCK", .v = INPCK }, .{ .k = "ISTRIP", .v = ISTRIP }, .{ .k = "INLCR", .v = INLCR }, .{ .k = "IGNCR", .v = IGNCR },
    .{ .k = "ICRNL", .v = ICRNL }, .{ .k = "IUCLC", .v = IUCLC }, .{ .k = "IXON", .v = IXON }, .{ .k = "IXANY", .v = IXANY },
    .{ .k = "IXOFF", .v = IXOFF }, .{ .k = "IMAXBEL", .v = IMAXBEL }, .{ .k = "IUTF8", .v = IUTF8 },
    .{ .k = "OPOST", .v = OPOST }, .{ .k = "ONLCR", .v = ONLCR }, .{ .k = "OCRNL", .v = OCRNL }, .{ .k = "ONOCR", .v = ONOCR }, .{ .k = "ONLRET", .v = ONLRET },
    .{ .k = "CSIZE", .v = CSIZE }, .{ .k = "CS5", .v = CS5 }, .{ .k = "CS6", .v = CS6 }, .{ .k = "CS7", .v = CS7 }, .{ .k = "CS8", .v = CS8 },
    .{ .k = "CSTOPB", .v = CSTOPB }, .{ .k = "CREAD", .v = CREAD }, .{ .k = "PARENB", .v = PARENB }, .{ .k = "PARODD", .v = PARODD },
    .{ .k = "HUPCL", .v = HUPCL }, .{ .k = "CLOCAL", .v = CLOCAL }, .{ .k = "CBAUD", .v = CBAUD },
    .{ .k = "ISIG", .v = ISIG }, .{ .k = "ICANON", .v = ICANON }, .{ .k = "ECHO", .v = ECHO }, .{ .k = "ECHOE", .v = ECHOE },
    .{ .k = "ECHOK", .v = ECHOK }, .{ .k = "ECHONL", .v = ECHONL }, .{ .k = "NOFLSH", .v = NOFLSH }, .{ .k = "TOSTOP", .v = TOSTOP }, .{ .k = "IEXTEN", .v = IEXTEN },
    .{ .k = "B0", .v = B0 }, .{ .k = "B50", .v = B50 }, .{ .k = "B75", .v = B75 }, .{ .k = "B110", .v = B110 }, .{ .k = "B134", .v = B134 },
    .{ .k = "B150", .v = B150 }, .{ .k = "B200", .v = B200 }, .{ .k = "B300", .v = B300 }, .{ .k = "B600", .v = B600 }, .{ .k = "B1200", .v = B1200 },
    .{ .k = "B1800", .v = B1800 }, .{ .k = "B2400", .v = B2400 }, .{ .k = "B4800", .v = B4800 }, .{ .k = "B9600", .v = B9600 },
    .{ .k = "B19200", .v = B19200 }, .{ .k = "B38400", .v = B38400 }, .{ .k = "B57600", .v = B57600 }, .{ .k = "B115200", .v = B115200 }, .{ .k = "B230400", .v = B230400 },
    .{ .k = "VINTR", .v = VINTR }, .{ .k = "VQUIT", .v = VQUIT }, .{ .k = "VERASE", .v = VERASE }, .{ .k = "VKILL", .v = VKILL },
    .{ .k = "VEOF", .v = VEOF }, .{ .k = "VTIME", .v = VTIME }, .{ .k = "VMIN", .v = VMIN }, .{ .k = "VSWTC", .v = VSWTC },
    .{ .k = "VSTART", .v = VSTART }, .{ .k = "VSTOP", .v = VSTOP }, .{ .k = "VSUSP", .v = VSUSP }, .{ .k = "VEOL", .v = VEOL }, .{ .k = "NCCS", .v = NCCS },
};

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "tcgetattr")) return Dynamic{ .value = .{ .func_type_slice = fn_tcgetattr } };
    if (std.mem.eql(u8, attr, "tcsetattr")) return Dynamic{ .value = .{ .func_type_slice = fn_tcsetattr } };
    if (std.mem.eql(u8, attr, "tcsendbreak")) return Dynamic{ .value = .{ .func_type_slice = fn_tcsendbreak } };
    if (std.mem.eql(u8, attr, "tcdrain")) return Dynamic{ .value = .{ .func_type_slice = fn_tcdrain } };
    if (std.mem.eql(u8, attr, "tcflush")) return Dynamic{ .value = .{ .func_type_slice = fn_tcflush } };
    if (std.mem.eql(u8, attr, "tcflow")) return Dynamic{ .value = .{ .func_type_slice = fn_tcflow } };
    if (std.mem.eql(u8, attr, "error")) return Dynamic.initStr("OSError");
    for (CONSTS) |c| {
        if (std.mem.eql(u8, attr, c.k)) return Dynamic.initInt(c.v);
    }
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
