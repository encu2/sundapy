const std = @import("std");
const arena = @import("arena.zig");
const ops = @import("rt_strict_ops.zig");

// SundaPy Pure-Static Runtime Helpers (zero `dynamic.zig` dependency)
pub const _sundapy_abi_fallback: void = {};
pub const _sundapy_strict_matmul = ops._sundapy_strict_matmul;
pub const _sundapy_strict_binop = ops._sundapy_strict_binop;
pub const _sundapy_strict_unary = ops._sundapy_strict_unary;
pub const _sundapy_struct_str = ops._sundapy_struct_str;
pub const _sundapy_struct_len = ops._sundapy_struct_len;
pub const _sundapy_struct_getitem = ops._sundapy_struct_getitem;
pub const _sundapy_struct_setitem = ops._sundapy_struct_setitem;
pub const _sundapyDunderStruct = ops._sundapyDunderStruct;
pub const _sundapyCallDunder = ops._sundapyCallDunder;
pub const _sundapyCallDunderRet = ops._sundapyCallDunderRet;
pub const _sundapy_strict_flush = ops._sundapy_strict_flush;
pub const _sundapy_strict_print_ex = ops._sundapy_strict_print_ex;
pub const _sundapy_strict_print = ops._sundapy_strict_print;
pub const _sundapy_strict_float = ops._sundapy_strict_float;
pub const _sundapy_strict_int = ops._sundapy_strict_int;
pub const _sundapy_strict_bool = ops._sundapy_strict_bool;
pub const _sundapy_cast = ops._sundapy_cast;

pub inline fn _sundapy_int_to_float(comptime F: type, v: anytype) F {
    const T = @TypeOf(v);
    if (comptime T == comptime_int or @typeInfo(T).int.bits <= 128) return @as(F, @floatFromInt(v));
    if (v == 0) return 0.0;
    const info = @typeInfo(T).int;
    const neg = if (comptime info.signedness == .signed) v < 0 else false;
    const U = @Int(.unsigned, info.bits);
    const mag: U = if (comptime info.signedness == .signed) @abs(v) else v;
    const bit_len: u16 = info.bits - @as(u16, @clz(mag));
    if (bit_len <= 64) {
        const f: F = @floatFromInt(@as(u64, @truncate(mag)));
        return if (neg) -f else f;
    }
    const max_bits: u16 = std.math.floatExponentMax(F) + 1;
    if (bit_len > max_bits) return if (neg) -std.math.inf(F) else std.math.inf(F);
    const shift: u16 = bit_len - (std.math.floatMantissaBits(F) + 3);
    const sh: std.math.Log2Int(U) = @intCast(shift);
    const top: u64 = @truncate(mag >> sh);
    const sticky: u64 = @intFromBool((mag & ((@as(U, 1) << sh) - 1)) != 0);
    const f: F = std.math.ldexp(@as(F, @floatFromInt(top | sticky)), @as(i32, shift));
    return if (neg) -f else f;
}

pub inline fn _sundapy_to_f64(v: anytype) f64 {
    const T = @TypeOf(v);
    if (T == comptime_int or @typeInfo(T) == .int) return _sundapy_int_to_float(f64, v);
    if (T == comptime_float or @typeInfo(T) == .float) return @as(f64, @floatCast(v));
    if (T == bool) return if (v) 1.0 else 0.0;
    return 0.0;
}

pub inline fn _sundapy_pow(pa: anytype, pb: anytype) ops.PowRet(@TypeOf(pa), @TypeOf(pb)) {
    const RetT = ops.PowRet(@TypeOf(pa), @TypeOf(pb));
    if (comptime RetT == f64) return std.math.pow(f64, _sundapy_to_f64(pa), _sundapy_to_f64(pb));
    if (comptime @TypeOf(pb) == comptime_int) {
        if (comptime pb < 0) return 0;
        return std.math.pow(RetT, @as(RetT, @intCast(pa)), @as(RetT, @intCast(pb)));
    }
    if (comptime @typeInfo(@TypeOf(pb)).int.signedness == .signed) {
        if (pb < 0) return 0;
    }
    return std.math.pow(RetT, @as(RetT, @intCast(pa)), @as(RetT, @intCast(pb)));
}

pub inline fn _sundapy_shl(a: anytype, b: anytype) if (@TypeOf(a) == comptime_int) i64 else @TypeOf(a) {
    const T = if (@TypeOf(a) == comptime_int) i64 else @TypeOf(a);
    return @as(T, a) << @as(std.math.Log2Int(T), @intCast(b));
}
pub inline fn _sundapy_shr(a: anytype, b: anytype) if (@TypeOf(a) == comptime_int) i64 else @TypeOf(a) {
    const T = if (@TypeOf(a) == comptime_int) i64 else @TypeOf(a);
    return @as(T, a) >> @as(std.math.Log2Int(T), @intCast(b));
}
pub inline fn _sundapy_param_type(comptime fi: anytype, comptime idx: usize) ?type { return if (idx < fi.param_types.len) fi.param_types[idx] else null; }

pub inline fn _sundapy_div(a: anytype, b: anytype) if ((@TypeOf(a) == f32 or @TypeOf(b) == f32) and @TypeOf(a) != f64 and @TypeOf(b) != f64) f32 else f64 {
    const TA = @TypeOf(a);
    const TB = @TypeOf(b);
    if (comptime ((TA == f32 or TB == f32) and TA != f64 and TB != f64)) {
        const fa: f32 = if (comptime (TA == comptime_int or @typeInfo(TA) == .int)) _sundapy_int_to_float(f32, a) else @floatCast(a);
        const fb: f32 = if (comptime (TB == comptime_int or @typeInfo(TB) == .int)) _sundapy_int_to_float(f32, b) else @floatCast(b);
        return fa / fb;
    }
    return _sundapy_to_f64(a) / _sundapy_to_f64(b);
}
pub inline fn _sundapy_to_c_arg(comptime TargetT: type, c_in: anytype) TargetT {
    const ValT = @TypeOf(c_in);
    if (ValT == TargetT) return c_in;
    if (@typeInfo(TargetT) == .@"struct" and @hasDecl(TargetT, "fromAny")) return TargetT.fromAny(c_in);
    if (@typeInfo(ValT) == .@"struct" and @hasDecl(ValT, "asInt")) {
        if (@typeInfo(TargetT) == .int) return @intCast(c_in.asInt());
        if (@typeInfo(TargetT) == .float) return @floatCast(c_in.asFloat());
        if (TargetT == bool) return c_in.toBool();
    }
    if (@typeInfo(TargetT) == .int and (@typeInfo(ValT) == .int or ValT == comptime_int)) return @intCast(c_in);
    if (@typeInfo(TargetT) == .float and (@typeInfo(ValT) == .int or ValT == comptime_int)) return _sundapy_int_to_float(TargetT, c_in);
    if (@typeInfo(TargetT) == .float and (@typeInfo(ValT) == .float or ValT == comptime_float)) return @floatCast(c_in);
    return c_in;
}
pub inline fn _sundapy_cast_param(comptime OptT: ?type, c_in: anytype) if (OptT) |Tc| Tc else @TypeOf(c_in) {
    return if (comptime OptT) |Tc| _sundapy_to_c_arg(Tc, c_in) else c_in;
}
pub fn StrictCallPayload(comptime FnT: type) type {
    const R = @typeInfo(FnT).@"fn".return_type orelse void;
    return if (@typeInfo(R) == .error_union) @typeInfo(R).error_union.payload else R;
}
fn StrictCallObjRet(comptime T: type) type {
    if (_sundapyDunderStruct(T, "__call__") != null) return _sundapyCallDunderRet(T, "__call__");
    return StrictCallPayload(if (@typeInfo(T) == .@"fn") T else @typeInfo(T).pointer.child);
}

pub fn InitArgsTuple(comptime T: type, comptime FnT: type, comptime ArgsT: type, comptime DefT: type) type {
    const pt = @typeInfo(FnT).@"fn".param_types;
    const af = @typeInfo(ArgsT).@"struct".field_types;
    var ts: [pt.len]type = undefined;
    ts[0] = *T;
    for (pt[1..], 0..) |opt_t, i| {
        ts[i + 1] = opt_t orelse (if (i < af.len) (switch (af[i]) {
            comptime_int => i64,
            comptime_float => f64,
            else => af[i],
        }) else DefT);
    }
    return @Tuple(&ts);
}

pub inline fn _sundapy_construct_strict(comptime T: type, args: anytype) anyerror!T {
    if (comptime @hasDecl(T, "init")) {
        const ifn = T.init;
        const fi = @typeInfo(@TypeOf(ifn)).@"fn";
        if (comptime fi.is_generic) return @call(.auto, ifn, args);
        var cargs: std.meta.ArgsTuple(@TypeOf(ifn)) = undefined;
        inline for (0..fi.param_types.len) |pi| cargs[pi] = _sundapy_cast_param(fi.param_types[pi], args[pi]);
        return @call(.auto, ifn, cargs);
    }
    var obj: T = undefined;
    inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types, @typeInfo(T).@"struct".field_attrs) |fnm, ft, fa| {
        if (fa.default_value_ptr) |dp| @field(obj, fnm) = @as(*const ft, @ptrCast(@alignCast(dp))).*;
    }
    if (comptime @hasDecl(T, "__init__")) {
        const mfn = T.__init__;
        const fi = @typeInfo(@TypeOf(mfn)).@"fn";
        var margs: (if (fi.is_generic) InitArgsTuple(T, @TypeOf(mfn), @TypeOf(args), void) else std.meta.ArgsTuple(@TypeOf(mfn))) = undefined;
        margs[0] = &obj;
        inline for (1..fi.param_types.len) |pi| {
            margs[pi] = if (comptime pi - 1 < args.len)
                (if (comptime fi.param_types[pi] == null) @as(@TypeOf(margs[pi]), args[pi - 1]) else _sundapy_cast_param(fi.param_types[pi], args[pi - 1]))
            else {};
        }
        const ir = @call(.auto, mfn, margs);
        if (comptime @typeInfo(@TypeOf(ir)) == .error_union) _ = try ir;
    }
    return obj;
}

pub inline fn _sundapy_call_strict(callee: anytype, args: anytype) anyerror!(if (@TypeOf(callee) == type) callee else StrictCallObjRet(@TypeOf(callee))) {
    const T = @TypeOf(callee);
    if (T == type) return try _sundapy_construct_strict(callee, args);
    if (comptime _sundapyDunderStruct(T, "__call__") != null) return _sundapyCallDunder("__call__", callee, args);
    const FnT = if (@typeInfo(T) == .@"fn") T else @typeInfo(T).pointer.child;
    const fi = @typeInfo(FnT).@"fn";
    if (comptime fi.is_generic) {
        const r = @call(.auto, callee, args);
        return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
    }
    var cargs: std.meta.ArgsTuple(FnT) = undefined;
    inline for (0..fi.param_types.len) |pi| cargs[pi] = _sundapy_cast_param(fi.param_types[pi], args[pi]);
    const r = @call(.auto, callee, cargs);
    return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
}

inline fn isDuckDyn(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "builtin_getattr") and @hasDecl(T, "fromAny");
}

fn StrictMethodRet(comptime TPtrT: type, comptime method: []const u8) type {
    const Child = @typeInfo(TPtrT).pointer.child;
    const S = if (@typeInfo(Child) == .pointer) @typeInfo(Child).pointer.child else Child;
    if (isDuckDyn(S)) return S;
    const R = @typeInfo(@TypeOf(@field(S, method))).@"fn".return_type orelse void;
    return if (@typeInfo(R) == .error_union) @typeInfo(R).error_union.payload else R;
}

pub inline fn _sundapy_strict_method_call(tptr: anytype, comptime method: []const u8, args: anytype) anyerror!StrictMethodRet(@TypeOf(tptr), method) {
    const Child = @typeInfo(@TypeOf(tptr)).pointer.child;
    const S = if (@typeInfo(Child) == .pointer) @typeInfo(Child).pointer.child else Child;
    if (comptime isDuckDyn(S)) {
        var da: [args.len]S = undefined;
        inline for (0..args.len) |i| da[i] = S.fromAny(args[i]);
        const rfv = if (comptime @typeInfo(Child) == .pointer) tptr.*.builtin_getattr(method) else tptr.builtin_getattr(method);
        const fv = if (comptime @typeInfo(@TypeOf(rfv)) == .error_union) try rfv else rfv;
        return fv.builtin_call(arena.alloc, &da, null);
    }
    const mfn = @field(S, method);
    const fi = @typeInfo(@TypeOf(mfn)).@"fn";
    if (comptime fi.param_types.len == args.len and (fi.param_types.len == 0 or fi.param_types[0] != *S)) return try _sundapy_call_strict(mfn, args);
    var margs: std.meta.ArgsTuple(@TypeOf(mfn)) = undefined;
    margs[0] = if (@typeInfo(Child) == .pointer) tptr.* else if (comptime fi.param_types[0] != null and @typeInfo(fi.param_types[0].?) == .pointer) tptr else tptr.*;
    inline for (1..fi.param_types.len) |pi| margs[pi] = _sundapy_cast_param(fi.param_types[pi], args[pi - 1]);
    const r = @call(.auto, mfn, margs);
    return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
}

fn StrictModRet(comptime target: type, comptime method: []const u8) type {
    const d = @field(target, method);
    if (@TypeOf(d) == type) return d;
    return StrictCallPayload(@TypeOf(d));
}

pub inline fn _sundapy_strict_mod_call(comptime target: type, comptime method: []const u8, args: anytype) anyerror!StrictModRet(target, method) {
    const decl = @field(target, method);
    if (comptime @TypeOf(decl) == type) return try _sundapy_construct_strict(decl, args);
    return try _sundapy_call_strict(decl, args);
}

pub inline fn _sundapy_is_str(comptime T: type) bool {
    if (T == []const u8 or T == [:0]const u8 or T == []u8 or T == [:0]u8) return true;
    const info = @typeInfo(T);
    if (info == .pointer) {
        if (info.pointer.size == .slice and info.pointer.child == u8) return true;
        if (info.pointer.size == .one and @typeInfo(info.pointer.child) == .array and @typeInfo(info.pointer.child).array.child == u8) return true;
    }
    return false;
}

pub inline fn _sundapy_eq(a: anytype, b: anytype) bool {
    const TA = @TypeOf(a);
    const TB = @TypeOf(b);
    if (comptime _sundapyDunderStruct(TA, "__eq__") != null) return _sundapyCallDunder("__eq__", a, .{b}) catch false;
    if (comptime _sundapyDunderStruct(TB, "__eq__") != null) return _sundapyCallDunder("__eq__", b, .{a}) catch false;
    const sa = _sundapy_is_str(TA);
    const sb = _sundapy_is_str(TB);
    if (comptime sa and sb) return std.mem.eql(u8, a, b);
    if (comptime @typeInfo(TA) == .optional) {
        if (a) |va| return _sundapy_eq(va, b) else return b == null;
    }
    if (comptime @typeInfo(TB) == .optional) {
        if (b) |vb| return _sundapy_eq(a, vb) else return a == null;
    }
    if (comptime sa != sb) return false;
    if (comptime (@typeInfo(TA) == .int or TA == comptime_int) and (@typeInfo(TB) == .int or TB == comptime_int)) {
        return ops._sundapy_cmp_int("==", a, b);
    }
    if (comptime (@typeInfo(TA) == .float or TA == comptime_float) and (@typeInfo(TB) == .int or TB == comptime_int)) return a == _sundapy_to_f64(b);
    if (comptime (@typeInfo(TA) == .int or TA == comptime_int) and (@typeInfo(TB) == .float or TB == comptime_float)) return _sundapy_to_f64(a) == b;
    if (comptime (@typeInfo(TA) == .float or TA == comptime_float) and (@typeInfo(TB) == .float or TB == comptime_float)) return a == b;
    if (comptime TA == bool and (@typeInfo(TB) == .int or TB == comptime_int)) return ops._sundapy_cmp_int("==", @as(u8, @intFromBool(a)), b);
    if (comptime (@typeInfo(TA) == .int or TA == comptime_int) and TB == bool) return ops._sundapy_cmp_int("==", a, @as(u8, @intFromBool(b)));
    if (comptime TA == bool and (@typeInfo(TB) == .float or TB == comptime_float)) return @as(f64, @floatFromInt(@intFromBool(a))) == b;
    if (comptime (@typeInfo(TA) == .float or TA == comptime_float) and TB == bool) return a == @as(f64, @floatFromInt(@intFromBool(b)));
    if (comptime TA == TB and @typeInfo(TA) != .@"struct" and @typeInfo(TA) != .array) return a == b;
    return false;
}

pub inline fn _sundapy_ne(a: anytype, b: anytype) bool { return !_sundapy_eq(a, b); }
pub inline fn _sundapy_strict_abs(v: anytype) @TypeOf(v) {
    const T = @TypeOf(v);
    if (comptime T == comptime_float or @typeInfo(T) == .float) return @abs(v);
    if (comptime T == comptime_int or (@typeInfo(T) == .int and @typeInfo(T).int.signedness == .signed)) return if (v < 0) -v else v;
    return v;
}
pub inline fn _sundapy_strict_round(v: anytype) i64 { return @as(i64, @intFromFloat(@round(_sundapy_to_f64(v)))); }
pub inline fn _sundapy_strict_round_n(v: anytype, ndigits: anytype) f64 {
    const factor = std.math.pow(f64, 10.0, @as(f64, @floatFromInt(@as(i64, @intCast(ndigits)))));
    return @round(_sundapy_to_f64(v) * factor) / factor;
}
pub inline fn _sundapy_strict_str(a: std.mem.Allocator, v: anytype) []const u8 {
    const T = @TypeOf(v);
    if (comptime _sundapyDunderStruct(T, "__str__") != null or _sundapyDunderStruct(T, "__repr__") != null) return _sundapy_struct_str(a, v);
    if (comptime _sundapy_is_str(T)) return v;
    if (comptime T == bool) return if (v) "True" else "False";
    if (comptime T == comptime_int or @typeInfo(T) == .int or T == comptime_float or @typeInfo(T) == .float) return std.fmt.allocPrint(a, "{d}", .{v}) catch "";
    return std.fmt.allocPrint(a, "{any}", .{v}) catch "";
}
pub inline fn _sundapy_strict_len(v: anytype) i64 {
    return if (comptime _sundapyDunderStruct(@TypeOf(v), "__len__") != null) _sundapy_struct_len(v) else @as(i64, @intCast(v.len));
}

fn StrictIdxRet(comptime T: type) type {
    if (_sundapyDunderStruct(T, "__getitem__") != null) return anyerror!_sundapyCallDunderRet(T, "__getitem__");
    const ti = @typeInfo(T);
    if (ti == .pointer and ti.pointer.size == .slice) return ti.pointer.child;
    if (ti == .pointer and ti.pointer.size == .one and @typeInfo(ti.pointer.child) == .array) return @typeInfo(ti.pointer.child).array.child;
    if (ti == .array) return ti.array.child;
    @compileError("unsupported subscript target in strict mode");
}

pub inline fn _sundapy_strict_index(target: anytype, idx: anytype) StrictIdxRet(@TypeOf(target)) {
    if (comptime _sundapyDunderStruct(@TypeOf(target), "__getitem__") != null) return _sundapy_struct_getitem(target, idx);
    const i: i64 = @intCast(idx);
    const n = target.len;
    const u: usize = if (i < 0) n - @as(usize, @intCast(-i)) else @as(usize, @intCast(i));
    return target[u];
}

fn StrictSliceRet(comptime T: type) type {
    const ti = @typeInfo(T);
    if (ti == .pointer and ti.pointer.size == .slice) return T;
    if (ti == .pointer and ti.pointer.size == .one and @typeInfo(ti.pointer.child) == .array) return []const @typeInfo(ti.pointer.child).array.child;
    return T;
}

pub inline fn _sundapy_strict_slice(target: anytype, sopt: anytype, eopt: anytype) StrictSliceRet(@TypeOf(target)) {
    const n: isize = @intCast(target.len);
    var lo: isize = if (@TypeOf(sopt) == @TypeOf(null)) 0 else @intCast(sopt);
    var hi: isize = if (@TypeOf(eopt) == @TypeOf(null)) n else @intCast(eopt);
    if (lo < 0) lo += n;
    if (hi < 0) hi += n;
    lo = std.math.clamp(lo, 0, n);
    hi = std.math.clamp(hi, lo, n);
    return target[@intCast(lo)..@intCast(hi)];
}
pub inline fn _sundapy_strict_setattr(tptr: anytype, comptime attr: []const u8, val: anytype) anyerror!void {
    const Child = @typeInfo(@TypeOf(tptr)).pointer.child;
    if (@typeInfo(Child) == .pointer) {
        const GC = @typeInfo(Child).pointer.child;
        if (@hasDecl(GC, "set_" ++ attr)) {
            const sf = @field(GC, "set_" ++ attr);
            const r = sf(tptr.*, _sundapy_cast_param(@typeInfo(@TypeOf(sf)).@"fn".param_types[1], val));
            if (comptime @typeInfo(@TypeOf(r)) == .error_union) _ = try r;
            return;
        }
        @field(tptr.*.*, attr) = _sundapy_to_c_arg(@FieldType(GC, attr), val);
        return;
    }
    if (@hasDecl(Child, "set_" ++ attr)) {
        const sf = @field(Child, "set_" ++ attr);
        const r = sf(tptr, _sundapy_cast_param(@typeInfo(@TypeOf(sf)).@"fn".param_types[1], val));
        if (comptime @typeInfo(@TypeOf(r)) == .error_union) _ = try r;
        return;
    }
    @field(tptr.*, attr) = _sundapy_to_c_arg(@FieldType(Child, attr), val);
}
pub inline fn _sundapy_strict_setitem(tptr: anytype, idx: anytype, val: anytype) anyerror!void {
    const Child = @typeInfo(@TypeOf(tptr)).pointer.child;
    if (comptime _sundapyDunderStruct(Child, "__setitem__") != null) return _sundapy_struct_setitem(tptr, idx, val);
    const i: i64 = @intCast(idx);
    const n = tptr.*.len;
    const u: usize = if (i < 0) n - @as(usize, @intCast(-i)) else @as(usize, @intCast(i));
    tptr.*[u] = _sundapy_to_c_arg(@TypeOf(tptr.*[0]), val);
}
fn StrictGetattrRet(comptime T: type, comptime attr: []const u8) type {
    const ti = @typeInfo(T);
    const S = if (ti == .pointer and ti.pointer.size == .one) ti.pointer.child else T;
    const si = @typeInfo(S);
    if ((si == .@"struct" or si == .@"union") and @hasDecl(S, "__sundapy_prop_" ++ attr)) {
        const R = @typeInfo(@TypeOf(@field(S, attr))).@"fn".return_type orelse void;
        return if (@typeInfo(R) == .error_union) R else anyerror!R;
    }
    return if (@hasField(S, attr)) @FieldType(S, attr) else @TypeOf(@field(S, attr));
}
pub inline fn _sundapy_strict_getattr(target: anytype, comptime attr: []const u8) StrictGetattrRet(@TypeOf(target), attr) {
    const T = @TypeOf(target);
    const ti = @typeInfo(T);
    const S = if (ti == .pointer and ti.pointer.size == .one) ti.pointer.child else T;
    const si = @typeInfo(S);
    if (comptime (si == .@"struct" or si == .@"union") and @hasDecl(S, "__sundapy_prop_" ++ attr)) {
        var mut_v = target;
        const f = @field(S, attr);
        const r = if (comptime ti == .pointer and ti.pointer.size == .one) f(target) else f(&mut_v);
        return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
    }
    return @field(target, attr);
}
fn SimdSliceRet(comptime PtrT: type) type {
    const pi = @typeInfo(PtrT).pointer;
    const P = pi.child;
    const ti = @typeInfo(P);
    if (ti == .pointer and ti.pointer.size == .slice) return P;
    if (ti == .array) return if (pi.attrs.@"const") []const ti.array.child else []ti.array.child;
    if (ti == .@"struct" and @hasField(P, "items")) return @FieldType(P, "items");
    return []const u8;
}
pub inline fn _sundapy_simd_slice(p: anytype) SimdSliceRet(@TypeOf(p)) {
    const ti = @typeInfo(@typeInfo(@TypeOf(p)).pointer.child);
    if (comptime ti == .pointer and ti.pointer.size == .slice) return p.*;
    if (comptime ti == .array) return p[0..];
    if (comptime ti == .@"struct" and @hasField(@typeInfo(@TypeOf(p)).pointer.child, "items")) return p.items;
    return &.{};
}
pub inline fn _sundapy_simd_is_num(comptime T: type) bool {
    const ti = @typeInfo(T);
    return ti == .float or (ti == .int and ti.int.bits >= 8 and ti.int.bits <= 64);
}
pub inline fn _sundapy_exc_match(exc_type: []const u8, target: []const u8) bool {
    if (std.mem.eql(u8, target, "BaseException") or std.mem.eql(u8, exc_type, target)) return true;
    if (std.mem.eql(u8, exc_type, "BaseExceptionGroup")) return std.mem.eql(u8, target, "BaseExceptionGroup") or std.mem.eql(u8, target, "BaseException");
    if (std.mem.eql(u8, exc_type, "ExceptionGroup")) return std.mem.eql(u8, target, "ExceptionGroup") or std.mem.eql(u8, target, "BaseExceptionGroup") or std.mem.eql(u8, target, "Exception") or std.mem.eql(u8, target, "BaseException");
    if (std.mem.eql(u8, target, "Exception")) return !std.mem.eql(u8, exc_type, "KeyboardInterrupt") and !std.mem.eql(u8, exc_type, "SystemExit") and !std.mem.eql(u8, exc_type, "GeneratorExit") and !std.mem.eql(u8, exc_type, "BaseException");
    if (std.mem.eql(u8, target, "MemoryError")) return std.mem.eql(u8, exc_type, "OutOfMemory");
    if (std.mem.eql(u8, target, "LookupError")) return std.mem.eql(u8, exc_type, "KeyError") or std.mem.eql(u8, exc_type, "IndexError");
    if (std.mem.eql(u8, target, "ArithmeticError")) return std.mem.eql(u8, exc_type, "ZeroDivisionError") or std.mem.eql(u8, exc_type, "OverflowError") or std.mem.eql(u8, exc_type, "FloatingPointError");
    if (std.mem.eql(u8, target, "OSError")) return std.mem.eql(u8, exc_type, "FileNotFoundError") or std.mem.eql(u8, exc_type, "PermissionError") or std.mem.eql(u8, exc_type, "TimeoutError") or std.mem.eql(u8, exc_type, "EBADF") or std.mem.eql(u8, exc_type, "ConnectionError") or std.mem.eql(u8, exc_type, "BrokenPipeError") or std.mem.eql(u8, exc_type, "ConnectionResetError") or std.mem.eql(u8, exc_type, "ConnectionRefusedError") or std.mem.eql(u8, exc_type, "FileExistsError") or std.mem.eql(u8, exc_type, "IsADirectoryError") or std.mem.eql(u8, exc_type, "NotADirectoryError");
    return false;
}

