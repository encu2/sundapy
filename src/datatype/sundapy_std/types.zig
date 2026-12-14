const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub fn SimpleNamespace(kwargs: anytype) Dynamic {
    const d = Dynamic.fromAny(kwargs);
    if (d.value == .dict_type) return d;
    const alloc = std.heap.c_allocator;
    return Dynamic.initDict(alloc);
}

pub fn ModuleType(args: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    const d_val = Dynamic.fromAny(args);
    _ = d.setSubscript(Dynamic.initStr("__name__"), d_val);
    _ = d.setSubscript(Dynamic.initStr("__doc__"), Dynamic.initNone());
    _ = d.setSubscript(Dynamic.initStr("__package__"), Dynamic.initNone());
    return d;
}

pub fn MappingProxyType(mapping: anytype) Dynamic {
    return Dynamic.fromAny(mapping);
}

pub const NoneType = Dynamic.initNone();
pub const EllipsisType = Dynamic.initEllipsis();

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "SimpleNamespace")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return SimpleNamespace(if (kw) |k| k else if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "MappingProxyType")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return MappingProxyType(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "ModuleType")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return ModuleType(if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "NoneType")) return NoneType;
    if (std.mem.eql(u8, attr, "EllipsisType")) return EllipsisType;
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
