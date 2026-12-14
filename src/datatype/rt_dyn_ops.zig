const std = @import("std");
const arena = @import("arena.zig");
const dynamic = @import("dynamic.zig");
const Dynamic = dynamic.Dynamic;
const s = @import("rt_strict.zig");
const rt = @import("rt_dyn.zig");
const dnd = @import("rt_dyn_dunder.zig");

// ============================================================================
// SundaPy Dynamic-Mode Operators, Containers, Attribute & Mixed-Strict Helpers
// ============================================================================

inline fn isValStruct(comptime T: type) bool {
    const ti = @typeInfo(T);
    return T != Dynamic and ti == .@"struct" and !ti.@"struct".is_tuple;
}

inline fn asDynHeap(v: anytype) anyerror!Dynamic {
    const p = try arena.alloc.create(@TypeOf(v));
    p.* = v;
    return Dynamic.fromAny(p);
}

pub inline fn _sundapy_as_dyn(v: anytype) anyerror!Dynamic {
    const T = @TypeOf(v);
    if (comptime T == Dynamic) return v;
    if (comptime T == type) return Dynamic.initStr(if (@typeInfo(v) == .@"struct" and @hasDecl(v, "__sundapy_class_name__")) v.__sundapy_class_name__ else @typeName(v));
    if (comptime isValStruct(T)) return asDynHeap(v);
    return Dynamic.fromAny(v);
}

pub inline fn _sundapy_binop(comptime m: []const u8, a: anytype, b: anytype) !Dynamic {
    const TA = @TypeOf(a);
    const TB = @TypeOf(b);
    if (comptime TA == Dynamic and TB == Dynamic) {
        const r = @field(Dynamic, m)(a, b);
        return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
    }
    var la: if (isValStruct(TA)) TA else u8 = if (comptime isValStruct(TA)) a else 0;
    var lb: if (isValStruct(TB)) TB else u8 = if (comptime isValStruct(TB)) b else 0;
    const da = if (comptime TA == type) Dynamic.initStr(if (@typeInfo(a) == .@"struct" and @hasDecl(a, "__sundapy_class_name__")) a.__sundapy_class_name__ else @typeName(a)) else if (comptime isValStruct(TA)) Dynamic.fromAny(&la) else Dynamic.fromAny(a);
    const db = if (comptime TB == type) Dynamic.initStr(if (@typeInfo(b) == .@"struct" and @hasDecl(b, "__sundapy_class_name__")) b.__sundapy_class_name__ else @typeName(b)) else if (comptime isValStruct(TB)) Dynamic.fromAny(&lb) else Dynamic.fromAny(b);
    const r = @field(Dynamic, m)(da, db);
    return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
}

pub inline fn _sundapy_imatmul(ptr: anytype, b: anytype) !@typeInfo(@TypeOf(ptr)).pointer.child {
    const T = @typeInfo(@TypeOf(ptr)).pointer.child;
    const TB = @TypeOf(b);
    var lb: if (isValStruct(TB)) TB else u8 = if (comptime isValStruct(TB)) b else 0;
    const db = if (comptime TB == Dynamic) b else if (comptime isValStruct(TB)) Dynamic.fromAny(&lb) else Dynamic.fromAny(b);
    if (comptime T == Dynamic) return try ptr.*.imatmul(db);
    if (comptime isValStruct(T)) {
        const da = Dynamic.fromAny(ptr);
        const res = try da.imatmul(db);
        if (res.value == .zig_obj_type) {
            const zo = res.value.zig_obj_type;
            if (zo.vtable == da.value.zig_obj_type.vtable) {
                const rp: *const T = @ptrCast(@alignCast(zo.ptr));
                if (rp != ptr) return rp.*;
            }
        }
    }
    return ptr.*;
}

fn AssignRet(comptime T: type, comptime V: type) type {
    if (T == Dynamic) return Dynamic;
    if (isValStruct(T) and V == Dynamic) return T;
    return V;
}

pub inline fn _sundapy_assign_to(comptime T: type, v: anytype) anyerror!AssignRet(T, @TypeOf(v)) {
    const V = @TypeOf(v);
    if (comptime T == Dynamic) {
        if (comptime V == Dynamic) return v;
        if (comptime isValStruct(V)) return asDynHeap(v);
        return Dynamic.fromAny(v);
    }
    if (comptime isValStruct(T) and V == Dynamic) {
        if (v.value == .zig_obj_type) {
            const zo = v.value.zig_obj_type;
            var tmp: T = undefined;
            if (zo.vtable == Dynamic.fromAny(&tmp).value.zig_obj_type.vtable) return @as(*const T, @ptrCast(@alignCast(zo.ptr))).*;
        }
        return error.TypeError;
    }
    return v;
}

pub inline fn _sundapy_unary(comptime m: []const u8, a: anytype) Dynamic {
    const TA = @TypeOf(a);
    if (comptime TA == Dynamic) return @field(Dynamic, m)(a);
    var la: if (isValStruct(TA)) TA else u8 = if (comptime isValStruct(TA)) a else 0;
    return @field(Dynamic, m)(if (comptime isValStruct(TA)) Dynamic.fromAny(&la) else Dynamic.fromAny(a));
}

pub inline fn _sundapy_bool(a: anytype) bool {
    const T = @TypeOf(a);
    if (comptime T == Dynamic) return a.toBool();
    if (comptime T == bool) return a;
    if (comptime T == comptime_int or @typeInfo(T) == .int) return a != 0;
    if (comptime T == comptime_float or @typeInfo(T) == .float) return a != 0.0;
    var la: if (isValStruct(T)) T else u8 = if (comptime isValStruct(T)) a else 0;
    return (if (comptime isValStruct(T)) Dynamic.fromAny(&la) else Dynamic.fromAny(a)).toBool();
}

pub inline fn _sundapy_getitem(target: anytype, idx: anytype) anyerror!Dynamic {
    const TT = @TypeOf(target);
    const TI = @TypeOf(idx);
    if (comptime TT == Dynamic and TI == Dynamic) return target.getDynamicItem(idx);
    var lt: if (isValStruct(TT)) TT else u8 = if (comptime isValStruct(TT)) target else 0;
    var li: if (isValStruct(TI)) TI else u8 = if (comptime isValStruct(TI)) idx else 0;
    const dt = if (comptime isValStruct(TT)) Dynamic.fromAny(&lt) else Dynamic.fromAny(target);
    const di = if (comptime isValStruct(TI)) Dynamic.fromAny(&li) else Dynamic.fromAny(idx);
    return dt.getDynamicItem(di);
}

pub inline fn _sundapy_setitem(tptr: anytype, idx: anytype, val: anytype) anyerror!void {
    const Child = @typeInfo(@TypeOf(tptr)).pointer.child;
    const dt = if (comptime Child == Dynamic) tptr.* else if (comptime @typeInfo(Child) == .pointer and @typeInfo(@typeInfo(Child).pointer.child) == .@"struct") Dynamic.fromAny(tptr.*) else if (comptime isValStruct(Child)) Dynamic.fromAny(tptr) else Dynamic.fromAny(tptr.*);
    var li: if (isValStruct(@TypeOf(idx))) @TypeOf(idx) else u8 = if (comptime isValStruct(@TypeOf(idx))) idx else 0;
    const di = if (comptime isValStruct(@TypeOf(idx))) Dynamic.fromAny(&li) else Dynamic.fromAny(idx);
    const dv = if (comptime isValStruct(@TypeOf(val))) try asDynHeap(val) else Dynamic.fromAny(val);
    return if (comptime Child == Dynamic) tptr.setDynamicItem(di, dv) else dt.setDynamicItem(di, dv);
}

pub inline fn _sundapy_delitem(tptr: anytype, idx: anytype) anyerror!void {
    const Child = @typeInfo(@TypeOf(tptr)).pointer.child;
    var li: if (isValStruct(@TypeOf(idx))) @TypeOf(idx) else u8 = if (comptime isValStruct(@TypeOf(idx))) idx else 0;
    const di = if (comptime isValStruct(@TypeOf(idx))) Dynamic.fromAny(&li) else Dynamic.fromAny(idx);
    if (comptime Child == Dynamic) return tptr.delDynamicItem(di);
    const dt = if (comptime @typeInfo(Child) == .pointer and @typeInfo(@typeInfo(Child).pointer.child) == .@"struct") Dynamic.fromAny(tptr.*) else if (comptime isValStruct(Child)) Dynamic.fromAny(tptr) else Dynamic.fromAny(tptr.*);
    return dt.delDynamicItem(di);
}

pub inline fn _sundapy_dyn_1(comptime m: []const u8, a: anytype) !Dynamic {
    @setEvalBranchQuota(50000);
    const TA = @TypeOf(a);
    var la: if (isValStruct(TA)) TA else u8 = if (comptime isValStruct(TA)) a else 0;
    var da = if (comptime isValStruct(TA)) Dynamic.fromAny(&la) else Dynamic.fromAny(a);
    if (comptime blk1: {
        @setEvalBranchQuota(50000);
        break :blk1 std.mem.eql(u8, m, "builtin_any") or std.mem.eql(u8, m, "builtin_all");
    }) {
        const want = comptime std.mem.eql(u8, m, "builtin_any");
        const it = Dynamic.builtin_iter(arena.alloc, &[_]Dynamic{da});
        while (true) {
            const item = Dynamic.builtin_next_try(arena.alloc, &[_]Dynamic{it}) catch |e| if (e == error.StopIteration) return Dynamic.initBool(!want) else return e;
            if (item.isTruthy() == want) return Dynamic.initBool(want);
        }
    }
    if (comptime blk2: {
        @setEvalBranchQuota(50000);
        break :blk2 std.mem.eql(u8, m, "builtin_sum") or std.mem.eql(u8, m, "builtin_enumerate") or std.mem.eql(u8, m, "builtin_sorted") or std.mem.eql(u8, m, "builtin_reversed");
    }) {
        const need_list = switch (da.value) {
            .zig_obj_type, .py_obj_type, .range_type, .set_type => true,
            .dict_type => da.value.dict_type.map.get("__iter_kind__") != null,
            else => false,
        };
        if (need_list) da = try Dynamic.builtin_list(arena.alloc, da);
    }
    if (comptime blk3: {
        @setEvalBranchQuota(50000);
        break :blk3 std.mem.eql(u8, m, "builtin_enumerate");
    }) {
        var el = std.ArrayList(Dynamic).empty;
        errdefer el.deinit(arena.alloc);
        var ei: usize = 0;
        while (ei < da.len()) : (ei += 1) {
            const tp = try arena.alloc.alloc(Dynamic, 2);
            tp[0] = Dynamic.initInt(@intCast(ei));
            tp[1] = da.getItem(ei);
            try el.append(arena.alloc, Dynamic.initTupleSlice(arena.alloc, tp));
        }
        return Dynamic.initList(el);
    }
    const r = @field(Dynamic, m)(da);
    return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
}

pub inline fn _sundapy_iter_list(al: std.mem.Allocator, a: anytype) !Dynamic {
    const TA = @TypeOf(a);
    var la: if (isValStruct(TA)) TA else u8 = if (comptime isValStruct(TA)) a else 0;
    const da = if (comptime isValStruct(TA)) Dynamic.fromAny(&la) else Dynamic.fromAny(a);
    return switch (da.value) {
        .list_type, .tuple_type => da,
        else => try Dynamic.builtin_list(al, da),
    };
}

pub fn _sundapy_zip(al: std.mem.Allocator, args: []const Dynamic) !Dynamic {
    var res = std.ArrayList(Dynamic).empty;
    errdefer res.deinit(al);
    if (args.len == 0) return Dynamic.initList(res);
    const iters = try al.alloc(Dynamic, args.len);
    defer al.free(iters);
    for (args, 0..) |a, i| iters[i] = Dynamic.builtin_iter(al, &[_]Dynamic{a});
    while (true) {
        const row = try al.alloc(Dynamic, args.len);
        for (iters, 0..) |it, col| {
            row[col] = Dynamic.builtin_next_try(al, &[_]Dynamic{it}) catch |e| if (e == error.StopIteration) return Dynamic.initList(res) else return e;
        }
        try res.append(al, Dynamic.initTupleSlice(al, row));
    }
}

pub inline fn _sundapy_dyn_1_alloc(comptime m: []const u8, al: std.mem.Allocator, a: anytype) !Dynamic {
    const TA = @TypeOf(a);
    var la: if (isValStruct(TA)) TA else u8 = if (comptime isValStruct(TA)) a else 0;
    const da = if (comptime isValStruct(TA)) Dynamic.fromAny(&la) else Dynamic.fromAny(a);
    const r = @field(Dynamic, m)(da, al);
    return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
}

pub inline fn _sundapy_dyn_2(comptime m: []const u8, a: anytype, b: anytype) !Dynamic {
    const TA = @TypeOf(a);
    const TB = @TypeOf(b);
    var la: if (isValStruct(TA)) TA else u8 = if (comptime isValStruct(TA)) a else 0;
    var lb: if (isValStruct(TB)) TB else u8 = if (comptime isValStruct(TB)) b else 0;
    const da = if (comptime isValStruct(TA)) Dynamic.fromAny(&la) else Dynamic.fromAny(a);
    const db = if (comptime isValStruct(TB)) Dynamic.fromAny(&lb) else Dynamic.fromAny(b);
    const r = @field(Dynamic, m)(da, db);
    return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
}

pub inline fn _sundapy_getattr(target: anytype, comptime attr: []const u8) anyerror!Dynamic {
    const T = @TypeOf(target);
    const info = @typeInfo(T);
    if (T == Dynamic) return target.builtin_getattr(attr);
    if (info == .pointer and @typeInfo(info.pointer.child) == .@"struct") {
        const Child = info.pointer.child;
        if (comptime std.mem.eql(u8, attr, "__annotations__") and @hasDecl(Child, "__sundapy_annotations__")) return Child.__sundapy_annotations__();
        if (@hasField(Child, attr)) return Dynamic.fromAny(@field(target, attr));
        if (@hasDecl(Child, attr)) {
            const m = @field(Child, attr);
            if (comptime @typeInfo(@TypeOf(m)) == .@"fn" and @typeInfo(@TypeOf(m)).@"fn".param_types.len == 1) {
                const r = @call(.auto, m, .{target});
                return Dynamic.fromAny(if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r);
            }
            return Dynamic.fromAny(m);
        }
    } else if (info == .@"struct") {
        if (comptime std.mem.eql(u8, attr, "__annotations__") and @hasDecl(T, "__sundapy_annotations__")) return T.__sundapy_annotations__();
        if (@hasField(T, attr)) return Dynamic.fromAny(@field(target, attr));
        if (@hasDecl(T, attr)) {
            const m = @field(T, attr);
            if (comptime @typeInfo(@TypeOf(m)) == .@"fn" and @typeInfo(@TypeOf(m)).@"fn".param_types.len == 1) {
                var mut_v = target;
                const p0 = @typeInfo(@TypeOf(m)).@"fn".param_types[0];
                const r = if (comptime p0 != null and @typeInfo(p0.?) == .pointer) @call(.auto, m, .{&mut_v}) else @call(.auto, m, .{mut_v});
                return Dynamic.fromAny(if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r);
            }
            return Dynamic.fromAny(m);
        }
        if (@hasDecl(T, "builtin_getattr")) {
            const r = target.builtin_getattr(attr);
            return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
        }
    } else if (T == type) {
        if (comptime std.mem.eql(u8, attr, "__annotations__") and @hasDecl(target, "__sundapy_annotations__")) return target.__sundapy_annotations__();
        if (comptime std.mem.eql(u8, attr, "__type_params__") and @hasDecl(target, "__sundapy_type_params__")) return target.__sundapy_type_params__();
        if (comptime std.mem.eql(u8, attr, "__name__") and @hasDecl(target, "__sundapy_class_name__")) return Dynamic.fromAny(target.__sundapy_class_name__);
        if (@hasDecl(target, attr)) {
            const d = @field(target, attr);
            if (@TypeOf(d) == type and @hasDecl(target, "builtin_getattr")) {
                const r = target.builtin_getattr(attr);
                return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
            }
            return Dynamic.fromAny(d);
        }
        if (@hasDecl(target, "builtin_getattr")) {
            const r = target.builtin_getattr(attr);
            return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
        }
    } else if (info == .@"union" and @hasDecl(T, "builtin_getattr")) {
        const r = target.builtin_getattr(attr);
        return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
    }
    return Dynamic.initNone();
}

pub inline fn _sundapy_setattr(tptr: anytype, comptime attr: []const u8, val: anytype) anyerror!void {
    const Child = @typeInfo(@TypeOf(tptr)).pointer.child;
    if (Child == Dynamic) {
        _ = tptr.setAbiAttribute(attr, Dynamic.fromAny(val));
        return;
    }
    if (@typeInfo(Child) == .pointer) {
        const GC = @typeInfo(Child).pointer.child;
        if (GC == Dynamic) {
            _ = tptr.*.setAbiAttribute(attr, Dynamic.fromAny(val));
            return;
        }
        if (@hasDecl(GC, "set_" ++ attr)) {
            const sf = @field(GC, "set_" ++ attr);
            const r = sf(tptr.*, rt._sundapy_cast_param(@typeInfo(@TypeOf(sf)).@"fn".param_types[1], val));
            if (comptime @typeInfo(@TypeOf(r)) == .error_union) _ = try r;
            return;
        }
        const FT = @FieldType(GC, attr);
        @field(tptr.*.*, attr) = if (comptime FT == Dynamic) Dynamic.fromAny(val) else rt._sundapy_to_c_arg(FT, val);
        return;
    }
    if (@hasDecl(Child, "set_" ++ attr)) {
        const sf = @field(Child, "set_" ++ attr);
        const r = sf(tptr, rt._sundapy_cast_param(@typeInfo(@TypeOf(sf)).@"fn".param_types[1], val));
        if (comptime @typeInfo(@TypeOf(r)) == .error_union) _ = try r;
        return;
    }
    const FT = @FieldType(Child, attr);
    @field(tptr.*, attr) = if (comptime FT == Dynamic) Dynamic.fromAny(val) else rt._sundapy_to_c_arg(FT, val);
}

pub inline fn _sundapy_strict_setattr(tptr: anytype, comptime attr: []const u8, val: anytype) anyerror!void {
    return _sundapy_setattr(tptr, attr, val);
}

pub inline fn _sundapy_strict_str(a: std.mem.Allocator, v: anytype) []const u8 {
    const T = @TypeOf(v);
    if (comptime T == Dynamic) return dynamic.stringifyStr(a, v);
    if (comptime s._sundapyDunderStruct(T, "__str__") != null or s._sundapyDunderStruct(T, "__repr__") != null) return dnd._sundapy_struct_str(a, v);
    return s._sundapy_strict_str(a, v);
}

pub inline fn _sundapy_strict_len(v: anytype) i64 {
    if (@TypeOf(v) == Dynamic) return @as(i64, @intCast(v.len()));
    if (comptime s._sundapyDunderStruct(@TypeOf(v), "__len__") != null) return dnd._sundapy_struct_len(v);
    return @as(i64, @intCast(v.len));
}

fn StrictIdxRet(comptime T: type) type {
    if (T == Dynamic) return anyerror!Dynamic;
    if (s._sundapyDunderStruct(T, "__getitem__") != null) return anyerror!s._sundapyCallDunderRet(T, "__getitem__");
    const ti = @typeInfo(T);
    if (ti == .pointer and ti.pointer.size == .slice) return ti.pointer.child;
    if (ti == .pointer and ti.pointer.size == .one and @typeInfo(ti.pointer.child) == .array) return @typeInfo(ti.pointer.child).array.child;
    if (ti == .array) return ti.array.child;
    @compileError("unsupported subscript target in strict mode");
}

pub inline fn _sundapy_strict_index(target: anytype, idx: anytype) StrictIdxRet(@TypeOf(target)) {
    if (@TypeOf(target) == Dynamic) return target.getDynamicItem(Dynamic.fromAny(idx));
    if (comptime s._sundapyDunderStruct(@TypeOf(target), "__getitem__") != null) return dnd._sundapyCallDunder("__getitem__", target, .{idx});
    const i: i64 = @intCast(idx);
    const n = target.len;
    return target[if (i < 0) n - @as(usize, @intCast(-i)) else @as(usize, @intCast(i))];
}

fn StrictSliceRet(comptime T: type) type {
    if (T == Dynamic) return anyerror!Dynamic;
    const ti = @typeInfo(T);
    if (ti == .pointer and ti.pointer.size == .slice) return T;
    if (ti == .pointer and ti.pointer.size == .one and @typeInfo(ti.pointer.child) == .array) return []const @typeInfo(ti.pointer.child).array.child;
    return T;
}

pub inline fn _sundapy_strict_slice(target: anytype, sopt: anytype, eopt: anytype) StrictSliceRet(@TypeOf(target)) {
    if (@TypeOf(target) == Dynamic) {
        const ds = if (@TypeOf(sopt) == @TypeOf(null)) Dynamic.initNone() else Dynamic.fromAny(sopt);
        const de = if (@TypeOf(eopt) == @TypeOf(null)) Dynamic.initNone() else Dynamic.fromAny(eopt);
        return target.getDynamicSlice(ds, de, Dynamic.initNone());
    }
    return s._sundapy_strict_slice(target, sopt, eopt);
}

pub inline fn _sundapy_strict_setitem(tptr: anytype, idx: anytype, val: anytype) anyerror!void {
    const Child = @typeInfo(@TypeOf(tptr)).pointer.child;
    if (Child == Dynamic) return tptr.setDynamicItem(Dynamic.fromAny(idx), Dynamic.fromAny(val));
    if (comptime s._sundapyDunderStruct(Child, "__setitem__") != null) return dnd._sundapy_struct_setitem(tptr, idx, val);
    const i: i64 = @intCast(idx);
    const n = tptr.*.len;
    const u: usize = if (i < 0) n - @as(usize, @intCast(-i)) else @as(usize, @intCast(i));
    const ET = @TypeOf(tptr.*[0]);
    tptr.*[u] = if (comptime ET == Dynamic) Dynamic.fromAny(val) else rt._sundapy_to_c_arg(ET, val);
}

fn StrictMatmulRet(comptime TA: type, comptime TB: type) type {
    if (s._sundapyDunderStruct(TA, "__matmul__") != null) return anyerror!s._sundapyCallDunderRet(TA, "__matmul__");
    if (s._sundapyDunderStruct(TB, "__rmatmul__") != null) return anyerror!s._sundapyCallDunderRet(TB, "__rmatmul__");
    return anyerror!Dynamic;
}

pub inline fn _sundapy_strict_matmul(a: anytype, b: anytype) StrictMatmulRet(@TypeOf(a), @TypeOf(b)) {
    if (comptime s._sundapyDunderStruct(@TypeOf(a), "__matmul__") != null) return dnd._sundapyCallDunder("__matmul__", a, .{b});
    if (comptime s._sundapyDunderStruct(@TypeOf(b), "__rmatmul__") != null) return dnd._sundapyCallDunder("__rmatmul__", b, .{a});
    return Dynamic.fromAny(a).matmul(Dynamic.fromAny(b));
}
