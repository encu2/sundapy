const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;
const arena = @import("../arena.zig");

fn safeFloatToI64(f: f64) ?i64 {
    if (std.math.isNan(f) or std.math.isInf(f) or f < -9223372036854775808.0 or f >= 9223372036854775808.0) return null;
    return @intFromFloat(f);
}

pub fn builtin_int(self: Dynamic) Dynamic {
    switch (self.value) {
        .i64_type, .i128_type, .u128_type, .wide_int_type => return self,
        .i32_type => |v| return Dynamic.initInt(v),
        .i16_type => |v| return Dynamic.initInt(v),
        .i8_type => |v| return Dynamic.initInt(v),
        .u64_type => |v| return Dynamic.fromAny(v),
        .u32_type => |v| return Dynamic.initInt(v),
        .u16_type => |v| return Dynamic.initInt(v),
        .u8_type => |v| return Dynamic.initInt(v),
        .bool_type => |b| return Dynamic.initInt(if (b) 1 else 0),
        .float_type => |f| {
            const iv = safeFloatToI64(@trunc(f)) orelse std.debug.panic("OverflowError: cannot convert float to integer\n", .{});
            return Dynamic.initInt(iv);
        },
        .str_type => |s| {
            return @import("../numeric/int.zig").parseWideIntStr(s) catch std.debug.panic("ValueError: invalid literal for int() with base 10: {s}\n", .{s});
        },
        .zig_obj_type => |zo| {
            if (zo.vtable.unary_op(zo.ptr, .int) catch null) |res| return res.builtin_int();
            std.debug.panic("TypeError: int() argument cannot be converted for '{s}'\n", .{zo.vtable.class_name});
        },
        .py_obj_type => |p| {
            if (p) |obj| {
                const s = std.mem.trim(u8, @import("../python_abi.zig").sundapyBridge.getString(obj), " \t\r\n");
                const val = std.fmt.parseInt(i64, s, 10) catch 0;
                return Dynamic.initInt(val);
            }
            return Dynamic.initInt(0);
        },
        .dict_type => |d| {
            if (d.get(Dynamic.initStr("__int__"))) |int_fn| {
                if (int_fn.value == .func_type_slice) {
                    const args = [_]Dynamic{self};
                    if (int_fn.value.func_type_slice(arena.alloc, &args, null) catch null) |res| return res;
                }
            }
            std.debug.panic("TypeError: int() argument must be a string, a bytes-like object or a real number\n", .{});
        },
        else => std.debug.panic("TypeError: int() argument must be a string, a bytes-like object or a real number\n", .{}),
    }
}
pub fn builtin_float(self: Dynamic) Dynamic {
    switch (self.value) {
        .float_type => return self,
        .i64_type => |i| return Dynamic.initFloat(@as(f64, @floatFromInt(i))),
        .i128_type => |i| return Dynamic.initFloat(@as(f64, @floatFromInt(i))),
        .i32_type => |i| return Dynamic.initFloat(@as(f64, @floatFromInt(i))),
        .i16_type => |i| return Dynamic.initFloat(@as(f64, @floatFromInt(i))),
        .i8_type => |i| return Dynamic.initFloat(@as(f64, @floatFromInt(i))),
        .u64_type => |u| return Dynamic.initFloat(@as(f64, @floatFromInt(u))),
        .u128_type => |u| return Dynamic.initFloat(@as(f64, @floatFromInt(u))),
        .wide_int_type => |w| return Dynamic.initFloat(@import("../numeric/int.zig").wideToFloat(w)),
        .u32_type => |u| return Dynamic.initFloat(@as(f64, @floatFromInt(u))),
        .u16_type => |u| return Dynamic.initFloat(@as(f64, @floatFromInt(u))),
        .u8_type => |u| return Dynamic.initFloat(@as(f64, @floatFromInt(u))),
        .bool_type => |b| return Dynamic.initFloat(if (b) 1.0 else 0.0),
        .str_type => |s| {
            const trimmed = std.mem.trim(u8, s, " \t\r\n");
            const val = std.fmt.parseFloat(f64, trimmed) catch std.debug.panic("ValueError: could not convert string to float: {s}\n", .{s});
            return Dynamic.initFloat(val);
        },
        .zig_obj_type => |zo| {
            if (zo.vtable.unary_op(zo.ptr, .float) catch null) |res| return res.builtin_float();
            std.debug.panic("TypeError: float() argument cannot be converted for '{s}'\n", .{zo.vtable.class_name});
        },
        .py_obj_type => |p| {
            if (p) |obj| {
                const s = std.mem.trim(u8, @import("../python_abi.zig").sundapyBridge.getString(obj), " \t\r\n");
                const val = std.fmt.parseFloat(f64, s) catch 0.0;
                return Dynamic.initFloat(val);
            }
            return Dynamic.initFloat(0.0);
        },
        .dict_type => |d| {
            if (d.get(Dynamic.initStr("__float__"))) |fl_fn| {
                if (fl_fn.value == .func_type_slice) {
                    const args = [_]Dynamic{self};
                    if (fl_fn.value.func_type_slice(arena.alloc, &args, null) catch null) |res| return res;
                }
            }
            std.debug.panic("TypeError: float() argument must be a string or a real number\n", .{});
        },
        else => std.debug.panic("TypeError: float() argument must be a string or a real number\n", .{}),
    }
}

pub fn toBool(self: Dynamic) bool {
    return switch (self.value) {
        .none_type => false,
        .bool_type => |b| b,
        .i8_type => |v| v != 0,
        .i16_type => |v| v != 0,
        .i32_type => |v| v != 0,
        .i64_type => |v| v != 0,
        .i128_type => |v| v != 0,
        .u8_type => |v| v != 0,
        .u16_type => |v| v != 0,
        .u32_type => |v| v != 0,
        .u64_type => |v| v != 0,
        .u128_type => |v| v != 0,
        .wide_int_type => |w| @import("../numeric/int.zig").wideIsNonZero(w),
        .float_type => |v| v != 0.0,
        .complex_type => |c| c.re != 0.0 or c.im != 0.0,
        .str_type => |s| s.len > 0,
        .str16_type => |s| s.len > 0,
        .bytes_type => |b| b.len > 0,
        .bytearray_type => |ba| ba.list.items.len > 0,
        .tuple_type => |t| t.items.len > 0,
        .list_type => |l| l.items.items.len > 0,
        .set_type => |s| s.items.items.len > 0,
        .frozenset_type => |f| f.items.len > 0,
        .range_type => |r| (r.step > 0 and r.start < r.stop) or (r.step < 0 and r.start > r.stop),
        .dict_type => dictToBool(self),
        .zig_obj_type => |zo| blk: {
            if (zo.vtable.unary_op(zo.ptr, .@"bool") catch null) |res| break :blk res.toBool();
            if (zo.vtable.unary_op(zo.ptr, .len) catch null) |lres| break :blk lres.toInt() != 0;
            break :blk true;
        },
        .py_obj_type => |p| if (p) |obj| @import("../python_abi.zig").sundapyBridge.isTrue(obj) else false,
        else => true,
    };
}

fn tryAppendSeqStr(alloc: std.mem.Allocator, items: []const Dynamic, open: []const u8, close: []const u8, empty_str: []const u8, single_comma: bool) anyerror!Dynamic {
    if (items.len == 0) return Dynamic.initStr(empty_str);
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(alloc);
    try buf.appendSlice(alloc, open);
    for (items, 0..) |item, idx| {
        const str_item = try item.tryBuiltinStr(alloc);
        if (item.value == .str_type) {
            try buf.append(alloc, '\'');
            try buf.appendSlice(alloc, str_item.value.str_type);
            try buf.append(alloc, '\'');
        } else {
            try buf.appendSlice(alloc, str_item.value.str_type);
        }
        if (single_comma and items.len == 1) {
            try buf.append(alloc, ',');
        } else if (idx + 1 < items.len) {
            try buf.appendSlice(alloc, ", ");
        }
    }
    try buf.appendSlice(alloc, close);
    return Dynamic.initStr(try buf.toOwnedSlice(alloc));
}

pub fn dictToBool(self: Dynamic) bool {
    const d = self.value.dict_type;
    if (d.get(Dynamic.initStr("__bool__"))) |bfn| {
        if (bfn.value == .func_type_slice) {
            const args = [_]Dynamic{self};
            if (bfn.value.func_type_slice(arena.alloc, &args, null) catch null) |res| return res.toBool();
        }
    }
    if (d.get(Dynamic.initStr("__len__"))) |lfn| {
        if (lfn.value == .func_type_slice) {
            const args = [_]Dynamic{self};
            if (lfn.value.func_type_slice(arena.alloc, &args, null) catch null) |res| return res.toInt() > 0;
        }
    }
    return d.count() > 0;
}

pub fn tryBuiltinStr(self: Dynamic, alloc: std.mem.Allocator) anyerror!Dynamic {
    switch (self.value) {
        .str_type => return self,
        .i8_type => |v| return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{d}", .{v})),
        .i16_type => |v| return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{d}", .{v})),
        .i32_type => |v| return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{d}", .{v})),
        .i64_type => |v| return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{d}", .{v})),
        .i128_type => |v| return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{d}", .{v})),
        .u8_type => |v| return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{d}", .{v})),
        .u16_type => |v| return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{d}", .{v})),
        .u32_type => |v| return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{d}", .{v})),
        .u64_type => |v| return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{d}", .{v})),
        .u128_type => |v| return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{d}", .{v})),
        .wide_int_type => |w| return Dynamic.initStr(try @import("../numeric/int.zig").wideAllocPrint(alloc, w)),
        .float_type => |f| return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{d}", .{f})),
        .complex_type => |v| return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{d}+{d}j", .{ v.re, v.im })),
        .bool_type => |b| return Dynamic.initStr(if (b) "True" else "False"),
        .none_type => return Dynamic.initStr("None"),
        .ellipsis_type => return Dynamic.initStr("Ellipsis"),
        .list_type => |l| return tryAppendSeqStr(alloc, l.items.items, "[", "]", "[]", false),
        .dict_type => |d| {
            if (d.get(Dynamic.initStr("__str__"))) |str_fn| {
                if (str_fn.value == .func_type_slice) {
                    const args = [_]Dynamic{self};
                    if (str_fn.value.func_type_slice(alloc, &args, null)) |res| {
                        return res;
                    } else |err| if (err == error.OutOfMemory) return err;
                }
            }
            const DictEntry = @import("../mapping/dict.zig").DictEntry;
            var entries: std.ArrayList(DictEntry) = .empty;
            defer entries.deinit(alloc);
            var cap_err: ?anyerror = null;
            d.lock();
            {
                var it = d.map.iterator();
                while (it.next()) |entry| {
                    entries.append(alloc, entry.value_ptr.*) catch |e| {
                        cap_err = e;
                        break;
                    };
                }
            }
            d.unlock();
            if (cap_err) |e| return e;
            var buf: std.ArrayList(u8) = .empty;
            errdefer buf.deinit(alloc);
            try buf.append(alloc, '{');
            for (entries.items, 0..) |entry, idx| {
                if (idx > 0) try buf.appendSlice(alloc, ", ");
                const k_dyn = entry.key;
                const v_dyn = entry.value;
                const k_str = try k_dyn.tryBuiltinStr(alloc);
                if (k_dyn.value == .str_type) {
                    try buf.append(alloc, '\'');
                    try buf.appendSlice(alloc, k_str.value.str_type);
                    try buf.append(alloc, '\'');
                } else {
                    try buf.appendSlice(alloc, k_str.value.str_type);
                }
                try buf.appendSlice(alloc, ": ");
                const val_str = try v_dyn.tryBuiltinStr(alloc);
                if (v_dyn.value == .str_type) {
                    try buf.append(alloc, '\'');
                    try buf.appendSlice(alloc, val_str.value.str_type);
                    try buf.append(alloc, '\'');
                } else {
                    try buf.appendSlice(alloc, val_str.value.str_type);
                }
            }
            try buf.append(alloc, '}');
            return Dynamic.initStr(try buf.toOwnedSlice(alloc));
        },
        .tuple_type => |t| return tryAppendSeqStr(alloc, t.items, "(", ")", "()", true),
        .set_type => |s| return tryAppendSeqStr(alloc, s.items.items, "{", "}", "set()", false),
        .frozenset_type => |fs| {
            if (fs.items.len == 0) return Dynamic.initStr("frozenset()");
            var buf: std.ArrayList(u8) = .empty;
            errdefer buf.deinit(alloc);
            try buf.appendSlice(alloc, "frozenset({");
            for (fs.items, 0..) |item, idx| {
                const str_item = try item.tryBuiltinStr(alloc);
                if (item.value == .str_type) {
                    try buf.append(alloc, '\'');
                    try buf.appendSlice(alloc, str_item.value.str_type);
                    try buf.append(alloc, '\'');
                } else {
                    try buf.appendSlice(alloc, str_item.value.str_type);
                }
                if (idx < fs.items.len - 1) try buf.appendSlice(alloc, ", ");
            }
            try buf.appendSlice(alloc, "})");
            return Dynamic.initStr(try buf.toOwnedSlice(alloc));
        },
        .range_type => |r| {
            if (r.step == 1) return Dynamic.initStr(try std.fmt.allocPrint(alloc, "range({d}, {d})", .{ r.start, r.stop }));
            return Dynamic.initStr(try std.fmt.allocPrint(alloc, "range({d}, {d}, {d})", .{ r.start, r.stop, r.step }));
        },
        .bytes_type => |b| return Dynamic.initStr(try std.fmt.allocPrint(alloc, "b'{s}'", .{b})),
        .bytearray_type => |b| return Dynamic.initStr(try std.fmt.allocPrint(alloc, "bytearray(b'{s}')", .{b.list.items})),
        .zig_obj_type => |zo| {
            if (zo.vtable.unary_op(zo.ptr, .str) catch null) |res| return res;
            if (zo.vtable.unary_op(zo.ptr, .repr) catch null) |res| return res;
            return Dynamic.initStr(try std.fmt.allocPrint(alloc, "<{s} object>", .{zo.vtable.class_name}));
        },
        .py_obj_type => |p| {
            if (p) |obj| return Dynamic.initStr(@import("../python_abi.zig").sundapyBridge.getString(obj));
            return Dynamic.initStr("None");
        },
        else => return Dynamic.initStr("<object>"),
    }
}

pub fn builtin_str(self: Dynamic, alloc: std.mem.Allocator) Dynamic {
    return tryBuiltinStr(self, alloc) catch Dynamic.initStr("");
}

pub fn tryStringifyStr(allocator: std.mem.Allocator, val: anytype) anyerror![]const u8 {
    const T = @TypeOf(val);
    if (T == Dynamic) {
        return (try val.tryBuiltinStr(allocator)).value.str_type;
    } else if (T == []const u8 or T == [:0]const u8 or T == []u8 or T == [:0]u8) {
        return val;
    } else if (T == bool) {
        return if (val) "True" else "False";
    } else if (T == @TypeOf(null)) {
        return "None";
    } else {
        const info = @typeInfo(T);
        switch (info) {
            .pointer => |ptr| {
                if (ptr.size == .one) {
                    const child_info = @typeInfo(ptr.child);
                    if (child_info == .array and child_info.array.child == u8) return val[0..];
                    if (ptr.child == Dynamic) return (try val.*.tryBuiltinStr(allocator)).value.str_type;
                    if (child_info == .@"struct") return (try Dynamic.fromAny(val).tryBuiltinStr(allocator)).value.str_type;
                } else if (ptr.size == .slice and ptr.child == u8) {
                    return val;
                }
            },
            .@"struct" => {
                if (!info.@"struct".is_tuple) return (try Dynamic.fromAny(val).tryBuiltinStr(allocator)).value.str_type;
            },
            .optional => {
                if (val) |unwrapped| return tryStringifyStr(allocator, unwrapped) else return "None";
            },
            .int, .comptime_int => return try std.fmt.allocPrint(allocator, "{d}", .{val}),
            .float, .comptime_float => return try std.fmt.allocPrint(allocator, "{d}", .{val}),
            else => {},
        }
        return try std.fmt.allocPrint(allocator, "{any}", .{val});
    }
}

pub fn stringifyStr(allocator: std.mem.Allocator, val: anytype) []const u8 {
    return tryStringifyStr(allocator, val) catch "";
}
pub fn builtin_bool(self: Dynamic) Dynamic {
    return Dynamic.initBool(self.toBool());
}

pub fn toInt(self: Dynamic) i64 {
    return switch (self.value) {
        .i64_type => |v| v,
        .i128_type => |v| std.math.cast(i64, v) orelse @truncate(v),
        .i32_type => |v| v,
        .i16_type => |v| v,
        .i8_type => |v| v,
        .u64_type => |v| @bitCast(v),
        .u128_type => |v| std.math.cast(i64, v) orelse @bitCast(@as(u64, @truncate(v))),
        .wide_int_type => |w| @import("../numeric/int.zig").wideToI64(w),
        .u32_type => |v| @intCast(v),
        .u16_type => |v| @intCast(v),
        .u8_type => |v| @intCast(v),
        .bool_type => |b| if (b) 1 else 0,
        .float_type => |f| safeFloatToI64(f) orelse 0,
        else => 0,
    };
}

pub fn toFloat(self: Dynamic) f64 {
    return switch (self.value) {
        .float_type => |f| f,
        .i64_type => |v| @floatFromInt(v),
        .i128_type => |v| @floatFromInt(v),
        .i32_type => |v| @floatFromInt(v),
        .i16_type => |v| @floatFromInt(v),
        .i8_type => |v| @floatFromInt(v),
        .u64_type => |v| @floatFromInt(v),
        .u128_type => |v| @floatFromInt(v),
        .wide_int_type => |w| @import("../numeric/int.zig").wideToFloat(w),
        .u32_type => |v| @floatFromInt(v),
        .u16_type => |v| @floatFromInt(v),
        .u8_type => |v| @floatFromInt(v),
        .bool_type => |b| if (b) 1.0 else 0.0,
        else => 0.0,
    };
}

