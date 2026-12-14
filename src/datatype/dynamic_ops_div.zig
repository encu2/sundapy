const std = @import("std");
const Dynamic = @import("dynamic.zig").Dynamic;
const arena = @import("arena.zig");

inline fn tryDictBinOp(lhs: Dynamic, rhs: Dynamic, dunder: []const u8) ?Dynamic {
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

pub fn div(a: Dynamic, b: Dynamic) anyerror!Dynamic {
    if (a.value == .i64_type and b.value == .i64_type) {
        if (b.value.i64_type == 0) return error.ZeroDivisionError;
        return Dynamic.initFloat(@as(f64, @floatFromInt(a.value.i64_type)) / @as(f64, @floatFromInt(b.value.i64_type)));
    }
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) {
        if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .truediv, .rtruediv)) |res| return res;
    }
    if (tryDictBinOp(a, b, "__truediv__")) |res| return res;
    if (tryDictBinOp(b, a, "__rtruediv__")) |res| return res;
    if (a.value == .py_obj_type) {
        return try @import("python_abi.zig").sundapyBridge.doMath(a.value.py_obj_type.?, b, "/");
    }
    if (b.value == .py_obj_type) {
        return try @import("python_abi.zig").sundapyBridge.doMathReverse(a, b.value.py_obj_type.?, "/");
    }
    if (try @import("numeric/int.zig").tryWideDiv(a, b)) |res| return res;

    switch (a.value) {
        .i64_type => |av| {
            switch (b.value) {
                .i64_type => |bv| {
                    if (bv == 0) return error.ZeroDivisionError;
                    return Dynamic.initFloat(@as(f64, @floatFromInt(av)) / @as(f64, @floatFromInt(bv)));
                },
                .bool_type => |bv| {
                    if (!bv) return error.ZeroDivisionError;
                    return Dynamic.initFloat(@floatFromInt(av));
                },
                .float_type => |bv| {
                    if (bv == 0.0) return error.ZeroDivisionError;
                    return Dynamic.initFloat(@as(f64, @floatFromInt(av)) / bv);
                },
                else => return error.TypeError,
            }
        },
        .bool_type => |av| {
            const af: f64 = if (av) 1.0 else 0.0;
            switch (b.value) {
                .i64_type => |bv| {
                    if (bv == 0) return error.ZeroDivisionError;
                    return Dynamic.initFloat(af / @as(f64, @floatFromInt(bv)));
                },
                .bool_type => |bv| {
                    if (!bv) return error.ZeroDivisionError;
                    return Dynamic.initFloat(af);
                },
                .float_type => |bv| {
                    if (bv == 0.0) return error.ZeroDivisionError;
                    return Dynamic.initFloat(af / bv);
                },
                else => return error.TypeError,
            }
        },
        .float_type => |av| {
            switch (b.value) {
                .i64_type => |bv| {
                    if (bv == 0) return error.ZeroDivisionError;
                    return Dynamic.initFloat(av / @as(f64, @floatFromInt(bv)));
                },
                .bool_type => |bv| {
                    if (!bv) return error.ZeroDivisionError;
                    return Dynamic.initFloat(av);
                },
                .float_type => |bv| {
                    if (bv == 0.0) return error.ZeroDivisionError;
                    return Dynamic.initFloat(av / bv);
                },
                else => return error.TypeError,
            }
        },
        else => return error.TypeError,
    }
}

pub fn floorDiv(a: Dynamic, b: Dynamic) anyerror!Dynamic {
    if (a.value == .i64_type and b.value == .i64_type) {
        const bv = b.value.i64_type;
        if (bv == 0) return error.ZeroDivisionError;
        if (bv == -1 and a.value.i64_type == std.math.minInt(i64)) return .{ .value = .{ .i128_type = -@as(i128, a.value.i64_type) } };
        return Dynamic.initInt(@divFloor(a.value.i64_type, bv));
    }
    if (tryDictBinOp(a, b, "__floordiv__")) |res| return res;
    if (tryDictBinOp(b, a, "__rfloordiv__")) |res| return res;
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) {
        if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .floordiv, .rfloordiv)) |res| return res;
    }
    if (a.value == .py_obj_type) {
        return try @import("python_abi.zig").sundapyBridge.doMath(a.value.py_obj_type.?, b, "//");
    }
    if (b.value == .py_obj_type) {
        return try @import("python_abi.zig").sundapyBridge.doMathReverse(a, b.value.py_obj_type.?, "//");
    }
    if (try @import("numeric/int.zig").tryWideBinOp(.floordiv, a, b)) |res| return res;

    switch (a.value) {
        .i64_type => |av| {
            switch (b.value) {
                .i64_type => |bv| {
                    if (bv == 0) return error.ZeroDivisionError;
                    if (bv == -1 and av == std.math.minInt(i64)) return .{ .value = .{ .i128_type = -@as(i128, av) } };
                    return Dynamic.initInt(@divFloor(av, bv));
                },
                .bool_type => |bv| {
                    if (!bv) return error.ZeroDivisionError;
                    return Dynamic.initInt(av);
                },
                .float_type => |bv| {
                    if (bv == 0.0) return error.ZeroDivisionError;
                    return Dynamic.initFloat(@floor(@as(f64, @floatFromInt(av)) / bv));
                },
                else => return error.TypeError,
            }
        },
        .bool_type => |av| {
            const ai: i64 = if (av) 1 else 0;
            switch (b.value) {
                .i64_type => |bv| {
                    if (bv == 0) return error.ZeroDivisionError;
                    return Dynamic.initInt(@divFloor(ai, bv));
                },
                .bool_type => |bv| {
                    if (!bv) return error.ZeroDivisionError;
                    return Dynamic.initInt(ai);
                },
                .float_type => |bv| {
                    if (bv == 0.0) return error.ZeroDivisionError;
                    return Dynamic.initFloat(@floor(@as(f64, @floatFromInt(ai)) / bv));
                },
                else => return error.TypeError,
            }
        },
        .float_type => |av| {
            switch (b.value) {
                .i64_type => |bv| {
                    if (bv == 0) return error.ZeroDivisionError;
                    return Dynamic.initFloat(@floor(av / @as(f64, @floatFromInt(bv))));
                },
                .bool_type => |bv| {
                    if (!bv) return error.ZeroDivisionError;
                    return Dynamic.initFloat(@floor(av));
                },
                .float_type => |bv| {
                    if (bv == 0.0) return error.ZeroDivisionError;
                    return Dynamic.initFloat(@floor(av / bv));
                },
                else => return error.TypeError,
            }
        },
        else => return error.TypeError,
    }
}

pub fn mod(a: Dynamic, b: Dynamic) anyerror!Dynamic {
    if (a.value == .i64_type and b.value == .i64_type) {
        const bv = b.value.i64_type;
        if (bv == 0) return error.ZeroDivisionError;
        if (bv == -1) return Dynamic.initInt(0);
        return Dynamic.initInt(@mod(a.value.i64_type, bv));
    }
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) {
        if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .mod, .rmod)) |res| return res;
    }
    if (tryDictBinOp(a, b, "__mod__")) |res| return res;
    if (tryDictBinOp(b, a, "__rmod__")) |res| return res;
    if (a.value == .py_obj_type) {
        return try @import("python_abi.zig").sundapyBridge.doMath(a.value.py_obj_type.?, b, "%");
    }
    if (b.value == .py_obj_type) {
        return try @import("python_abi.zig").sundapyBridge.doMathReverse(a, b.value.py_obj_type.?, "%");
    }
    if (try @import("numeric/int.zig").tryWideBinOp(.mod, a, b)) |res| return res;

    switch (a.value) {
        .i64_type => |av| {
            switch (b.value) {
                .i64_type => |bv| {
                    if (bv == 0) return error.ZeroDivisionError;
                    if (bv == -1) return Dynamic.initInt(0);
                    return Dynamic.initInt(@mod(av, bv));
                },
                .bool_type => |bv| {
                    if (!bv) return error.ZeroDivisionError;
                    return Dynamic.initInt(0);
                },
                .float_type => |bv| {
                    if (bv == 0.0) return error.ZeroDivisionError;
                    const af: f64 = @floatFromInt(av);
                    return Dynamic.initFloat(af - @floor(af / bv) * bv);
                },
                else => return error.TypeError,
            }
        },
        .bool_type => |av| {
            const ai: i64 = if (av) 1 else 0;
            switch (b.value) {
                .i64_type => |bv| {
                    if (bv == 0) return error.ZeroDivisionError;
                    if (bv == -1) return Dynamic.initInt(0);
                    return Dynamic.initInt(@mod(ai, bv));
                },
                .bool_type => |bv| {
                    if (!bv) return error.ZeroDivisionError;
                    return Dynamic.initInt(0);
                },
                .float_type => |bv| {
                    if (bv == 0.0) return error.ZeroDivisionError;
                    const af: f64 = @floatFromInt(ai);
                    return Dynamic.initFloat(af - @floor(af / bv) * bv);
                },
                else => return error.TypeError,
            }
        },
        .float_type => |av| {
            switch (b.value) {
                .i64_type => |bv| {
                    if (bv == 0) return error.ZeroDivisionError;
                    const bf: f64 = @floatFromInt(bv);
                    return Dynamic.initFloat(av - @floor(av / bf) * bf);
                },
                .bool_type => |bv| {
                    if (!bv) return error.ZeroDivisionError;
                    return Dynamic.initFloat(av - @floor(av));
                },
                .float_type => |bv| {
                    if (bv == 0.0) return error.ZeroDivisionError;
                    return Dynamic.initFloat(av - @floor(av / bv) * bv);
                },
                else => return error.TypeError,
            }
        },
        else => return error.TypeError,
    }
}
