const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const MINYEAR: i64 = 1;
pub const MAXYEAR: i64 = 9999;

fn toI64(d: Dynamic) i64 {
    return switch (d.value) {
        .i64_type => |v| v,
        else => 0,
    };
}

pub fn sundapy_now() Dynamic {
    var ts: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.REALTIME, &ts);
    const tm = @import("time.zig").epochToTm(ts.sec);
    return datetime.init(Dynamic.initInt(tm.year), Dynamic.initInt(tm.mon), Dynamic.initInt(tm.mday), Dynamic.initInt(tm.hour), Dynamic.initInt(tm.min), Dynamic.initInt(tm.sec));
}

pub const now = sundapy_now;
pub const utcnow = sundapy_now;

fn clampU32(v: i64) u32 {
    if (v <= 0) return 0;
    if (v >= std.math.maxInt(u32)) return std.math.maxInt(u32);
    return @intCast(v);
}

fn date_isoformat(a: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1 or args[0].value != .dict_type) return error.TypeError;
    const s = args[0].value.dict_type;
    const y = clampU32((s.get(Dynamic.initStr("year")) orelse Dynamic.initInt(1970)).toInt());
    const m = clampU32((s.get(Dynamic.initStr("month")) orelse Dynamic.initInt(1)).toInt());
    const d = clampU32((s.get(Dynamic.initStr("day")) orelse Dynamic.initInt(1)).toInt());
    return Dynamic.initStr(try std.fmt.allocPrint(a, "{d:0>4}-{d:0>2}-{d:0>2}", .{ y, m, d }));
}

fn dt_isoformat(a: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1 or args[0].value != .dict_type) return error.TypeError;
    const s = args[0].value.dict_type;
    const y = clampU32((s.get(Dynamic.initStr("year")) orelse Dynamic.initInt(1970)).toInt());
    const m = clampU32((s.get(Dynamic.initStr("month")) orelse Dynamic.initInt(1)).toInt());
    const d = clampU32((s.get(Dynamic.initStr("day")) orelse Dynamic.initInt(1)).toInt());
    const h = clampU32((s.get(Dynamic.initStr("hour")) orelse Dynamic.initInt(0)).toInt());
    const min_v = clampU32((s.get(Dynamic.initStr("minute")) orelse Dynamic.initInt(0)).toInt());
    const sec = clampU32((s.get(Dynamic.initStr("second")) orelse Dynamic.initInt(0)).toInt());
    return Dynamic.initStr(try std.fmt.allocPrint(a, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}", .{ y, m, d, h, min_v, sec }));
}

pub const date = struct {
    pub fn today() Dynamic {
        const n = sundapy_now();
        return init(n.getAbiAttribute("year"), n.getAbiAttribute("month"), n.getAbiAttribute("day"));
    }
    pub fn init(year_arg: anytype, month_arg: anytype, day_arg: anytype) Dynamic {
        const y = toI64(Dynamic.fromAny(year_arg));
        const m = toI64(Dynamic.fromAny(month_arg));
        const d = toI64(Dynamic.fromAny(day_arg));
        const alloc = std.heap.c_allocator;
        var dict = Dynamic.initDict(alloc);
        dict.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
        dict.setSubscript(Dynamic.initStr("year"), Dynamic.initInt(y));
        dict.setSubscript(Dynamic.initStr("month"), Dynamic.initInt(m));
        dict.setSubscript(Dynamic.initStr("day"), Dynamic.initInt(d));
        dict.setSubscript(Dynamic.initStr("isoformat"), Dynamic{ .value = .{ .func_type_slice = date_isoformat } });
        dict.setSubscript(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = date_isoformat } });
        dict.setSubscript(Dynamic.initStr("__repr__"), Dynamic{ .value = .{ .func_type_slice = date_isoformat } });
        return dict;
    }
};

pub const datetime = struct {
    pub fn now() Dynamic {
        return sundapy_now();
    }
    pub fn utcnow() Dynamic {
        return sundapy_now();
    }
    pub fn today() Dynamic {
        return sundapy_now();
    }
    pub fn init(year: anytype, month: anytype, day: anytype, hour: anytype, minute: anytype, second: anytype) Dynamic {
        const y = toI64(Dynamic.fromAny(year));
        const m = toI64(Dynamic.fromAny(month));
        const d = toI64(Dynamic.fromAny(day));
        const h = toI64(Dynamic.fromAny(hour));
        const min_v = toI64(Dynamic.fromAny(minute));
        const sec = toI64(Dynamic.fromAny(second));
        const alloc = std.heap.c_allocator;
        var dict = Dynamic.initDict(alloc);
        dict.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
        dict.setSubscript(Dynamic.initStr("year"), Dynamic.initInt(y));
        dict.setSubscript(Dynamic.initStr("month"), Dynamic.initInt(m));
        dict.setSubscript(Dynamic.initStr("day"), Dynamic.initInt(d));
        dict.setSubscript(Dynamic.initStr("hour"), Dynamic.initInt(h));
        dict.setSubscript(Dynamic.initStr("minute"), Dynamic.initInt(min_v));
        dict.setSubscript(Dynamic.initStr("second"), Dynamic.initInt(sec));
        dict.setSubscript(Dynamic.initStr("isoformat"), Dynamic{ .value = .{ .func_type_slice = dt_isoformat } });
        dict.setSubscript(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = dt_isoformat } });
        dict.setSubscript(Dynamic.initStr("__repr__"), Dynamic{ .value = .{ .func_type_slice = dt_isoformat } });
        return dict;
    }
};

pub fn timedelta(days: anytype, seconds: anytype) Dynamic {
    const d = toI64(Dynamic.fromAny(days));
    const s = toI64(Dynamic.fromAny(seconds));
    const alloc = std.heap.c_allocator;
    var dict = Dynamic.initDict(alloc);
    _ = dict.setDynamicItem(Dynamic.initStr("days"), Dynamic.initInt(d)) catch {};
    _ = dict.setDynamicItem(Dynamic.initStr("seconds"), Dynamic.initInt(s)) catch {};
    const total_secs: f64 = @as(f64, @floatFromInt(d)) * 86400.0 + @as(f64, @floatFromInt(s));
    _ = dict.setDynamicItem(Dynamic.initStr("total_seconds"), Dynamic.initFloat(total_secs)) catch {};
    return dict;
}

pub fn makeDateClass() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setDynamicItem(Dynamic.initStr("today"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return date.today();
        }
    }.f } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("__call__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return date.init(if (a.len > 0) a[0] else Dynamic.initInt(1970), if (a.len > 1) a[1] else Dynamic.initInt(1), if (a.len > 2) a[2] else Dynamic.initInt(1));
        }
    }.f } }) catch {};
    return d;
}

pub fn makeDatetimeClass() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setDynamicItem(Dynamic.initStr("now"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return sundapy_now();
        }
    }.f } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("utcnow"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return sundapy_now();
        }
    }.f } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("today"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return sundapy_now();
        }
    }.f } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("__call__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return datetime.init(if (a.len > 0) a[0] else Dynamic.initInt(1970), if (a.len > 1) a[1] else Dynamic.initInt(1), if (a.len > 2) a[2] else Dynamic.initInt(1), if (a.len > 3) a[3] else Dynamic.initInt(0), if (a.len > 4) a[4] else Dynamic.initInt(0), if (a.len > 5) a[5] else Dynamic.initInt(0));
        }
    }.f } }) catch {};
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "MINYEAR")) return Dynamic.initInt(MINYEAR);
    if (std.mem.eql(u8, attr, "MAXYEAR")) return Dynamic.initInt(MAXYEAR);
    if (std.mem.eql(u8, attr, "date")) return makeDateClass();
    if (std.mem.eql(u8, attr, "datetime")) return makeDatetimeClass();
    if (std.mem.eql(u8, attr, "timedelta")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return timedelta(if (a.len > 0) a[0] else Dynamic.initInt(0), if (a.len > 1) a[1] else Dynamic.initInt(0)); } }.f } };
    if (std.mem.eql(u8, attr, "now")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return sundapy_now(); } }.f } };
    if (std.mem.eql(u8, attr, "utcnow")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return sundapy_now(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
