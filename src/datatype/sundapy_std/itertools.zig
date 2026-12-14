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
    const count_num: usize = if (d_times.value == .i64_type) (std.math.cast(usize, @max(0, d_times.value.i64_type)) orelse std.math.maxInt(usize)) else 1;
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    var i: usize = 0;
    while (i < count_num) : (i += 1) {
        list.append(alloc, d_elem) catch break;
    }
    return Dynamic.initList(list);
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
            list.append(alloc, sub.getItem(j)) catch break;
        }
    }
    return Dynamic.initList(list);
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
    const max_u: u64 = std.math.maxInt(usize);
    if (d2.isNone()) {
        if (d1.value == .i64_type) {
            stop = @min(it_len, @as(usize, @intCast(@min(max_u, @as(u64, @intCast(@max(0, d1.value.i64_type)))))));
        }
    } else {
        if (d1.value == .i64_type) start = @min(it_len, @as(usize, @intCast(@min(max_u, @as(u64, @intCast(@max(0, d1.value.i64_type)))))));
        if (d2.value == .i64_type) stop = @min(it_len, @as(usize, @intCast(@min(max_u, @as(u64, @intCast(@max(0, d2.value.i64_type)))))));
        if (d3.value == .i64_type and d3.value.i64_type > 0) step = @as(usize, @intCast(@min(max_u, @as(u64, @intCast(d3.value.i64_type)))));
    }
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    var idx = start;
    while (idx < stop) {
        list.append(alloc, it.getItem(idx)) catch break;
        idx = std.math.add(usize, idx, step) catch break;
    }
    return Dynamic.initList(list);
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
            list.append(alloc, Dynamic.initTuple(alloc, &[_]Dynamic{ da.getItem(i), db.getItem(j) })) catch return Dynamic.initList(list);
        }
    }
    return Dynamic.initList(list);
}

pub fn pairwise(iterable: anytype) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    const appendIter = @import("datatype/dynamic/builtins_iter.zig").appendIterable;
    var src = std.ArrayList(Dynamic).empty;
    defer src.deinit(alloc);
    try appendIter(alloc, &src, Dynamic.fromAny(iterable));
    var out = std.ArrayList(Dynamic).empty;
    if (src.items.len >= 2) {
        var i: usize = 0;
        while (i + 1 < src.items.len) : (i += 1) {
            try out.append(alloc, Dynamic.initTuple(alloc, &[_]Dynamic{ src.items[i], src.items[i + 1] }));
        }
    }
    return Dynamic.initList(out);
}

pub fn batched_strict(iterable: anytype, n_arg: anytype, strict_arg: anytype) anyerror!Dynamic {
    const dn = Dynamic.fromAny(n_arg);
    const n_i64: i64 = switch (dn.value) {
        .i64_type => |v| v,
        .i32_type => |v| v,
        .i16_type => |v| v,
        .i8_type => |v| v,
        .u8_type => |v| v,
        .u16_type => |v| v,
        .u32_type => |v| v,
        .bool_type => |b| if (b) 1 else 0,
        else => return error.TypeError,
    };
    if (n_i64 < 1) return error.ValueError;
    const chunk_sz = std.math.cast(usize, n_i64) orelse return error.OverflowError;
    const strict = Dynamic.fromAny(strict_arg).toBool();

    const alloc = std.heap.c_allocator;
    const appendIter = @import("datatype/dynamic/builtins_iter.zig").appendIterable;
    var src = std.ArrayList(Dynamic).empty;
    defer src.deinit(alloc);
    try appendIter(alloc, &src, Dynamic.fromAny(iterable));

    var out = std.ArrayList(Dynamic).empty;
    errdefer out.deinit(alloc);
    var i: usize = 0;
    while (i < src.items.len) {
        const end = @min(i + chunk_sz, src.items.len);
        const chunk = src.items[i..end];
        if (strict and chunk.len < chunk_sz) return error.ValueError;
        try out.append(alloc, Dynamic.initTuple(alloc, chunk));
        i = end;
    }
    return Dynamic.initList(out);
}

pub fn batched(iterable: anytype, n_arg: anytype) anyerror!Dynamic {
    return batched_strict(iterable, n_arg, false);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "count")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return count(if (a.len > 0) a[0] else Dynamic.initInt(0), if (a.len > 1) a[1] else Dynamic.initInt(1)); } }.f } };
    if (std.mem.eql(u8, attr, "cycle")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return cycle(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "repeat")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return repeat(a[0], if (a.len > 1) a[1] else Dynamic.initInt(1)); } }.f } };
    if (std.mem.eql(u8, attr, "chain")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        var list = std.ArrayList(Dynamic).empty;
        for (a) |sub| {
            const sub_len = sub.len();
            var j: usize = 0;
            while (j < sub_len) : (j += 1) {
                try list.append(alloc, sub.getItem(j));
            }
        }
        return Dynamic.initList(list);
    } }.f } };
    if (std.mem.eql(u8, attr, "islice")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return islice(a[0], if (a.len > 1) a[1] else Dynamic.initNone(), if (a.len > 2) a[2] else Dynamic.initNone(), if (a.len > 3) a[3] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "product")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return product(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "pairwise")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return pairwise(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "batched")) return Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
            if (a.len < 2) return error.TypeError;
            var strict = if (a.len > 2) a[2] else Dynamic.initBool(false);
            if (kw) |k| if (k.value == .dict_type) {
                if (k.value.dict_type.get(Dynamic.initStr("strict"))) |v| strict = v;
            };
            return batched_strict(a[0], a[1], strict);
        }
    }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
