const std = @import("std");
const dynamic = @import("dynamic.zig");
const Dynamic = dynamic.Dynamic;
const arena = @import("arena.zig");

pub fn getDynamicItem(self: Dynamic, index: Dynamic) !Dynamic {
    return @import("dynamic_item.zig").getDynamicItem(self, index);
}

const SliceIndices = struct {
    start: i64,
    stop: i64,
    step: i64,
};

fn sliceIndexOpt(d: Dynamic) ?i64 {
    return switch (d.value) {
        .i64_type => |v| v,
        .bool_type => |v| if (v) 1 else 0,
        else => null,
    };
}

fn adjustSliceIndices(length: usize, start: Dynamic, stop: Dynamic, step: Dynamic) !SliceIndices {
    const len_i64: i64 = @intCast(length);
    const step_val: i64 = sliceIndexOpt(step) orelse 1;
    if (step_val == 0) return error.ValueError;
    const opt_start = sliceIndexOpt(start);
    const opt_stop = sliceIndexOpt(stop);
    var start_val: i64 = 0;
    var stop_val: i64 = 0;
    if (step_val > 0) {
        start_val = opt_start orelse 0;
        stop_val = opt_stop orelse len_i64;
        if (start_val < 0) start_val += len_i64;
        if (start_val < 0) start_val = 0;
        if (start_val > len_i64) start_val = len_i64;
        if (stop_val < 0) stop_val += len_i64;
        if (stop_val < 0) stop_val = 0;
        if (stop_val > len_i64) stop_val = len_i64;
    } else {
        start_val = opt_start orelse (len_i64 - 1);
        stop_val = opt_stop orelse -1;
        if (start_val < 0) start_val += len_i64;
        if (start_val < -1) start_val = -1;
        if (start_val >= len_i64) start_val = len_i64 - 1;
        if (opt_stop != null) {
            if (stop_val < 0) stop_val += len_i64;
            if (stop_val < -1) stop_val = -1;
            if (stop_val >= len_i64) stop_val = len_i64 - 1;
        } else {
            stop_val = -1;
        }
    }
    return .{ .start = start_val, .stop = stop_val, .step = step_val };
}

fn collectSliceElems(comptime E: type, alloc: std.mem.Allocator, src: []const E, indices: SliceIndices) ![]E {
    var out = std.ArrayList(E).empty;
    errdefer out.deinit(alloc);
    var i = indices.start;
    if (indices.step > 0) {
        while (i < indices.stop) : (i += indices.step) try out.append(alloc, src[@intCast(i)]);
    } else {
        while (i > indices.stop) : (i += indices.step) try out.append(alloc, src[@intCast(i)]);
    }
    return try out.toOwnedSlice(alloc);
}

pub fn getDynamicSlice(self: Dynamic, start: Dynamic, stop: Dynamic, step: Dynamic) !Dynamic {
    if (self.value == .py_obj_type) {
        if (self.value.py_obj_type) |obj| return @import("python_abi.zig").sundapyBridge.getDynamicSlice(obj, start, stop, step);
        return error.TypeError;
    }
    if (self.value == .zig_obj_type) {
        const zo = self.value.zig_obj_type;
        if (zo.vtable.get_slice) |gs| return gs(zo.ptr, start, stop, step);
        return error.TypeError;
    }
    const alloc = arena.alloc;
    return switch (self.value) {
        .str_type => |s| blk: {
            const cp_len = @import("dynamic_item.zig").utf8CodepointLen(s);
            if (cp_len == s.len) {
                const idx = try adjustSliceIndices(s.len, start, stop, step);
                if (idx.step == 1) {
                    if (idx.start >= idx.stop) break :blk Dynamic.initStr("");
                    break :blk Dynamic.initStr(s[@intCast(idx.start)..@intCast(idx.stop)]);
                }
                break :blk Dynamic.initStr(try collectSliceElems(u8, alloc, s, idx));
            }
            const idx = try adjustSliceIndices(cp_len, start, stop, step);
            var offsets = try alloc.alloc(usize, cp_len + 1);
            defer alloc.free(offsets);
            var pos: usize = 0;
            var ci: usize = 0;
            while (pos < s.len and ci < cp_len) : (ci += 1) {
                offsets[ci] = pos;
                const sl: usize = std.unicode.utf8ByteSequenceLength(s[pos]) catch 1;
                pos = @min(pos + sl, s.len);
            }
            offsets[ci] = s.len;
            if (idx.step == 1) {
                if (idx.start >= idx.stop) break :blk Dynamic.initStr("");
                break :blk Dynamic.initStr(s[offsets[@intCast(idx.start)]..offsets[@intCast(idx.stop)]]);
            }
            var out = std.ArrayList(u8).empty;
            errdefer out.deinit(alloc);
            var cur = idx.start;
            while ((idx.step > 0 and cur < idx.stop) or (idx.step < 0 and cur > idx.stop)) : (cur += idx.step) {
                const uc: usize = @intCast(cur);
                try out.appendSlice(alloc, s[offsets[uc]..offsets[uc + 1]]);
            }
            break :blk Dynamic.initStr(try out.toOwnedSlice(alloc));
        },
        .bytes_type => |b| blk: {
            const idx = try adjustSliceIndices(b.len, start, stop, step);
            if (idx.step == 1) {
                if (idx.start >= idx.stop) break :blk Dynamic{ .value = .{ .bytes_type = "" } };
                break :blk Dynamic{ .value = .{ .bytes_type = b[@intCast(idx.start)..@intCast(idx.stop)] } };
            }
            break :blk Dynamic{ .value = .{ .bytes_type = try collectSliceElems(u8, alloc, b, idx) } };
        },
        .bytearray_type => |ba| blk: {
            const idx = try adjustSliceIndices(ba.list.items.len, start, stop, step);
            const elems = try collectSliceElems(u8, alloc, ba.list.items, idx);
            break :blk Dynamic{ .value = .{ .bytearray_type = .{ .list = std.ArrayList(u8).fromOwnedSlice(elems), .allocator = alloc } } };
        },
        .list_type => |l| blk: {
            const idx = try adjustSliceIndices(l.items.items.len, start, stop, step);
            const elems = try collectSliceElems(Dynamic, alloc, l.items.items, idx);
            break :blk try Dynamic.tryInitListFrom(alloc, std.ArrayList(Dynamic).fromOwnedSlice(elems));
        },
        .tuple_type => |t| blk: {
            const idx = try adjustSliceIndices(t.items.len, start, stop, step);
            const elems = try collectSliceElems(Dynamic, alloc, t.items, idx);
            break :blk Dynamic{ .value = .{ .tuple_type = .{ .items = elems, .allocator = alloc } } };
        },
        else => error.TypeError,
    };
}

pub fn setDynamicSlice(self: anytype, start: Dynamic, stop: Dynamic, step: Dynamic, value: Dynamic) !void {
    const is_ptr = comptime (@typeInfo(@TypeOf(self)) == .pointer);
    const self_val = if (is_ptr) self.* else self;
    if (self_val.value == .py_obj_type) {
        if (self_val.value.py_obj_type) |obj| return @import("python_abi.zig").sundapyBridge.setDynamicSlice(obj, start, stop, step, value);
        return error.TypeError;
    }
    if (self_val.value == .zig_obj_type) {
        const zo = self_val.value.zig_obj_type;
        if (zo.vtable.set_slice) |ss| return ss(zo.ptr, start, stop, step, value);
        return error.TypeError;
    }
    const alloc = arena.alloc;
    if (self_val.value == .bytearray_type) {
        const raw = @import("dynamic/buffer.zig").extractRawBytes(value) orelse return error.TypeError;
        var self_ptr = @constCast(if (is_ptr) self else &self);
        const ba_alloc = self_ptr.value.bytearray_type.activeAlloc(alloc);
        const indices = try adjustSliceIndices(self_ptr.value.bytearray_type.list.items.len, start, stop, step);
        if (indices.step != 1) return error.ValueError;
        const ustart: usize = @intCast(@max(0, indices.start));
        const ustop: usize = @intCast(@max(0, indices.stop));
        try self_ptr.value.bytearray_type.list.replaceRange(ba_alloc, ustart, if (ustop >= ustart) ustop - ustart else 0, raw);
        return;
    }
    if (self_val.value != .list_type) return error.TypeError;
    const indices = try adjustSliceIndices(self_val.value.list_type.items.items.len, start, stop, step);
    var vals = std.ArrayList(Dynamic).empty;
    defer vals.deinit(alloc);
    if (value.value == .list_type) {
        try vals.appendSlice(alloc, value.value.list_type.items.items);
    } else if (value.value == .tuple_type) {
        try vals.appendSlice(alloc, value.value.tuple_type.items);
    } else {
        var i: usize = 0;
        const val_len = value.len();
        while (i < val_len) : (i += 1) try vals.append(alloc, value.getItem(i));
    }
    var self_ptr = @constCast(if (is_ptr) self else &self);
    const list_alloc = self_ptr.value.list_type.activeAlloc(alloc);
    if (indices.step == 1) {
        const ustart: usize = @intCast(@max(0, indices.start));
        const ustop: usize = @intCast(@max(0, indices.stop));
        try self_ptr.value.list_type.items.replaceRange(list_alloc, ustart, if (ustop >= ustart) ustop - ustart else 0, vals.items);
        return;
    }
    var count: usize = 0;
    var idx = indices.start;
    while (if (indices.step > 0) idx < indices.stop else idx > indices.stop) : (idx += indices.step) count += 1;
    if (vals.items.len != count) return error.ValueError;
    idx = indices.start;
    var v_idx: usize = 0;
    while (if (indices.step > 0) idx < indices.stop else idx > indices.stop) : (idx += indices.step) {
        self_ptr.value.list_type.items.items[@intCast(idx)] = vals.items[v_idx];
        v_idx += 1;
    }
}

pub fn setDynamicItem(self: Dynamic, index: Dynamic, value: Dynamic) !void {
    return @import("dynamic_item.zig").setDynamicItem(self, index, value);
}
pub fn delDynamicItem(self: anytype, index: Dynamic) !void {
    return @import("dynamic_item.zig").delDynamicItem(self, index);
}
pub fn dict_delete(self: anytype, key: Dynamic) !void {
    return @import("dynamic_item.zig").delDynamicItem(self, key);
}
pub fn list_delete(self: anytype, idx: Dynamic) !void {
    return @import("dynamic_item.zig").delDynamicItem(self, idx);
}
pub inline fn trySetSubscript(self: Dynamic, key: anytype, val: anytype) !void {
    const k = if (@TypeOf(key) == Dynamic) key else Dynamic.fromAny(key);
    const v = if (@TypeOf(val) == Dynamic) val else Dynamic.fromAny(val);
    try @import("dynamic_item.zig").setDynamicItem(self, k, v);
}
pub inline fn setSubscript(self: Dynamic, key: anytype, val: anytype) void {
    _ = trySetSubscript(self, key, val) catch return;
}
pub inline fn getSubscript(self: Dynamic, key: anytype) Dynamic {
    const k = if (@TypeOf(key) == Dynamic) key else Dynamic.fromAny(key);
    return self.getDynamicItem(k) catch Dynamic.initNone();
}
pub inline fn dictSet(self: Dynamic, key: Dynamic, val: Dynamic) !void {
    return @import("dynamic_item.zig").setDynamicItem(self, key, val);
}
pub inline fn dictGet(self: Dynamic, key: Dynamic) !?Dynamic {
    if (self.value == .dict_type) {
        return self.value.dict_type.get(key);
    }
    return null;
}
