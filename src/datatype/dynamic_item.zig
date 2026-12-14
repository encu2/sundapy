const std = @import("std");
const Dynamic = @import("dynamic.zig").Dynamic;
const arena = @import("arena.zig");

fn rangeLen(r: @import("sequence/range.zig").Range) u64 {
    if (r.step > 0) {
        if (r.start >= r.stop) return 0;
        const span: u64 = @as(u64, @bitCast(r.stop)) -% @as(u64, @bitCast(r.start));
        return (span - 1) / @as(u64, @intCast(r.step)) + 1;
    } else if (r.step < 0) {
        if (r.start <= r.stop) return 0;
        const span: u64 = @as(u64, @bitCast(r.start)) -% @as(u64, @bitCast(r.stop));
        return (span - 1) / @abs(r.step) + 1;
    }
    return 0;
}

inline fn isAllAscii(s: []const u8) bool {
    var i: usize = 0;
    while (i + 8 <= s.len) : (i += 8) {
        const w = std.mem.readInt(u64, s[i..][0..8], .little);
        if ((w & 0x8080_8080_8080_8080) != 0) return false;
    }
    while (i < s.len) : (i += 1) {
        if (s[i] >= 0x80) return false;
    }
    return true;
}

pub fn utf8CodepointLen(s: []const u8) usize {
    if (isAllAscii(s)) return s.len;
    var count: usize = 0;
    for (s) |b| {
        if ((b & 0xC0) != 0x80) count += 1;
    }
    return count;
}

fn utf8NthSlice(s: []const u8, cp_idx: usize) ?[]const u8 {
    if (isAllAscii(s)) {
        return if (cp_idx < s.len) s[cp_idx .. cp_idx + 1] else null;
    }
    var i: usize = 0;
    var cur: usize = 0;
    while (i < s.len) {
        const seq_len: usize = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        const end = @min(i + seq_len, s.len);
        if (cur == cp_idx) return s[i..end];
        cur += 1;
        i = end;
    }
    return null;
}

pub fn len(self: Dynamic) usize {
    return switch (self.value) {
        .zig_obj_type => |zo| blk: {
            if (zo.vtable.unary_op(zo.ptr, .len) catch null) |res| {
                const n = res.toInt();
                if (n < 0) break :blk 0;
                break :blk @intCast(n);
            }
            break :blk 0;
        },
        .str_type => |s| utf8CodepointLen(s),
        .bytes_type => |b| b.len,
        .bytearray_type => |ba| ba.list.items.len,
        .range_type => |r| std.math.cast(usize, rangeLen(r)) orelse std.math.maxInt(usize),
        .list_type => |l| l.items.items.len,
        .dict_type => |d| d.count(),
        .set_type => |s| s.items.items.len,
        .frozenset_type => |f| f.items.len,
        .tuple_type => |t| t.items.len,
        .py_obj_type => |p| if (p) |obj| @import("python_abi.zig").sundapyBridge.getLength(obj) else 0,
        .gpu_buffer_type => |g| @import("gpu_types.zig").bufferLen(g),
        else => 0,
    };
}

pub fn getItem(self: Dynamic, idx: usize) Dynamic {
    return switch (self.value) {
        .str_type => |s| .{ .value = .{ .str_type = utf8NthSlice(s, idx) orelse "" } },
        .bytes_type => |b| Dynamic.initInt(b[idx]),
        .bytearray_type => |ba| Dynamic.initInt(ba.list.items[idx]),
        .range_type => |r| .{ .value = .{ .i64_type = @intCast(@as(i128, r.start) + @as(i128, @intCast(idx)) * @as(i128, r.step)) } },
        .list_type => |l| l.items.items[idx],
        .tuple_type => |t| t.items[idx],
        .zig_obj_type => |zo| if (zo.vtable.get_item) |gi| (gi(zo.ptr, Dynamic.initInt(@intCast(idx))) catch .{ .value = .{ .none_type = {} } }) else .{ .value = .{ .none_type = {} } },
        .py_obj_type => |p| if (p) |obj| @import("python_abi.zig").sundapyBridge.getItem(obj, idx) else .{ .value = .{ .none_type = {} } },
        .gpu_buffer_type => |g| @import("gpu_types.zig").bufferGetItem(g, Dynamic.initInt(@intCast(idx))) catch .{ .value = .{ .none_type = {} } },
        else => .{ .value = .{ .none_type = {} } },
    };
}

pub fn getDynamicItem(self: Dynamic, index: Dynamic) !Dynamic {
    if (self.value == .dict_type) {
        if (self.value.dict_type.get(Dynamic.initStr("__getitem__"))) |gi| {
            if (gi.value == .func_type_slice) {
                const args = [_]Dynamic{ self, index };
                return gi.value.func_type_slice(arena.alloc, &args, null);
            }
        }
        if (self.value.dict_type.get(index)) |val| {
            return val;
        } else {
            return error.KeyError;
        }
    } else if (self.value == .list_type) {
        if (index.value != .i64_type) return error.TypeError;
        var idx = index.value.i64_type;
        if (idx < 0) idx = @as(i64, @intCast(self.value.list_type.items.items.len)) + idx;
        if (idx < 0 or idx >= self.value.list_type.items.items.len) return error.IndexError;
        return self.value.list_type.items.items[@intCast(idx)];
    } else if (self.value == .tuple_type) {
        if (index.value != .i64_type) return error.TypeError;
        var idx = index.value.i64_type;
        const t_len: i64 = @intCast(self.value.tuple_type.items.len);
        if (idx < 0) idx += t_len;
        if (idx < 0 or idx >= t_len) return error.IndexError;
        return self.value.tuple_type.items[@intCast(idx)];
    } else if (self.value == .range_type) {
        if (index.value != .i64_type) return error.TypeError;
        const r = self.value.range_type;
        const r_len = rangeLen(r);
        const raw_idx = index.value.i64_type;
        const uidx: u64 = if (raw_idx >= 0) blk: {
            const u: u64 = @intCast(raw_idx);
            if (u >= r_len) return error.IndexError;
            break :blk u;
        } else blk: {
            const a: u64 = @abs(raw_idx);
            if (a > r_len) return error.IndexError;
            break :blk r_len - a;
        };
        return Dynamic.initInt(@intCast(@as(i128, r.start) + @as(i128, @intCast(uidx)) * @as(i128, r.step)));
    } else if (self.value == .bytes_type) {
        if (index.value != .i64_type) return error.TypeError;
        const b = self.value.bytes_type;
        var idx = index.value.i64_type;
        const b_len: i64 = @intCast(b.len);
        if (idx < 0) idx += b_len;
        if (idx < 0 or idx >= b_len) return error.IndexError;
        return Dynamic.initInt(b[@intCast(idx)]);
    } else if (self.value == .bytearray_type) {
        if (index.value != .i64_type) return error.TypeError;
        const ba = self.value.bytearray_type;
        var idx = index.value.i64_type;
        const ba_len: i64 = @intCast(ba.list.items.len);
        if (idx < 0) idx += ba_len;
        if (idx < 0 or idx >= ba_len) return error.IndexError;
        return Dynamic.initInt(ba.list.items[@intCast(idx)]);
    } else if (self.value == .str_type) {
        if (index.value != .i64_type) return error.TypeError;
        const cp_len: i64 = @intCast(utf8CodepointLen(self.value.str_type));
        var idx = index.value.i64_type;
        if (idx < 0) idx += cp_len;
        if (idx < 0 or idx >= cp_len) return error.IndexError;
        const ch = utf8NthSlice(self.value.str_type, @intCast(idx)) orelse return error.IndexError;
        return Dynamic.initStr(ch);
    } else if (self.value == .zig_obj_type) {
        const zo = self.value.zig_obj_type;
        if (zo.vtable.get_item) |gi| return gi(zo.ptr, index);
        return error.TypeError;
    } else if (self.value == .py_obj_type) {
        if (self.value.py_obj_type) |obj| {
            return @import("python_abi.zig").sundapyBridge.getDynamicItem(obj, arena.alloc, index) catch return error.KeyError;
        }
    } else if (self.value == .gpu_buffer_type) {
        return @import("gpu_types.zig").bufferGetItem(self.value.gpu_buffer_type, index);
    } else if (self.isFunction()) {
        return @import("gpu_types.zig").createBoundKernel(self, index);
    }
    return error.TypeError;
}

pub fn setDynamicItem(self: Dynamic, index: Dynamic, value: Dynamic) !void {
    if (self.value == .dict_type) {
        if (self.value.dict_type.get(Dynamic.initStr("__setitem__"))) |si| {
            if (si.value == .func_type_slice) {
                const args = [_]Dynamic{ self, index, value };
                _ = try si.value.func_type_slice(arena.alloc, &args, null);
                return;
            }
        }
        try self.value.dict_type.put(index, value);
        return;
    } else if (self.value == .list_type) {
        if (index.value != .i64_type) return error.TypeError;
        var idx = index.value.i64_type;
        if (idx < 0) idx = @as(i64, @intCast(self.value.list_type.items.items.len)) + idx;
        if (idx < 0 or idx >= self.value.list_type.items.items.len) return error.IndexError;
        self.value.list_type.items.items[@intCast(idx)] = value;
        return;
    } else if (self.value == .bytearray_type) {
        if (index.value != .i64_type) return error.TypeError;
        var idx = index.value.i64_type;
        const items = self.value.bytearray_type.list.items;
        if (idx < 0) idx = @as(i64, @intCast(items.len)) + idx;
        if (idx < 0 or idx >= items.len) return error.IndexError;
        const v = value.toInt();
        if (v < 0 or v > 255) return error.ValueError;
        items[@intCast(idx)] = @intCast(v);
        return;
    } else if (self.value == .zig_obj_type) {
        const zo = self.value.zig_obj_type;
        if (zo.vtable.set_item) |si| return si(zo.ptr, index, value);
        return error.TypeError;
    } else if (self.value == .py_obj_type) {
        if (self.value.py_obj_type) |obj| {
            return @import("python_abi.zig").sundapyBridge.setDynamicItem(obj, index, value);
        }
    } else if (self.value == .gpu_buffer_type) {
        return @import("gpu_types.zig").bufferSetItem(self.value.gpu_buffer_type, index, value);
    }
    return error.TypeError;
}

pub fn delDynamicItem(self: anytype, index: Dynamic) !void {
    const is_ptr = comptime (@typeInfo(@TypeOf(self)) == .pointer);
    const self_val = if (is_ptr) self.* else self;
    if (self_val.value == .dict_type) {
        if (self_val.value.dict_type.get(Dynamic.initStr("__delitem__"))) |di| {
            if (di.value == .func_type_slice) {
                const args = [_]Dynamic{ self_val, index };
                _ = try di.value.func_type_slice(arena.alloc, &args, null);
                return;
            }
        }
        if (!self_val.value.dict_type.remove(index)) {
            return error.KeyError;
        }
        return;
    } else if (self_val.value == .list_type) {
        if (index.value != .i64_type) return error.TypeError;
        var idx = index.value.i64_type;
        const len_i64 = @as(i64, @intCast(self_val.value.list_type.items.items.len));
        if (idx < 0) idx += len_i64;
        if (idx < 0 or idx >= len_i64) return error.IndexError;
        var self_ptr = @constCast(if (is_ptr) self else &self);
        _ = self_ptr.value.list_type.items.orderedRemove(@intCast(idx));
        return;
    } else if (self_val.value == .zig_obj_type) {
        const zo = self_val.value.zig_obj_type;
        if (zo.vtable.del_item) |di| return di(zo.ptr, index);
        return error.TypeError;
    } else if (self_val.value == .py_obj_type) {
        if (self_val.value.py_obj_type) |obj| {
            return @import("python_abi.zig").sundapyBridge.delDynamicItem(obj, index);
        }
    }
    return error.TypeError;
}


pub const getDynamicSlice = @import("dynamic_items.zig").getDynamicSlice;
pub const setDynamicSlice = @import("dynamic_items.zig").setDynamicSlice;

