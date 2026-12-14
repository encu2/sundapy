const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub fn add(a: anytype, b: anytype) !Dynamic { return Dynamic.fromAny(a).add(Dynamic.fromAny(b)); }
pub fn sub(a: anytype, b: anytype) !Dynamic { return Dynamic.fromAny(a).sub(Dynamic.fromAny(b)); }
pub fn mul(a: anytype, b: anytype) !Dynamic { return Dynamic.fromAny(a).mul(Dynamic.fromAny(b)); }
pub fn truediv(a: anytype, b: anytype) !Dynamic { return Dynamic.fromAny(a).div(Dynamic.fromAny(b)); }
pub fn floordiv(a: anytype, b: anytype) !Dynamic { return Dynamic.fromAny(a).floorDiv(Dynamic.fromAny(b)); }
pub fn mod(a: anytype, b: anytype) !Dynamic { return Dynamic.fromAny(a).mod(Dynamic.fromAny(b)); }
pub fn pow(a: anytype, b: anytype) !Dynamic { return Dynamic.fromAny(a).pow(Dynamic.fromAny(b)); }
pub fn neg(a: anytype) Dynamic { return Dynamic.fromAny(a).neg(); }
pub fn pos(a: anytype) Dynamic { return Dynamic.fromAny(a).pos(); }
pub fn abs(a: anytype) Dynamic { return Dynamic.fromAny(a).builtin_abs(); }
pub fn not_(a: anytype) bool { return !Dynamic.fromAny(a).toBool(); }
pub fn truth(a: anytype) bool { return Dynamic.fromAny(a).toBool(); }
pub fn is_(a: anytype, b: anytype) bool { return Dynamic.fromAny(a).eq(Dynamic.fromAny(b)).toBool(); }
pub fn is_not(a: anytype, b: anytype) bool { return !is_(a, b); }

pub fn eq(a: anytype, b: anytype) bool { return Dynamic.fromAny(a).eq(Dynamic.fromAny(b)).toBool(); }
pub fn ne(a: anytype, b: anytype) bool { return Dynamic.fromAny(a).neq(Dynamic.fromAny(b)).toBool(); }
pub fn lt(a: anytype, b: anytype) bool { return Dynamic.fromAny(a).lt(Dynamic.fromAny(b)).toBool(); }
pub fn le(a: anytype, b: anytype) bool { return Dynamic.fromAny(a).le(Dynamic.fromAny(b)).toBool(); }
pub fn gt(a: anytype, b: anytype) bool { return Dynamic.fromAny(a).gt(Dynamic.fromAny(b)).toBool(); }
pub fn ge(a: anytype, b: anytype) bool { return Dynamic.fromAny(a).ge(Dynamic.fromAny(b)).toBool(); }

pub fn and_(a: anytype, b: anytype) !Dynamic { return Dynamic.fromAny(a).bitAnd(Dynamic.fromAny(b)); }
pub fn or_(a: anytype, b: anytype) !Dynamic { return Dynamic.fromAny(a).bitOr(Dynamic.fromAny(b)); }
pub fn xor(a: anytype, b: anytype) !Dynamic { return Dynamic.fromAny(a).bitXor(Dynamic.fromAny(b)); }
pub fn invert(a: anytype) Dynamic { return Dynamic.fromAny(a).bitNot(); }
pub fn lshift(a: anytype, b: anytype) !Dynamic { return Dynamic.fromAny(a).shl(Dynamic.fromAny(b)); }
pub fn rshift(a: anytype, b: anytype) !Dynamic { return Dynamic.fromAny(a).shr(Dynamic.fromAny(b)); }
pub fn contains(a: anytype, b: anytype) bool { return Dynamic.fromAny(a).contains(Dynamic.fromAny(b)).toBool(); }
pub fn getitem(a: anytype, b: anytype) Dynamic { return Dynamic.fromAny(a).getSubscript(Dynamic.fromAny(b)); }

fn itemgetterCall(alloc: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (ag.len < 2) return error.TypeError;
    const self = ag[0].value.dict_type;
    const obj = ag[1];
    const keys = self.get(Dynamic.initStr("_keys")) orelse return Dynamic.initNone();
    const n = keys.len();
    if (n == 1) return obj.getSubscript(keys.getItem(0));
    const out = try alloc.alloc(Dynamic, n);
    var i: usize = 0;
    while (i < n) : (i += 1) out[i] = obj.getSubscript(keys.getItem(i));
    return Dynamic{ .value = .{ .tuple_type = .{ .items = out, .allocator = alloc } } };
}

fn dyn_itemgetter(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const d = Dynamic.initDict(alloc);
    const dt = d.value.dict_type;
    try dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try dt.put(Dynamic.initStr("_keys"), Dynamic.initTuple(alloc, args));
    try dt.put(Dynamic.initStr("__call__"), .{ .value = .{ .func_type_slice = itemgetterCall } });
    return d;
}

pub fn itemgetter(idx_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const T = @TypeOf(idx_arg);
    if (@typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        const field_names = @typeInfo(T).@"struct".field_names;
        var k: [field_names.len]Dynamic = undefined;
        inline for (field_names, 0..) |fname, i| k[i] = Dynamic.fromAny(@field(idx_arg, fname));
        return dyn_itemgetter(alloc, &k, null) catch Dynamic.initNone();
    }
    const k = [_]Dynamic{Dynamic.fromAny(idx_arg)};
    return dyn_itemgetter(alloc, &k, null) catch Dynamic.initNone();
}

fn resolveDottedAttr(obj: Dynamic, path: []const u8) Dynamic {
    var cur = obj;
    var it = std.mem.splitScalar(u8, path, '.');
    while (it.next()) |part| {
        const sub_val = cur.getSubscript(Dynamic.initStr(part));
        if (sub_val.value != .none_type) {
            cur = sub_val;
        } else {
            cur = cur.builtin_getattr(part);
        }
    }
    return cur;
}

fn attrgetterCall(alloc: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (ag.len < 2) return error.TypeError;
    const self = ag[0].value.dict_type;
    const obj = ag[1];
    const attrs = self.get(Dynamic.initStr("_attrs")) orelse return Dynamic.initNone();
    const n = attrs.len();
    if (n == 1) {
        const k = attrs.getItem(0);
        const s = if (k.value == .str_type) k.value.str_type else "";
        return resolveDottedAttr(obj, s);
    }
    const out = try alloc.alloc(Dynamic, n);
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const k = attrs.getItem(i);
        const s = if (k.value == .str_type) k.value.str_type else "";
        out[i] = resolveDottedAttr(obj, s);
    }
    return Dynamic{ .value = .{ .tuple_type = .{ .items = out, .allocator = alloc } } };
}

fn dyn_attrgetter(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const d = Dynamic.initDict(alloc);
    const dt = d.value.dict_type;
    try dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try dt.put(Dynamic.initStr("_attrs"), Dynamic.initTuple(alloc, args));
    try dt.put(Dynamic.initStr("__call__"), .{ .value = .{ .func_type_slice = attrgetterCall } });
    return d;
}

pub fn attrgetter(attr_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const T = @TypeOf(attr_arg);
    if (@typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        const field_names = @typeInfo(T).@"struct".field_names;
        var k: [field_names.len]Dynamic = undefined;
        inline for (field_names, 0..) |fname, i| k[i] = Dynamic.fromAny(@field(attr_arg, fname));
        return dyn_attrgetter(alloc, &k, null) catch Dynamic.initNone();
    }
    const k = [_]Dynamic{Dynamic.fromAny(attr_arg)};
    return dyn_attrgetter(alloc, &k, null) catch Dynamic.initNone();
}

fn methodcallerCall(alloc: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (ag.len < 2 or ag[0].value != .dict_type) return error.TypeError;
    const self = ag[0].value.dict_type;
    var obj = ag[1];
    const name_d = self.get(Dynamic.initStr("_name")) orelse return error.TypeError;
    const name = if (name_d.value == .str_type) name_d.value.str_type else "";
    const bound_args = self.get(Dynamic.initStr("_args")) orelse Dynamic.initTuple(alloc, &.{});
    const bound_kw = self.get(Dynamic.initStr("_kw"));
    const b_len = bound_args.len();
    if (obj.value == .str_type) {
        if (std.mem.eql(u8, name, "upper")) return obj.str_upper(alloc);
        if (std.mem.eql(u8, name, "lower")) return obj.str_lower(alloc);
        if (std.mem.eql(u8, name, "strip")) return obj.str_strip(alloc, if (b_len > 0) bound_args.getItem(0) else null);
        if (std.mem.eql(u8, name, "lstrip")) return obj.str_lstrip(alloc, if (b_len > 0) bound_args.getItem(0) else null);
        if (std.mem.eql(u8, name, "rstrip")) return obj.str_rstrip(alloc, if (b_len > 0) bound_args.getItem(0) else null);
        if (std.mem.eql(u8, name, "split")) return obj.str_split_max(alloc, if (b_len > 0) bound_args.getItem(0) else null, if (b_len > 1) bound_args.getItem(1) else null);
        if (std.mem.eql(u8, name, "replace") and b_len >= 2) return obj.str_replace(alloc, bound_args.getItem(0), bound_args.getItem(1));
        if (std.mem.eql(u8, name, "startswith") and b_len >= 1) return obj.str_startswith(alloc, bound_args.getItem(0));
        if (std.mem.eql(u8, name, "endswith") and b_len >= 1) return obj.str_endswith(alloc, bound_args.getItem(0));
        if (std.mem.eql(u8, name, "find") and b_len >= 1) return obj.str_find(alloc, bound_args.getItem(0));
        if (std.mem.eql(u8, name, "join") and b_len >= 1) return obj.str_join(alloc, bound_args.getItem(0));
    }
    const m = obj.builtin_getattr(name);
    const call_args = try alloc.alloc(Dynamic, b_len);
    defer alloc.free(call_args);
    var i: usize = 0;
    while (i < b_len) : (i += 1) call_args[i] = bound_args.getItem(i);
    return m.builtin_call(alloc, call_args, bound_kw);
}

fn dyn_methodcaller(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const d = Dynamic.initDict(alloc);
    const dt = d.value.dict_type;
    try dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try dt.put(Dynamic.initStr("_name"), args[0]);
    try dt.put(Dynamic.initStr("_args"), Dynamic.initTuple(alloc, if (args.len > 1) args[1..] else &.{}));
    if (kw) |k| try dt.put(Dynamic.initStr("_kw"), k);
    try dt.put(Dynamic.initStr("__call__"), .{ .value = .{ .func_type_slice = methodcallerCall } });
    return d;
}

pub fn methodcaller(arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const T = @TypeOf(arg);
    if (@typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        const field_names = @typeInfo(T).@"struct".field_names;
        var k: [field_names.len]Dynamic = undefined;
        inline for (field_names, 0..) |fname, i| k[i] = Dynamic.fromAny(@field(arg, fname));
        return dyn_methodcaller(alloc, &k, null) catch Dynamic.initNone();
    }
    const k = [_]Dynamic{Dynamic.fromAny(arg)};
    return dyn_methodcaller(alloc, &k, null) catch Dynamic.initNone();
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "add") or std.mem.eql(u8, attr, "concat")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return add(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "sub")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return sub(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "mul")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return mul(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "truediv")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return truediv(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "floordiv")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return floordiv(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "mod")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return mod(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "pow")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return pow(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "neg")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return neg(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "pos")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return pos(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "abs")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return abs(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "not_")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return Dynamic.initBool(not_(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "truth")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return Dynamic.initBool(truth(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "eq")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return Dynamic.initBool(eq(a[0], a[1])); } }.f } };
    if (std.mem.eql(u8, attr, "ne")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return Dynamic.initBool(ne(a[0], a[1])); } }.f } };
    if (std.mem.eql(u8, attr, "lt")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return Dynamic.initBool(lt(a[0], a[1])); } }.f } };
    if (std.mem.eql(u8, attr, "le")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return Dynamic.initBool(le(a[0], a[1])); } }.f } };
    if (std.mem.eql(u8, attr, "gt")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return Dynamic.initBool(gt(a[0], a[1])); } }.f } };
    if (std.mem.eql(u8, attr, "ge")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return Dynamic.initBool(ge(a[0], a[1])); } }.f } };
    if (std.mem.eql(u8, attr, "and_")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return and_(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "or_")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return or_(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "xor")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return xor(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "invert") or std.mem.eql(u8, attr, "inv")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return invert(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "lshift")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return lshift(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "rshift")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return rshift(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "contains")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return Dynamic.initBool(contains(a[0], a[1])); } }.f } };
    if (std.mem.eql(u8, attr, "getitem")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return getitem(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "itemgetter")) return Dynamic{ .value = .{ .func_type_slice = dyn_itemgetter } };
    if (std.mem.eql(u8, attr, "attrgetter")) return Dynamic{ .value = .{ .func_type_slice = dyn_attrgetter } };
    if (std.mem.eql(u8, attr, "methodcaller")) return Dynamic{ .value = .{ .func_type_slice = dyn_methodcaller } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
