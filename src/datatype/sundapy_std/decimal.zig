const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const ROUND_HALF_EVEN = "ROUND_HALF_EVEN";
pub const ROUND_HALF_UP = "ROUND_HALF_UP";
pub const ROUND_HALF_DOWN = "ROUND_HALF_DOWN";
pub const ROUND_DOWN = "ROUND_DOWN";
pub const ROUND_UP = "ROUND_UP";
pub const ROUND_FLOOR = "ROUND_FLOOR";
pub const ROUND_CEILING = "ROUND_CEILING";
pub const ROUND_05UP = "ROUND_05UP";

const sync = @import("datatype/dynamic/sync.zig");
var ctx_mtx: sync.Mutex = .{};
var global_ctx: ?Dynamic = null;

fn lockCtx() void {
    ctx_mtx.lock();
}

fn makeCtxDict(alloc: std.mem.Allocator, prec: i64, rounding: []const u8) Dynamic {
    const d = Dynamic.initDict(alloc);
    d.value.dict_type.put(Dynamic.initStr("prec"), Dynamic.initInt(prec)) catch {};
    d.value.dict_type.put(Dynamic.initStr("rounding"), Dynamic.initStr(rounding)) catch {};
    return d;
}

fn ensureCtx() Dynamic {
    lockCtx();
    defer ctx_mtx.unlock();
    if (global_ctx) |c| return c;
    global_ctx = makeCtxDict(std.heap.c_allocator, 28, ROUND_HALF_EVEN);
    return global_ctx.?;
}

fn getPrec() u32 {
    if (ensureCtx().value.dict_type.get(Dynamic.initStr("prec"))) |p| {
        const v = p.toInt();
        return if (v < 1) 1 else if (v > 38) 38 else @intCast(v);
    }
    return 28;
}

fn getRounding(ov: ?Dynamic) []const u8 {
    if (ov) |o| if (o.value == .str_type) return o.value.str_type;
    if (ensureCtx().value.dict_type.get(Dynamic.initStr("rounding"))) |r| if (r.value == .str_type) return r.value.str_type;
    return ROUND_HALF_EVEN;
}

const DecVal = struct { coeff: u128 = 0, exp: i32 = 0, sign: u8 = 0, kind: u8 = 0 };

fn numDigits(v: u128) u32 {
    var x = v; var n: u32 = 0;
    while (x > 0) : (x /= 10) n += 1;
    return n;
}

fn pow10(n: u32) u128 {
    var r: u128 = 1; var i: u32 = 0;
    while (i < n and i < 38) : (i += 1) r *= 10;
    return r;
}

fn roundQuotient(q: u128, rem: u128, div: u128, sign: u8, mode: []const u8) u128 {
    if (rem == 0 or div == 0) return q;
    const diff = div - rem;
    const cmp: i8 = if (rem > diff) 1 else if (rem == diff) 0 else -1;
    const inc = if (std.mem.eql(u8, mode, ROUND_DOWN)) false
    else if (std.mem.eql(u8, mode, ROUND_UP)) true
    else if (std.mem.eql(u8, mode, ROUND_FLOOR)) (sign == 1)
    else if (std.mem.eql(u8, mode, ROUND_CEILING)) (sign == 0)
    else if (std.mem.eql(u8, mode, ROUND_HALF_UP)) (cmp >= 0)
    else if (std.mem.eql(u8, mode, ROUND_HALF_DOWN)) (cmp > 0)
    else if (std.mem.eql(u8, mode, ROUND_05UP)) ((q % 10) == 0 or (q % 10) == 5)
    else (cmp > 0 or (cmp == 0 and (q & 1) == 1));
    return if (inc) q +| 1 else q;
}

fn roundToPrec(d: DecVal, prec: u32, mode: []const u8) DecVal {
    if (d.kind != 0 or d.coeff == 0) return d;
    const digs = numDigits(d.coeff);
    if (digs <= prec) return d;
    const drop = digs - prec;
    const p = pow10(drop);
    return .{ .coeff = roundQuotient(d.coeff / p, d.coeff % p, p, d.sign, mode), .exp = d.exp + @as(i32, @intCast(drop)), .sign = d.sign, .kind = 0 };
}

fn parseDecStr(raw: []const u8) !DecVal {
    const s = std.mem.trim(u8, raw, " \t\r\n");
    if (s.len == 0) return error.InvalidOperation;
    const sign: u8 = if (s[0] == '-') 1 else 0;
    const rest = if (s[0] == '-' or s[0] == '+') s[1..] else s;
    if (rest.len == 0) return error.InvalidOperation;
    if (std.ascii.eqlIgnoreCase(rest, "inf") or std.ascii.eqlIgnoreCase(rest, "infinity")) return .{ .sign = sign, .kind = 1 };
    if (std.ascii.eqlIgnoreCase(rest, "nan") or std.ascii.eqlIgnoreCase(rest, "snan")) return .{ .sign = sign, .kind = 2 };
    var mant = rest;
    var exp_part: i32 = 0;
    if (std.mem.indexOfAny(u8, rest, "eE")) |ep| {
        mant = rest[0..ep];
        if (ep + 1 >= rest.len) return error.InvalidOperation;
        exp_part = std.fmt.parseInt(i32, rest[ep + 1 ..], 10) catch return error.InvalidOperation;
    }
    var coeff: u128 = 0; var frac: i32 = 0; var dot = false; var any_dig = false;
    for (mant) |c| {
        if (c == '_') continue;
        if (c == '.') { if (dot) return error.InvalidOperation; dot = true; continue; }
        if (c < '0' or c > '9') return error.InvalidOperation;
        any_dig = true;
        if (coeff <= (std.math.maxInt(u128) - 9) / 10) { coeff = coeff * 10 + (c - '0'); if (dot) frac += 1; } else if (!dot) exp_part += 1;
    }
    if (!any_dig) return error.InvalidOperation;
    return .{ .coeff = coeff, .exp = exp_part - frac, .sign = sign, .kind = 0 };
}

fn toDecVal(v: Dynamic) !DecVal {
    return switch (v.value) {
        .dict_type => |d| {
            const c_dyn = d.get(Dynamic.initStr("_dc")) orelse return error.TypeError;
            const m = (d.get(Dynamic.initStr("_dm")) orelse Dynamic.initInt(0)).toInt();
            const coeff: u128 = if (c_dyn.value == .u128_type) c_dyn.value.u128_type else @intCast(@max(0, c_dyn.toInt()));
            return .{ .coeff = coeff, .sign = @intCast(m & 1), .kind = @intCast((m >> 1) & 3), .exp = @truncate(m >> 8) };
        },
        .i64_type, .i32_type, .i16_type, .i8_type, .u64_type, .u32_type, .u16_type, .u8_type => blk: {
            const iv = v.toInt();
            break :blk .{ .coeff = @abs(iv), .exp = 0, .sign = if (iv < 0) 1 else 0, .kind = 0 };
        },
        .bool_type => |b| .{ .coeff = if (b) 1 else 0, .exp = 0, .sign = 0, .kind = 0 },
        .float_type => |f| blk: {
            const sign: u8 = if (std.math.signbit(f)) 1 else 0;
            if (std.math.isNan(f)) break :blk .{ .sign = sign, .kind = 2 };
            if (std.math.isInf(f)) break :blk .{ .sign = sign, .kind = 1 };
            var buf: [64]u8 = undefined;
            break :blk try parseDecStr(std.fmt.bufPrint(&buf, "{d}", .{f}) catch return error.InvalidOperation);
        },
        .str_type => |s| parseDecStr(s),
        .tuple_type => |t| blk: {
            if (t.items.len != 3) return error.InvalidOperation;
            const sign: u8 = if (t.items[0].toInt() != 0) 1 else 0;
            if (t.items[2].value == .str_type) break :blk .{ .sign = sign, .kind = if (std.mem.eql(u8, t.items[2].value.str_type, "F")) 1 else 2 };
            var coeff: u128 = 0; var i: usize = 0; var extra_exp: i64 = 0;
            while (i < t.items[1].len()) : (i += 1) {
                const dig: u128 = @intCast(@min(9, @max(0, t.items[1].getItem(i).toInt())));
                if (coeff <= (std.math.maxInt(u128) - 9) / 10) coeff = coeff * 10 + dig else extra_exp += 1;
            }
            const raw_exp = std.math.clamp(t.items[2].toInt() +| extra_exp, std.math.minInt(i32) + 64, std.math.maxInt(i32) - 64);
            break :blk .{ .coeff = coeff, .exp = @intCast(raw_exp), .sign = sign, .kind = 0 };
        },
        else => error.TypeError,
    };
}

fn formatDec(alloc: std.mem.Allocator, d: DecVal) ![]const u8 {
    if (d.kind == 2) return if (d.sign == 1) "-NaN" else "NaN";
    if (d.kind == 1) return if (d.sign == 1) "-Infinity" else "Infinity";
    var dbuf: [48]u8 = undefined;
    const digs = std.fmt.bufPrint(&dbuf, "{d}", .{d.coeff}) catch "0";
    var out = std.ArrayList(u8).empty;
    if (d.sign == 1) try out.append(alloc, '-');
    const dlen: i64 = @intCast(digs.len);
    const adj: i64 = @as(i64, d.exp) + dlen - 1;
    if (d.exp <= 0 and adj >= -6) {
        if (d.exp == 0) try out.appendSlice(alloc, digs) else if (dlen > -@as(i64, d.exp)) {
            const sp: usize = @intCast(dlen + @as(i64, d.exp));
            try out.appendSlice(alloc, digs[0..sp]); try out.append(alloc, '.'); try out.appendSlice(alloc, digs[sp..]);
        } else {
            try out.appendSlice(alloc, "0.");
            var z: i64 = 0; while (z < -@as(i64, d.exp) - dlen) : (z += 1) try out.append(alloc, '0');
            try out.appendSlice(alloc, digs);
        }
    } else {
        try out.append(alloc, digs[0]);
        if (digs.len > 1) { try out.append(alloc, '.'); try out.appendSlice(alloc, digs[1..]); }
        var ebuf: [24]u8 = undefined;
        try out.appendSlice(alloc, if (adj >= 0) try std.fmt.bufPrint(&ebuf, "E+{d}", .{adj}) else try std.fmt.bufPrint(&ebuf, "E{d}", .{adj}));
    }
    return out.toOwnedSlice(alloc);
}

fn addSubDec(a: DecVal, b_in: DecVal, sub_op: bool) DecVal {
    const b = DecVal{ .coeff = b_in.coeff, .exp = b_in.exp, .sign = if (sub_op) b_in.sign ^ 1 else b_in.sign, .kind = b_in.kind };
    if (a.kind == 2 or b.kind == 2) return .{ .kind = 2 };
    if (a.kind == 1 or b.kind == 1) return if (a.kind == 1 and b.kind == 1 and a.sign != b.sign) .{ .kind = 2 } else if (a.kind == 1) a else b;
    var x = a; var y = b;
    const mode = getRounding(null);
    while (x.exp > y.exp) {
        if (x.coeff == 0) { x.exp = y.exp; break; }
        if (x.coeff <= std.math.maxInt(u128) / 10) { x.coeff *= 10; x.exp -= 1; } else if (y.coeff == 0) { y.exp = x.exp; break; } else { y.coeff = roundQuotient(y.coeff / 10, y.coeff % 10, 10, y.sign, mode); y.exp += 1; }
    }
    while (y.exp > x.exp) {
        if (y.coeff == 0) { y.exp = x.exp; break; }
        if (y.coeff <= std.math.maxInt(u128) / 10) { y.coeff *= 10; y.exp -= 1; } else if (x.coeff == 0) { x.exp = y.exp; break; } else { x.coeff = roundQuotient(x.coeff / 10, x.coeff % 10, 10, x.sign, mode); x.exp += 1; }
    }
    const res: DecVal = if (x.sign == y.sign) .{ .coeff = x.coeff +| y.coeff, .exp = x.exp, .sign = x.sign }
    else if (x.coeff >= y.coeff) .{ .coeff = x.coeff - y.coeff, .exp = x.exp, .sign = if (x.coeff == y.coeff) 0 else x.sign }
    else .{ .coeff = y.coeff - x.coeff, .exp = x.exp, .sign = y.sign };
    return roundToPrec(res, getPrec(), mode);
}

fn mulDec(a: DecVal, b: DecVal) DecVal {
    const s = a.sign ^ b.sign;
    if (a.kind == 2 or b.kind == 2) return .{ .kind = 2 };
    if (a.kind == 1 or b.kind == 1) return if ((a.kind == 0 and a.coeff == 0) or (b.kind == 0 and b.coeff == 0)) .{ .kind = 2 } else .{ .sign = s, .kind = 1 };
    var prod: u256 = @as(u256, a.coeff) * @as(u256, b.coeff);
    var exp: i32 = @intCast(std.math.clamp(@as(i64, a.exp) + @as(i64, b.exp), std.math.minInt(i32) + 64, std.math.maxInt(i32) - 64));
    while (prod > std.math.maxInt(u128)) { prod = (prod + 5) / 10; exp += 1; }
    return roundToPrec(.{ .coeff = @intCast(prod), .exp = exp, .sign = s }, getPrec(), getRounding(null));
}

fn divDec(a: DecVal, b: DecVal) !DecVal {
    const s = a.sign ^ b.sign;
    if (a.kind == 2 or b.kind == 2 or (a.kind == 1 and b.kind == 1)) return .{ .kind = 2 };
    if (b.kind == 1) return .{ .sign = s };
    if (a.kind == 1) return .{ .sign = s, .kind = 1 };
    if (b.coeff == 0) return error.ZeroDivisionError;
    if (a.coeff == 0) return .{ .sign = s };
    const prec = getPrec(); const div256: u256 = b.coeff;
    var q: u128 = a.coeff / b.coeff; var rem: u256 = a.coeff % b.coeff;
    var exp: i32 = @intCast(std.math.clamp(@as(i64, a.exp) - @as(i64, b.exp), std.math.minInt(i32) + 64, std.math.maxInt(i32) - 64));
    while (rem != 0 and numDigits(q) < prec) {
        rem *= 10; q = q * 10 + @as(u128, @intCast(rem / div256)); rem %= div256; exp -= 1;
    }
    const mode = getRounding(null);
    if (rem != 0) q = roundQuotient(q, @intCast(rem), b.coeff, s, mode);
    var res = roundToPrec(.{ .coeff = q, .exp = exp, .sign = s }, prec, mode);
    while (res.exp > 0 and numDigits(res.coeff) < prec and res.coeff <= std.math.maxInt(u128) / 10) { res.coeff *= 10; res.exp -= 1; }
    return res;
}

fn cmpDec(a: DecVal, b: DecVal) ?i8 {
    if (a.kind == 2 or b.kind == 2) return null;
    if (a.kind == 0 and b.kind == 0 and a.coeff == 0 and b.coeff == 0) return 0;
    if (a.sign != b.sign) return if (a.sign == 1) -1 else 1;
    if (a.kind == 1 and b.kind == 1) return 0;
    if (a.kind == 1) return if (a.sign == 1) -1 else 1;
    if (b.kind == 1) return if (b.sign == 1) 1 else -1;
    const diff = addSubDec(a, b, true);
    return if (diff.coeff == 0) 0 else if (diff.sign == 1) -1 else 1;
}

fn quantizeDec(d: DecVal, target_exp: i32, mode: []const u8) DecVal {
    if (d.kind != 0) return d;
    var res = d;
    if (res.coeff == 0) { res.exp = target_exp; return res; }
    while (res.exp > target_exp and res.coeff <= std.math.maxInt(u128) / 10) { res.coeff *= 10; res.exp -= 1; }
    if (res.exp < target_exp) {
        const diff = @as(i64, target_exp) - @as(i64, res.exp);
        if (diff >= 39) res.coeff = roundQuotient(0, if (res.coeff > 0) 1 else 0, 10, res.sign, mode)
        else { const p = pow10(@intCast(diff)); res.coeff = roundQuotient(res.coeff / p, res.coeff % p, p, res.sign, mode); }
        res.exp = target_exp;
    }
    return res;
}

const DecMethods = struct {
    fn add(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return makeDecimal(a, addSubDec(try toDecVal(ag[0]), try toDecVal(ag[1]), false)); }
    fn sub(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return makeDecimal(a, addSubDec(try toDecVal(ag[0]), try toDecVal(ag[1]), true)); }
    fn rsub(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return makeDecimal(a, addSubDec(try toDecVal(ag[1]), try toDecVal(ag[0]), true)); }
    fn mul(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return makeDecimal(a, mulDec(try toDecVal(ag[0]), try toDecVal(ag[1]))); }
    fn truediv(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return makeDecimal(a, try divDec(try toDecVal(ag[0]), try toDecVal(ag[1]))); }
    fn rtruediv(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return makeDecimal(a, try divDec(try toDecVal(ag[1]), try toDecVal(ag[0]))); }
    fn floordiv(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return makeDecimal(a, quantizeDec(try divDec(try toDecVal(ag[0]), try toDecVal(ag[1])), 0, ROUND_DOWN)); }
    fn rfloordiv(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return makeDecimal(a, quantizeDec(try divDec(try toDecVal(ag[1]), try toDecVal(ag[0])), 0, ROUND_DOWN)); }
    fn mod_op(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const x = try toDecVal(ag[0]); const y = try toDecVal(ag[1]);
        return makeDecimal(a, addSubDec(x, mulDec(quantizeDec(try divDec(x, y), 0, ROUND_DOWN), y), true));
    }
    fn rmod_op(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const x = try toDecVal(ag[1]); const y = try toDecVal(ag[0]);
        return makeDecimal(a, addSubDec(x, mulDec(quantizeDec(try divDec(x, y), 0, ROUND_DOWN), y), true));
    }
    fn neg(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        var x = try toDecVal(ag[0]); if (x.kind != 2 and !(x.kind == 0 and x.coeff == 0)) x.sign ^= 1; return makeDecimal(a, x);
    }
    fn eq_op(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const x = try toDecVal(ag[0]); const y = toDecVal(ag[1]) catch return Dynamic.initBool(false);
        return Dynamic.initBool((cmpDec(x, y) orelse 1) == 0);
    }
    fn lt_op(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return Dynamic.initBool((cmpDec(try toDecVal(ag[0]), try toDecVal(ag[1])) orelse return error.InvalidOperation) < 0);
    }
    fn str_op(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initStr(try formatDec(a, try toDecVal(ag[0]))); }
    fn repr_op(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initStr(try std.fmt.allocPrint(a, "Decimal('{s}')", .{try formatDec(a, try toDecVal(ag[0]))})); }
    fn int_op(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const q = quantizeDec(try toDecVal(ag[0]), 0, ROUND_DOWN);
        const iv: i64 = @intCast(@min(q.coeff, @as(u128, std.math.maxInt(i64))));
        return Dynamic.initInt(if (q.sign == 1) -iv else iv);
    }
    fn float_op(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initFloat(std.fmt.parseFloat(f64, try formatDec(a, try toDecVal(ag[0]))) catch 0.0); }
    fn bool_op(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { const x = try toDecVal(ag[0]); return Dynamic.initBool(x.kind != 0 or x.coeff != 0); }
    fn quantize(a: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
        var r_ov: ?Dynamic = if (ag.len > 2) ag[2] else null;
        if (r_ov == null and kw != null and kw.?.value == .dict_type) r_ov = kw.?.value.dict_type.get(Dynamic.initStr("rounding"));
        return makeDecimal(a, quantizeDec(try toDecVal(ag[0]), (try toDecVal(ag[1])).exp, getRounding(r_ov)));
    }
    fn to_integral(a: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
        const x = try toDecVal(ag[0]);
        var r_ov: ?Dynamic = if (ag.len > 1) ag[1] else null;
        if (r_ov == null and kw != null and kw.?.value == .dict_type) r_ov = kw.?.value.dict_type.get(Dynamic.initStr("rounding"));
        return makeDecimal(a, if (x.exp < 0) quantizeDec(x, 0, getRounding(r_ov)) else quantizeDec(x, 0, ROUND_DOWN));
    }
    fn normalize(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        var x = try toDecVal(ag[0]);
        if (x.kind == 0) { if (x.coeff == 0) x.exp = 0 else while (x.coeff > 0 and x.coeff % 10 == 0) { x.coeff /= 10; x.exp += 1; } }
        return makeDecimal(a, x);
    }
    fn copy_abs(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { var x = try toDecVal(ag[0]); x.sign = 0; return makeDecimal(a, x); }
    fn copy_negate(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { var x = try toDecVal(ag[0]); x.sign ^= 1; return makeDecimal(a, x); }
    fn is_nan(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool((try toDecVal(ag[0])).kind == 2); }
    fn is_inf(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool((try toDecVal(ag[0])).kind == 1); }
    fn is_zero(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { const x = try toDecVal(ag[0]); return Dynamic.initBool(x.kind == 0 and x.coeff == 0); }
    fn is_signed(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool((try toDecVal(ag[0])).sign == 1); }
    fn as_tuple(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const x = try toDecVal(ag[0]);
        var dbuf: [48]u8 = undefined;
        const ds = if (x.kind == 0) (std.fmt.bufPrint(&dbuf, "{d}", .{x.coeff}) catch "0") else if (x.kind == 1) "0" else "";
        const di = try a.alloc(Dynamic, ds.len);
        for (ds, 0..) |ch, i| di[i] = Dynamic.initInt(ch - '0');
        const exp_dyn = if (x.kind == 0) Dynamic.initInt(x.exp) else if (x.kind == 1) Dynamic.initStr("F") else Dynamic.initStr("n");
        return Dynamic.initTuple(a, &[_]Dynamic{ Dynamic.initInt(x.sign), Dynamic.initTupleSlice(a, di), exp_dyn });
    }
};

fn makeDecimal(alloc: std.mem.Allocator, val: DecVal) Dynamic {
    const d = Dynamic.initDict(alloc); const dt = d.value.dict_type;
    dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    dt.put(Dynamic.initStr("_dc"), .{ .value = .{ .u128_type = val.coeff } }) catch {};
    dt.put(Dynamic.initStr("_dm"), Dynamic.initInt((@as(i64, val.exp) << 8) | (@as(i64, val.kind) << 1) | @as(i64, val.sign))) catch {};
    const bind = [_]struct { []const u8, *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic }{
        .{ "__add__", DecMethods.add }, .{ "__radd__", DecMethods.add }, .{ "__sub__", DecMethods.sub }, .{ "__rsub__", DecMethods.rsub },
        .{ "__mul__", DecMethods.mul }, .{ "__rmul__", DecMethods.mul }, .{ "__truediv__", DecMethods.truediv }, .{ "__rtruediv__", DecMethods.rtruediv },
        .{ "__floordiv__", DecMethods.floordiv }, .{ "__rfloordiv__", DecMethods.rfloordiv }, .{ "__mod__", DecMethods.mod_op }, .{ "__rmod__", DecMethods.rmod_op },
        .{ "__neg__", DecMethods.neg }, .{ "__eq__", DecMethods.eq_op }, .{ "__lt__", DecMethods.lt_op }, .{ "__str__", DecMethods.str_op }, .{ "__repr__", DecMethods.repr_op },
        .{ "__int__", DecMethods.int_op }, .{ "__float__", DecMethods.float_op }, .{ "__bool__", DecMethods.bool_op },
        .{ "quantize", DecMethods.quantize }, .{ "to_integral_value", DecMethods.to_integral }, .{ "normalize", DecMethods.normalize },
        .{ "copy_abs", DecMethods.copy_abs }, .{ "copy_negate", DecMethods.copy_negate }, .{ "is_nan", DecMethods.is_nan },
        .{ "is_infinite", DecMethods.is_inf }, .{ "is_zero", DecMethods.is_zero }, .{ "is_signed", DecMethods.is_signed }, .{ "as_tuple", DecMethods.as_tuple },
    };
    for (bind) |e| dt.put(Dynamic.initStr(e[0]), .{ .value = .{ .func_type_slice = e[1] } }) catch {};
    return d;
}

fn fn_Decimal(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return makeDecimal(alloc, if (args.len == 0 or args[0].isNone()) .{} else try toDecVal(args[0]));
}
fn fn_Context(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    var prec: i64 = if (args.len > 0 and !args[0].isNone()) args[0].toInt() else 28;
    var rnd: []const u8 = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else ROUND_HALF_EVEN;
    if (kw) |k| if (k.value == .dict_type) {
        if (k.value.dict_type.get(Dynamic.initStr("prec"))) |p| prec = p.toInt();
        if (k.value.dict_type.get(Dynamic.initStr("rounding"))) |r| if (r.value == .str_type) { rnd = r.value.str_type; };
    };
    return makeCtxDict(alloc, prec, rnd);
}
fn fn_getcontext(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return ensureCtx(); }
fn fn_setcontext(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0 and args[0].value == .dict_type) { lockCtx(); defer ctx_mtx.unlock(); global_ctx = args[0]; }
    return Dynamic.initNone();
}
fn fn_localcontext(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const cur = ensureCtx(); const mgr = Dynamic.initDict(alloc); const dt = mgr.value.dict_type;
    dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    dt.put(Dynamic.initStr("_saved"), cur) catch {};
    dt.put(Dynamic.initStr("_next"), if (args.len > 0 and args[0].value == .dict_type) args[0] else makeCtxDict(alloc, getPrec(), getRounding(null))) catch {};
    dt.put(Dynamic.initStr("__enter__"), .{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            const n = if (a.len > 0 and a[0].value == .dict_type) (a[0].value.dict_type.get(Dynamic.initStr("_next")) orelse ensureCtx()) else ensureCtx();
            lockCtx(); defer ctx_mtx.unlock(); global_ctx = n; return n;
        }
    }.f } }) catch {};
    dt.put(Dynamic.initStr("__exit__"), .{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (a.len > 0 and a[0].value == .dict_type) {
                if (a[0].value.dict_type.get(Dynamic.initStr("_saved"))) |sv| { lockCtx(); defer ctx_mtx.unlock(); global_ctx = sv; }
            }
            return Dynamic.initBool(false);
        }
    }.f } }) catch {};
    return mgr;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Decimal")) return .{ .value = .{ .func_type_slice = fn_Decimal } };
    if (std.mem.eql(u8, attr, "Context")) return .{ .value = .{ .func_type_slice = fn_Context } };
    if (std.mem.eql(u8, attr, "getcontext")) return .{ .value = .{ .func_type_slice = fn_getcontext } };
    if (std.mem.eql(u8, attr, "setcontext")) return .{ .value = .{ .func_type_slice = fn_setcontext } };
    if (std.mem.eql(u8, attr, "localcontext")) return .{ .value = .{ .func_type_slice = fn_localcontext } };
    const modes = [_][]const u8{ ROUND_HALF_EVEN, ROUND_HALF_UP, ROUND_HALF_DOWN, ROUND_DOWN, ROUND_UP, ROUND_FLOOR, ROUND_CEILING, ROUND_05UP };
    for (modes) |m| if (std.mem.eql(u8, attr, m)) return Dynamic.initStr(m);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
