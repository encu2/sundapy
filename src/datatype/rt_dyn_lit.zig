const std = @import("std");
const arena = @import("arena.zig");
const dynamic = @import("dynamic.zig");
const Dynamic = dynamic.Dynamic;
const zig_obj = @import("dynamic/zig_obj.zig");

// ============================================================================
// SundaPy Dynamic-Mode Literal Constructors & Iterator Helper
// Keeps transpiled dynamic `.zig` modules 1:1 readable with Python source.
// ============================================================================

pub inline fn _sundapy_list(items: anytype) anyerror!Dynamic {
    var lst: std.ArrayList(Dynamic) = .empty;
    errdefer lst.deinit(arena.alloc);
    if (comptime items.len > 0) try lst.ensureTotalCapacity(arena.alloc, items.len);
    inline for (items) |it| {
        try lst.append(arena.alloc, try zig_obj.tryFromAny(it));
    }
    return Dynamic.tryInitListFrom(arena.alloc, lst);
}

pub inline fn _sundapy_tuple(items: anytype) anyerror!Dynamic {
    const buf = try arena.alloc.alloc(Dynamic, items.len);
    errdefer arena.alloc.free(buf);
    inline for (items, 0..) |it, i| {
        buf[i] = try zig_obj.tryFromAny(it);
    }
    return .{ .value = .{ .tuple_type = .{ .items = buf, .allocator = arena.alloc } } };
}

pub inline fn _sundapy_dict(entries: anytype) anyerror!Dynamic {
    var d = try dynamic.mapping.Dict.init(arena.alloc);
    errdefer d.deinit();
    inline for (entries) |kv| {
        try d.put(try zig_obj.tryFromAny(kv[0]), try zig_obj.tryFromAny(kv[1]));
    }
    return .{ .value = .{ .dict_type = d } };
}

pub inline fn _sundapy_set(items: anytype) anyerror!Dynamic {
    var s = dynamic.set_type.Set.init(arena.alloc);
    errdefer s.deinit();
    inline for (items) |it| {
        try s.add(arena.alloc, try zig_obj.tryFromAny(it));
    }
    return .{ .value = .{ .set_type = s } };
}

inline fn rangeInt(v: anytype) i64 {
    const T = @TypeOf(v);
    if (comptime T == Dynamic) return v.asInt();
    if (comptime T == comptime_int or @typeInfo(T) == .int) return @intCast(v);
    return Dynamic.fromAny(v).asInt();
}

pub inline fn _sundapy_range(args: anytype) if (args.len == 3) anyerror!Dynamic else Dynamic {
    if (comptime args.len == 1) {
        return .{ .value = .{ .range_type = .{ .start = 0, .stop = rangeInt(args[0]), .step = 1 } } };
    } else if (comptime args.len == 2) {
        return .{ .value = .{ .range_type = .{ .start = rangeInt(args[0]), .stop = rangeInt(args[1]), .step = 1 } } };
    } else {
        const step = rangeInt(args[2]);
        if (step == 0) return error.ValueError;
        return .{ .value = .{ .range_type = .{ .start = rangeInt(args[0]), .stop = rangeInt(args[1]), .step = step } } };
    }
}

pub const _SundapyIter = struct {
    obj: Dynamic,
    dyn_it: Dynamic,
    idx: usize = 0,
    is_seq: bool,
    err: ?anyerror = null,

    pub inline fn next(self: *@This()) anyerror!?Dynamic {
        if (self.err) |e| {
            self.err = null;
            return e;
        }
        if (self.is_seq) {
            if (self.idx >= self.obj.len()) return null;
            const item = self.obj.getItem(self.idx);
            self.idx += 1;
            return item;
        }
        return Dynamic.builtin_next_try(arena.alloc, &[_]Dynamic{self.dyn_it}) catch |e|
            if (e == error.StopIteration) null else return e;
    }
};

pub inline fn _sundapy_iter(src: anytype) _SundapyIter {
    const T = @TypeOf(src);
    const obj: Dynamic = if (comptime T == Dynamic) src else Dynamic.fromAny(src);
    var err: ?anyerror = null;
    const is_seq = switch (obj.value) {
        .list_type, .tuple_type, .str_type, .bytes_type, .bytearray_type, .gpu_buffer_type => true,
        .range_type => |r| blk: {
            if (r.step == 0) err = error.ValueError;
            break :blk true;
        },
        .dict_type, .set_type, .frozenset_type, .zig_obj_type, .py_obj_type => false,
        else => blk: {
            err = error.TypeError;
            break :blk false;
        },
    };
    return .{
        .obj = obj,
        .dyn_it = if (is_seq or err != null) Dynamic.initNone() else Dynamic.builtin_iter(arena.alloc, &[_]Dynamic{obj}),
        .is_seq = is_seq,
        .err = err,
    };
}
