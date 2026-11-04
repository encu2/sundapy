const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub fn count(start_arg: anytype, step_arg: anytype) Dynamic {
    _ = start_arg; _ = step_arg;
    return Dynamic.initStr("itertools.count");
}

pub fn cycle(iterable: anytype) Dynamic {
    return Dynamic.fromAny(iterable);
}

pub fn repeat(elem: anytype, times: anytype) Dynamic {
    const d_elem = Dynamic.fromAny(elem);
    const d_times = Dynamic.fromAny(times);
    const count_num: usize = if (d_times.value == .i64_type) @intCast(@max(0, d_times.value.i64_type)) else 1;
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    var i: usize = 0;
    while (i < count_num) : (i += 1) {
        list.append(alloc, d_elem) catch unreachable;
    }
    return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
}

pub fn chain(a0: anytype, a1: anytype, a2: anytype, a3: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    const items = [_]Dynamic{ Dynamic.fromAny(a0), Dynamic.fromAny(a1), Dynamic.fromAny(a2), Dynamic.fromAny(a3) };
    for (items) |sub| {
        if (sub.isNone()) continue;
        const sub_len = sub.len();
        var j: usize = 0;
        while (j < sub_len) : (j += 1) {
            list.append(alloc, sub.getItem(j)) catch unreachable;
        }
    }
    return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
}

pub fn islice(iterable: anytype, a1: anytype, a2: anytype, a3: anytype) Dynamic {
    const it = Dynamic.fromAny(iterable);
    const d1 = Dynamic.fromAny(a1);
    const d2 = Dynamic.fromAny(a2);
    const d3 = Dynamic.fromAny(a3);
    const it_len = it.len();
    var start: usize = 0;
    var stop: usize = it_len;
    var step: usize = 1;
    if (d2.isNone()) {
        if (d1.value == .i64_type) {
            stop = @min(it_len, @as(usize, @intCast(@max(0, d1.value.i64_type))));
        }
    } else {
        if (d1.value == .i64_type) start = @min(it_len, @as(usize, @intCast(@max(0, d1.value.i64_type))));
        if (d2.value == .i64_type) stop = @min(it_len, @as(usize, @intCast(@max(0, d2.value.i64_type))));
        if (d3.value == .i64_type and d3.value.i64_type > 0) step = @as(usize, @intCast(d3.value.i64_type));
    }
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    var idx = start;
    while (idx < stop) : (idx += step) {
        list.append(alloc, it.getItem(idx)) catch unreachable;
    }
    return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
}

pub fn product(a: anytype, b: anytype) Dynamic {
    const da = Dynamic.fromAny(a);
    const db = Dynamic.fromAny(b);
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    const na = da.len();
    const nb = db.len();
    var i: usize = 0;
    while (i < na) : (i += 1) {
        var j: usize = 0;
        while (j < nb) : (j += 1) {
            list.append(alloc, Dynamic.initTuple(alloc, &[_]Dynamic{ da.getItem(i), db.getItem(j) })) catch unreachable;
        }
    }
    return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "count")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return count(if (a.len > 0) a[0] else Dynamic.initInt(0), if (a.len > 1) a[1] else Dynamic.initInt(1)); } }.f } };
    if (std.mem.eql(u8, attr, "cycle")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return cycle(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "repeat")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return repeat(a[0], if (a.len > 1) a[1] else Dynamic.initInt(1)); } }.f } };
    if (std.mem.eql(u8, attr, "chain")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        var list = std.ArrayList(Dynamic).empty;
        for (a) |sub| {
            const sub_len = sub.len();
            var j: usize = 0;
            while (j < sub_len) : (j += 1) {
                try list.append(alloc, sub.getItem(j));
            }
        }
        return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
    } }.f } };
    if (std.mem.eql(u8, attr, "islice")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return islice(a[0], if (a.len > 1) a[1] else Dynamic.initNone(), if (a.len > 2) a[2] else Dynamic.initNone(), if (a.len > 3) a[3] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "product")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return product(a[0], a[1]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
