const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;
const sequence = @import("../sequence.zig");
const mapping = @import("../mapping.zig");
const buffer_mod = @import("buffer.zig");

fn fillBytesFromArg(alloc: std.mem.Allocator, arg: Dynamic) !std.ArrayList(u8) {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(alloc);
    if (arg.isNone()) return out;
    if (buffer_mod.extractRawBytes(arg)) |raw| {
        try out.appendSlice(alloc, raw);
        return out;
    }
    switch (arg.value) {
        .i64_type => |n| {
            if (n < 0) return error.ValueError;
            const cnt: usize = @intCast(n);
            try out.appendNTimes(alloc, 0, cnt);
            return out;
        },
        .list_type, .tuple_type, .range_type, .set_type, .frozenset_type, .zig_obj_type, .dict_type => {
            var elems = std.ArrayList(Dynamic).empty;
            defer elems.deinit(alloc);
            try appendIterable(alloc, &elems, arg);
            try out.ensureTotalCapacity(alloc, elems.items.len);
            for (elems.items) |it| {
                const iv = it.toInt();
                if (iv < 0 or iv > 255) return error.ValueError;
                try out.append(alloc, @intCast(iv));
            }
            return out;
        },
        else => return error.TypeError,
    }
}

pub fn builtin_bytearray(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
    const list = fillBytesFromArg(alloc, arg) catch return Dynamic{ .value = .{ .bytearray_type = .{ .list = .empty, .allocator = alloc } } };
    return Dynamic{ .value = .{ .bytearray_type = .{ .list = list, .allocator = alloc } } };
}

pub fn builtin_bytes(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
    var list = fillBytesFromArg(alloc, arg) catch return Dynamic{ .value = .{ .bytes_type = "" } };
    const slice = list.toOwnedSlice(alloc) catch {
        list.deinit(alloc);
        return Dynamic{ .value = .{ .bytes_type = "" } };
    };
    return Dynamic{ .value = .{ .bytes_type = slice } };
}

pub fn builtin_dict(alloc: std.mem.Allocator, arg: Dynamic) !Dynamic {
    const d = try mapping.Dict.init(alloc);
    if (arg.value != .none_type) {
        if (arg.value == .dict_type) {
            arg.value.dict_type.lock();
            defer arg.value.dict_type.unlock();
            var it = arg.value.dict_type.map.iterator();
            while (it.next()) |entry| {
                try d.put(entry.value_ptr.key, entry.value_ptr.value);
            }
        } else if (arg.value == .list_type or arg.value == .tuple_type) {
            const length = arg.len();
            var i: usize = 0;
            while (i < length) : (i += 1) {
                const pair = arg.getItem(i);
                if (pair.len() >= 2) {
                    const k = pair.getItem(0);
                    const v = pair.getItem(1);
                    try d.put(k, v);
                }
            }
        } else {
            return error.TypeError;
        }
    }
    return Dynamic{ .value = .{ .dict_type = d } };
}

pub fn builtin_frozenset(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
    var s = @import("../set.zig").Set.init(alloc);
    defer s.deinit();
    if (!arg.isNone()) {
        var tmp = std.ArrayList(Dynamic).empty;
        defer tmp.deinit(alloc);
        appendIterable(alloc, &tmp, arg) catch return Dynamic{ .value = .{ .frozenset_type = .{ .items = &.{}, .allocator = alloc } } };
        for (tmp.items) |item| {
            s.add(alloc, item) catch break;
        }
    }
    const items = alloc.dupe(Dynamic, s.items.items) catch return Dynamic{ .value = .{ .frozenset_type = .{ .items = &.{}, .allocator = alloc } } };
    return Dynamic{ .value = .{ .frozenset_type = .{ .items = items, .allocator = alloc } } };
}

pub fn appendIterable(alloc: std.mem.Allocator, out: *std.ArrayList(Dynamic), raw: Dynamic) anyerror!void {
    switch (raw.value) {
        .list_type => |l| try out.appendSlice(alloc, l.items.items),
        .tuple_type => |t| try out.appendSlice(alloc, t.items),
        .set_type => |s| try out.appendSlice(alloc, s.items.items),
        .frozenset_type => |fs| try out.appendSlice(alloc, fs.items),
        .range_type => |r| {
            if (r.step == 0) return error.ValueError;
            var cur = r.start;
            var guard: usize = 0;
            while ((r.step > 0 and cur < r.stop) or (r.step < 0 and cur > r.stop)) {
                if (guard >= 16_777_216) return error.MemoryError;
                try out.append(alloc, Dynamic.initInt(cur));
                cur = std.math.add(i64, cur, r.step) catch break;
                guard += 1;
            }
        },
        .dict_type => |d| {
            if (d.get(Dynamic.initStr("__next__"))) |nx| {
                var guard: usize = 0;
                while (guard < 16_777_216) : (guard += 1) {
                    const item = nx.builtin_call(alloc, &.{raw}, null) catch |err| switch (err) {
                        error.StopIteration => break,
                        else => return err,
                    };
                    try out.append(alloc, item);
                }
                return;
            }
            if (d.get(Dynamic.initStr("__iter__"))) |it_fn| {
                const it_obj = try it_fn.builtin_call(alloc, &.{raw}, null);
                return appendIterable(alloc, out, it_obj);
            }
            d.lock();
            defer d.unlock();
            var it = d.map.iterator();
            while (it.next()) |entry| {
                try out.append(alloc, entry.value_ptr.key);
            }
        },
        .str_type, .bytes_type, .bytearray_type, .py_obj_type => {
            const length = raw.len();
            var i: usize = 0;
            while (i < length) : (i += 1) {
                try out.append(alloc, raw.getItem(i));
            }
        },
        .zig_obj_type => {
            const zig_obj = @import("zig_obj.zig");
            const iter_obj = zig_obj.tryUnaryOp(raw, .iter) orelse raw;
            if (iter_obj.value != .zig_obj_type) return appendIterable(alloc, out, iter_obj);
            var guard: usize = 0;
            while (guard < 16_777_216) : (guard += 1) {
                const next_fn = iter_obj.value.zig_obj_type.vtable.unary_op;
                const item = next_fn(iter_obj.value.zig_obj_type.ptr, .next) catch |err| switch (err) {
                    error.StopIteration => break,
                    else => return err,
                } orelse break;
                try out.append(alloc, item);
            }
        },
        else => return error.TypeError,
    }
}

pub fn builtin_list(alloc: std.mem.Allocator, arg: Dynamic) !Dynamic {
    var l = try sequence.List.tryInit(alloc);
    errdefer l.deinit();
    if (arg.value != .none_type) {
        try appendIterable(alloc, l.items, arg);
    }
    return Dynamic{ .value = .{ .list_type = l } };
}
pub fn builtin_set(alloc: std.mem.Allocator, arg: Dynamic) !Dynamic {
    var s = @import("../set.zig").Set.init(alloc);
    errdefer s.deinit();
    if (arg.value != .none_type) {
        var tmp = std.ArrayList(Dynamic).empty;
        defer tmp.deinit(alloc);
        try appendIterable(alloc, &tmp, arg);
        for (tmp.items) |item| {
            try s.add(alloc, item);
        }
    }
    return Dynamic{ .value = .{ .set_type = s } };
}
pub fn builtin_tuple(alloc: std.mem.Allocator, arg: Dynamic) !Dynamic {
    var tmp = std.ArrayList(Dynamic).empty;
    defer tmp.deinit(alloc);
    if (arg.value != .none_type) {
        try appendIterable(alloc, &tmp, arg);
    }

    const t = try sequence.Tuple.init(alloc, tmp.items);
    return Dynamic{ .value = .{ .tuple_type = t } };
}
