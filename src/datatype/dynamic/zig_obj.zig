const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;
const arena = @import("../arena.zig");

pub const BinOp = enum {
    add, radd, sub, rsub, mul, rmul,
    truediv, rtruediv, floordiv, rfloordiv, mod, rmod,
    pow, rpow, matmul, rmatmul,
    @"and", rand, @"or", ror, xor, rxor,
    lshift, rlshift, rshift, rrshift,
    iadd, isub, imul, itruediv, ifloordiv, imod, ipow, imatmul,
    eq, ne, lt, le, gt, ge, contains,
};

pub const UnaryOp = enum {
    neg, pos, invert, @"bool", len, str, repr,
    int, float, iter, next, enter,
};

pub const ZigObjVTable = struct {
    type_id: *const u8,
    class_name: []const u8,
    bases: []const []const u8,
    match_args: []const []const u8,
    annotations_fn: ?*const fn () Dynamic,
    bin_op: *const fn (*anyopaque, BinOp, Dynamic) anyerror!?Dynamic,
    unary_op: *const fn (*anyopaque, UnaryOp) anyerror!?Dynamic,
    call_fn: ?*const fn (*anyopaque, std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic,
    get_item: ?*const fn (*anyopaque, Dynamic) anyerror!Dynamic,
    set_item: ?*const fn (*anyopaque, Dynamic, Dynamic) anyerror!void,
    del_item: ?*const fn (*anyopaque, Dynamic) anyerror!void,
    get_slice: ?*const fn (*anyopaque, Dynamic, Dynamic, Dynamic) anyerror!Dynamic = null,
    set_slice: ?*const fn (*anyopaque, Dynamic, Dynamic, Dynamic, Dynamic) anyerror!void = null,
    exit_fn: ?*const fn (*anyopaque, []const Dynamic) anyerror!Dynamic,
    deinit_fn: ?*const fn (*anyopaque) void = null,
    has_buffer: bool = false,
    buffer_fn: ?*const fn (*anyopaque, Dynamic) anyerror!Dynamic = null,
    release_buffer_fn: ?*const fn (*anyopaque, Dynamic) anyerror!void = null,
    get_attr: *const fn (*anyopaque, Dynamic, []const u8) ?Dynamic,
    set_attr: *const fn (*anyopaque, []const u8, Dynamic) anyerror!bool,
};

pub const ZigObj = struct {
    ptr: *anyopaque,
    vtable: *const ZigObjVTable,
};

fn isNotImplemented(d: Dynamic) bool { return d.value == .str_type and std.mem.eql(u8, d.value.str_type, "NotImplemented"); }
pub fn tryBinOp(lhs: Dynamic, rhs: Dynamic, op: BinOp, rop: BinOp) ?Dynamic {
    if (lhs.value == .zig_obj_type) {
        const zo = lhs.value.zig_obj_type;
        if (zo.vtable.bin_op(zo.ptr, op, rhs) catch null) |res| if (!isNotImplemented(res)) return res;
    }
    if (rhs.value == .zig_obj_type) {
        const zo = rhs.value.zig_obj_type;
        if (zo.vtable.bin_op(zo.ptr, rop, lhs) catch null) |res| if (!isNotImplemented(res)) return res;
    }
    return null;
}
pub fn tryUnaryOp(self: Dynamic, op: UnaryOp) ?Dynamic {
    return if (self.value == .zig_obj_type) self.value.zig_obj_type.vtable.unary_op(self.value.zig_obj_type.ptr, op) catch null else null;
}

pub fn ValueBox(comptime T: type) type { return struct { val: T }; }
pub fn tryFromAny(val: anytype) anyerror!Dynamic {
    const T = @TypeOf(val);
    const info = @typeInfo(T);
    if (T == Dynamic) return val;
    if (T == @TypeOf(null)) return Dynamic.initNone();
    if (info == .int or T == comptime_int) {
        if (std.math.cast(i64, val)) |v| return Dynamic.initInt(v);
        if (std.math.cast(i128, val)) |v| return .{ .value = .{ .i128_type = v } };
        if (std.math.cast(u128, val)) |v| return .{ .value = .{ .u128_type = v } };
        const int_mod = @import("../numeric/int.zig");
        if (std.math.cast(i1024, val)) |v| return try int_mod.tryFromWideInt(v);
        if (std.math.cast(u1024, val)) |v| return try int_mod.tryFromWideInt(v);
        if (comptime T == comptime_int or info.int.bits > 1024) return Dynamic.initFloat(@import("../rt_strict.zig")._sundapy_int_to_float(f64, val));
        return error.OverflowError;
    }
    if (info == .float or T == comptime_float) return Dynamic.initFloat(@floatCast(val));
    if (T == bool) return Dynamic.initBool(val);
    if (T == std.math.Complex(f64)) return Dynamic.initComplex(val);
    if (T == std.ArrayList(Dynamic)) return Dynamic.initList(val);
    if (info == .optional) return if (val) |unwrapped| try tryFromAny(unwrapped) else Dynamic.initNone();
    if (info == .pointer) {
        if (info.pointer.size == .slice and info.pointer.child == u8) return Dynamic.initStr(val);
        if (info.pointer.size == .slice) { const B = ValueBox(T); const bp = try arena.alloc.create(B); bp.* = .{ .val = val }; return initZigObjPtr(B, bp); }
        if (info.pointer.size == .one and @typeInfo(info.pointer.child) == .array and @typeInfo(info.pointer.child).array.child == u8) return Dynamic.initStr(val);
        if (info.pointer.size == .one and @typeInfo(info.pointer.child) == .@"struct") {
            if (info.pointer.child == Dynamic) return val.*;
            if (comptime isOpaqueStruct(info.pointer.child)) return Dynamic.initNone();
            return initZigObjPtr(info.pointer.child, @constCast(@ptrCast(val)));
        }
    }
    if (info == .@"fn") return @import("../dynamic_dispatch.zig").toDynamicFunc(val);
    if (info == .@"union") { const B = ValueBox(T); const bp = try arena.alloc.create(B); bp.* = .{ .val = val }; return initZigObjPtr(B, bp); }
    if (info == .@"struct") {
        if (comptime isOpaqueStruct(T)) return Dynamic.initNone();
        const alloc = arena.alloc;
        if (info.@"struct".is_tuple) {
            var list = std.ArrayList(Dynamic).empty;
            errdefer list.deinit(alloc);
            inline for (info.@"struct".field_names) |field_name| {
                try list.append(alloc, try tryFromAny(@field(val, field_name)));
            }
            return try Dynamic.tryInitListFrom(alloc, list);
        }
        const heap_ptr = try alloc.create(T);
        heap_ptr.* = val;
        return initZigObjPtr(T, heap_ptr);
    }
    return Dynamic.initNone();
}

pub fn fromAny(val: anytype) Dynamic { return tryFromAny(val) catch Dynamic.initNone(); }
pub fn initZigObjPtr(comptime T: type, ptr: *T) Dynamic {
    return .{ .value = .{ .zig_obj_type = .{ .ptr = @ptrCast(ptr), .vtable = vtableFor(T) } } };
}

fn TypeToken(comptime T: type) type { return struct { comptime { _ = T; } var id_marker: u8 = 0; }; }
fn typeId(comptime T: type) *const u8 { return &TypeToken(T).id_marker; }
fn shortTypeName(comptime full: []const u8) []const u8 {
    return if (std.mem.lastIndexOfScalar(u8, full, '.')) |dot| full[dot + 1 ..] else full;
}

pub fn unboxArg(comptime P: type, arg: Dynamic) anyerror!P {
    if (P == Dynamic) return arg;
    const pinfo = @typeInfo(P);
    switch (pinfo) {
        .optional => |opt| return if (arg.isNone()) null else try unboxArg(opt.child, arg),
        .pointer => |ptr| {
            if (ptr.size == .slice and ptr.child == u8 and ptr.attrs.@"const") {
                return switch (arg.value) { .str_type => |s| s, .bytes_type => |b| b, else => error.TypeError };
            }
            if (ptr.size == .slice) {
                if (arg.value == .zig_obj_type and arg.value.zig_obj_type.vtable.type_id == typeId(ValueBox(P))) {
                    return @as(*const ValueBox(P), @ptrCast(@alignCast(arg.value.zig_obj_type.ptr))).val;
                }
                return error.TypeError;
            }
            if (ptr.size == .one and @typeInfo(ptr.child) == .@"struct") {
                if (arg.value != .zig_obj_type or arg.value.zig_obj_type.vtable.type_id != typeId(ptr.child)) return error.TypeError;
                return @ptrCast(@alignCast(arg.value.zig_obj_type.ptr));
            }
            return error.TypeError;
        },
        .@"struct" => {
            if (arg.value != .zig_obj_type or arg.value.zig_obj_type.vtable.type_id != typeId(P)) return error.TypeError;
            return @as(*const P, @ptrCast(@alignCast(arg.value.zig_obj_type.ptr))).*;
        },
        .@"union" => |un| {
            if (arg.value != .zig_obj_type) return error.TypeError;
            const zo = arg.value.zig_obj_type;
            if (zo.vtable.type_id == typeId(ValueBox(P))) return @as(*const ValueBox(P), @ptrCast(@alignCast(zo.ptr))).val;
            if (un.tag_type != null) {
                inline for (un.field_names, un.field_types) |fname, FT| {
                    if (@typeInfo(FT) == .@"struct" and zo.vtable.type_id == typeId(FT)) {
                        return @unionInit(P, fname, @as(*const FT, @ptrCast(@alignCast(zo.ptr))).*);
                    }
                }
            }
            return error.TypeError;
        },
        .bool => return arg.toBool(),
        .int => {
            if (@import("../numeric/int.zig").asWideInt(arg)) |w| return std.math.cast(P, w) orelse error.OverflowError;
            return std.math.cast(P, arg.toInt()) orelse error.OverflowError;
        },
        .float => return @floatCast(arg.toFloat()),
        else => return error.TypeError,
    }
}

fn wrapRet(raw: anytype) anyerror!Dynamic {
    const R = @TypeOf(raw);
    if (@typeInfo(R) == .error_union) {
        const val = try raw;
        if (@TypeOf(val) == void) return Dynamic.initNone();
        return tryFromAny(val);
    }
    if (R == void) return Dynamic.initNone();
    return tryFromAny(raw);
}

fn isOpaqueStruct(comptime T: type) bool {
    const n = @typeName(T);
    inline for (.{ "std.", "array_list.", "mem.", "atomic.", "hash_map.", "Thread", "Io.", "crypto.", "os.", "posix.", "heap.", "fmt.", "datatype.dynamic.sync." }) |p| {
        if (std.mem.startsWith(u8, n, p)) return true;
    }
    return false;
}
fn callDeclMethod(comptime T: type, comptime decl_name: []const u8, ptr: *anyopaque, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const method = @field(T, decl_name);
    const M = @TypeOf(method);
    const fn_info = @typeInfo(M).@"fn";
    if (comptime fn_info.is_generic or fn_info.return_type == null or fn_info.attrs.varargs) return error.TypeError;
    const ptypes = fn_info.param_types;
    inline for (ptypes) |pt| if (pt == null) return error.TypeError;
    var call_args: std.meta.ArgsTuple(M) = undefined;

    const has_self = comptime blk: {
        if (ptypes.len == 0) break :blk false;
        const P0 = ptypes[0] orelse break :blk false;
        break :blk (P0 == *T or P0 == *const T or P0 == T);
    };
    const start_idx: usize = if (has_self) 1 else 0;
    if (has_self) {
        const P0 = ptypes[0].?;
        const typed_ptr: *T = @ptrCast(@alignCast(ptr));
        call_args[0] = if (P0 == T) typed_ptr.* else typed_ptr;
    }

    const rem = ptypes.len - start_idx;
    if (rem == 2 and ptypes[start_idx] == []const Dynamic and ptypes[start_idx + 1] == ?Dynamic) {
        call_args[start_idx] = args;
        call_args[start_idx + 1] = kwargs;
        return wrapRet(@call(.auto, method, call_args));
    }
    if (rem == 1 and ptypes[start_idx] == []const Dynamic) {
        call_args[start_idx] = args;
        return wrapRet(@call(.auto, method, call_args));
    }

    var a_idx: usize = 0;
    inline for (start_idx..ptypes.len) |pi| {
        const P = ptypes[pi] orelse return error.TypeError;
        if (a_idx < args.len) {
            call_args[pi] = try unboxArg(P, args[a_idx]);
        } else if (P == Dynamic) {
            call_args[pi] = Dynamic.initNone();
        } else if (@typeInfo(P) == .optional) {
            call_args[pi] = null;
        } else {
            return error.TypeError;
        }
        a_idx += 1;
    }
    return wrapRet(@call(.auto, method, call_args));
}

const BoundMethod = struct { self_ptr: *anyopaque, invoke: *const fn (*anyopaque, []const Dynamic, ?Dynamic) anyerror!Dynamic };
fn bmNoBin(_: *anyopaque, _: BinOp, _: Dynamic) anyerror!?Dynamic { return null; }
fn bmNoUn(_: *anyopaque, _: UnaryOp) anyerror!?Dynamic { return null; }
fn bmNoGet(_: *anyopaque, _: Dynamic, _: []const u8) ?Dynamic { return null; }
fn bmNoSet(_: *anyopaque, _: []const u8, _: Dynamic) anyerror!bool { return false; }
fn bmCall(ptr: *anyopaque, _: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const bm: *const BoundMethod = @ptrCast(@alignCast(ptr));
    return bm.invoke(bm.self_ptr, args, kwargs);
}
var bm_id_marker: u8 = 0;
const bound_vtable = ZigObjVTable{
    .type_id = &bm_id_marker, .class_name = "builtin_function_or_method", .bases = &.{}, .match_args = &.{},
    .annotations_fn = null, .bin_op = bmNoBin, .unary_op = bmNoUn, .call_fn = bmCall,
    .get_item = null, .set_item = null, .del_item = null, .exit_fn = null, .get_attr = bmNoGet, .set_attr = bmNoSet,
};
threadlocal var bound_ring: [256]BoundMethod = undefined;
threadlocal var bound_ring_idx: usize = 0;
fn makeBoundMethod(comptime T: type, comptime decl_name: []const u8, self_dyn: Dynamic) Dynamic {
    const W = struct { fn call(sp: *anyopaque, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return callDeclMethod(T, decl_name, sp, a, kw); } };
    const slot = &bound_ring[bound_ring_idx & 255];
    bound_ring_idx +%= 1;
    slot.* = .{ .self_ptr = self_dyn.value.zig_obj_type.ptr, .invoke = W.call };
    return .{ .value = .{ .zig_obj_type = .{ .ptr = @ptrCast(slot), .vtable = &bound_vtable } } };
}

pub fn vtableFor(comptime T: type) *const ZigObjVTable {
    const Impl = struct {
        const cls_name: []const u8 = if (@hasDecl(T, "__sundapy_class_name__")) T.__sundapy_class_name__ else shortTypeName(@typeName(T));
        const bases_list: []const []const u8 = if (@hasDecl(T, "__sundapy_bases__")) T.__sundapy_bases__ else &.{};
        const match_list: []const []const u8 = if (@hasDecl(T, "__match_args__")) T.__match_args__ else &.{};
        const ann_fn: ?*const fn () Dynamic = if (@hasDecl(T, "__sundapy_annotations__")) T.__sundapy_annotations__ else null;

        fn binOp(ptr: *anyopaque, op: BinOp, other: Dynamic) anyerror!?Dynamic {
            inline for (@typeInfo(BinOp).@"enum".field_names) |fname| {
                if (op == comptime @field(BinOp, fname)) {
                    const name = comptime "__" ++ fname ++ "__";
                    if (@hasDecl(T, name) and @typeInfo(@TypeOf(@field(T, name))) == .@"fn") return try callDeclMethod(T, name, ptr, &[_]Dynamic{other}, null);
                    return null;
                }
            }
            return null;
        }
        fn unaryOp(ptr: *anyopaque, op: UnaryOp) anyerror!?Dynamic {
            inline for (@typeInfo(UnaryOp).@"enum".field_names) |fname| {
                if (op == comptime @field(UnaryOp, fname)) {
                    const name = comptime "__" ++ fname ++ "__";
                    if (@hasDecl(T, name) and @typeInfo(@TypeOf(@field(T, name))) == .@"fn") return try callDeclMethod(T, name, ptr, &.{}, null);
                    return null;
                }
            }
            return null;
        }
        fn callFn(ptr: *anyopaque, _: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
            return if (@hasDecl(T, "__call__") and @typeInfo(@TypeOf(@field(T, "__call__"))) == .@"fn") callDeclMethod(T, "__call__", ptr, args, kwargs) else error.TypeError;
        }

        fn getItemFn(ptr: *anyopaque, key: Dynamic) anyerror!Dynamic { return callDeclMethod(T, "__getitem__", ptr, &[_]Dynamic{key}, null); }
        fn setItemFn(ptr: *anyopaque, key: Dynamic, val: Dynamic) anyerror!void { _ = try callDeclMethod(T, "__setitem__", ptr, &[_]Dynamic{ key, val }, null); }
        fn delItemFn(ptr: *anyopaque, key: Dynamic) anyerror!void { _ = try callDeclMethod(T, "__delitem__", ptr, &[_]Dynamic{key}, null); }
        fn getSliceFn(ptr: *anyopaque, s: Dynamic, e: Dynamic, st: Dynamic) anyerror!Dynamic { return callDeclMethod(T, "getSlice", ptr, &[_]Dynamic{ s, e, st }, null); }
        fn setSliceFn(ptr: *anyopaque, s: Dynamic, e: Dynamic, st: Dynamic, val: Dynamic) anyerror!void { _ = try callDeclMethod(T, "setSlice", ptr, &[_]Dynamic{ s, e, st, val }, null); }
        fn exitFn(ptr: *anyopaque, args: []const Dynamic) anyerror!Dynamic { return callDeclMethod(T, "__exit__", ptr, args, null); }
        fn deinitFn(ptr: *anyopaque) void { @as(*T, @ptrCast(@alignCast(ptr))).deinit(); }
        fn bufferFn(ptr: *anyopaque, flags: Dynamic) anyerror!Dynamic { return callDeclMethod(T, "__buffer__", ptr, &[_]Dynamic{flags}, null); }
        fn releaseBufferFn(ptr: *anyopaque, view: Dynamic) anyerror!void { _ = try callDeclMethod(T, "__release_buffer__", ptr, &[_]Dynamic{view}, null); }

        fn getAttr(ptr: *anyopaque, self_dyn: Dynamic, attr: []const u8) ?Dynamic {
            if (std.mem.eql(u8, attr, "__annotations__")) {
                if (ann_fn) |af| return af();
            }
            if (std.mem.eql(u8, attr, "__match_args__")) {
                const alloc = arena.alloc;
                var items = alloc.alloc(Dynamic, match_list.len) catch return null;
                for (match_list, 0..) |m, idx| items[idx] = Dynamic.initStr(m);
                return Dynamic.initTupleSlice(alloc, items);
            }
            const self_ptr: *T = @ptrCast(@alignCast(ptr));
            inline for (@typeInfo(T).@"struct".field_names) |fname| {
                if (std.mem.eql(u8, attr, fname)) return fromAny(@field(self_ptr, fname));
            }
            inline for (@typeInfo(T).@"struct".decl_names) |dname| {
                if (std.mem.eql(u8, attr, dname)) {
                    const val = @field(T, dname);
                    if (@TypeOf(val) != type) {
                        if (@typeInfo(@TypeOf(val)) == .@"fn") {
                            if (comptime @hasDecl(T, "__sundapy_prop_" ++ dname)) {
                                return callDeclMethod(T, dname, ptr, &.{}, null) catch null;
                            }
                            return makeBoundMethod(T, dname, self_dyn);
                        }
                        return fromAny(val);
                    }
                }
            }
            if (@hasDecl(T, "__getattr__") and @typeInfo(@TypeOf(@field(T, "__getattr__"))) == .@"fn") {
                return callDeclMethod(T, "__getattr__", ptr, &[_]Dynamic{Dynamic.initStr(attr)}, null) catch null;
            }
            return null;
        }

        fn setAttr(ptr: *anyopaque, attr: []const u8, val: Dynamic) anyerror!bool {
            const self_ptr: *T = @ptrCast(@alignCast(ptr));
            inline for (@typeInfo(T).@"struct".decl_names) |dname| {
                if (comptime std.mem.startsWith(u8, dname, "set_")) {
                    const target_name = comptime dname[4..];
                    if (std.mem.eql(u8, attr, target_name)) {
                        if (@TypeOf(@field(T, dname)) != type and @typeInfo(@TypeOf(@field(T, dname))) == .@"fn") {
                            _ = try callDeclMethod(T, dname, ptr, &[_]Dynamic{val}, null);
                            return true;
                        }
                    }
                }
            }
            inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |fname, ftype| {
                if (std.mem.eql(u8, attr, fname)) {
                    @field(self_ptr, fname) = try unboxArg(ftype, val);
                    return true;
                }
            }
            if (@hasDecl(T, "__setattr__") and @typeInfo(@TypeOf(@field(T, "__setattr__"))) == .@"fn") {
                _ = try callDeclMethod(T, "__setattr__", ptr, &[_]Dynamic{ Dynamic.initStr(attr), val }, null);
                return true;
            }
            return false;
        }

        const has_deinit = @hasDecl(T, "deinit") and blk: {
            const ti = @typeInfo(@TypeOf(@field(T, "deinit")));
            break :blk ti == .@"fn" and ti.@"fn".param_types.len == 1 and ti.@"fn".return_type == void;
        };

        const table = ZigObjVTable{
            .type_id = typeId(T), .class_name = cls_name, .bases = bases_list, .match_args = match_list,
            .annotations_fn = ann_fn, .bin_op = binOp, .unary_op = unaryOp,
            .call_fn = if (@hasDecl(T, "__call__")) callFn else null,
            .get_item = if (@hasDecl(T, "__getitem__")) getItemFn else null,
            .set_item = if (@hasDecl(T, "__setitem__")) setItemFn else null,
            .del_item = if (@hasDecl(T, "__delitem__")) delItemFn else null,
            .get_slice = if (@hasDecl(T, "getSlice")) getSliceFn else null,
            .set_slice = if (@hasDecl(T, "setSlice")) setSliceFn else null,
            .exit_fn = if (@hasDecl(T, "__exit__")) exitFn else null,
            .deinit_fn = if (has_deinit) deinitFn else null,
            .has_buffer = @hasDecl(T, "__buffer__"),
            .buffer_fn = if (@hasDecl(T, "__buffer__")) bufferFn else null,
            .release_buffer_fn = if (@hasDecl(T, "__release_buffer__")) releaseBufferFn else null,
            .get_attr = getAttr, .set_attr = setAttr,
        };
    };
    return &Impl.table;
}
