const std = @import("std");
const Dynamic = @import("dynamic.zig").Dynamic;
const arena = @import("arena.zig");

pub inline fn tryDictBinOp(lhs: Dynamic, rhs: Dynamic, comptime dunder: []const u8) ?Dynamic {
    if (lhs.value == .dict_type) {
        if (lhs.value.dict_type.get(Dynamic.initStr(dunder))) |op_fn| {
            if (op_fn.value == .func_type_slice) {
                const args = [_]Dynamic{ lhs, rhs };
                if (op_fn.value.func_type_slice(arena.alloc, &args, null) catch null) |res| return res;
            }
        }
    }
    return null;
}

noinline fn tryReverseNonPrimAdd(a: Dynamic, b: Dynamic) ?Dynamic {
    if (b.value == .zig_obj_type) {
        if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .add, .radd)) |res| return res;
    }
    if (tryDictBinOp(b, a, "__radd__")) |res| return res;
    if (b.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMathReverse(a, b.value.py_obj_type.?, "+") catch std.debug.panic("Python ABI Math Error for +\n", .{});
    }
    return null;
}

pub inline fn add(a: Dynamic, b: Dynamic) !Dynamic {
    if (a.value == .i64_type) {
        if (b.value == .i64_type) {
            const ov = @addWithOverflow(a.value.i64_type, b.value.i64_type);
            return if (ov[1] == 0) Dynamic.initInt(ov[0]) else .{ .value = .{ .i128_type = @as(i128, a.value.i64_type) + @as(i128, b.value.i64_type) } };
        }
        if (b.value == .float_type) return Dynamic.initFloat(@as(f64, @floatFromInt(a.value.i64_type)) + b.value.float_type);
        if (b.value == .bool_type) {
            const bv: i64 = if (b.value.bool_type) 1 else 0;
            const ov = @addWithOverflow(a.value.i64_type, bv);
            return if (ov[1] == 0) Dynamic.initInt(ov[0]) else .{ .value = .{ .i128_type = @as(i128, a.value.i64_type) + bv } };
        }
        return addSlow(a, b);
    }
    if (a.value == .float_type) {
        if (b.value == .float_type) return Dynamic.initFloat(a.value.float_type + b.value.float_type);
        if (b.value == .i64_type) return Dynamic.initFloat(a.value.float_type + @as(f64, @floatFromInt(b.value.i64_type)));
        if (b.value == .bool_type) return Dynamic.initFloat(a.value.float_type + if (b.value.bool_type) @as(f64, 1.0) else @as(f64, 0.0));
        return addSlow(a, b);
    }
    if (a.value == .bool_type) {
        const ai: i64 = if (a.value.bool_type) 1 else 0;
        if (b.value == .bool_type) return Dynamic.initInt(ai + if (b.value.bool_type) @as(i64, 1) else @as(i64, 0));
        if (b.value == .i64_type) {
            const ov = @addWithOverflow(ai, b.value.i64_type);
            return if (ov[1] == 0) Dynamic.initInt(ov[0]) else .{ .value = .{ .i128_type = @as(i128, ai) + b.value.i64_type } };
        }
        if (b.value == .float_type) return Dynamic.initFloat(@as(f64, @floatFromInt(ai)) + b.value.float_type);
        return addSlow(a, b);
    }
    return addSlow(a, b);
}

noinline fn addSlow(a: Dynamic, b: Dynamic) !Dynamic {
    if (try @import("numeric/int.zig").tryWideBinOp(.add, a, b)) |res| return res;
    switch (a.value) {
        .i64_type => {
            if (tryReverseNonPrimAdd(a, b)) |res| return res;
            std.debug.panic("TypeError: unsupported operand type(s) for +: 'int' and '{s}'\n", .{@tagName(b.value)});
        },
        .float_type => {
            if (tryReverseNonPrimAdd(a, b)) |res| return res;
            std.debug.panic("TypeError: unsupported operand type(s) for +: 'float' and '{s}'\n", .{@tagName(b.value)});
        },
        .bool_type => {
            if (tryReverseNonPrimAdd(a, b)) |res| return res;
            std.debug.panic("TypeError: unsupported operand type(s) for +: 'bool' and '{s}'\n", .{@tagName(b.value)});
        },
        .zig_obj_type => {
            if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .add, .radd)) |res| return res;
            if (tryDictBinOp(b, a, "__radd__")) |res| return res;
            std.debug.panic("TypeError: unsupported operand type(s) for +: '{s}' and '{s}'\n", .{ @tagName(a.value), @tagName(b.value) });
        },
        .dict_type => {
            if (tryDictBinOp(a, b, "__add__")) |res| return res;
            if (tryReverseNonPrimAdd(a, b)) |res| return res;
            std.debug.panic("TypeError: unsupported operand type(s) for +: 'dict' and '{s}'\n", .{@tagName(b.value)});
        },
        .py_obj_type => |p| {
            return @import("python_abi.zig").sundapyBridge.doMath(p.?, b, "+") catch std.debug.panic("Python ABI Math Error for +\n", .{});
        },
        .str_type => |av| {
            switch (b.value) {
                .str_type => |bv| {
                    const allocator = arena.alloc;
                    const total = std.math.add(usize, av.len, bv.len) catch return error.OverflowError;
                    const new_str = try allocator.alloc(u8, total);
                    @memcpy(new_str[0..av.len], av);
                    @memcpy(new_str[av.len..], bv);
                    return Dynamic{ .value = .{ .str_type = new_str } };
                },
                else => std.debug.panic("TypeError: unsupported operand type(s) for +: 'str' and '{s}'\n", .{@tagName(b.value)}),
            }
        },
        .bytes_type => |av| {
            switch (b.value) {
                .bytes_type => |bv| {
                    const allocator = arena.alloc;
                    const total = std.math.add(usize, av.len, bv.len) catch return error.OverflowError;
                    const new_bytes = try allocator.alloc(u8, total);
                    @memcpy(new_bytes[0..av.len], av);
                    @memcpy(new_bytes[av.len..], bv);
                    return Dynamic{ .value = .{ .bytes_type = new_bytes } };
                },
                else => std.debug.panic("TypeError: can't concat {s} to bytes\n", .{@tagName(b.value)}),
            }
        },
        .list_type => |av| {
            switch (b.value) {
                .list_type => |bv| {
                    const allocator = arena.alloc;
                    var new_list = std.ArrayList(Dynamic).empty;
                    errdefer new_list.deinit(allocator);
                    const total_len = std.math.add(usize, av.items.items.len, bv.items.items.len) catch return error.OverflowError;
                    try new_list.ensureTotalCapacity(allocator, total_len);
                    try new_list.appendSlice(allocator, av.items.items);
                    try new_list.appendSlice(allocator, bv.items.items);
                    return try Dynamic.tryInitListFrom(allocator, new_list);
                },
                else => std.debug.panic("TypeError: can only concatenate list to list\n", .{}),
            }
        },
        .tuple_type => |av| {
            switch (b.value) {
                .tuple_type => |bv| {
                    const allocator = arena.alloc;
                    const total_len = std.math.add(usize, av.items.len, bv.items.len) catch return error.OverflowError;
                    const combined = try allocator.alloc(Dynamic, total_len);
                    @memcpy(combined[0..av.items.len], av.items);
                    @memcpy(combined[av.items.len..], bv.items);
                    return Dynamic{ .value = .{ .tuple_type = .{ .items = combined, .allocator = allocator } } };
                },
                else => std.debug.panic("TypeError: can only concatenate tuple to tuple\n", .{}),
            }
        },
        else => std.debug.panic("TypeError: unsupported operand type(s) for +\n", .{}),
    }
}

pub inline fn sub(a: Dynamic, b: Dynamic) !Dynamic {
    if (a.value == .i64_type) {
        if (b.value == .i64_type) {
            const ov = @subWithOverflow(a.value.i64_type, b.value.i64_type);
            return if (ov[1] == 0) Dynamic.initInt(ov[0]) else .{ .value = .{ .i128_type = @as(i128, a.value.i64_type) - @as(i128, b.value.i64_type) } };
        }
        if (b.value == .float_type) return Dynamic.initFloat(@as(f64, @floatFromInt(a.value.i64_type)) - b.value.float_type);
        if (b.value == .bool_type) {
            const bv: i64 = if (b.value.bool_type) 1 else 0;
            const ov = @subWithOverflow(a.value.i64_type, bv);
            return if (ov[1] == 0) Dynamic.initInt(ov[0]) else .{ .value = .{ .i128_type = @as(i128, a.value.i64_type) - bv } };
        }
        return subSlow(a, b);
    }
    if (a.value == .float_type) {
        if (b.value == .float_type) return Dynamic.initFloat(a.value.float_type - b.value.float_type);
        if (b.value == .i64_type) return Dynamic.initFloat(a.value.float_type - @as(f64, @floatFromInt(b.value.i64_type)));
        if (b.value == .bool_type) return Dynamic.initFloat(a.value.float_type - if (b.value.bool_type) @as(f64, 1.0) else @as(f64, 0.0));
        return subSlow(a, b);
    }
    return subSlow(a, b);
}

noinline fn subSlow(a: Dynamic, b: Dynamic) !Dynamic {
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) {
        if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .sub, .rsub)) |res| return res;
    }
    if (tryDictBinOp(a, b, "__sub__")) |res| return res;
    if (tryDictBinOp(b, a, "__rsub__")) |res| return res;
    if (a.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMath(a.value.py_obj_type.?, b, "-") catch std.debug.panic("Python ABI Math Error for -\n", .{});
    }
    if (b.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMathReverse(a, b.value.py_obj_type.?, "-") catch std.debug.panic("Python ABI Math Error for -\n", .{});
    }
    if (try @import("numeric/int.zig").tryWideBinOp(.sub, a, b)) |res| return res;

    switch (a.value) {
        .i64_type => std.debug.panic("TypeError: unsupported operand type(s) for -: 'int' and '{s}'\n", .{@tagName(b.value)}),
        .float_type => std.debug.panic("TypeError: unsupported operand type(s) for -: 'float' and '{s}'\n", .{@tagName(b.value)}),
        .set_type => |av| {
            switch (b.value) {
                .set_type => |bv| {
                    const allocator = arena.alloc;
                    var res_set = @import("set.zig").Set.init(allocator);
                    errdefer res_set.deinit();
                    var lk = try @import("set.zig").Set.Lookup.init(allocator, bv.items.items);
                    defer lk.deinit();
                    for (av.items.items) |elem| {
                        if (!lk.contains(elem)) try res_set.add(allocator, elem);
                    }
                    return Dynamic{ .value = .{ .set_type = res_set } };
                },
                else => std.debug.panic("TypeError: unsupported operand type(s) for -: 'set' and '{s}'\n", .{@tagName(b.value)}),
            }
        },
        else => std.debug.panic("TypeError: unsupported operand type(s) for -\n", .{}),
    }
}

pub inline fn mul(a: Dynamic, b: Dynamic) !Dynamic {
    if (a.value == .i64_type) {
        if (b.value == .i64_type) {
            const ov = @mulWithOverflow(a.value.i64_type, b.value.i64_type);
            return if (ov[1] == 0) Dynamic.initInt(ov[0]) else .{ .value = .{ .i128_type = @as(i128, a.value.i64_type) * @as(i128, b.value.i64_type) } };
        }
        if (b.value == .float_type) return Dynamic.initFloat(@as(f64, @floatFromInt(a.value.i64_type)) * b.value.float_type);
        return mulSlow(a, b);
    }
    if (a.value == .float_type) {
        if (b.value == .float_type) return Dynamic.initFloat(a.value.float_type * b.value.float_type);
        if (b.value == .i64_type) return Dynamic.initFloat(a.value.float_type * @as(f64, @floatFromInt(b.value.i64_type)));
        return mulSlow(a, b);
    }
    return mulSlow(a, b);
}

noinline fn mulSlow(a: Dynamic, b: Dynamic) !Dynamic {
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) {
        if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .mul, .rmul)) |res| return res;
    }
    if (tryDictBinOp(a, b, "__mul__")) |res| return res;
    if (tryDictBinOp(b, a, "__rmul__")) |res| return res;
    if (a.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMath(a.value.py_obj_type.?, b, "*") catch std.debug.panic("Python ABI Math Error for *\n", .{});
    }
    if (b.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMathReverse(a, b.value.py_obj_type.?, "*") catch std.debug.panic("Python ABI Math Error for *\n", .{});
    }
    if (try @import("numeric/int.zig").tryWideBinOp(.mul, a, b)) |res| return res;

    switch (a.value) {
        .i64_type => |av| {
            switch (b.value) {
                .list_type => |bv| return repeatList(bv.items.items, av),
                .tuple_type => |tv| return repeatTuple(tv.items, av),
                .str_type => |sv| return repeatStr(sv, av),
                .bytes_type => |bv| return repeatBytes(bv, av),
                else => std.debug.panic("TypeError: unsupported operand type(s) for *\n", .{}),
            }
        },
        .float_type => std.debug.panic("TypeError: unsupported operand type(s) for *\n", .{}),
        .list_type => |lv| {
            if (b.value == .i64_type) return repeatList(lv.items.items, b.value.i64_type);
            std.debug.panic("TypeError: unsupported operand type(s) for *\n", .{});
        },
        .tuple_type => |tv| {
            if (b.value == .i64_type) return repeatTuple(tv.items, b.value.i64_type);
            std.debug.panic("TypeError: unsupported operand type(s) for *\n", .{});
        },
        .str_type => |sv| {
            if (b.value == .i64_type) return repeatStr(sv, b.value.i64_type);
            std.debug.panic("TypeError: unsupported operand type(s) for *\n", .{});
        },
        .bytes_type => |bv| {
            if (b.value == .i64_type) return repeatBytes(bv, b.value.i64_type);
            std.debug.panic("TypeError: unsupported operand type(s) for *\n", .{});
        },
        else => std.debug.panic("TypeError: unsupported operand type(s) for *\n", .{}),
    }
}

fn repeatList(items: []const Dynamic, count_i64: i64) !Dynamic {
    const count: usize = if (count_i64 <= 0) 0 else std.math.cast(usize, count_i64) orelse return error.OverflowError;
    const allocator = arena.alloc;
    var new_list = std.ArrayList(Dynamic).empty;
    errdefer new_list.deinit(allocator);
    const total_len = std.math.mul(usize, items.len, count) catch return error.OverflowError;
    try new_list.ensureTotalCapacity(allocator, total_len);
    var rep: usize = 0;
    while (rep < count) : (rep += 1) {
        try new_list.appendSlice(allocator, items);
    }
    return try Dynamic.tryInitListFrom(allocator, new_list);
}

fn repeatTuple(items: []const Dynamic, count_i64: i64) !Dynamic {
    const count: usize = if (count_i64 <= 0) 0 else std.math.cast(usize, count_i64) orelse return error.OverflowError;
    const allocator = arena.alloc;
    const total_len = std.math.mul(usize, items.len, count) catch return error.OverflowError;
    const new_items = try allocator.alloc(Dynamic, total_len);
    var rep: usize = 0;
    while (rep < count) : (rep += 1) {
        @memcpy(new_items[rep * items.len .. (rep + 1) * items.len], items);
    }
    return Dynamic{ .value = .{ .tuple_type = .{ .items = new_items, .allocator = allocator } } };
}

fn repeatStr(sv: []const u8, count_i64: i64) !Dynamic {
    const count: usize = if (count_i64 <= 0) 0 else std.math.cast(usize, count_i64) orelse return error.OverflowError;
    const allocator = arena.alloc;
    const total_len = std.math.mul(usize, sv.len, count) catch return error.OverflowError;
    const new_str = try allocator.alloc(u8, total_len);
    var rep: usize = 0;
    while (rep < count) : (rep += 1) {
        @memcpy(new_str[rep * sv.len .. (rep + 1) * sv.len], sv);
    }
    return Dynamic{ .value = .{ .str_type = new_str } };
}

fn repeatBytes(bv: []const u8, count_i64: i64) !Dynamic {
    const count: usize = if (count_i64 <= 0) 0 else std.math.cast(usize, count_i64) orelse return error.OverflowError;
    const allocator = arena.alloc;
    const total_len = std.math.mul(usize, bv.len, count) catch return error.OverflowError;
    const new_bytes = try allocator.alloc(u8, total_len);
    var rep: usize = 0;
    while (rep < count) : (rep += 1) {
        @memcpy(new_bytes[rep * bv.len .. (rep + 1) * bv.len], bv);
    }
    return Dynamic{ .value = .{ .bytes_type = new_bytes } };
}

pub const div = @import("dynamic_ops_div.zig").div;
pub const floorDiv = @import("dynamic_ops_div.zig").floorDiv;
pub const mod = @import("dynamic_ops_div.zig").mod;
pub const matmul = @import("dynamic_ops_matmul.zig").matmul;
pub const imatmul = @import("dynamic_ops_matmul.zig").imatmul;

pub const eq = @import("dynamic_ops_cmp.zig").eq;
pub const neq = @import("dynamic_ops_cmp.zig").neq;
pub const lt = @import("dynamic_ops_cmp.zig").lt;
pub const gt = @import("dynamic_ops_cmp.zig").gt;
pub const le = @import("dynamic_ops_cmp.zig").le;
pub const ge = @import("dynamic_ops_cmp.zig").ge;
pub const contains = @import("dynamic_ops_cmp.zig").contains;
pub const notContains = @import("dynamic_ops_cmp.zig").notContains;

pub const pow = @import("dynamic_ops_bitwise.zig").pow;
pub const bitAnd = @import("dynamic_ops_bitwise.zig").bitAnd;
pub const bitOr = @import("dynamic_ops_bitwise.zig").bitOr;
pub const bitXor = @import("dynamic_ops_bitwise.zig").bitXor;
pub const shl = @import("dynamic_ops_bitwise.zig").shl;
pub const shr = @import("dynamic_ops_bitwise.zig").shr;
pub const bitNot = @import("dynamic_ops_bitwise.zig").bitNot;

pub const isTruthy = @import("dynamic_ops_logic.zig").isTruthy;
pub const logicAnd = @import("dynamic_ops_logic.zig").logicAnd;
pub const logicOr = @import("dynamic_ops_logic.zig").logicOr;
pub const logicNot = @import("dynamic_ops_logic.zig").logicNot;
pub const neg = @import("dynamic_ops_logic.zig").neg;
pub const pos = @import("dynamic_ops_logic.zig").pos;
