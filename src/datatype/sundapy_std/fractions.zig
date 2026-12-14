const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

const Frac = struct { n: i128, d: i128 };

fn gcd128(a: u128, b: u128) u128 {
    var x = a;
    var y = b;
    while (y != 0) {
        const t = x % y;
        x = y;
        y = t;
    }
    return if (x == 0) 1 else x;
}

fn norm(n_in: i128, d_in: i128) !Frac {
    if (d_in == 0) return error.ZeroDivisionError;
    if (n_in == 0) return .{ .n = 0, .d = 1 };
    if (n_in == std.math.minInt(i128) or d_in == std.math.minInt(i128)) return error.OverflowError;
    var n = n_in;
    var d = d_in;
    if (d < 0) {
        n = -n;
        d = -d;
    }
    const g: i128 = @intCast(gcd128(@abs(n), @abs(d)));
    return .{ .n = @divTrunc(n, g), .d = @divTrunc(d, g) };
}

fn dynFromI128(v: i128) Dynamic {
    if (v >= std.math.minInt(i64) and v <= std.math.maxInt(i64)) return Dynamic.initInt(@intCast(v));
    return .{ .value = .{ .i128_type = v } };
}

fn i128FromDyn(v: Dynamic) ?i128 {
    return switch (v.value) {
        .i128_type => |x| x,
        .u128_type => |x| @intCast(@min(x, @as(u128, std.math.maxInt(i128)))),
        .i64_type, .i32_type, .i16_type, .i8_type, .u64_type, .u32_type, .u16_type, .u8_type => v.toInt(),
        .bool_type => |b| if (b) 1 else 0,
        else => null,
    };
}

fn parseDecPart(raw: []const u8) !Frac {
    const s = std.mem.trim(u8, raw, " \t\r\n");
    if (s.len == 0) return error.ValueError;
    const sign: i128 = if (s[0] == '-') -1 else 1;
    const rest = if (s[0] == '-' or s[0] == '+') s[1..] else s;
    if (rest.len == 0) return error.ValueError;
    var mant = rest;
    var exp_part: i32 = 0;
    if (std.mem.indexOfAny(u8, rest, "eE")) |ep| {
        mant = rest[0..ep];
        if (ep + 1 >= rest.len) return error.ValueError;
        exp_part = std.fmt.parseInt(i32, rest[ep + 1 ..], 10) catch return error.ValueError;
    }
    var coeff: i128 = 0;
    var frac_d: i32 = 0;
    var dot = false;
    var any_dig = false;
    for (mant) |c| {
        if (c == '_') continue;
        if (c == '.') {
            if (dot) return error.ValueError;
            dot = true;
            continue;
        }
        if (c < '0' or c > '9') return error.ValueError;
        any_dig = true;
        coeff = std.math.add(i128, std.math.mul(i128, coeff, 10) catch return error.OverflowError, c - '0') catch return error.OverflowError;
        if (dot) frac_d += 1;
    }
    if (!any_dig) return error.ValueError;
    const adj: i64 = @as(i64, exp_part) - @as(i64, frac_d);
    var n = std.math.mul(i128, sign, coeff) catch return error.OverflowError;
    var d: i128 = 1;
    if (adj > 0) {
        var i: i64 = 0;
        while (i < adj) : (i += 1) n = std.math.mul(i128, n, 10) catch return error.OverflowError;
    } else if (adj < 0) {
        var i: i64 = 0;
        while (i < -adj) : (i += 1) d = std.math.mul(i128, d, 10) catch return error.OverflowError;
    }
    return norm(n, d);
}

fn parseFracStr(raw: []const u8) !Frac {
    const s = std.mem.trim(u8, raw, " \t\r\n");
    if (std.mem.indexOfScalar(u8, s, '/')) |slash| {
        const ns = std.mem.trim(u8, s[0..slash], " \t");
        const ds = std.mem.trim(u8, s[slash + 1 ..], " \t");
        if (ns.len == 0 or ds.len == 0 or std.mem.indexOfScalar(u8, ds, '/') != null) return error.ValueError;
        const n = std.fmt.parseInt(i128, ns, 10) catch return error.ValueError;
        const d = std.fmt.parseInt(i128, ds, 10) catch return error.ValueError;
        return norm(n, d);
    }
    return parseDecPart(s);
}

fn floatToFrac(f: f64) !Frac {
    if (std.math.isNan(f)) return error.ValueError;
    if (std.math.isInf(f)) return error.OverflowError;
    if (f == 0.0) return .{ .n = 0, .d = 1 };
    const bits: u64 = @bitCast(f);
    const sign: i128 = if ((bits >> 63) != 0) -1 else 1;
    const raw_exp: i32 = @intCast((bits >> 52) & 0x7ff);
    const mant_bits: u64 = bits & ((@as(u64, 1) << 52) - 1);
    var m: u64 = if (raw_exp == 0) mant_bits else mant_bits | (@as(u64, 1) << 52);
    var e: i32 = (if (raw_exp == 0) @as(i32, 1) else raw_exp) - 1023 - 52;
    const tz: u6 = @intCast(@ctz(m));
    m >>= tz;
    e += tz;
    if (e >= 0 and e <= 73) return .{ .n = sign * (@as(i128, m) << @intCast(e)), .d = 1 };
    if (e < 0 and -e <= 125) return .{ .n = sign * @as(i128, m), .d = @as(i128, 1) << @intCast(-e) };
    var buf: [64]u8 = undefined;
    return parseDecPart(std.fmt.bufPrint(&buf, "{d}", .{f}) catch return error.ValueError);
}

fn toFrac(v: Dynamic) !Frac {
    if (i128FromDyn(v)) |iv| return .{ .n = iv, .d = 1 };
    return switch (v.value) {
        .dict_type => |d| {
            if (d.get(Dynamic.initStr("_fn"))) |nv| {
                const dv = d.get(Dynamic.initStr("_fd")) orelse Dynamic.initInt(1);
                return norm(i128FromDyn(nv) orelse 0, i128FromDyn(dv) orelse 1);
            }
            if (d.get(Dynamic.initStr("_dc"))) |c_dyn| {
                const m = (d.get(Dynamic.initStr("_dm")) orelse Dynamic.initInt(0)).toInt();
                if (((m >> 1) & 3) != 0) return error.ValueError;
                const coeff: i128 = @intCast(@min(if (c_dyn.value == .u128_type) c_dyn.value.u128_type else @as(u128, @intCast(@max(0, c_dyn.toInt()))), @as(u128, std.math.maxInt(i128))));
                const sign: i128 = if ((m & 1) != 0) -1 else 1;
                const exp: i64 = @as(i64, m >> 8);
                var n = std.math.mul(i128, sign, coeff) catch return error.OverflowError;
                var den: i128 = 1;
                if (exp > 0) {
                    var i: i64 = 0;
                    while (i < exp) : (i += 1) n = std.math.mul(i128, n, 10) catch return error.OverflowError;
                } else if (exp < 0) {
                    var i: i64 = 0;
                    while (i < -exp) : (i += 1) den = std.math.mul(i128, den, 10) catch return error.OverflowError;
                }
                return norm(n, den);
            }
            return error.TypeError;
        },
        .float_type => |f| floatToFrac(f),
        .str_type => |s| parseFracStr(s),
        else => error.TypeError,
    };
}

fn addFrac(a: Frac, b: Frac) !Frac {
    const g: i128 = @intCast(gcd128(@abs(a.d), @abs(b.d)));
    const ad = @divTrunc(a.d, g);
    const bd = @divTrunc(b.d, g);
    const t1 = std.math.mul(i128, a.n, bd) catch return error.OverflowError;
    const t2 = std.math.mul(i128, b.n, ad) catch return error.OverflowError;
    const num = std.math.add(i128, t1, t2) catch return error.OverflowError;
    const den = std.math.mul(i128, ad, b.d) catch return error.OverflowError;
    return norm(num, den);
}
fn subFrac(a: Frac, b: Frac) !Frac {
    if (b.n == std.math.minInt(i128)) return error.OverflowError;
    return addFrac(a, .{ .n = -b.n, .d = b.d });
}
fn mulFrac(a: Frac, b: Frac) !Frac {
    const g1: i128 = @intCast(gcd128(@abs(a.n), @abs(b.d)));
    const g2: i128 = @intCast(gcd128(@abs(b.n), @abs(a.d)));
    const num = std.math.mul(i128, @divTrunc(a.n, g1), @divTrunc(b.n, g2)) catch return error.OverflowError;
    const den = std.math.mul(i128, @divTrunc(a.d, g2), @divTrunc(b.d, g1)) catch return error.OverflowError;
    return norm(num, den);
}
fn divFrac(a: Frac, b: Frac) !Frac {
    if (b.n == 0) return error.ZeroDivisionError;
    return mulFrac(a, .{ .n = b.d, .d = b.n });
}
fn cmpFrac(a: Frac, b: Frac) i8 {
    const lhs: i256 = @as(i256, a.n) * @as(i256, b.d);
    const rhs: i256 = @as(i256, b.n) * @as(i256, a.d);
    return if (lhs < rhs) -1 else if (lhs > rhs) 1 else 0;
}

fn limitDenom(self: Frac, max_den: i128) !Frac {
    if (max_den < 1) return error.ValueError;
    if (self.d <= max_den) return self;
    var p0: i128 = 0; var q0: i128 = 1; var p1: i128 = 1; var q1: i128 = 0;
    var n = @as(i128, @intCast(@abs(self.n)));
    var d = self.d;
    while (true) {
        const a = @divFloor(n, d);
        const q2 = q0 + a * q1;
        if (q2 > max_den) break;
        const p2 = p0 + a * p1;
        p0 = p1; q0 = q1; p1 = p2; q1 = q2;
        const rem = n - a * d;
        n = d; d = rem;
        if (d == 0) break;
    }
    const k = @divFloor(max_den - q0, q1);
    const b1 = Frac{ .n = p0 + k * p1, .d = q0 + k * q1 };
    const b2 = Frac{ .n = p1, .d = q1 };
    const pos = Frac{ .n = @intCast(@abs(self.n)), .d = self.d };
    const d1 = try subFrac(b1, pos);
    const d2 = try subFrac(b2, pos);
    const best = if (@as(u256, @abs(d2.n)) * @as(u256, @abs(d1.d)) <= @as(u256, @abs(d1.n)) * @as(u256, @abs(d2.d))) b2 else b1;
    return norm(if (self.n < 0) -best.n else best.n, best.d);
}

const FracMethods = struct {
    fn add(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        if (ag[1].value == .float_type) return Dynamic.initFloat(fracToFloat(try toFrac(ag[0])) + ag[1].value.float_type);
        return makeFraction(a, try addFrac(try toFrac(ag[0]), try toFrac(ag[1])));
    }
    fn sub(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        if (ag[1].value == .float_type) return Dynamic.initFloat(fracToFloat(try toFrac(ag[0])) - ag[1].value.float_type);
        return makeFraction(a, try subFrac(try toFrac(ag[0]), try toFrac(ag[1])));
    }
    fn rsub(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        if (ag[1].value == .float_type) return Dynamic.initFloat(ag[1].value.float_type - fracToFloat(try toFrac(ag[0])));
        return makeFraction(a, try subFrac(try toFrac(ag[1]), try toFrac(ag[0])));
    }
    fn mul(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        if (ag[1].value == .float_type) return Dynamic.initFloat(fracToFloat(try toFrac(ag[0])) * ag[1].value.float_type);
        return makeFraction(a, try mulFrac(try toFrac(ag[0]), try toFrac(ag[1])));
    }
    fn truediv(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        if (ag[1].value == .float_type) return Dynamic.initFloat(fracToFloat(try toFrac(ag[0])) / ag[1].value.float_type);
        return makeFraction(a, try divFrac(try toFrac(ag[0]), try toFrac(ag[1])));
    }
    fn rtruediv(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        if (ag[1].value == .float_type) return Dynamic.initFloat(ag[1].value.float_type / fracToFloat(try toFrac(ag[0])));
        return makeFraction(a, try divFrac(try toFrac(ag[1]), try toFrac(ag[0])));
    }
    fn floordiv(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        const q = try divFrac(try toFrac(ag[0]), try toFrac(ag[1]));
        return dynFromI128(@divFloor(q.n, q.d));
    }
    fn rfloordiv(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        const q = try divFrac(try toFrac(ag[1]), try toFrac(ag[0]));
        return dynFromI128(@divFloor(q.n, q.d));
    }
    fn mod_op(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        const x = try toFrac(ag[0]); const y = try toFrac(ag[1]);
        const q = try divFrac(x, y);
        const fl = @divFloor(q.n, q.d);
        return makeFraction(a, try subFrac(x, try mulFrac(.{ .n = fl, .d = 1 }, y)));
    }
    fn rmod_op(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        const x = try toFrac(ag[1]); const y = try toFrac(ag[0]);
        const q = try divFrac(x, y);
        return makeFraction(a, try subFrac(x, try mulFrac(.{ .n = @divFloor(q.n, q.d), .d = 1 }, y)));
    }
    fn neg(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 1) return error.TypeError;
        const x = try toFrac(ag[0]);
        if (x.n == std.math.minInt(i128)) return error.OverflowError;
        return makeFraction(a, .{ .n = -x.n, .d = x.d });
    }
    fn eq_op(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        const x = try toFrac(ag[0]);
        const y = toFrac(ag[1]) catch return Dynamic.initBool(false);
        return Dynamic.initBool(x.n == y.n and x.d == y.d);
    }
    fn lt_op(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        return Dynamic.initBool(cmpFrac(try toFrac(ag[0]), try toFrac(ag[1])) < 0);
    }
    fn str_op(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 1) return error.TypeError;
        const x = try toFrac(ag[0]);
        const s = if (x.d == 1) try std.fmt.allocPrint(a, "{d}", .{x.n}) else try std.fmt.allocPrint(a, "{d}/{d}", .{ x.n, x.d });
        return Dynamic.initStr(s);
    }
    fn repr_op(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 1) return error.TypeError;
        const x = try toFrac(ag[0]);
        return Dynamic.initStr(try std.fmt.allocPrint(a, "Fraction({d}, {d})", .{ x.n, x.d }));
    }
    fn int_op(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 1) return error.TypeError;
        const x = try toFrac(ag[0]);
        return dynFromI128(@divTrunc(x.n, x.d));
    }
    fn float_op(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 1) return error.TypeError;
        return Dynamic.initFloat(fracToFloat(try toFrac(ag[0])));
    }
    fn bool_op(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 1) return error.TypeError;
        return Dynamic.initBool((try toFrac(ag[0])).n != 0);
    }
    fn limit_den(a: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 1) return error.TypeError;
        var md: i128 = if (ag.len > 1 and !ag[1].isNone()) (i128FromDyn(ag[1]) orelse 1000000) else 1000000;
        if (kw) |k| if (k.value == .dict_type) if (k.value.dict_type.get(Dynamic.initStr("max_denominator"))) |v| { md = i128FromDyn(v) orelse md; };
        return makeFraction(a, try limitDenom(try toFrac(ag[0]), md));
    }
    fn as_ratio(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 1) return error.TypeError;
        const x = try toFrac(ag[0]);
        return Dynamic.initTuple(a, &[_]Dynamic{ dynFromI128(x.n), dynFromI128(x.d) });
    }
};

fn fracToFloat(x: Frac) f64 {
    return @as(f64, @floatFromInt(x.n)) / @as(f64, @floatFromInt(x.d));
}

fn makeFraction(alloc: std.mem.Allocator, f: Frac) Dynamic {
    const d = Dynamic.initDict(alloc); const dt = d.value.dict_type;
    dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    dt.put(Dynamic.initStr("_fn"), .{ .value = .{ .i128_type = f.n } }) catch {};
    dt.put(Dynamic.initStr("_fd"), .{ .value = .{ .i128_type = f.d } }) catch {};
    dt.put(Dynamic.initStr("numerator"), dynFromI128(f.n)) catch {};
    dt.put(Dynamic.initStr("denominator"), dynFromI128(f.d)) catch {};
    const bind = [_]struct { []const u8, *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic }{
        .{ "__add__", FracMethods.add }, .{ "__radd__", FracMethods.add }, .{ "__sub__", FracMethods.sub }, .{ "__rsub__", FracMethods.rsub },
        .{ "__mul__", FracMethods.mul }, .{ "__rmul__", FracMethods.mul }, .{ "__truediv__", FracMethods.truediv }, .{ "__rtruediv__", FracMethods.rtruediv },
        .{ "__floordiv__", FracMethods.floordiv }, .{ "__rfloordiv__", FracMethods.rfloordiv }, .{ "__mod__", FracMethods.mod_op }, .{ "__rmod__", FracMethods.rmod_op },
        .{ "__neg__", FracMethods.neg }, .{ "__eq__", FracMethods.eq_op }, .{ "__lt__", FracMethods.lt_op },
        .{ "__str__", FracMethods.str_op }, .{ "__repr__", FracMethods.repr_op }, .{ "__int__", FracMethods.int_op },
        .{ "__float__", FracMethods.float_op }, .{ "__bool__", FracMethods.bool_op },
        .{ "limit_denominator", FracMethods.limit_den }, .{ "as_integer_ratio", FracMethods.as_ratio },
    };
    for (bind) |e| dt.put(Dynamic.initStr(e[0]), .{ .value = .{ .func_type_slice = e[1] } }) catch {};
    return d;
}

fn fn_Fraction(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    var num_arg: ?Dynamic = if (args.len > 0) args[0] else null;
    var den_arg: ?Dynamic = if (args.len > 1) args[1] else null;
    if (kw) |k| if (k.value == .dict_type) {
        if (num_arg == null) num_arg = k.value.dict_type.get(Dynamic.initStr("numerator"));
        if (den_arg == null) den_arg = k.value.dict_type.get(Dynamic.initStr("denominator"));
    };
    if (num_arg == null or num_arg.?.isNone()) {
        if (den_arg != null and !den_arg.?.isNone()) return error.TypeError;
        return makeFraction(alloc, .{ .n = 0, .d = 1 });
    }
    const a = try toFrac(num_arg.?);
    if (den_arg == null or den_arg.?.isNone()) return makeFraction(alloc, a);
    const b = try toFrac(den_arg.?);
    return makeFraction(alloc, try divFrac(a, b));
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Fraction")) return .{ .value = .{ .func_type_slice = fn_Fraction } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
