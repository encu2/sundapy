const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toI64(d: Dynamic) i64 {
    return switch (d.value) {
        .i64_type => |v| v,
        else => 0,
    };
}

pub fn isleap(year_arg: anytype) bool {
    const y = toI64(Dynamic.fromAny(year_arg));
    return (@mod(y, 4) == 0 and @mod(y, 100) != 0) or (@mod(y, 400) == 0);
}

pub fn leapdays(y1_arg: anytype, y2_arg: anytype) i64 {
    const a = toI64(Dynamic.fromAny(y1_arg)) - 1;
    const b = toI64(Dynamic.fromAny(y2_arg)) - 1;
    return (@divFloor(b, 4) - @divFloor(a, 4)) - (@divFloor(b, 100) - @divFloor(a, 100)) + (@divFloor(b, 400) - @divFloor(a, 400));
}

pub fn weekday(year_arg: anytype, month_arg: anytype, day_arg: anytype) i64 {
    var y = toI64(Dynamic.fromAny(year_arg));
    const m = toI64(Dynamic.fromAny(month_arg));
    const d = toI64(Dynamic.fromAny(day_arg));
    if (m < 1 or m > 12) return 0;
    const t = [_]i64{ 0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4 };
    if (m < 3) y -= 1;
    const sakamoto = @mod(y + @divFloor(y, 4) - @divFloor(y, 100) + @divFloor(y, 400) + t[@intCast(m - 1)] + d, 7);
    return @mod(sakamoto + 6, 7);
}

pub fn monthrange(year_arg: anytype, month_arg: anytype) anyerror!Dynamic {
    const y = toI64(Dynamic.fromAny(year_arg));
    const m = toI64(Dynamic.fromAny(month_arg));
    var days: i64 = 31;
    if (m == 2) {
        days = if (isleap(Dynamic.initInt(y))) 29 else 28;
    } else if (m == 4 or m == 6 or m == 9 or m == 11) {
        days = 30;
    }
    const alloc = @import("datatype/arena.zig").alloc;
    const items = try alloc.alloc(Dynamic, 2);
    items[0] = Dynamic.initInt(weekday(year_arg, month_arg, Dynamic.initInt(1)));
    items[1] = Dynamic.initInt(days);
    return Dynamic{ .value = .{ .tuple_type = .{ .items = items, .allocator = alloc } } };
}

pub const MONDAY: i64 = 0;
pub const TUESDAY: i64 = 1;
pub const WEDNESDAY: i64 = 2;
pub const THURSDAY: i64 = 3;
pub const FRIDAY: i64 = 4;
pub const SATURDAY: i64 = 5;
pub const SUNDAY: i64 = 6;

pub fn timegm(time_tuple_arg: anytype) i64 {
    const d = Dynamic.fromAny(time_tuple_arg);
    var y: i64 = 1970;
    var m: i64 = 1;
    var day: i64 = 1;
    var h: i64 = 0;
    var min: i64 = 0;
    var s: i64 = 0;
    if (d.value == .tuple_type and d.value.tuple_type.items.len >= 6) {
        y = d.value.tuple_type.items[0].toInt();
        m = d.value.tuple_type.items[1].toInt();
        day = d.value.tuple_type.items[2].toInt();
        h = d.value.tuple_type.items[3].toInt();
        min = d.value.tuple_type.items[4].toInt();
        s = d.value.tuple_type.items[5].toInt();
    } else if (d.value == .list_type and d.value.list_type.items.items.len >= 6) {
        y = d.value.list_type.items.items[0].toInt();
        m = d.value.list_type.items.items[1].toInt();
        day = d.value.list_type.items.items[2].toInt();
        h = d.value.list_type.items.items[3].toInt();
        min = d.value.list_type.items.items[4].toInt();
        s = d.value.list_type.items.items[5].toInt();
    }
    const adj_y = if (m <= 2) y - 1 else y;
    const era = @divFloor(if (adj_y >= 0) adj_y else adj_y - 399, 400);
    const yoe = adj_y - era * 400;
    const mp = if (m > 2) m - 3 else m + 9;
    const doy = @divFloor(153 * mp + 2, 5) + day - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    const days = era * 146097 + doe - 719468;
    return days * 86400 + h * 3600 + min * 60 + s;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "MONDAY")) return Dynamic.initInt(MONDAY);
    if (std.mem.eql(u8, attr, "TUESDAY")) return Dynamic.initInt(TUESDAY);
    if (std.mem.eql(u8, attr, "WEDNESDAY")) return Dynamic.initInt(WEDNESDAY);
    if (std.mem.eql(u8, attr, "THURSDAY")) return Dynamic.initInt(THURSDAY);
    if (std.mem.eql(u8, attr, "FRIDAY")) return Dynamic.initInt(FRIDAY);
    if (std.mem.eql(u8, attr, "SATURDAY")) return Dynamic.initInt(SATURDAY);
    if (std.mem.eql(u8, attr, "SUNDAY")) return Dynamic.initInt(SUNDAY);
    if (std.mem.eql(u8, attr, "isleap")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return Dynamic.initBool(isleap(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "leapdays")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return Dynamic.initInt(leapdays(a[0], a[1])); } }.f } };
    if (std.mem.eql(u8, attr, "weekday")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 3) return error.TypeError; return Dynamic.initInt(weekday(a[0], a[1], a[2])); } }.f } };
    if (std.mem.eql(u8, attr, "monthrange")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return monthrange(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "timegm")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return Dynamic.initInt(timegm(a[0])); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
