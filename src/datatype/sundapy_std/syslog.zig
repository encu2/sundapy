const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

pub const LOG_EMERG: i64 = 0;
pub const LOG_ALERT: i64 = 1;
pub const LOG_CRIT: i64 = 2;
pub const LOG_ERR: i64 = 3;
pub const LOG_WARNING: i64 = 4;
pub const LOG_NOTICE: i64 = 5;
pub const LOG_INFO: i64 = 6;
pub const LOG_DEBUG: i64 = 7;

pub const LOG_KERN: i64 = 0 << 3;
pub const LOG_USER: i64 = 1 << 3;
pub const LOG_MAIL: i64 = 2 << 3;
pub const LOG_DAEMON: i64 = 3 << 3;
pub const LOG_AUTH: i64 = 4 << 3;
pub const LOG_SYSLOG: i64 = 5 << 3;
pub const LOG_LPR: i64 = 6 << 3;
pub const LOG_NEWS: i64 = 7 << 3;
pub const LOG_UUCP: i64 = 8 << 3;
pub const LOG_CRON: i64 = 9 << 3;
pub const LOG_AUTHPRIV: i64 = 10 << 3;
pub const LOG_FTP: i64 = 11 << 3;
pub const LOG_LOCAL0: i64 = 16 << 3;
pub const LOG_LOCAL1: i64 = 17 << 3;
pub const LOG_LOCAL2: i64 = 18 << 3;
pub const LOG_LOCAL3: i64 = 19 << 3;
pub const LOG_LOCAL4: i64 = 20 << 3;
pub const LOG_LOCAL5: i64 = 21 << 3;
pub const LOG_LOCAL6: i64 = 22 << 3;
pub const LOG_LOCAL7: i64 = 23 << 3;

pub const LOG_PID: i64 = 0x01;
pub const LOG_CONS: i64 = 0x02;
pub const LOG_ODELAY: i64 = 0x04;
pub const LOG_NDELAY: i64 = 0x08;
pub const LOG_NOWAIT: i64 = 0x10;
pub const LOG_PERROR: i64 = 0x20;

const SockAddrUn = extern struct {
    family: u16 = 1,
    path: [108]u8 = @splat(0),
};

const sync = @import("datatype/dynamic/sync.zig");
var mtx: sync.Mutex = .{};
var ident_buf: [128]u8 = [_]u8{'s', 'u', 'n', 'd', 'a', 'p', 'y'} ++ @as([121]u8, @splat(0));
var ident_len: usize = 7;
var cur_logopt: i64 = 0;
var cur_facility: i64 = LOG_USER;
var cur_mask: i64 = 0xFF;
var sock_fd: i32 = -1;

inline fn lock() void {
    mtx.lock();
}

inline fn kwGet(kwargs: ?Dynamic, key: []const u8) ?Dynamic {
    if (kwargs) |kw| {
        if (kw.value == .dict_type) return kw.value.dict_type.get(Dynamic.initStr(key));
    }
    return null;
}

inline fn asI64(d: Dynamic) !i64 {
    return switch (d.value) {
        .i64_type => |v| v, .i32_type => |v| v, .i16_type => |v| v, .i8_type => |v| v,
        .u64_type => |v| if (v <= std.math.maxInt(i64)) @intCast(v) else error.Overflow,
        .u32_type => |v| v, .u16_type => |v| v, .u8_type => |v| v,
        .bool_type => |v| if (v) 1 else 0,
        else => error.TypeError,
    };
}

fn ensureSocketLocked() i32 {
    if (sock_fd >= 0) return sock_fd;
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.DGRAM | linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC, 0);
    if (@as(isize, @bitCast(rc)) >= 0) {
        sock_fd = @intCast(rc);
    }
    return sock_fd;
}

fn fn_openlog(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const id_opt = if (args.len > 0) args[0] else kwGet(kwargs, "ident");
    const opt_d = if (args.len > 1) args[1] else kwGet(kwargs, "logoption") orelse kwGet(kwargs, "logopt") orelse Dynamic.initInt(0);
    const fac_d = if (args.len > 2) args[2] else kwGet(kwargs, "facility") orelse Dynamic.initInt(LOG_USER);

    const opt = try asI64(opt_d);
    const fac = try asI64(fac_d);

    lock();
    defer mtx.unlock();

    if (id_opt) |id_d| {
        if (!id_d.isNone()) {
            if (id_d.value != .str_type) return error.TypeError;
            const s = id_d.value.str_type;
            const n = @min(s.len, ident_buf.len);
            for (s[0..n], 0..) |c, idx| {
                ident_buf[idx] = if (c == 0 or c == '\r' or c == '\n') ' ' else c;
            }
            ident_len = n;
        }
    }
    cur_logopt = opt;
    cur_facility = fac;
    if ((opt & LOG_NDELAY) != 0) _ = ensureSocketLocked();
    return Dynamic.initNone();
}

fn fn_syslog(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    var pri: i64 = LOG_INFO;
    var has_explicit_pri = false;
    var msg: []const u8 = "";

    if (args.len >= 2) {
        pri = try asI64(args[0]);
        has_explicit_pri = true;
        if (args[1].value != .str_type) return error.TypeError;
        msg = args[1].value.str_type;
    } else if (args.len == 1) {
        if (args[0].value == .str_type) {
            msg = args[0].value.str_type;
            if (kwGet(kwargs, "priority")) |pd| {
                pri = try asI64(pd);
                has_explicit_pri = true;
            }
        } else {
            pri = try asI64(args[0]);
            has_explicit_pri = true;
            const m_d = kwGet(kwargs, "message") orelse return error.TypeError;
            if (m_d.value != .str_type) return error.TypeError;
            msg = m_d.value.str_type;
        }
    } else {
        if (kwGet(kwargs, "priority")) |pd| {
            pri = try asI64(pd);
            has_explicit_pri = true;
        }
        const m_d = kwGet(kwargs, "message") orelse return error.TypeError;
        if (m_d.value != .str_type) return error.TypeError;
        msg = m_d.value.str_type;
    }

    lock();
    defer mtx.unlock();

    const sev: u6 = @intCast(pri & 7);
    if ((cur_mask & (@as(i64, 1) << sev)) == 0) return Dynamic.initNone();

    const fac = if (has_explicit_pri and (pri & ~@as(i64, 7)) != 0) (pri & ~@as(i64, 7)) else cur_facility;
    const full_pri = fac | (pri & 7);
    const id_slice = ident_buf[0..ident_len];
    const pid = linux.getpid();

    var pkt_buf: [2048]u8 = undefined;
    var err_buf: [2048]u8 = undefined;

    const body = if ((cur_logopt & LOG_PID) != 0)
        std.fmt.bufPrint(&err_buf, "{s}[{d}]: {s}", .{ id_slice, pid, msg }) catch msg
    else
        std.fmt.bufPrint(&err_buf, "{s}: {s}", .{ id_slice, msg }) catch msg;

    if ((cur_logopt & LOG_PERROR) != 0) {
        _ = linux.write(2, body.ptr, body.len);
        if (body.len == 0 or body[body.len - 1] != '\n') {
            const nl = "\n";
            _ = linux.write(2, nl.ptr, 1);
        }
    }

    const pri_prefix = std.fmt.bufPrint(&pkt_buf, "<{d}>", .{full_pri}) catch "<14>";
    const rem = pkt_buf.len - pri_prefix.len;
    const copy_len = @min(body.len, rem);
    @memcpy(pkt_buf[pri_prefix.len .. pri_prefix.len + copy_len], body[0..copy_len]);
    const pkt = pkt_buf[0 .. pri_prefix.len + copy_len];
    const fd = ensureSocketLocked();
    if (fd >= 0) {
        var addr = SockAddrUn{};
        const dev_log = "/dev/log";
        @memcpy(addr.path[0..dev_log.len], dev_log);
        _ = linux.sendto(fd, pkt.ptr, pkt.len, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, @ptrCast(&addr), @sizeOf(SockAddrUn));
    }
    return Dynamic.initNone();
}

fn fn_closelog(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    lock();
    defer mtx.unlock();
    if (sock_fd >= 0) {
        _ = linux.close(sock_fd);
        sock_fd = -1;
    }
    const def = "sundapy";
    @memcpy(ident_buf[0..def.len], def);
    ident_len = def.len;
    cur_logopt = 0;
    cur_facility = LOG_USER;
    return Dynamic.initNone();
}

fn fn_setlogmask(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const m_d = if (args.len > 0) args[0] else kwGet(kwargs, "maskpri") orelse return error.TypeError;
    const m = try asI64(m_d);
    lock();
    defer mtx.unlock();
    const prev = cur_mask;
    if (m != 0) cur_mask = m & 0xFF;
    return Dynamic.initInt(prev);
}

fn fn_LOG_MASK(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const p = try asI64(args[0]);
    return Dynamic.initInt(@as(i64, 1) << @intCast(p & 7));
}

fn fn_LOG_UPTO(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const p = try asI64(args[0]);
    return Dynamic.initInt((@as(i64, 1) << @intCast((p & 7) + 1)) - 1);
}

const ConstPair = struct { k: []const u8, v: i64 };
const CONSTS = [_]ConstPair{
    .{ .k = "LOG_EMERG", .v = LOG_EMERG }, .{ .k = "LOG_ALERT", .v = LOG_ALERT }, .{ .k = "LOG_CRIT", .v = LOG_CRIT },
    .{ .k = "LOG_ERR", .v = LOG_ERR }, .{ .k = "LOG_WARNING", .v = LOG_WARNING }, .{ .k = "LOG_NOTICE", .v = LOG_NOTICE },
    .{ .k = "LOG_INFO", .v = LOG_INFO }, .{ .k = "LOG_DEBUG", .v = LOG_DEBUG },
    .{ .k = "LOG_KERN", .v = LOG_KERN }, .{ .k = "LOG_USER", .v = LOG_USER }, .{ .k = "LOG_MAIL", .v = LOG_MAIL },
    .{ .k = "LOG_DAEMON", .v = LOG_DAEMON }, .{ .k = "LOG_AUTH", .v = LOG_AUTH }, .{ .k = "LOG_SYSLOG", .v = LOG_SYSLOG },
    .{ .k = "LOG_LPR", .v = LOG_LPR }, .{ .k = "LOG_NEWS", .v = LOG_NEWS }, .{ .k = "LOG_UUCP", .v = LOG_UUCP },
    .{ .k = "LOG_CRON", .v = LOG_CRON }, .{ .k = "LOG_AUTHPRIV", .v = LOG_AUTHPRIV }, .{ .k = "LOG_FTP", .v = LOG_FTP },
    .{ .k = "LOG_LOCAL0", .v = LOG_LOCAL0 }, .{ .k = "LOG_LOCAL1", .v = LOG_LOCAL1 }, .{ .k = "LOG_LOCAL2", .v = LOG_LOCAL2 },
    .{ .k = "LOG_LOCAL3", .v = LOG_LOCAL3 }, .{ .k = "LOG_LOCAL4", .v = LOG_LOCAL4 }, .{ .k = "LOG_LOCAL5", .v = LOG_LOCAL5 },
    .{ .k = "LOG_LOCAL6", .v = LOG_LOCAL6 }, .{ .k = "LOG_LOCAL7", .v = LOG_LOCAL7 },
    .{ .k = "LOG_PID", .v = LOG_PID }, .{ .k = "LOG_CONS", .v = LOG_CONS }, .{ .k = "LOG_ODELAY", .v = LOG_ODELAY },
    .{ .k = "LOG_NDELAY", .v = LOG_NDELAY }, .{ .k = "LOG_NOWAIT", .v = LOG_NOWAIT }, .{ .k = "LOG_PERROR", .v = LOG_PERROR },
};

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "openlog")) return Dynamic{ .value = .{ .func_type_slice = fn_openlog } };
    if (std.mem.eql(u8, attr, "syslog")) return Dynamic{ .value = .{ .func_type_slice = fn_syslog } };
    if (std.mem.eql(u8, attr, "closelog")) return Dynamic{ .value = .{ .func_type_slice = fn_closelog } };
    if (std.mem.eql(u8, attr, "setlogmask")) return Dynamic{ .value = .{ .func_type_slice = fn_setlogmask } };
    if (std.mem.eql(u8, attr, "LOG_MASK")) return Dynamic{ .value = .{ .func_type_slice = fn_LOG_MASK } };
    if (std.mem.eql(u8, attr, "LOG_UPTO")) return Dynamic{ .value = .{ .func_type_slice = fn_LOG_UPTO } };
    for (CONSTS) |c| {
        if (std.mem.eql(u8, attr, c.k)) return Dynamic.initInt(c.v);
    }
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
