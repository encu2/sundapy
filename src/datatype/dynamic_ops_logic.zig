const std = @import("std");
const Dynamic = @import("dynamic.zig").Dynamic;
const arena = @import("arena.zig");

pub inline fn isTruthy(a: Dynamic) bool {
    return a.toBool();
}

pub inline fn logicAnd(a: Dynamic, b: Dynamic) Dynamic {
    if (isTruthy(a)) {
        return b;
    }
    return a;
}

pub inline fn logicOr(a: Dynamic, b: Dynamic) Dynamic {
    if (isTruthy(a)) {
        return a;
    }
    return b;
}

pub inline fn logicNot(a: Dynamic) Dynamic {
    return Dynamic.initBool(!isTruthy(a));
}

pub inline fn neg(a: Dynamic) Dynamic {
    switch (a.value) {
        .i64_type => |v| return if (v == std.math.minInt(i64)) .{ .value = .{ .i128_type = -@as(i128, v) } } else Dynamic.initInt(-v),
        .float_type => |v| return Dynamic.initFloat(-v),
        .bool_type => |v| return Dynamic.initInt(if (v) @as(i64, -1) else @as(i64, 0)),
        .zig_obj_type => {
            if (@import("dynamic/zig_obj.zig").tryUnaryOp(a, .neg)) |res| return res;
            std.debug.panic("TypeError: bad operand type for unary -\n", .{});
        },
        .dict_type => |d| {
            if (d.get(Dynamic.initStr("__neg__"))) |op_fn| {
                if (op_fn.value == .func_type_slice) {
                    const args = [_]Dynamic{a};
                    if (op_fn.value.func_type_slice(arena.alloc, &args, null) catch null) |res| return res;
                }
            }
            std.debug.panic("TypeError: bad operand type for unary -\n", .{});
        },
        .py_obj_type => {
            const m = a.getAbiAttribute("__neg__");
            if (!m.isNone()) {
                if (m.builtin_call(arena.alloc, &.{}, null) catch null) |res| return res;
            }
            std.debug.panic("TypeError: bad operand type for unary -\n", .{});
        },
        else => {
            if (@import("numeric/int.zig").asWideInt(a)) |w| return @import("numeric/int.zig").fromWideInt(-w);
            std.debug.panic("TypeError: bad operand type for unary -\n", .{});
        },
    }
}

pub inline fn pos(a: Dynamic) Dynamic {
    switch (a.value) {
        .i64_type, .float_type => return a,
        .bool_type => |v| return Dynamic.initInt(if (v) @as(i64, 1) else @as(i64, 0)),
        .zig_obj_type => {
            if (@import("dynamic/zig_obj.zig").tryUnaryOp(a, .pos)) |res| return res;
            std.debug.panic("TypeError: bad operand type for unary +\n", .{});
        },
        .dict_type => |d| {
            if (d.get(Dynamic.initStr("__pos__"))) |op_fn| {
                if (op_fn.value == .func_type_slice) {
                    const args = [_]Dynamic{a};
                    if (op_fn.value.func_type_slice(arena.alloc, &args, null) catch null) |res| return res;
                }
            }
            std.debug.panic("TypeError: bad operand type for unary +\n", .{});
        },
        .py_obj_type => {
            const m = a.getAbiAttribute("__pos__");
            if (!m.isNone()) {
                if (m.builtin_call(arena.alloc, &.{}, null) catch null) |res| return res;
            }
            std.debug.panic("TypeError: bad operand type for unary +\n", .{});
        },
        else => {
            if (@import("numeric/int.zig").asWideInt(a)) |w| return @import("numeric/int.zig").fromWideInt(w);
            std.debug.panic("TypeError: bad operand type for unary +\n", .{});
        },
    }
}
