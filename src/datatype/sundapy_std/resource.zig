const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

pub const RUSAGE_SELF: i64 = 0;
pub const RUSAGE_CHILDREN: i64 = -1;
pub const RUSAGE_BOTH: i64 = -2;
pub const RUSAGE_THREAD: i64 = 1;

pub const RLIMIT_CPU: i64 = 0;
pub const RLIMIT_FSIZE: i64 = 1;
pub const RLIMIT_DATA: i64 = 2;
pub const RLIMIT_STACK: i64 = 3;
pub const RLIMIT_CORE: i64 = 4;
pub const RLIMIT_RSS: i64 = 5;
pub const RLIMIT_NPROC: i64 = 6;
pub const RLIMIT_NOFILE: i64 = 7;
pub const RLIMIT_OFILE: i64 = 7;
pub const RLIMIT_MEMLOCK: i64 = 8;
pub const RLIMIT_AS: i64 = 9;
pub const RLIMIT_LOCKS: i64 = 10;
pub const RLIMIT_SIGPENDING: i64 = 11;
pub const RLIMIT_MSGQUEUE: i64 = 12;
pub const RLIMIT_NICE: i64 = 13;
pub const RLIMIT_RTPRIO: i64 = 14;
pub const RLIMIT_RTTIME: i64 = 15;
pub const RLIM_INFINITY: i64 = -1;

const RU_FIELDS = [16][]const u8{
    "ru_utime",   "ru_stime",   "ru_maxrss",  "ru_ixrss",
    "ru_idrss",   "ru_isrss",   "ru_minflt",  "ru_majflt",
    "ru_nswap",   "ru_inblock", "ru_oublock", "ru_msgsnd",
    "ru_msgrcv",  "ru_nsignals","ru_nvcsw",   "ru_nivcsw",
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

inline fn putRaw(d: Dynamic, key: []const u8, val: Dynamic) void {
    d.value.dict_type.put(Dynamic.initStr(key), val) catch {};
}

fn ru_len(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1 or args[0].value != .dict_type) return error.TypeError;
    return Dynamic.initInt(16);
}

fn ru_getitem(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .dict_type) return error.TypeError;
    const d = args[0].value.dict_type;
    if (args[1].value == .str_type) {
        return d.get(args[1]) orelse error.KeyError;
    }
    var idx = try asI64(args[1]);
    if (idx < 0) idx += 16;
    if (idx < 0 or idx >= 16) return error.IndexError;
    return d.get(Dynamic.initStr(RU_FIELDS[@intCast(idx)])) orelse Dynamic.initNone();
}

fn fn_getrusage(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const who = try asI64(args[0]);
    if (who != RUSAGE_SELF and who != RUSAGE_CHILDREN and who != RUSAGE_THREAD) return error.ValueError;

    var ru: linux.rusage = undefined;
    const rc = linux.getrusage(@intCast(who), &ru);
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;

    const utime = @as(f64, @floatFromInt(ru.utime.sec)) + @as(f64, @floatFromInt(ru.utime.usec)) * 1e-6;
    const stime = @as(f64, @floatFromInt(ru.stime.sec)) + @as(f64, @floatFromInt(ru.stime.usec)) * 1e-6;

    const d = Dynamic.initDict(alloc);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "ru_utime", Dynamic.initFloat(utime));
    putRaw(d, "ru_stime", Dynamic.initFloat(stime));
    putRaw(d, "ru_maxrss", Dynamic.initInt(@intCast(ru.maxrss)));
    putRaw(d, "ru_ixrss", Dynamic.initInt(@intCast(ru.ixrss)));
    putRaw(d, "ru_idrss", Dynamic.initInt(@intCast(ru.idrss)));
    putRaw(d, "ru_isrss", Dynamic.initInt(@intCast(ru.isrss)));
    putRaw(d, "ru_minflt", Dynamic.initInt(@intCast(ru.minflt)));
    putRaw(d, "ru_majflt", Dynamic.initInt(@intCast(ru.majflt)));
    putRaw(d, "ru_nswap", Dynamic.initInt(@intCast(ru.nswap)));
    putRaw(d, "ru_inblock", Dynamic.initInt(@intCast(ru.inblock)));
    putRaw(d, "ru_oublock", Dynamic.initInt(@intCast(ru.oublock)));
    putRaw(d, "ru_msgsnd", Dynamic.initInt(@intCast(ru.msgsnd)));
    putRaw(d, "ru_msgrcv", Dynamic.initInt(@intCast(ru.msgrcv)));
    putRaw(d, "ru_nsignals", Dynamic.initInt(@intCast(ru.nsignals)));
    putRaw(d, "ru_nvcsw", Dynamic.initInt(@intCast(ru.nvcsw)));
    putRaw(d, "ru_nivcsw", Dynamic.initInt(@intCast(ru.nivcsw)));
    putRaw(d, "__len__", Dynamic{ .value = .{ .func_type_slice = ru_len } });
    putRaw(d, "__getitem__", Dynamic{ .value = .{ .func_type_slice = ru_getitem } });
    return d;
}

inline fn fromRlim(v: u64) i64 {
    if (v == ~@as(u64, 0) or v > @as(u64, @intCast(std.math.maxInt(i64)))) return RLIM_INFINITY;
    return @intCast(v);
}

inline fn toRlim(v: i64) !u64 {
    if (v == RLIM_INFINITY) return ~@as(u64, 0);
    if (v < 0) return error.ValueError;
    return @intCast(v);
}

fn parseLimits(d: Dynamic) !linux.rlimit {
    if (d.len() != 2) return error.ValueError;
    const cur = try toRlim(try asI64(d.getItem(0)));
    const max = try toRlim(try asI64(d.getItem(1)));
    if (cur > max) return error.ValueError;
    return .{ .cur = cur, .max = max };
}

fn fn_getrlimit(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const res = try asI64(args[0]);
    if (res < 0 or res > 15) return error.ValueError;
    var old: linux.rlimit = undefined;
    const rc = linux.prlimit(0, @enumFromInt(@as(c_int, @intCast(res))), null, &old);
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
    const items = [_]Dynamic{ Dynamic.initInt(fromRlim(old.cur)), Dynamic.initInt(fromRlim(old.max)) };
    return Dynamic.initTuple(alloc, &items);
}

fn fn_setrlimit(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const res = try asI64(args[0]);
    if (res < 0 or res > 15) return error.ValueError;
    const lim = try parseLimits(args[1]);
    const rc = linux.prlimit(0, @enumFromInt(@as(c_int, @intCast(res))), &lim, null);
    const s_rc = @as(isize, @bitCast(rc));
    if (s_rc < 0) {
        if (-s_rc == 22) return error.ValueError;
        return error.OSError;
    }
    return Dynamic.initNone();
}

fn fn_prlimit(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const pid = try asI64(args[0]);
    if (pid < 0 or pid > std.math.maxInt(i32)) return error.ValueError;
    const res = try asI64(args[1]);
    if (res < 0 or res > 15) return error.ValueError;
    const lim_opt: ?Dynamic = if (args.len > 2) args[2] else if (kwargs) |kw| (if (kw.value == .dict_type) kw.value.dict_type.get(Dynamic.initStr("limits")) else null) else null;

    var old: linux.rlimit = undefined;
    var new_lim: linux.rlimit = undefined;
    const new_ptr: ?*const linux.rlimit = if (lim_opt != null and !lim_opt.?.isNone()) blk: {
        new_lim = try parseLimits(lim_opt.?);
        break :blk &new_lim;
    } else null;

    const rc = linux.prlimit(@intCast(pid), @enumFromInt(@as(c_int, @intCast(res))), new_ptr, &old);
    const s_rc = @as(isize, @bitCast(rc));
    if (s_rc < 0) {
        if (-s_rc == 22) return error.ValueError;
        if (-s_rc == 1) return error.PermissionError;
        return error.OSError;
    }
    const items = [_]Dynamic{ Dynamic.initInt(fromRlim(old.cur)), Dynamic.initInt(fromRlim(old.max)) };
    return Dynamic.initTuple(alloc, &items);
}

fn fn_getpagesize(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initInt(@intCast(std.heap.pageSize()));
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "getrusage")) return Dynamic{ .value = .{ .func_type_slice = fn_getrusage } };
    if (std.mem.eql(u8, attr, "getrlimit")) return Dynamic{ .value = .{ .func_type_slice = fn_getrlimit } };
    if (std.mem.eql(u8, attr, "setrlimit")) return Dynamic{ .value = .{ .func_type_slice = fn_setrlimit } };
    if (std.mem.eql(u8, attr, "prlimit")) return Dynamic{ .value = .{ .func_type_slice = fn_prlimit } };
    if (std.mem.eql(u8, attr, "getpagesize")) return Dynamic{ .value = .{ .func_type_slice = fn_getpagesize } };
    if (std.mem.eql(u8, attr, "struct_rusage")) return Dynamic{ .value = .{ .func_type_slice = fn_getrusage } };
    if (std.mem.eql(u8, attr, "error")) return Dynamic.initStr("OSError");
    if (std.mem.eql(u8, attr, "RUSAGE_SELF")) return Dynamic.initInt(RUSAGE_SELF);
    if (std.mem.eql(u8, attr, "RUSAGE_CHILDREN")) return Dynamic.initInt(RUSAGE_CHILDREN);
    if (std.mem.eql(u8, attr, "RUSAGE_BOTH")) return Dynamic.initInt(RUSAGE_BOTH);
    if (std.mem.eql(u8, attr, "RUSAGE_THREAD")) return Dynamic.initInt(RUSAGE_THREAD);
    if (std.mem.eql(u8, attr, "RLIMIT_CPU")) return Dynamic.initInt(RLIMIT_CPU);
    if (std.mem.eql(u8, attr, "RLIMIT_FSIZE")) return Dynamic.initInt(RLIMIT_FSIZE);
    if (std.mem.eql(u8, attr, "RLIMIT_DATA")) return Dynamic.initInt(RLIMIT_DATA);
    if (std.mem.eql(u8, attr, "RLIMIT_STACK")) return Dynamic.initInt(RLIMIT_STACK);
    if (std.mem.eql(u8, attr, "RLIMIT_CORE")) return Dynamic.initInt(RLIMIT_CORE);
    if (std.mem.eql(u8, attr, "RLIMIT_RSS")) return Dynamic.initInt(RLIMIT_RSS);
    if (std.mem.eql(u8, attr, "RLIMIT_NPROC")) return Dynamic.initInt(RLIMIT_NPROC);
    if (std.mem.eql(u8, attr, "RLIMIT_NOFILE")) return Dynamic.initInt(RLIMIT_NOFILE);
    if (std.mem.eql(u8, attr, "RLIMIT_OFILE")) return Dynamic.initInt(RLIMIT_OFILE);
    if (std.mem.eql(u8, attr, "RLIMIT_MEMLOCK")) return Dynamic.initInt(RLIMIT_MEMLOCK);
    if (std.mem.eql(u8, attr, "RLIMIT_AS")) return Dynamic.initInt(RLIMIT_AS);
    if (std.mem.eql(u8, attr, "RLIMIT_LOCKS")) return Dynamic.initInt(RLIMIT_LOCKS);
    if (std.mem.eql(u8, attr, "RLIMIT_SIGPENDING")) return Dynamic.initInt(RLIMIT_SIGPENDING);
    if (std.mem.eql(u8, attr, "RLIMIT_MSGQUEUE")) return Dynamic.initInt(RLIMIT_MSGQUEUE);
    if (std.mem.eql(u8, attr, "RLIMIT_NICE")) return Dynamic.initInt(RLIMIT_NICE);
    if (std.mem.eql(u8, attr, "RLIMIT_RTPRIO")) return Dynamic.initInt(RLIMIT_RTPRIO);
    if (std.mem.eql(u8, attr, "RLIMIT_RTTIME")) return Dynamic.initInt(RLIMIT_RTTIME);
    if (std.mem.eql(u8, attr, "RLIM_INFINITY")) return Dynamic.initInt(RLIM_INFINITY);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
