const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub fn abs(val: anytype) Dynamic {
    const d = Dynamic.fromAny(val);
    return switch (d.value) {
        .i64_type => |v| Dynamic.initInt(@intCast(@abs(v))),
        .float_type => |v| Dynamic.initFloat(@abs(v)),
        else => d,
    };
}

pub fn all(iterable: anytype) bool {
    const d = Dynamic.fromAny(iterable);
    const count = d.len();
    var i: usize = 0;
    while (i < count) : (i += 1) {
        if (!d.getItem(i).toBool()) return false;
    }
    return true;
}

pub fn any(iterable: anytype) bool {
    const d = Dynamic.fromAny(iterable);
    const count = d.len();
    var i: usize = 0;
    while (i < count) : (i += 1) {
        if (d.getItem(i).toBool()) return true;
    }
    return false;
}

pub fn len(val: anytype) i64 {
    const d = Dynamic.fromAny(val);
    return @intCast(d.len());
}

pub fn min(a: anytype, b: anytype) Dynamic {
    const da = Dynamic.fromAny(a);
    const db = Dynamic.fromAny(b);
    if (da.value == .i64_type and db.value == .i64_type) {
        return Dynamic.initInt(@min(da.value.i64_type, db.value.i64_type));
    }
    if (da.value == .float_type and db.value == .float_type) {
        return Dynamic.initFloat(@min(da.value.float_type, db.value.float_type));
    }
    return da;
}

pub fn max(a: anytype, b: anytype) Dynamic {
    const da = Dynamic.fromAny(a);
    const db = Dynamic.fromAny(b);
    if (da.value == .i64_type and db.value == .i64_type) {
        return Dynamic.initInt(@max(da.value.i64_type, db.value.i64_type));
    }
    if (da.value == .float_type and db.value == .float_type) {
        return Dynamic.initFloat(@max(da.value.float_type, db.value.float_type));
    }
    return da;
}

pub fn sum(iterable: anytype) Dynamic {
    const d = Dynamic.fromAny(iterable);
    const count = d.len();
    var s_int: i64 = 0;
    var s_float: f64 = 0.0;
    var is_flt = false;
    var i: usize = 0;
    while (i < count) : (i += 1) {
        const item = d.getItem(i);
        if (item.value == .float_type) {
            is_flt = true;
            s_float += item.value.float_type;
        } else if (item.value == .i64_type) {
            if (is_flt) s_float += @floatFromInt(item.value.i64_type) else s_int += item.value.i64_type;
        }
    }
    if (is_flt) return Dynamic.initFloat(s_float + @as(f64, @floatFromInt(s_int)));
    return Dynamic.initInt(s_int);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "abs")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return abs(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "all")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(all(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "any")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(any(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "len")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(len(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "sum")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return sum(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
