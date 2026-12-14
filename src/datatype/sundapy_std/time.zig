const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const timezone: i64 = 0;
pub const altzone: i64 = 0;
pub const daylight: i64 = 0;

fn dynToF64(d: Dynamic) f64 {
    return switch (d.value) {
        .i64_type => |v| @floatFromInt(v),
        .float_type => |v| v,
        .bool_type => |b| if (b) 1.0 else 0.0,
        else => d.toFloat(),
    };
}

fn clockNs(clk: std.os.linux.clockid_t) i64 {
    var ts: std.os.linux.timespec = .{ .sec = 0, .nsec = 0 };
    const rc = std.os.linux.clock_gettime(clk, &ts);
    if (std.os.linux.errno(rc) != .SUCCESS) return 0;
    return @as(i64, ts.sec) *| 1_000_000_000 +| @as(i64, ts.nsec);
}

pub fn sleep(seconds: anytype) anyerror!Dynamic {
    const raw_sec = dynToF64(Dynamic.fromAny(seconds));
    if (std.math.isNan(raw_sec) or std.math.isInf(raw_sec)) return error.ValueError;
    const sec = @max(0.0, raw_sec);
    if (sec == 0.0) return Dynamic.initNone();
    const max_sec: f64 = @floatFromInt(std.math.maxInt(i32));
    const clamped_sec = @min(sec, max_sec);
    const sec_floor = @floor(clamped_sec);
    const frac_ns = @min(999_999_999.0, @max(0.0, @round((clamped_sec - sec_floor) * 1e9)));
    var req = std.os.linux.timespec{
        .sec = @as(isize, @intFromFloat(sec_floor)),
        .nsec = @as(isize, @intFromFloat(frac_ns)),
    };
    var rem = std.os.linux.timespec{ .sec = 0, .nsec = 0 };
    while (true) {
        const rc = std.os.linux.nanosleep(&req, &rem);
        if (std.os.linux.errno(rc) != .INTR) break;
        req = rem;
    }
    return Dynamic.initNone();
}

pub fn time_ns() anyerror!i64 {
    return clockNs(.REALTIME);
}

pub fn time_ns_dynamic() anyerror!Dynamic {
    return Dynamic.initInt(try time_ns());
}

pub fn time() anyerror!Dynamic {
    return Dynamic.initFloat(@as(f64, @floatFromInt(clockNs(.REALTIME))) * 1e-9);
}

pub fn monotonic_ns() i64 {
    return clockNs(.MONOTONIC);
}

pub fn monotonic() f64 {
    return @as(f64, @floatFromInt(clockNs(.MONOTONIC))) * 1e-9;
}

pub fn perf_counter_ns() i64 {
    return clockNs(.MONOTONIC);
}

pub fn perf_counter() f64 {
    return @as(f64, @floatFromInt(clockNs(.MONOTONIC))) * 1e-9;
}

pub fn process_time_ns() i64 {
    return clockNs(.PROCESS_CPUTIME_ID);
}

pub fn process_time() f64 {
    return @as(f64, @floatFromInt(clockNs(.PROCESS_CPUTIME_ID))) * 1e-9;
}

pub fn thread_time_ns() i64 {
    return clockNs(.THREAD_CPUTIME_ID);
}

pub fn thread_time() f64 {
    return @as(f64, @floatFromInt(clockNs(.THREAD_CPUTIME_ID))) * 1e-9;
}

pub const Tm = struct {
    year: i64,
    mon: i64, // 1..12
    mday: i64, // 1..31
    hour: i64, // 0..23
    min: i64, // 0..59
    sec: i64, // 0..59
    wday: i64, // 0=Mon..6=Sun
    yday: i64, // 1..366
    isdst: i64,
};

fn isLeap(y: i64) bool {
    return (@mod(y, 4) == 0 and @mod(y, 100) != 0) or (@mod(y, 400) == 0);
}

// Howard Hinnant civil-from-days cleanroom Gregorian inverse
pub fn epochToTm(epoch_sec: i64) Tm {
    const es: i128 = epoch_sec;
    const days = @divFloor(es, 86400);
    const rem = @mod(es, 86400);
    const hour: i64 = @intCast(@divFloor(rem, 3600));
    const min: i64 = @intCast(@divFloor(@mod(rem, 3600), 60));
    const sec: i64 = @intCast(@mod(rem, 60));
    // 1970-01-01 was Thursday (Python wday: Mon=0 -> Thu=3)
    const wday: i64 = @intCast(@mod(days + 3, 7));

    const z = days + 719468;
    const era = @divFloor(if (z >= 0) z else z - 146096, 146097);
    const doe = z - era * 146097; // [0, 146096]
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    var y = yoe + era * 400;
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d: i64 = @intCast(doy - @divFloor(153 * mp + 2, 5) + 1);
    const m: i64 = @intCast(if (mp < 10) mp + 3 else mp - 9);
    if (m <= 2) y += 1;

    const year_i64: i64 = @intCast(std.math.clamp(y, std.math.minInt(i64), std.math.maxInt(i64)));
    const mdays_norm = [_]i64{ 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334 };
    var yday = mdays_norm[@intCast(m - 1)] + d;
    if (m > 2 and isLeap(year_i64)) yday += 1;

    return .{ .year = year_i64, .mon = m, .mday = d, .hour = hour, .min = min, .sec = sec, .wday = wday, .yday = yday, .isdst = 0 };
}

fn tmToEpoch(tm: Tm) i64 {
    var y: i128 = tm.year;
    const m: i128 = tm.mon;
    if (m <= 2) y -= 1;
    const era = @divFloor(if (y >= 0) y else y - 399, 400);
    const yoe = y - era * 400;
    const mp = if (m > 2) m - 3 else m + 9;
    const doy = @divFloor(153 * mp + 2, 5) + @as(i128, tm.mday) - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    const days = era * 146097 + doe - 719468;
    const total = days * 86400 + @as(i128, tm.hour) * 3600 + @as(i128, tm.min) * 60 + @as(i128, tm.sec);
    return @intCast(std.math.clamp(total, std.math.minInt(i64), std.math.maxInt(i64)));
}

fn makeStructTime(alloc: std.mem.Allocator, tm: Tm) Dynamic {
    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    _ = d.dictSet(Dynamic.initStr("tm_year"), Dynamic.initInt(tm.year)) catch {};
    _ = d.dictSet(Dynamic.initStr("tm_mon"), Dynamic.initInt(tm.mon)) catch {};
    _ = d.dictSet(Dynamic.initStr("tm_mday"), Dynamic.initInt(tm.mday)) catch {};
    _ = d.dictSet(Dynamic.initStr("tm_hour"), Dynamic.initInt(tm.hour)) catch {};
    _ = d.dictSet(Dynamic.initStr("tm_min"), Dynamic.initInt(tm.min)) catch {};
    _ = d.dictSet(Dynamic.initStr("tm_sec"), Dynamic.initInt(tm.sec)) catch {};
    _ = d.dictSet(Dynamic.initStr("tm_wday"), Dynamic.initInt(tm.wday)) catch {};
    _ = d.dictSet(Dynamic.initStr("tm_yday"), Dynamic.initInt(tm.yday)) catch {};
    _ = d.dictSet(Dynamic.initStr("tm_isdst"), Dynamic.initInt(tm.isdst)) catch {};
    const fields = [_]Dynamic{
        Dynamic.initInt(tm.year), Dynamic.initInt(tm.mon), Dynamic.initInt(tm.mday),
        Dynamic.initInt(tm.hour), Dynamic.initInt(tm.min), Dynamic.initInt(tm.sec),
        Dynamic.initInt(tm.wday), Dynamic.initInt(tm.yday), Dynamic.initInt(tm.isdst),
    };
    _ = d.dictSet(Dynamic.initStr("_tuple"), Dynamic.initTuple(alloc, &fields)) catch {};
    _ = d.dictSet(Dynamic.initStr("__len__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(9); }
    }.f } }) catch {};
    _ = d.dictSet(Dynamic.initStr("__getitem__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (a.len < 2 or a[0].value != .dict_type) return error.IndexError;
            const tup_dyn = a[0].value.dict_type.get(Dynamic.initStr("_tuple")) orelse return error.IndexError;
            if (tup_dyn.value != .tuple_type) return error.IndexError;
            const tup = tup_dyn.value.tuple_type;
            var idx = a[1].toInt();
            const n: i64 = @intCast(tup.items.len);
            if (idx < 0) idx += n;
            if (idx < 0 or idx >= n) return error.IndexError;
            return tup.items[@intCast(idx)];
        }
    }.f } }) catch {};
    return d;
}

fn extractTm(d: Dynamic) Tm {
    if (d.value == .dict_type) {
        const g = d.value.dict_type;
        return .{
            .year = if (g.get(Dynamic.initStr("tm_year"))) |v| v.toInt() else 1970,
            .mon = if (g.get(Dynamic.initStr("tm_mon"))) |v| v.toInt() else 1,
            .mday = if (g.get(Dynamic.initStr("tm_mday"))) |v| v.toInt() else 1,
            .hour = if (g.get(Dynamic.initStr("tm_hour"))) |v| v.toInt() else 0,
            .min = if (g.get(Dynamic.initStr("tm_min"))) |v| v.toInt() else 0,
            .sec = if (g.get(Dynamic.initStr("tm_sec"))) |v| v.toInt() else 0,
            .wday = if (g.get(Dynamic.initStr("tm_wday"))) |v| v.toInt() else 0,
            .yday = if (g.get(Dynamic.initStr("tm_yday"))) |v| v.toInt() else 1,
            .isdst = if (g.get(Dynamic.initStr("tm_isdst"))) |v| v.toInt() else 0,
        };
    }
    if (d.len() >= 6) {
        return .{
            .year = d.getItem(0).toInt(), .mon = d.getItem(1).toInt(), .mday = d.getItem(2).toInt(),
            .hour = d.getItem(3).toInt(), .min = d.getItem(4).toInt(), .sec = d.getItem(5).toInt(),
            .wday = if (d.len() > 6) d.getItem(6).toInt() else 0,
            .yday = if (d.len() > 7) d.getItem(7).toInt() else 1,
            .isdst = if (d.len() > 8) d.getItem(8).toInt() else 0,
        };
    }
    return epochToTm(@divFloor(clockNs(.REALTIME), 1_000_000_000));
}

fn safeSecFromArg(arg: Dynamic) !i64 {
    const f = @floor(dynToF64(arg));
    if (std.math.isNan(f) or std.math.isInf(f)) return error.ValueError;
    const min_f: f64 = @floatFromInt(std.math.minInt(i64) + 1024);
    const max_f: f64 = @floatFromInt(std.math.maxInt(i64) - 1024);
    return @intFromFloat(std.math.clamp(f, min_f, max_f));
}

fn fn_gmtime(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const sec: i64 = if (args.len > 0 and args[0].value != .none_type) try safeSecFromArg(args[0]) else @divFloor(clockNs(.REALTIME), 1_000_000_000);
    return makeStructTime(alloc, epochToTm(sec));
}

fn fn_mktime(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return Dynamic.initFloat(@floatFromInt(tmToEpoch(extractTm(args[0]))));
}

const wday_abbr = [_][]const u8{ "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" };
const wday_full = [_][]const u8{ "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday" };
const mon_abbr = [_][]const u8{ "", "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
const mon_full = [_][]const u8{ "", "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" };

fn clampI64(v: i64, lo: i64, hi: i64) i64 {
    return @min(hi, @max(lo, v));
}

fn formatAsc(alloc: std.mem.Allocator, tm: Tm) ![]const u8 {
    const wd = wday_abbr[@intCast(@mod(tm.wday, 7))];
    const mn = mon_abbr[@intCast(clampI64(tm.mon, 1, 12))];
    return std.fmt.allocPrint(alloc, "{s} {s} {d: >2} {d:0>2}:{d:0>2}:{d:0>2} {d:0>4}", .{
        wd, mn, @as(u64, @intCast(@max(1, tm.mday))),
        @as(u64, @intCast(@max(0, tm.hour))), @as(u64, @intCast(@max(0, tm.min))), @as(u64, @intCast(@max(0, tm.sec))),
        @as(u64, @intCast(@max(0, tm.year))),
    });
}

fn fn_strftime(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0 or args[0].value != .str_type) return error.TypeError;
    const fmt = args[0].value.str_type;
    const tm = if (args.len > 1 and args[1].value != .none_type) extractTm(args[1]) else epochToTm(@divFloor(clockNs(.REALTIME), 1_000_000_000));
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < fmt.len) : (i += 1) {
        if (fmt[i] == '%' and i + 1 < fmt.len) {
            i += 1;
            var tmp: [32]u8 = undefined;
            const piece: []const u8 = switch (fmt[i]) {
                'Y' => try std.fmt.bufPrint(&tmp, "{d:0>4}", .{@as(u64, @intCast(@max(0, tm.year)))}),
                'y' => try std.fmt.bufPrint(&tmp, "{d:0>2}", .{@as(u64, @intCast(@mod(tm.year, 100)))}),
                'm' => try std.fmt.bufPrint(&tmp, "{d:0>2}", .{@as(u64, @intCast(clampI64(tm.mon, 1, 12)))}),
                'd' => try std.fmt.bufPrint(&tmp, "{d:0>2}", .{@as(u64, @intCast(clampI64(tm.mday, 1, 31)))}),
                'H' => try std.fmt.bufPrint(&tmp, "{d:0>2}", .{@as(u64, @intCast(clampI64(tm.hour, 0, 23)))}),
                'M' => try std.fmt.bufPrint(&tmp, "{d:0>2}", .{@as(u64, @intCast(clampI64(tm.min, 0, 59)))}),
                'S' => try std.fmt.bufPrint(&tmp, "{d:0>2}", .{@as(u64, @intCast(clampI64(tm.sec, 0, 60)))}),
                'j' => try std.fmt.bufPrint(&tmp, "{d:0>3}", .{@as(u64, @intCast(clampI64(tm.yday, 1, 366)))}),
                'a' => wday_abbr[@intCast(@mod(tm.wday, 7))],
                'A' => wday_full[@intCast(@mod(tm.wday, 7))],
                'b', 'h' => mon_abbr[@intCast(clampI64(tm.mon, 1, 12))],
                'B' => mon_full[@intCast(clampI64(tm.mon, 1, 12))],
                'Z' => "UTC",
                'z' => "+0000",
                '%' => "%",
                else => fmt[i - 1 .. i + 1],
            };
            try out.appendSlice(alloc, piece);
        } else {
            try out.append(alloc, fmt[i]);
        }
    }
    return Dynamic.initStr(try out.toOwnedSlice(alloc));
}

fn fn_asctime(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const tm = if (args.len > 0 and args[0].value != .none_type) extractTm(args[0]) else epochToTm(@divFloor(clockNs(.REALTIME), 1_000_000_000));
    return Dynamic.initStr(try formatAsc(alloc, tm));
}

fn fn_ctime(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const sec: i64 = if (args.len > 0 and args[0].value != .none_type) try safeSecFromArg(args[0]) else @divFloor(clockNs(.REALTIME), 1_000_000_000);
    return Dynamic.initStr(try formatAsc(alloc, epochToTm(sec)));
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "time")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return time(); } }.f } };
    if (std.mem.eql(u8, attr, "time_ns")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return time_ns_dynamic(); } }.f } };
    if (std.mem.eql(u8, attr, "sleep")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len > 0) sleep(a[0]) else Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "monotonic")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initFloat(monotonic()); } }.f } };
    if (std.mem.eql(u8, attr, "monotonic_ns")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(monotonic_ns()); } }.f } };
    if (std.mem.eql(u8, attr, "perf_counter")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initFloat(perf_counter()); } }.f } };
    if (std.mem.eql(u8, attr, "perf_counter_ns")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(perf_counter_ns()); } }.f } };
    if (std.mem.eql(u8, attr, "process_time")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initFloat(process_time()); } }.f } };
    if (std.mem.eql(u8, attr, "process_time_ns")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(process_time_ns()); } }.f } };
    if (std.mem.eql(u8, attr, "thread_time")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initFloat(thread_time()); } }.f } };
    if (std.mem.eql(u8, attr, "thread_time_ns")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(thread_time_ns()); } }.f } };
    if (std.mem.eql(u8, attr, "gmtime") or std.mem.eql(u8, attr, "localtime")) return Dynamic{ .value = .{ .func_type_slice = fn_gmtime } };
    if (std.mem.eql(u8, attr, "mktime")) return Dynamic{ .value = .{ .func_type_slice = fn_mktime } };
    if (std.mem.eql(u8, attr, "strftime")) return Dynamic{ .value = .{ .func_type_slice = fn_strftime } };
    if (std.mem.eql(u8, attr, "asctime")) return Dynamic{ .value = .{ .func_type_slice = fn_asctime } };
    if (std.mem.eql(u8, attr, "ctime")) return Dynamic{ .value = .{ .func_type_slice = fn_ctime } };
    if (std.mem.eql(u8, attr, "struct_time")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len > 0) makeStructTime(al, extractTm(a[0])) else Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "timezone") or std.mem.eql(u8, attr, "altzone") or std.mem.eql(u8, attr, "daylight")) return Dynamic.initInt(0);
    if (std.mem.eql(u8, attr, "tzname")) {
        const pair = [_]Dynamic{ Dynamic.initStr("UTC"), Dynamic.initStr("UTC") };
        return Dynamic.initTuple(std.heap.c_allocator, &pair);
    }
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
