const std = @import("std");
const arena = @import("arena.zig");
const dynamic = @import("dynamic.zig");
const Dynamic = dynamic.Dynamic;
const s = @import("rt_strict.zig");
const ops = @import("rt_dyn_ops.zig");
const lit = @import("rt_dyn_lit.zig");
const dnd = @import("rt_dyn_dunder.zig");

// ============================================================================
// SundaPy Dynamic-Mode Runtime Helpers
// Shared across all transpiled dynamic `.zig` modules to keep outputs slim & 1:1.
// ============================================================================

pub threadlocal var _sundapy_kw_arg: ?Dynamic = null;
pub const _sundapy_abi_fallback: Dynamic = Dynamic.initNone();

// Re-export pure-static helpers (single shared stdout buffer across modules)
pub const _sundapy_to_f64 = s._sundapy_to_f64;
pub const _sundapy_pow = s._sundapy_pow;
pub const _sundapy_shl = s._sundapy_shl;
pub const _sundapy_shr = s._sundapy_shr;
pub const _sundapy_param_type = s._sundapy_param_type;
pub const _sundapy_is_str = s._sundapy_is_str;
pub const _sundapy_strict_abs = s._sundapy_strict_abs;
pub const _sundapy_strict_round = s._sundapy_strict_round;
pub const _sundapy_strict_round_n = s._sundapy_strict_round_n;
pub const _sundapy_strict_getattr = s._sundapy_strict_getattr;
pub const _sundapy_strict_print = s._sundapy_strict_print;
pub const _sundapy_strict_print_ex = s._sundapy_strict_print_ex;
pub const _sundapy_strict_flush = s._sundapy_strict_flush;
pub const _sundapy_strict_float = s._sundapy_strict_float;
pub const _sundapy_strict_int = s._sundapy_strict_int;
pub const _sundapy_strict_bool = s._sundapy_strict_bool;
pub const _sundapy_cast = s._sundapy_cast;
pub const _sundapy_simd_slice = s._sundapy_simd_slice;
pub const _sundapy_simd_is_num = s._sundapy_simd_is_num;
pub const _sundapy_exc_match = s._sundapy_exc_match;

// Re-export dynamic ops & dunder helpers
pub const _sundapy_as_dyn = ops._sundapy_as_dyn;
pub const _sundapy_binop = ops._sundapy_binop;
pub const _sundapy_imatmul = ops._sundapy_imatmul;
pub const _sundapy_assign_to = ops._sundapy_assign_to;
pub const _sundapy_unary = ops._sundapy_unary;
pub const _sundapy_bool = ops._sundapy_bool;
pub const _sundapy_getitem = ops._sundapy_getitem;
pub const _sundapy_setitem = ops._sundapy_setitem;
pub const _sundapy_delitem = ops._sundapy_delitem;
pub const _sundapy_dyn_1 = ops._sundapy_dyn_1;
pub const _sundapy_iter_list = ops._sundapy_iter_list;
pub const _sundapy_zip = ops._sundapy_zip;
pub const _sundapy_dyn_1_alloc = ops._sundapy_dyn_1_alloc;
pub const _sundapy_dyn_2 = ops._sundapy_dyn_2;
pub const _sundapy_strict_str = ops._sundapy_strict_str;
pub const _sundapy_strict_len = ops._sundapy_strict_len;
pub const _sundapy_strict_index = ops._sundapy_strict_index;
pub const _sundapy_strict_slice = ops._sundapy_strict_slice;
pub const _sundapy_strict_setattr = ops._sundapy_strict_setattr;
pub const _sundapy_strict_setitem = ops._sundapy_strict_setitem;
pub const _sundapy_strict_matmul = ops._sundapy_strict_matmul;
pub const _sundapy_getattr = ops._sundapy_getattr;
pub const _sundapy_setattr = ops._sundapy_setattr;
pub const _sundapy_list = lit._sundapy_list;
pub const _sundapy_tuple = lit._sundapy_tuple;
pub const _sundapy_dict = lit._sundapy_dict;
pub const _sundapy_set = lit._sundapy_set;
pub const _sundapy_range = lit._sundapy_range;
pub const _sundapy_iter = lit._sundapy_iter;
pub const _SundapyIter = lit._SundapyIter;

pub const _sundapy_strict_binop = dnd._sundapy_strict_binop;
pub const _sundapy_strict_unary = dnd._sundapy_strict_unary;
pub const _sundapy_call_extra = dnd._sundapy_call_extra;
pub const _sundapyCallDunder = dnd._sundapyCallDunder;
pub const _sundapy_method_call = dnd._sundapy_method_call;
pub const _sundapy_mod_call = dnd._sundapy_mod_call;

pub inline fn _sundapy_div(a: anytype, b: anytype) if (@TypeOf(a) == Dynamic or @TypeOf(b) == Dynamic) Dynamic else if ((@TypeOf(a) == f32 or @TypeOf(b) == f32) and @TypeOf(a) != f64 and @TypeOf(b) != f64) f32 else f64 {
    const TA = @TypeOf(a);
    const TB = @TypeOf(b);
    if (comptime (TA == Dynamic or TB == Dynamic)) {
        const dr = Dynamic.fromAny(a).div(Dynamic.fromAny(b));
        return if (comptime @typeInfo(@TypeOf(dr)) == .error_union) (dr catch Dynamic.initNone()) else dr;
    }
    return s._sundapy_div(a, b);
}

pub inline fn _sundapy_to_c_arg(comptime TargetT: type, c_in: anytype) TargetT {
    const ValT = @TypeOf(c_in);
    if (ValT == TargetT) return c_in;
    if (TargetT == Dynamic) return Dynamic.fromAny(c_in);
    if (ValT == Dynamic) {
        if (@typeInfo(TargetT) == .int) return @intCast(c_in.asInt());
        if (@typeInfo(TargetT) == .float) return @floatCast(c_in.asFloat());
        if (TargetT == bool) return c_in.toBool();
        if (TargetT == []const u8 or TargetT == [:0]const u8) return c_in.value.str_type;
        if (TargetT == [*c]const u8 or TargetT == [*:0]const u8) return @ptrCast(c_in.value.str_type.ptr);
        if (TargetT == ?*anyopaque or TargetT == *anyopaque) return @ptrFromInt(@as(usize, @bitCast(c_in.asInt())));
    }
    return s._sundapy_to_c_arg(TargetT, c_in);
}

pub inline fn _sundapy_cast_param(comptime OptT: ?type, c_in: anytype) if (OptT) |Tc| Tc else @TypeOf(c_in) {
    return if (comptime OptT) |Tc| _sundapy_to_c_arg(Tc, c_in) else c_in;
}

pub inline fn _sundapy_eq(a: anytype, b: anytype) bool {
    const TA = @TypeOf(a);
    const TB = @TypeOf(b);
    if (comptime TA == Dynamic or TB == Dynamic) return Dynamic.fromAny(a).eq(Dynamic.fromAny(b)).toBool();
    if (comptime @typeInfo(TA) == .optional) {
        if (a) |va| return _sundapy_eq(va, b) else return b == null;
    }
    if (comptime @typeInfo(TB) == .optional) {
        if (b) |vb| return _sundapy_eq(a, vb) else return a == null;
    }
    if (comptime s._sundapyDunderStruct(TA, "__eq__") != null) {
        const r = dnd._sundapyCallDunder("__eq__", a, .{b}) catch return false;
        return if (comptime @TypeOf(r) == Dynamic) r.toBool() else r;
    }
    if (comptime s._sundapyDunderStruct(TB, "__eq__") != null) {
        const r = dnd._sundapyCallDunder("__eq__", b, .{a}) catch return false;
        return if (comptime @TypeOf(r) == Dynamic) r.toBool() else r;
    }
    return s._sundapy_eq(a, b);
}

pub inline fn _sundapy_ne(a: anytype, b: anytype) bool {
    return !_sundapy_eq(a, b);
}

pub fn WrapRet(comptime T: type) type {
    if (T == type or (@typeInfo(T) == .pointer and @typeInfo(@typeInfo(T).pointer.child) == .@"struct" and @typeInfo(T).pointer.child != Dynamic) or (@typeInfo(T) == .@"struct" and !@typeInfo(T).@"struct".is_tuple and T != Dynamic)) return T;
    return Dynamic;
}

pub inline fn _sundapy_wrap(v: anytype) WrapRet(@TypeOf(v)) {
    const T = @TypeOf(v);
    if (comptime T == type or (@typeInfo(T) == .pointer and @typeInfo(@typeInfo(T).pointer.child) == .@"struct" and @typeInfo(T).pointer.child != Dynamic) or (@typeInfo(T) == .@"struct" and !@typeInfo(T).@"struct".is_tuple and T != Dynamic)) return v;
    return Dynamic.fromAny(v);
}

pub inline fn _sundapy_to_dyn_args(args: anytype) [args.len]Dynamic {
    var da: [args.len]Dynamic = undefined;
    inline for (0..args.len) |i| da[i] = Dynamic.fromAny(args[i]);
    return da;
}

pub inline fn _sundapy_dyn_call_wb(fn_val: Dynamic, args: anytype, ptrs: anytype) anyerror!Dynamic {
    var da = _sundapy_to_dyn_args(args);
    const res = try fn_val.builtin_call(arena.alloc, &da, null);
    inline for (0..ptrs.len) |i| {
        const P = @TypeOf(ptrs[i]);
        if (comptime P != @TypeOf(null) and @typeInfo(P) == .pointer and !@typeInfo(P).pointer.attrs.@"const" and @typeInfo(P).pointer.child == Dynamic) {
            ptrs[i].* = da[i];
        }
    }
    return res;
}

pub inline fn _sundapy_construct(comptime T: type, args: anytype) anyerror!T {
    if (comptime @hasDecl(T, "init")) {
        const ifn = T.init;
        const fi = @typeInfo(@TypeOf(ifn)).@"fn";
        if (comptime fi.is_generic) return @call(.auto, ifn, args);
        var cargs: std.meta.ArgsTuple(@TypeOf(ifn)) = undefined;
        inline for (0..fi.param_types.len) |pi| cargs[pi] = if (comptime pi < args.len) _sundapy_cast_param(fi.param_types[pi], args[pi]) else Dynamic.initNone();
        return @call(.auto, ifn, cargs);
    }
    var obj: T = undefined;
    inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types, @typeInfo(T).@"struct".field_attrs) |fnm, ft, fa| {
        if (fa.default_value_ptr) |dp| @field(obj, fnm) = @as(*const ft, @ptrCast(@alignCast(dp))).*;
    }
    if (comptime @hasDecl(T, "__init__")) {
        const mfn = T.__init__;
        const fi = @typeInfo(@TypeOf(mfn)).@"fn";
        if (comptime fi.param_types.len == 2 and fi.param_types[1] == []const Dynamic) {
            var da = _sundapy_to_dyn_args(args);
            const ir = mfn(&obj, &da);
            if (comptime @typeInfo(@TypeOf(ir)) == .error_union) _ = try ir;
        } else {
            var margs: (if (fi.is_generic) s.InitArgsTuple(T, @TypeOf(mfn), @TypeOf(args), Dynamic) else std.meta.ArgsTuple(@TypeOf(mfn))) = undefined;
            margs[0] = &obj;
            inline for (1..fi.param_types.len) |pi| {
                margs[pi] = if (comptime pi - 1 < args.len)
                    (if (comptime fi.param_types[pi] == null) @as(@TypeOf(margs[pi]), args[pi - 1]) else _sundapy_cast_param(fi.param_types[pi], args[pi - 1]))
                else
                    Dynamic.initNone();
            }
            const ir = @call(.auto, mfn, margs);
            if (comptime @typeInfo(@TypeOf(ir)) == .error_union) _ = try ir;
        }
    }
    return obj;
}

pub inline fn _sundapy_construct_strict(comptime T: type, args: anytype) anyerror!T {
    return _sundapy_construct(T, args);
}

fn RuntimeArgT(comptime T: type) type {
    return switch (T) {
        comptime_int => i64,
        comptime_float => f64,
        else => T,
    };
}

fn MixArgsTuple(comptime FnT: type, comptime ArgsT: type) type {
    const pt = @typeInfo(FnT).@"fn".param_types;
    const af = @typeInfo(ArgsT).@"struct".field_types;
    var ts: [pt.len]type = undefined;
    for (pt, 0..) |opt_t, i| ts[i] = opt_t orelse (if (i < af.len) RuntimeArgT(af[i]) else Dynamic);
    return @Tuple(&ts);
}

pub inline fn _sundapy_invoke_fn(callee: anytype, args: anytype) anyerror!s.StrictCallPayload(if (@typeInfo(@TypeOf(callee)) == .@"fn") @TypeOf(callee) else @typeInfo(@TypeOf(callee)).pointer.child) {
    const T = @TypeOf(callee);
    const FnT = if (@typeInfo(T) == .@"fn") T else @typeInfo(T).pointer.child;
    const fi = @typeInfo(FnT).@"fn";
    if (comptime (fi.param_types.len == 3 and fi.param_types[0] == std.mem.Allocator and fi.param_types[1] == []const Dynamic and fi.param_types[2] == ?Dynamic)) {
        var da = _sundapy_to_dyn_args(args);
        const r = callee(arena.alloc, &da, null);
        return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
    }
    if (comptime (fi.param_types.len == 1 and fi.param_types[0] == []const Dynamic)) {
        var da = _sundapy_to_dyn_args(args);
        const r = callee(&da);
        return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
    }
    if (comptime (args.len > 1 and fi.param_types.len == 1)) {
        const r = @call(.auto, callee, .{args});
        return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
    }
    if (comptime fi.is_generic and args.len == fi.param_types.len) {
        const all_any = comptime blk: {
            for (fi.param_types) |pt| {
                if (pt != null) break :blk false;
            }
            break :blk true;
        };
        if (comptime all_any) {
            const r = @call(.auto, callee, args);
            return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
        }
    }
    var cargs: (if (fi.is_generic) MixArgsTuple(FnT, @TypeOf(args)) else std.meta.ArgsTuple(FnT)) = undefined;
    inline for (0..fi.param_types.len) |pi| {
        if (comptime fi.param_types[pi] == null) {
            cargs[pi] = if (comptime pi < args.len) @as(@TypeOf(cargs[pi]), args[pi]) else Dynamic.initNone();
        } else {
            cargs[pi] = _sundapy_cast_param(fi.param_types[pi], if (comptime pi < args.len) args[pi] else Dynamic.initNone());
        }
    }
    const r = @call(.auto, callee, cargs);
    return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
}

pub inline fn _sundapy_call(callee: anytype, args: anytype, ptrs: anytype) anyerror!Dynamic {
    const T = @TypeOf(callee);
    if (T == Dynamic) return _sundapy_dyn_call_wb(callee, args, ptrs);
    if (T == type and comptime (@typeInfo(callee) == .@"struct" or @typeInfo(callee) == .@"union" or @typeInfo(callee) == .@"enum" or @typeInfo(callee) == .@"opaque")) {
        const hp = try arena.alloc.create(callee);
        hp.* = try _sundapy_construct(callee, args);
        return Dynamic.fromAny(hp);
    }
    if (comptime s._sundapyDunderStruct(T, "__call__") != null) {
        const rv = try dnd._sundapyCallDunder("__call__", callee, args);
        return if (comptime @TypeOf(rv) == void) Dynamic.initNone() else Dynamic.fromAny(rv);
    }
    const FnT = if (@typeInfo(T) == .@"fn") T else @typeInfo(T).pointer.child;
    if (comptime @typeInfo(FnT).@"fn".return_type == null) {
        const r = @call(.auto, callee, args);
        const rv = if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
        return if (comptime @TypeOf(rv) == void) Dynamic.initNone() else Dynamic.fromAny(rv);
    }
    const rv = try _sundapy_invoke_fn(callee, args);
    return if (comptime @TypeOf(rv) == void) Dynamic.initNone() else Dynamic.fromAny(rv);
}

fn StrictCallObjRet(comptime T: type) type {
    if (T == Dynamic) return Dynamic;
    if (s._sundapyDunderStruct(T, "__call__") != null) return s._sundapyCallDunderRet(T, "__call__");
    return s.StrictCallPayload(if (@typeInfo(T) == .@"fn") T else @typeInfo(T).pointer.child);
}

pub inline fn _sundapy_call_strict(callee: anytype, args: anytype) anyerror!(if (@TypeOf(callee) == type) callee else StrictCallObjRet(@TypeOf(callee))) {
    const T = @TypeOf(callee);
    if (T == type) return try _sundapy_construct_strict(callee, args);
    if (comptime T == Dynamic) {
        var da = _sundapy_to_dyn_args(args);
        return callee.builtin_call(arena.alloc, &da, null);
    }
    if (comptime s._sundapyDunderStruct(T, "__call__") != null) return dnd._sundapyCallDunder("__call__", callee, args);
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

fn StrictMethodRet(comptime TPtrT: type, comptime method: []const u8) type {
    const Child = @typeInfo(TPtrT).pointer.child;
    if (Child == Dynamic) return Dynamic;
    const S = if (@typeInfo(Child) == .pointer) @typeInfo(Child).pointer.child else Child;
    if (S == Dynamic) return Dynamic;
    const R = @typeInfo(@TypeOf(@field(S, method))).@"fn".return_type orelse void;
    return if (@typeInfo(R) == .error_union) @typeInfo(R).error_union.payload else R;
}

pub inline fn _sundapy_strict_method_call(tptr: anytype, comptime method: []const u8, args: anytype) anyerror!StrictMethodRet(@TypeOf(tptr), method) {
    const Child = @typeInfo(@TypeOf(tptr)).pointer.child;
    if (Child == Dynamic) {
        var da = _sundapy_to_dyn_args(args);
        const rfv = tptr.builtin_getattr(method);
        const fv = if (comptime @typeInfo(@TypeOf(rfv)) == .error_union) try rfv else rfv;
        return fv.builtin_call(arena.alloc, &da, null);
    }
    const S = if (@typeInfo(Child) == .pointer) @typeInfo(Child).pointer.child else Child;
    if (S == Dynamic) {
        var da = _sundapy_to_dyn_args(args);
        const rfv = tptr.*.builtin_getattr(method);
        const fv = if (comptime @typeInfo(@TypeOf(rfv)) == .error_union) try rfv else rfv;
        return fv.builtin_call(arena.alloc, &da, null);
    }
    const mfn = @field(S, method);
    const fi = @typeInfo(@TypeOf(mfn)).@"fn";
    if (comptime fi.param_types.len == 2 and fi.param_types[1] == []const Dynamic) {
        var da = _sundapy_to_dyn_args(args);
        const sv = if (comptime fi.param_types[0] != null and @typeInfo(fi.param_types[0].?) == .pointer) (if (@typeInfo(Child) == .pointer) tptr.* else tptr) else (if (@typeInfo(Child) == .pointer) tptr.*.* else tptr.*);
        const r = mfn(sv, &da);
        return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
    }
    if (comptime fi.param_types.len == 3 and fi.param_types[1] == []const Dynamic and fi.param_types[2] == ?Dynamic) {
        var da = _sundapy_to_dyn_args(args);
        const sv = if (comptime fi.param_types[0] != null and @typeInfo(fi.param_types[0].?) == .pointer) (if (@typeInfo(Child) == .pointer) tptr.* else tptr) else (if (@typeInfo(Child) == .pointer) tptr.*.* else tptr.*);
        const r = mfn(sv, &da, null);
        return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
    }
    if (comptime fi.param_types.len == args.len and (fi.param_types.len == 0 or fi.param_types[0] != *S)) return try _sundapy_call_strict(mfn, args);
    var margs: std.meta.ArgsTuple(@TypeOf(mfn)) = undefined;
    margs[0] = if (@typeInfo(Child) == .pointer) tptr.* else if (comptime fi.param_types[0] != null and @typeInfo(fi.param_types[0].?) == .pointer) tptr else tptr.*;
    inline for (1..fi.param_types.len) |pi| margs[pi] = if (comptime pi - 1 < args.len) _sundapy_cast_param(fi.param_types[pi], args[pi - 1]) else Dynamic.initNone();
    const r = @call(.auto, mfn, margs);
    return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
}

fn StrictModRet(comptime target: type, comptime method: []const u8) type {
    if (target == Dynamic) return Dynamic;
    if (@hasDecl(target, method) and !(@TypeOf(@field(target, method)) == type and @hasDecl(target, "builtin_getattr") and !@hasDecl(@field(target, method), "__init__"))) {
        const d = @field(target, method);
        return if (@TypeOf(d) == type) d else s.StrictCallPayload(@TypeOf(d));
    }
    return Dynamic;
}

pub inline fn _sundapy_strict_mod_call(comptime target: type, comptime method: []const u8, args: anytype) anyerror!StrictModRet(target, method) {
    if (comptime @hasDecl(target, method) and !(@TypeOf(@field(target, method)) == type and @hasDecl(target, "builtin_getattr") and !@hasDecl(@field(target, method), "__init__"))) {
        const decl = @field(target, method);
        return if (comptime @TypeOf(decl) == type) try _sundapy_construct_strict(decl, args) else try _sundapy_call_strict(decl, args);
    }
    var da = _sundapy_to_dyn_args(args);
    const rfv = target.builtin_getattr(method);
    const fv = if (comptime @typeInfo(@TypeOf(rfv)) == .error_union) try rfv else rfv;
    return fv.builtin_call(arena.alloc, &da, null);
}

