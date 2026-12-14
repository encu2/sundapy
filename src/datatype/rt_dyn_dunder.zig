const std = @import("std");
const arena = @import("arena.zig");
const dynamic = @import("dynamic.zig");
const Dynamic = dynamic.Dynamic;
const s = @import("rt_strict.zig");
const sops = @import("rt_strict_ops.zig");
const rt = @import("rt_dyn.zig");

// ============================================================================
// SundaPy Dynamic-Mode Struct Dunder, Strict-Binop/Unary & Kwargs Call Helpers
// ============================================================================

fn DunderArgsTuple(comptime FnT: type, comptime SelfT: type, comptime ArgsT: type) type {
    const pt = @typeInfo(FnT).@"fn".param_types;
    const af = @typeInfo(ArgsT).@"struct".field_types;
    var ts: [pt.len]type = undefined;
    ts[0] = SelfT;
    for (pt[1..], 0..) |opt_t, i| {
        ts[i + 1] = opt_t orelse (if (i < af.len) (switch (af[i]) {
            comptime_int => i64,
            comptime_float => f64,
            else => af[i],
        }) else @compileError("missing dunder arg"));
    }
    return @Tuple(&ts);
}

pub inline fn _sundapyCallDunder(comptime m: []const u8, obj: anytype, args: anytype) anyerror!s._sundapyCallDunderRet(@TypeOf(obj), m) {
    const T = @TypeOf(obj);
    const is_ptr = comptime @typeInfo(T) == .pointer;
    const S = comptime s._sundapyDunderStruct(T, m).?;
    const mfn = @field(S, m);
    const fi = @typeInfo(@TypeOf(mfn)).@"fn";
    var mut_v: S = if (comptime is_ptr) obj.* else obj;
    const p0 = fi.param_types[0];
    const self_v = if (comptime p0 == null or @typeInfo(p0.?) == .pointer)
        (if (comptime is_ptr and !@typeInfo(T).pointer.attrs.@"const") obj else &mut_v)
    else
        mut_v;
    if (comptime fi.param_types.len == 2 and fi.param_types[1] == []const Dynamic) {
        var da: [args.len]Dynamic = undefined;
        inline for (0..args.len) |i| da[i] = Dynamic.fromAny(args[i]);
        const r = mfn(self_v, &da);
        return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
    }
    if (comptime fi.param_types.len == 3 and fi.param_types[1] == []const Dynamic and fi.param_types[2] == ?Dynamic) {
        var da: [args.len]Dynamic = undefined;
        inline for (0..args.len) |i| da[i] = Dynamic.fromAny(args[i]);
        const r = mfn(self_v, &da, null);
        return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
    }
    var cargs: DunderArgsTuple(@TypeOf(mfn), @TypeOf(self_v), @TypeOf(args)) = undefined;
    cargs[0] = self_v;
    inline for (1..fi.param_types.len) |pi| {
        if (comptime fi.param_types[pi] == null) {
            cargs[pi] = args[pi - 1];
        } else if (comptime pi - 1 < args.len) {
            cargs[pi] = rt._sundapy_to_c_arg(fi.param_types[pi].?, args[pi - 1]);
        } else if (comptime fi.param_types[pi].? == Dynamic) {
            cargs[pi] = Dynamic.initNone();
        } else {
            @compileError("missing strict dunder arg");
        }
    }
    const r = @call(.auto, mfn, cargs);
    return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
}

pub inline fn _sundapy_struct_str(a: std.mem.Allocator, v: anytype) []const u8 {
    const m = comptime if (s._sundapyDunderStruct(@TypeOf(v), "__str__") != null) "__str__" else "__repr__";
    const r = _sundapyCallDunder(m, v, .{}) catch return "";
    return if (comptime @TypeOf(r) == Dynamic) dynamic.stringifyStr(a, r) else r;
}

pub inline fn _sundapy_struct_len(v: anytype) i64 {
    const r = _sundapyCallDunder("__len__", v, .{}) catch return 0;
    if (comptime @TypeOf(r) == Dynamic) return r.asInt();
    return @as(i64, @intCast(r));
}

pub inline fn _sundapy_struct_setitem(tptr: anytype, idx: anytype, val: anytype) anyerror!void {
    const C = @typeInfo(@TypeOf(tptr)).pointer.child;
    _ = try _sundapyCallDunder("__setitem__", if (comptime @typeInfo(C) == .pointer) tptr.* else tptr, .{ idx, val });
}

fn StrictBinopRet(comptime op: []const u8, comptime TA: type, comptime TB: type) type {
    if (s._sundapyDunderStruct(TA, sops.fwdDunder(op)) != null) return anyerror!s._sundapyCallDunderRet(TA, sops.fwdDunder(op));
    if (std.mem.eql(u8, op, "@=") and s._sundapyDunderStruct(TA, "__matmul__") != null) return anyerror!s._sundapyCallDunderRet(TA, "__matmul__");
    if (s._sundapyDunderStruct(TB, sops.revDunder(op)) != null) return anyerror!s._sundapyCallDunderRet(TB, sops.revDunder(op));
    if (std.mem.eql(u8, op, "+") and s._sundapy_is_str(TA) and s._sundapy_is_str(TB)) return anyerror![]const u8;
    if (TA == Dynamic or TB == Dynamic) return anyerror!Dynamic;
    if (std.mem.eql(u8, op, "<") or std.mem.eql(u8, op, "<=") or std.mem.eql(u8, op, ">") or std.mem.eql(u8, op, ">=")) return anyerror!bool;
    if (std.mem.eql(u8, op, "/")) return anyerror!(if ((TA == f32 or TB == f32) and TA != f64 and TB != f64) f32 else f64);
    if (std.mem.eql(u8, op, "**")) return anyerror!sops.PowRet(TA, TB);
    if (std.mem.eql(u8, op, "<<") or std.mem.eql(u8, op, ">>")) return anyerror!(if (TA == comptime_int) i64 else TA);
    if (TA == comptime_float or @typeInfo(TA) == .float or TB == comptime_float or @typeInfo(TB) == .float) return anyerror!(if ((TA == f32 or TB == f32) and TA != f64 and TB != f64) f32 else f64);
    if ((TA == comptime_int or @typeInfo(TA) == .int) and (TB == comptime_int or @typeInfo(TB) == .int)) return anyerror!sops.CommonInt(TA, TB);
    return anyerror!(if (TA == comptime_int) TB else TA);
}

pub inline fn _sundapy_strict_binop(comptime op: []const u8, a: anytype, b: anytype) StrictBinopRet(op, @TypeOf(a), @TypeOf(b)) {
    const TA = @TypeOf(a);
    const TB = @TypeOf(b);
    if (comptime s._sundapyDunderStruct(TA, sops.fwdDunder(op)) != null) return _sundapyCallDunder(sops.fwdDunder(op), a, .{b});
    if (comptime std.mem.eql(u8, op, "@=") and s._sundapyDunderStruct(TA, "__matmul__") != null) return _sundapyCallDunder("__matmul__", a, .{b});
    if (comptime s._sundapyDunderStruct(TB, sops.revDunder(op)) != null) return _sundapyCallDunder(sops.revDunder(op), b, .{a});
    if (comptime TA == Dynamic or TB == Dynamic) {
        const da = Dynamic.fromAny(a);
        const db = Dynamic.fromAny(b);
        if (comptime std.mem.eql(u8, op, "+")) return da.add(db);
        if (comptime std.mem.eql(u8, op, "-")) return da.sub(db);
        if (comptime std.mem.eql(u8, op, "*")) return da.mul(db);
        if (comptime std.mem.eql(u8, op, "/")) return da.div(db);
        if (comptime std.mem.eql(u8, op, "//")) return da.floorDiv(db);
        if (comptime std.mem.eql(u8, op, "%")) return da.mod(db);
        if (comptime std.mem.eql(u8, op, "**")) return da.pow(db);
        if (comptime std.mem.eql(u8, op, "&")) return da.bitAnd(db);
        if (comptime std.mem.eql(u8, op, "|")) return da.bitOr(db);
        if (comptime std.mem.eql(u8, op, "^")) return da.bitXor(db);
        if (comptime std.mem.eql(u8, op, "<<")) return da.shl(db);
        if (comptime std.mem.eql(u8, op, ">>")) return da.shr(db);
        if (comptime std.mem.eql(u8, op, "@")) return da.matmul(db);
        if (comptime std.mem.eql(u8, op, "@=")) return da.imatmul(db);
        if (comptime std.mem.eql(u8, op, "<")) return da.lt(db);
        if (comptime std.mem.eql(u8, op, "<=")) return da.le(db);
        if (comptime std.mem.eql(u8, op, ">")) return da.gt(db);
        return da.ge(db);
    }
    return sops._sundapy_strict_binop(op, a, b);
}

fn StrictUnaryRet(comptime op: []const u8, comptime TA: type) type {
    if (std.mem.eql(u8, op, "not") and (s._sundapyDunderStruct(TA, "__bool__") != null or s._sundapyDunderStruct(TA, "__len__") != null)) return anyerror!bool;
    if (s._sundapyDunderStruct(TA, sops.unaryDunder(op)) != null) return anyerror!s._sundapyCallDunderRet(TA, sops.unaryDunder(op));
    if (TA == Dynamic) return anyerror!(if (std.mem.eql(u8, op, "not")) bool else Dynamic);
    return anyerror!(if (std.mem.eql(u8, op, "not")) bool else if (TA == comptime_int) i64 else if (TA == comptime_float) f64 else TA);
}

pub inline fn _sundapy_strict_unary(comptime op: []const u8, a: anytype) StrictUnaryRet(op, @TypeOf(a)) {
    const TA = @TypeOf(a);
    if (comptime std.mem.eql(u8, op, "not")) {
        if (comptime s._sundapyDunderStruct(TA, "__bool__") != null) {
            const r = try _sundapyCallDunder("__bool__", a, .{});
            return if (comptime @TypeOf(r) == Dynamic) !r.toBool() else !r;
        }
        if (comptime s._sundapyDunderStruct(TA, "__len__") != null) {
            const r = try _sundapyCallDunder("__len__", a, .{});
            return if (comptime @TypeOf(r) == Dynamic) r.asInt() == 0 else r == 0;
        }
    } else if (comptime s._sundapyDunderStruct(TA, sops.unaryDunder(op)) != null) {
        return _sundapyCallDunder(sops.unaryDunder(op), a, .{});
    }
    if (comptime TA == Dynamic) {
        if (comptime std.mem.eql(u8, op, "-")) return a.neg();
        if (comptime std.mem.eql(u8, op, "+")) return a.pos();
        if (comptime std.mem.eql(u8, op, "~")) return a.bitNot();
        return !a.toBool();
    }
    return sops._sundapy_strict_unary(op, a);
}

pub inline fn _sundapy_call_extra(callee: anytype, args: []const Dynamic, kwargs: Dynamic) anyerror!Dynamic {
    const T = @TypeOf(callee);
    if (T == Dynamic) return callee.builtin_call(arena.alloc, args, kwargs);
    if (comptime s._sundapyDunderStruct(T, "__call__") != null) {
        if (comptime @typeInfo(T) == .pointer) return Dynamic.fromAny(callee).builtin_call(arena.alloc, args, kwargs);
        var mut_v = callee;
        return Dynamic.fromAny(&mut_v).builtin_call(arena.alloc, args, kwargs);
    }
    if (T == type and comptime @typeInfo(callee) == .@"struct") {
        const p = try arena.alloc.create(callee);
        p.* = undefined;
        inline for (@typeInfo(callee).@"struct".field_names, @typeInfo(callee).@"struct".field_types, @typeInfo(callee).@"struct".field_attrs) |fnm, ft, fa| {
            if (fa.default_value_ptr) |dp| @field(p.*, fnm) = @as(*const ft, @ptrCast(@alignCast(dp))).*;
        }
        if (comptime @hasDecl(callee, "__init__")) {
            const mfn = callee.__init__;
            const fi = @typeInfo(@TypeOf(mfn)).@"fn";
            if (comptime fi.param_types.len == 2 and fi.param_types[1] == []const Dynamic) {
                rt._sundapy_kw_arg = kwargs;
                const ir = mfn(p, args);
                if (comptime @typeInfo(@TypeOf(ir)) == .error_union) _ = try ir;
            } else {
                var margs: std.meta.ArgsTuple(@TypeOf(mfn)) = undefined;
                margs[0] = p;
                inline for (1..fi.param_types.len) |pi| {
                    const av = if (pi - 1 < args.len) args[pi - 1] else Dynamic.initNone();
                    margs[pi] = rt._sundapy_to_c_arg(fi.param_types[pi].?, av);
                }
                const ir = @call(.auto, mfn, margs);
                if (comptime @typeInfo(@TypeOf(ir)) == .error_union) _ = try ir;
            }
        }
        if (kwargs.value == .dict_type) {
            inline for (@typeInfo(callee).@"struct".field_names, @typeInfo(callee).@"struct".field_types) |fnm, ft| {
                if (kwargs.value.dict_type.get(Dynamic.initStr(fnm))) |kv| {
                    @field(p.*, fnm) = rt._sundapy_to_c_arg(ft, kv);
                }
            }
        }
        return Dynamic.fromAny(p);
    }
    const FT = if (@typeInfo(T) == .@"fn") T else if (@typeInfo(T) == .pointer and @typeInfo(@typeInfo(T).pointer.child) == .@"fn") @typeInfo(T).pointer.child else void;
    if (comptime FT != void and @typeInfo(FT).@"fn".param_types.len == 3 and @typeInfo(FT).@"fn".param_types[0] == std.mem.Allocator and @typeInfo(FT).@"fn".param_types[1] == []const Dynamic and @typeInfo(FT).@"fn".param_types[2] == ?Dynamic) {
        return try callee(arena.alloc, args, kwargs);
    }
    return dynamic.toDynamicFunc(callee).builtin_call(arena.alloc, args, kwargs);
}

pub inline fn _sundapy_method_call(tptr: anytype, comptime method: []const u8, args: anytype, ptrs: anytype) anyerror!Dynamic {
    const Child = @typeInfo(@TypeOf(tptr)).pointer.child;
    if (Child == Dynamic) {
        const rfv = tptr.builtin_getattr(method);
        return rt._sundapy_dyn_call_wb(if (comptime @typeInfo(@TypeOf(rfv)) == .error_union) try rfv else rfv, args, ptrs);
    }
    const S = if (@typeInfo(Child) == .pointer) @typeInfo(Child).pointer.child else Child;
    if (S == Dynamic) {
        const rfv = tptr.*.builtin_getattr(method);
        return rt._sundapy_dyn_call_wb(if (comptime @typeInfo(@TypeOf(rfv)) == .error_union) try rfv else rfv, args, ptrs);
    }
    if (comptime !@hasDecl(S, method) and @hasDecl(S, "builtin_getattr")) {
        const rfv = if (comptime @typeInfo(Child) == .pointer) tptr.*.builtin_getattr(method) else tptr.builtin_getattr(method);
        return rt._sundapy_dyn_call_wb(if (comptime @typeInfo(@TypeOf(rfv)) == .error_union) try rfv else rfv, args, ptrs);
    }
    const mfn = @field(S, method);
    const fi = @typeInfo(@TypeOf(mfn)).@"fn";
    const sv = if (comptime fi.param_types[0] != null and @typeInfo(fi.param_types[0].?) == .pointer) (if (@typeInfo(Child) == .pointer) tptr.* else tptr) else (if (@typeInfo(Child) == .pointer) tptr.*.* else tptr.*);
    if (comptime fi.is_generic) {
        const r = @call(.auto, mfn, .{sv} ++ args);
        const rv = if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
        return if (comptime @TypeOf(rv) == void) Dynamic.initNone() else Dynamic.fromAny(rv);
    }
    if (comptime fi.param_types.len == 2 and fi.param_types[1] == []const Dynamic) {
        var da = rt._sundapy_to_dyn_args(args);
        const r = mfn(sv, &da);
        const rv = if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
        return if (comptime @TypeOf(rv) == void) Dynamic.initNone() else Dynamic.fromAny(rv);
    }
    if (comptime fi.param_types.len == 3 and fi.param_types[1] == []const Dynamic and fi.param_types[2] == ?Dynamic) {
        var da = rt._sundapy_to_dyn_args(args);
        const r = mfn(sv, &da, null);
        const rv = if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
        return if (comptime @TypeOf(rv) == void) Dynamic.initNone() else Dynamic.fromAny(rv);
    }
    if (comptime fi.param_types.len == args.len and (fi.param_types.len == 0 or fi.param_types[0] != *S)) return try rt._sundapy_call(mfn, args, ptrs);
    var margs: std.meta.ArgsTuple(@TypeOf(mfn)) = undefined;
    margs[0] = sv;
    inline for (1..fi.param_types.len) |pi| margs[pi] = if (comptime pi - 1 < args.len) rt._sundapy_cast_param(fi.param_types[pi], args[pi - 1]) else Dynamic.initNone();
    const r = @call(.auto, mfn, margs);
    const rv = if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
    return if (comptime @TypeOf(rv) == void) Dynamic.initNone() else Dynamic.fromAny(rv);
}

fn ModCallRet(comptime target: type, comptime method: []const u8) type {
    @setEvalBranchQuota(100000);
    if (target == Dynamic or !@hasDecl(target, method)) return Dynamic;
    const d = @field(target, method);
    if (@TypeOf(d) == type) return if (@hasDecl(target, "builtin_getattr") and !@hasDecl(d, "__init__")) Dynamic else rt.WrapRet(d);
    const DT = @TypeOf(d);
    const FnT = if (@typeInfo(DT) == .@"fn") DT else if (@typeInfo(DT) == .pointer and @typeInfo(@typeInfo(DT).pointer.child) == .@"fn") @typeInfo(DT).pointer.child else return rt.WrapRet(DT);
    if (@typeInfo(FnT).@"fn".return_type == null) return Dynamic;
    return rt.WrapRet(s.StrictCallPayload(FnT));
}

pub inline fn _sundapy_mod_call(comptime target: type, comptime method: []const u8, args: anytype, ptrs: anytype) anyerror!ModCallRet(target, method) {
    comptime {
        @setEvalBranchQuota(100000);
    }
    if (comptime target != Dynamic and @hasDecl(target, method) and !(@TypeOf(@field(target, method)) == type and @hasDecl(target, "builtin_getattr") and !@hasDecl(@field(target, method), "__init__"))) {
        const decl = @field(target, method);
        const RetT = comptime ModCallRet(target, method);
        if (comptime RetT != Dynamic) {
            return if (comptime @TypeOf(decl) == type) try rt._sundapy_construct(decl, args) else try rt._sundapy_invoke_fn(decl, args);
        }
        if (comptime @TypeOf(decl) == type) {
            const hp = try arena.alloc.create(decl);
            hp.* = try rt._sundapy_construct(decl, args);
            return Dynamic.fromAny(hp);
        }
        return try rt._sundapy_call(decl, args, ptrs);
    }
    const rfv = target.builtin_getattr(method);
    return rt._sundapy_dyn_call_wb(if (comptime @typeInfo(@TypeOf(rfv)) == .error_union) try rfv else rfv, args, ptrs);
}
