const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn ref_call(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    return a[0].value.dict_type.get(Dynamic.initStr("_obj")) orelse Dynamic.initNone();
}

pub fn ref(obj_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("_obj"), Dynamic.fromAny(obj_arg));
    d.setSubscript(Dynamic.initStr("__call__"), Dynamic{ .value = .{ .func_type_slice = ref_call } });
    return d;
}

pub fn proxy(obj: anytype) Dynamic { return Dynamic.fromAny(obj); }
pub fn getweakrefcount(obj: anytype) i64 { _ = obj; return 0; }

pub fn WeakKeyDictionary() Dynamic {
    const alloc = std.heap.c_allocator;
    return Dynamic.initDict(alloc);
}

pub fn WeakValueDictionary() Dynamic {
    const alloc = std.heap.c_allocator;
    return Dynamic.initDict(alloc);
}

pub fn WeakSet() Dynamic {
    const alloc = std.heap.c_allocator;
    return Dynamic.initSet(alloc);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "ref")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return ref(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "proxy")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return proxy(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "WeakKeyDictionary")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return WeakKeyDictionary(); } }.f } };
    if (std.mem.eql(u8, attr, "WeakValueDictionary")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return WeakValueDictionary(); } }.f } };
    if (std.mem.eql(u8, attr, "WeakSet")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return WeakSet(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
