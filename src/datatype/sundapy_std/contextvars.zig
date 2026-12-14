const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn cv_get(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const has_val = s.get(Dynamic.initStr("_has_val")) orelse Dynamic.initBool(false);
    if (has_val.toBool()) {
        return s.get(Dynamic.initStr("_value")) orelse Dynamic.initNone();
    }
    if (a.len > 1) return a[1];
    return s.get(Dynamic.initStr("_default")) orelse Dynamic.initNone();
}

fn cv_set(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const old_val = s.get(Dynamic.initStr("_value")) orelse (s.get(Dynamic.initStr("_default")) orelse Dynamic.initNone());
    const had_val = s.get(Dynamic.initStr("_has_val")) orelse Dynamic.initBool(false);
    var tok = Dynamic.initDict(alloc);
    tok.setSubscript(Dynamic.initStr("_old_value"), old_val);
    tok.setSubscript(Dynamic.initStr("_had_value"), had_val);
    try s.put(Dynamic.initStr("_value"), a[1]);
    try s.put(Dynamic.initStr("_has_val"), Dynamic.initBool(true));
    return tok;
}

fn cv_reset(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const tok = a[1];
    if (tok.value == .dict_type) {
        if (tok.value.dict_type.get(Dynamic.initStr("_old_value"))) |ov| {
            try s.put(Dynamic.initStr("_value"), ov);
            const had = tok.value.dict_type.get(Dynamic.initStr("_had_value")) orelse Dynamic.initBool(false);
            try s.put(Dynamic.initStr("_has_val"), had);
            return Dynamic.initNone();
        }
    }
    return Dynamic.initNone();
}

fn ContextVar_impl(name_arg: anytype, default_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("name"), Dynamic.fromAny(name_arg));
    d.setSubscript(Dynamic.initStr("_default"), Dynamic.fromAny(default_arg));
    d.setSubscript(Dynamic.initStr("_value"), Dynamic.initNone());
    d.setSubscript(Dynamic.initStr("_has_val"), Dynamic.initBool(false));
    d.setSubscript(Dynamic.initStr("get"), Dynamic{ .value = .{ .func_type_slice = cv_get } });
    d.setSubscript(Dynamic.initStr("set"), Dynamic{ .value = .{ .func_type_slice = cv_set } });
    d.setSubscript(Dynamic.initStr("reset"), Dynamic{ .value = .{ .func_type_slice = cv_reset } });
    return d;
}

pub fn copy_context() Dynamic {
    const alloc = std.heap.c_allocator;
    return Dynamic.initDict(alloc);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "ContextVar")) return Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
            const name = if (a.len > 0) a[0] else Dynamic.initNone();
            const def_val = if (a.len > 1) a[1] else if (kw) |k| (if (k.value == .dict_type) k.value.dict_type.get(Dynamic.initStr("default")) orelse Dynamic.initNone() else Dynamic.initNone()) else Dynamic.initNone();
            return ContextVar_impl(name, def_val);
        }
    }.f } };
    if (std.mem.eql(u8, attr, "copy_context")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return copy_context(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
