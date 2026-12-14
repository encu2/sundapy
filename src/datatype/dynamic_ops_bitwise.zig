const std = @import("std");
const Dynamic = @import("dynamic.zig").Dynamic;
const arena = @import("arena.zig");

inline fn toIntVal(d: Dynamic) ?i64 {
    return switch (d.value) {
        .i64_type => |v| v,
        .bool_type => |v| if (v) 1 else 0,
        else => null,
    };
}

pub fn pow(a: Dynamic, b: Dynamic) !Dynamic {
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) {
        if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .pow, .rpow)) |res| return res;
    }
    if (@import("dynamic_ops.zig").tryDictBinOp(a, b, "__pow__")) |res| return res;
    if (@import("dynamic_ops.zig").tryDictBinOp(b, a, "__rpow__")) |res| return res;
    if (a.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMath(a.value.py_obj_type.?, b, "**") catch std.debug.panic("Python ABI Math Error for **\n", .{});
    }
    if (b.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMathReverse(a, b.value.py_obj_type.?, "**") catch std.debug.panic("Python ABI Math Error for **\n", .{});
    }

    if (toIntVal(a)) |ai| {
        if (toIntVal(b)) |bi| {
            if (bi < 0) {
                return Dynamic.initFloat(std.math.pow(f64, @as(f64, @floatFromInt(ai)), @as(f64, @floatFromInt(bi))));
            }
            if (std.math.powi(i64, ai, bi) catch null) |v| return Dynamic.initInt(v);
        } else if (b.value == .float_type) {
            return Dynamic.initFloat(std.math.pow(f64, @as(f64, @floatFromInt(ai)), b.value.float_type));
        }
    } else if (a.value == .float_type) {
        if (b.value == .float_type) {
            return Dynamic.initFloat(std.math.pow(f64, a.value.float_type, b.value.float_type));
        } else if (toIntVal(b)) |bi| {
            return Dynamic.initFloat(std.math.pow(f64, a.value.float_type, @as(f64, @floatFromInt(bi))));
        }
    }
    if (try @import("numeric/int.zig").tryWidePow(a, b)) |res| return res;
    return error.TypeError;
}

pub fn bitAnd(a: Dynamic, b: Dynamic) !Dynamic {
    if (a.value == .i64_type and b.value == .i64_type) return Dynamic.initInt(a.value.i64_type & b.value.i64_type);
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) {
        if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .@"and", .rand)) |res| return res;
    }
    if (@import("dynamic_ops.zig").tryDictBinOp(a, b, "__and__")) |res| return res;
    if (@import("dynamic_ops.zig").tryDictBinOp(b, a, "__rand__")) |res| return res;
    if (a.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMath(a.value.py_obj_type.?, b, "&") catch std.debug.panic("Python ABI Math Error for &\n", .{});
    }
    if (b.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMathReverse(a, b.value.py_obj_type.?, "&") catch std.debug.panic("Python ABI Math Error for &\n", .{});
    }

    if (a.value == .bool_type and b.value == .bool_type) {
        return Dynamic.initBool(a.value.bool_type and b.value.bool_type);
    } else if (toIntVal(a)) |ai| {
        if (toIntVal(b)) |bi| {
            return Dynamic.initInt(ai & bi);
        }
    }
    if (try @import("numeric/int.zig").tryWideBinOp(.bit_and, a, b)) |res| return res;
    if (a.value == .set_type and b.value == .set_type) {
        const alloc = arena.alloc;
        var res_set = @import("set.zig").Set.init(alloc);
        errdefer res_set.deinit();
        var lk = try @import("set.zig").Set.Lookup.init(alloc, b.value.set_type.items.items);
        defer lk.deinit();
        for (a.value.set_type.items.items) |elem| {
            if (lk.contains(elem)) try res_set.add(alloc, elem);
        }
        return Dynamic{ .value = .{ .set_type = res_set } };
    }
    std.debug.panic("TypeError: unsupported operand type(s) for &\n", .{});
}

pub fn bitOr(a: Dynamic, b: Dynamic) !Dynamic {
    if (a.value == .i64_type and b.value == .i64_type) return Dynamic.initInt(a.value.i64_type | b.value.i64_type);
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) {
        if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .@"or", .ror)) |res| return res;
    }
    if (@import("dynamic_ops.zig").tryDictBinOp(a, b, "__or__")) |res| return res;
    if (@import("dynamic_ops.zig").tryDictBinOp(b, a, "__ror__")) |res| return res;
    if (a.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMath(a.value.py_obj_type.?, b, "|") catch std.debug.panic("Python ABI Math Error for |\n", .{});
    }
    if (b.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMathReverse(a, b.value.py_obj_type.?, "|") catch std.debug.panic("Python ABI Math Error for |\n", .{});
    }

    if (a.value == .bool_type and b.value == .bool_type) {
        return Dynamic.initBool(a.value.bool_type or b.value.bool_type);
    } else if (toIntVal(a)) |ai| {
        if (toIntVal(b)) |bi| {
            return Dynamic.initInt(ai | bi);
        }
    }
    if (try @import("numeric/int.zig").tryWideBinOp(.bit_or, a, b)) |res| return res;
    if (a.value == .set_type and b.value == .set_type) {
        const alloc = arena.alloc;
        var res_set = @import("set.zig").Set.init(alloc);
        errdefer res_set.deinit();
        for (a.value.set_type.items.items) |elem| {
            try res_set.add(alloc, elem);
        }
        for (b.value.set_type.items.items) |elem| {
            try res_set.add(alloc, elem);
        }
        return Dynamic{ .value = .{ .set_type = res_set } };
    }
    std.debug.panic("TypeError: unsupported operand type(s) for |\n", .{});
}

pub fn bitXor(a: Dynamic, b: Dynamic) !Dynamic {
    if (a.value == .i64_type and b.value == .i64_type) return Dynamic.initInt(a.value.i64_type ^ b.value.i64_type);
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) {
        if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .xor, .rxor)) |res| return res;
    }
    if (@import("dynamic_ops.zig").tryDictBinOp(a, b, "__xor__")) |res| return res;
    if (@import("dynamic_ops.zig").tryDictBinOp(b, a, "__rxor__")) |res| return res;
    if (a.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMath(a.value.py_obj_type.?, b, "^") catch std.debug.panic("Python ABI Math Error for ^\n", .{});
    }
    if (b.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMathReverse(a, b.value.py_obj_type.?, "^") catch std.debug.panic("Python ABI Math Error for ^\n", .{});
    }

    if (a.value == .bool_type and b.value == .bool_type) {
        return Dynamic.initBool(a.value.bool_type != b.value.bool_type);
    } else if (toIntVal(a)) |ai| {
        if (toIntVal(b)) |bi| {
            return Dynamic.initInt(ai ^ bi);
        }
    }
    if (try @import("numeric/int.zig").tryWideBinOp(.bit_xor, a, b)) |res| return res;
    if (a.value == .set_type and b.value == .set_type) {
        const alloc = arena.alloc;
        var res_set = @import("set.zig").Set.init(alloc);
        errdefer res_set.deinit();
        var lk_b = try @import("set.zig").Set.Lookup.init(alloc, b.value.set_type.items.items);
        defer lk_b.deinit();
        var lk_a = try @import("set.zig").Set.Lookup.init(alloc, a.value.set_type.items.items);
        defer lk_a.deinit();
        for (a.value.set_type.items.items) |elem| {
            if (!lk_b.contains(elem)) try res_set.add(alloc, elem);
        }
        for (b.value.set_type.items.items) |elem| {
            if (!lk_a.contains(elem)) try res_set.add(alloc, elem);
        }
        return Dynamic{ .value = .{ .set_type = res_set } };
    }
    std.debug.panic("TypeError: unsupported operand type(s) for ^\n", .{});
}

pub fn shl(a: Dynamic, b: Dynamic) !Dynamic {
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) {
        if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .lshift, .rlshift)) |res| return res;
    }
    if (@import("dynamic_ops.zig").tryDictBinOp(a, b, "__lshift__")) |res| return res;
    if (@import("dynamic_ops.zig").tryDictBinOp(b, a, "__rlshift__")) |res| return res;
    if (a.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMath(a.value.py_obj_type.?, b, "<<") catch std.debug.panic("Python ABI Math Error for <<\n", .{});
    }
    if (b.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMathReverse(a, b.value.py_obj_type.?, "<<") catch std.debug.panic("Python ABI Math Error for <<\n", .{});
    }
    if (toIntVal(a)) |ai| {
        if (toIntVal(b)) |bi| {
            if (bi < 0) return error.ValueError;
            if (bi < 64) {
                const shifted: i1025 = @as(i1025, ai) << @as(u6, @intCast(bi));
                if (std.math.cast(i64, shifted)) |sv| return Dynamic.initInt(sv);
            }
        }
    }
    if (try @import("numeric/int.zig").tryWideBinOp(.shl, a, b)) |res| return res;
    return error.TypeError;
}

pub fn shr(a: Dynamic, b: Dynamic) !Dynamic {
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) {
        if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .rshift, .rrshift)) |res| return res;
    }
    if (@import("dynamic_ops.zig").tryDictBinOp(a, b, "__rshift__")) |res| return res;
    if (@import("dynamic_ops.zig").tryDictBinOp(b, a, "__rrshift__")) |res| return res;
    if (a.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMath(a.value.py_obj_type.?, b, ">>") catch std.debug.panic("Python ABI Math Error for >>\n", .{});
    }
    if (b.value == .py_obj_type) {
        return @import("python_abi.zig").sundapyBridge.doMathReverse(a, b.value.py_obj_type.?, ">>") catch std.debug.panic("Python ABI Math Error for >>\n", .{});
    }
    if (toIntVal(a)) |ai| {
        if (toIntVal(b)) |bi| {
            if (bi < 0) return error.ValueError;
            if (bi >= 64) return Dynamic.initInt(if (ai < 0) -1 else 0);
            return Dynamic.initInt(ai >> @as(u6, @intCast(bi)));
        }
    }
    if (try @import("numeric/int.zig").tryWideBinOp(.shr, a, b)) |res| return res;
    return error.TypeError;
}

pub fn bitNot(a: Dynamic) Dynamic {
    if (a.value == .i64_type) {
        return Dynamic.initInt(~a.value.i64_type);
    } else if (a.value == .bool_type) {
        const v: i64 = if (a.value.bool_type) 1 else 0;
        return Dynamic.initInt(~v);
    } else if (@import("numeric/int.zig").asWideInt(a)) |w| {
        return @import("numeric/int.zig").fromWideInt(~w);
    } else if (a.value == .zig_obj_type) {
        if (@import("dynamic/zig_obj.zig").tryUnaryOp(a, .invert)) |res| return res;
    } else if (a.value == .dict_type) {
        if (a.value.dict_type.get(Dynamic.initStr("__invert__"))) |inv_fn| {
            const args = [_]Dynamic{a};
            if (inv_fn.value == .func_type_slice) {
                if (inv_fn.value.func_type_slice(arena.alloc, &args, null) catch null) |res| return res;
            }
        }
    }
    std.debug.panic("TypeError: bad operand type for unary ~\n", .{});
}
