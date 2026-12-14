const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;
const arena = @import("../arena.zig");

pub const WideInt = union(enum) {
    s: i1024,
    u: u1024,
};

pub fn wideToI1025(w: *const WideInt) i1025 {
    return switch (w.*) {
        .s => |v| @as(i1025, v),
        .u => |v| @as(i1025, v),
    };
}

pub fn i1025ToF64(v: i1025) f64 {
    if (v == 0) return 0.0;
    const neg = v < 0;
    const mag: u1025 = @abs(v);
    const bit_len: u16 = 1025 - @as(u16, @clz(mag));
    if (bit_len <= 64) {
        const f: f64 = @floatFromInt(@as(u64, @truncate(mag)));
        return if (neg) -f else f;
    }
    if (bit_len > 1024) return if (neg) -std.math.inf(f64) else std.math.inf(f64);
    const shift: u16 = bit_len - 55;
    const sh: std.math.Log2Int(u1025) = @intCast(shift);
    const top: u64 = @truncate(mag >> sh);
    const sticky: u64 = @intFromBool((mag & ((@as(u1025, 1) << sh) - 1)) != 0);
    const f: f64 = std.math.ldexp(@as(f64, @floatFromInt(top | sticky)), @as(i32, shift));
    return if (neg) -f else f;
}

pub fn wideToFloat(w: *const WideInt) f64 {
    return i1025ToF64(wideToI1025(w));
}

pub fn wideToI64(w: *const WideInt) i64 {
    return switch (w.*) {
        .s => |v| std.math.cast(i64, v) orelse @truncate(v),
        .u => |v| std.math.cast(i64, v) orelse @bitCast(@as(u64, @truncate(v))),
    };
}

pub fn wideIsNonZero(w: *const WideInt) bool {
    return switch (w.*) {
        .s => |v| v != 0,
        .u => |v| v != 0,
    };
}

pub fn wideAllocPrint(alloc: std.mem.Allocator, w: *const WideInt) ![]u8 {
    return switch (w.*) {
        .s => |v| std.fmt.allocPrint(alloc, "{d}", .{v}),
        .u => |v| std.fmt.allocPrint(alloc, "{d}", .{v}),
    };
}

pub fn asWideInt(d: Dynamic) ?i1025 {
    return switch (d.value) {
        .i8_type => |v| v,
        .i16_type => |v| v,
        .i32_type => |v| v,
        .i64_type => |v| v,
        .i128_type => |v| v,
        .u8_type => |v| v,
        .u16_type => |v| v,
        .u32_type => |v| v,
        .u64_type => |v| v,
        .u128_type => |v| v,
        .wide_int_type => |w| wideToI1025(w),
        .bool_type => |b| if (b) @as(i1025, 1) else 0,
        else => null,
    };
}

pub fn tryFromWideInt(v: i1025) anyerror!Dynamic {
    if (std.math.cast(i64, v)) |iv| return Dynamic.initInt(iv);
    if (std.math.cast(i128, v)) |iv| return .{ .value = .{ .i128_type = iv } };
    if (std.math.cast(u128, v)) |uv| return .{ .value = .{ .u128_type = uv } };
    const p = try arena.alloc.create(WideInt);
    if (std.math.cast(i1024, v)) |iv| {
        p.* = .{ .s = iv };
    } else if (std.math.cast(u1024, v)) |uv| {
        p.* = .{ .u = uv };
    } else {
        arena.alloc.destroy(p);
        return error.OverflowError;
    }
    return .{ .value = .{ .wide_int_type = p } };
}

pub fn fromWideInt(v: i1025) Dynamic {
    return tryFromWideInt(v) catch Dynamic.initFloat(i1025ToF64(v));
}

pub fn parseWideIntStr(s: []const u8) !Dynamic {
    const t = std.mem.trim(u8, s, " \t\r\n");
    if (std.fmt.parseInt(i64, t, 10)) |v| return Dynamic.initInt(v) else |_| {}
    if (std.fmt.parseInt(i128, t, 10)) |v| return .{ .value = .{ .i128_type = v } } else |_| {}
    if (std.fmt.parseInt(u128, t, 10)) |v| return .{ .value = .{ .u128_type = v } } else |_| {}
    if (std.fmt.parseInt(i1024, t, 10)) |v| return try tryFromWideInt(v) else |_| {}
    if (std.fmt.parseInt(u1024, t, 10)) |v| return try tryFromWideInt(v) else |_| {}
    return error.ValueError;
}

pub const WideBinOp = enum { add, sub, mul, floordiv, mod, bit_and, bit_or, bit_xor, shl, shr };
pub const WideCmpOp = enum { eq, lt, le, gt, ge };

pub noinline fn tryWideBinOp(comptime op: WideBinOp, a: Dynamic, b: Dynamic) anyerror!?Dynamic {
    const wa = asWideInt(a);
    const wb = asWideInt(b);
    if (wa != null and wb != null) {
        const av = wa.?;
        const bv = wb.?;
        const res: i1025 = switch (op) {
            .add => blk: {
                const ov = @addWithOverflow(av, bv);
                if (ov[1] != 0) return error.OverflowError;
                break :blk ov[0];
            },
            .sub => blk: {
                const ov = @subWithOverflow(av, bv);
                if (ov[1] != 0) return error.OverflowError;
                break :blk ov[0];
            },
            .mul => blk: {
                const ov = @mulWithOverflow(av, bv);
                if (ov[1] != 0) return error.OverflowError;
                break :blk ov[0];
            },
            .floordiv => blk: {
                if (bv == 0) return error.ZeroDivisionError;
                if (av == std.math.minInt(i1025) and bv == -1) return error.OverflowError;
                break :blk @divFloor(av, bv);
            },
            .mod => blk: {
                if (bv == 0) return error.ZeroDivisionError;
                break :blk @mod(av, bv);
            },
            .bit_and => av & bv,
            .bit_or => av | bv,
            .bit_xor => av ^ bv,
            .shl => blk: {
                if (bv < 0) return error.ValueError;
                if (av == 0) break :blk 0;
                if (bv >= 1025) return error.OverflowError;
                const sh: std.math.Log2Int(i1025) = @intCast(bv);
                const shifted = av << sh;
                if ((shifted >> sh) != av) return error.OverflowError;
                break :blk shifted;
            },
            .shr => blk: {
                if (bv < 0) return error.ValueError;
                if (bv >= 1025) break :blk if (av < 0) -1 else 0;
                break :blk av >> @as(std.math.Log2Int(i1025), @intCast(bv));
            },
        };
        return try tryFromWideInt(res);
    }
    if (op == .add or op == .sub or op == .mul or op == .floordiv or op == .mod) {
        if ((wa != null and b.value == .float_type) or (a.value == .float_type and wb != null)) {
            const af: f64 = if (wa) |v| i1025ToF64(v) else a.value.float_type;
            const bf: f64 = if (wb) |v| i1025ToF64(v) else b.value.float_type;
            return switch (op) {
                .add => Dynamic.initFloat(af + bf),
                .sub => Dynamic.initFloat(af - bf),
                .mul => Dynamic.initFloat(af * bf),
                .floordiv => if (bf == 0.0) error.ZeroDivisionError else Dynamic.initFloat(@floor(af / bf)),
                .mod => if (bf == 0.0) error.ZeroDivisionError else Dynamic.initFloat(af - @floor(af / bf) * bf),
                else => null,
            };
        }
    }
    return null;
}

pub noinline fn tryWideDiv(a: Dynamic, b: Dynamic) anyerror!?Dynamic {
    const wa = asWideInt(a);
    const wb = asWideInt(b);
    if ((wa != null or a.value == .float_type) and (wb != null or b.value == .float_type)) {
        const af: f64 = if (wa) |v| i1025ToF64(v) else a.value.float_type;
        const bf: f64 = if (wb) |v| i1025ToF64(v) else b.value.float_type;
        if (bf == 0.0) return error.ZeroDivisionError;
        return Dynamic.initFloat(af / bf);
    }
    return null;
}

pub noinline fn tryWideCmp(comptime op: WideCmpOp, a: Dynamic, b: Dynamic) ?bool {
    const wa = asWideInt(a);
    const wb = asWideInt(b);
    if (wa != null and wb != null) {
        return switch (op) {
            .eq => wa.? == wb.?,
            .lt => wa.? < wb.?,
            .le => wa.? <= wb.?,
            .gt => wa.? > wb.?,
            .ge => wa.? >= wb.?,
        };
    }
    if ((wa != null and b.value == .float_type) or (a.value == .float_type and wb != null)) {
        const af: f64 = if (wa) |v| i1025ToF64(v) else a.value.float_type;
        const bf: f64 = if (wb) |v| i1025ToF64(v) else b.value.float_type;
        return switch (op) {
            .eq => af == bf,
            .lt => af < bf,
            .le => af <= bf,
            .gt => af > bf,
            .ge => af >= bf,
        };
    }
    return null;
}

pub noinline fn tryWidePow(a: Dynamic, b: Dynamic) anyerror!?Dynamic {
    const wa = asWideInt(a);
    const wb = asWideInt(b);
    if ((wa != null and b.value == .float_type) or (a.value == .float_type and wb != null)) {
        const af: f64 = if (wa) |v| i1025ToF64(v) else a.value.float_type;
        const bf: f64 = if (wb) |v| i1025ToF64(v) else b.value.float_type;
        return Dynamic.initFloat(std.math.pow(f64, af, bf));
    }
    const av = wa orelse return null;
    const bv = wb orelse return null;
    if (bv < 0) return Dynamic.initFloat(std.math.pow(f64, i1025ToF64(av), i1025ToF64(bv)));
    if (bv == 0) return Dynamic.initInt(1);
    if (av == 0) return Dynamic.initInt(0);
    if (av == 1) return Dynamic.initInt(1);
    if (av == -1) return Dynamic.initInt(if ((bv & 1) != 0) -1 else 1);
    var base: i1025 = av;
    var exp: i1025 = bv;
    var acc: i1025 = 1;
    while (exp > 0) : (exp >>= 1) {
        if ((exp & 1) != 0) {
            const ov = @mulWithOverflow(acc, base);
            if (ov[1] != 0) return error.OverflowError;
            acc = ov[0];
        }
        if (exp > 1) {
            const ov = @mulWithOverflow(base, base);
            if (ov[1] != 0) return error.OverflowError;
            base = ov[0];
        }
    }
    return try tryFromWideInt(acc);
}

/// Provides Python's int.bit_length() functionality for any int type
pub fn bit_length(val: anytype) u64 {
    const T = @TypeOf(val);
    const info = @typeInfo(T);
    if (info != .int) @compileError("bit_length expects an integer");
    
    if (val == 0) return 0;
    const abs_val = @abs(val);
    const bit_width = info.int.bits;
    return bit_width - @clz(abs_val);
}

/// Provides Python's int.bit_count() functionality for any int type
pub fn bit_count(val: anytype) u64 {
    const T = @TypeOf(val);
    if (@typeInfo(T) != .int) @compileError("bit_count expects an integer");
    
    const abs_val = @abs(val);
    return @popCount(abs_val);
}

test "i1025ToF64 exact IEEE-754 conversion across bit widths" {
    try std.testing.expectEqual(@as(f64, 0.0), i1025ToF64(0));
    try std.testing.expectEqual(@as(f64, -42.0), i1025ToF64(-42));
    try std.testing.expectEqual(std.math.ldexp(@as(f64, 1.0), 200), i1025ToF64(@as(i1025, 1) << 200));
    try std.testing.expectEqual(-std.math.ldexp(@as(f64, 1.0), 200), i1025ToF64(-(@as(i1025, 1) << 200)));
    try std.testing.expectEqual(std.math.ldexp(@as(f64, 1.0), 1023), i1025ToF64(@as(i1025, 1) << 1023));
    try std.testing.expect(std.math.isPositiveInf(i1025ToF64((@as(i1025, 1) << 1024) - 1)));
    try std.testing.expect(std.math.isNegativeInf(i1025ToF64(-((@as(i1025, 1) << 1024) - 1))));
}

