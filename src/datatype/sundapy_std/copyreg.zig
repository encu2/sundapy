const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

var dispatch_table_storage: ?Dynamic = null;
var extension_registry_storage: ?Dynamic = null;

fn getDispatchTable() Dynamic {
    if (dispatch_table_storage == null) {
        dispatch_table_storage = Dynamic.initDict(std.heap.c_allocator);
    }
    return dispatch_table_storage.?;
}

fn getExtensionRegistry() Dynamic {
    if (extension_registry_storage == null) {
        extension_registry_storage = Dynamic.initDict(std.heap.c_allocator);
    }
    return extension_registry_storage.?;
}

pub fn pickle(ob_type: anytype, pickle_func: anytype, constructor_func: anytype) void {
    const t = Dynamic.fromAny(ob_type);
    const f = Dynamic.fromAny(pickle_func);
    const c = Dynamic.fromAny(constructor_func);

    const dt = getDispatchTable();
    _ = dt.dictSet(t, f) catch {};

    if (c.value != .none_type) {
        constructor(c);
    }
}

pub fn constructor(object_arg: anytype) void {
    const obj = Dynamic.fromAny(object_arg);
    const reg = getExtensionRegistry();
    _ = reg.dictSet(obj, Dynamic.initBool(true)) catch {};
}

pub fn add_extension(module: anytype, name: anytype, code: anytype) void {
    const m = Dynamic.fromAny(module);
    const n = Dynamic.fromAny(name);
    const c = Dynamic.fromAny(code);
    const reg = getExtensionRegistry();
    const alloc = std.heap.c_allocator;
    const pair = [_]Dynamic{ m, n };
    const tuple = Dynamic.initTuple(alloc, &pair);
    _ = reg.dictSet(c, tuple) catch {};
}

pub fn remove_extension(module: anytype, name: anytype, code: anytype) void {
    _ = module; _ = name;
    const c = Dynamic.fromAny(code);
    const reg = getExtensionRegistry();
    _ = reg.delDynamicItem(c) catch {};
}

pub fn clear_extension_cache() void {
    if (extension_registry_storage) |reg| {
        if (reg.value == .dict_type) {
            reg.value.dict_type.map.clearRetainingCapacity();
        }
    }
}

fn dyn_pickle(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const c = if (args.len > 2) args[2] else Dynamic.initNone();
    pickle(args[0], args[1], c);
    return Dynamic.initNone();
}

fn dyn_constructor(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0) constructor(args[0]);
    return Dynamic.initNone();
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "dispatch_table")) return getDispatchTable();
    if (std.mem.eql(u8, attr, "pickle")) return Dynamic{ .value = .{ .func_type_slice = dyn_pickle } };
    if (std.mem.eql(u8, attr, "constructor")) return Dynamic{ .value = .{ .func_type_slice = dyn_constructor } };
    if (std.mem.eql(u8, attr, "add_extension")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len >= 3) add_extension(a[0], a[1], a[2]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "remove_extension")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len >= 3) remove_extension(a[0], a[1], a[2]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "clear_extension_cache")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { clear_extension_cache(); return Dynamic.initNone(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
