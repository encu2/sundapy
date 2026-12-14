const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

var cache_token: std.atomic.Value(usize) = .init(0);

pub fn get_cache_token() i64 {
    return @intCast(cache_token.load(.acquire));
}

pub fn abstractmethod(func: anytype) Dynamic {
    const fn_d = Dynamic.fromAny(func);
    if (fn_d.value == .dict_type) {
        _ = fn_d.dictSet(Dynamic.initStr("__isabstractmethod__"), Dynamic.initBool(true)) catch {};
    }
    return fn_d;
}

pub fn abstractclassmethod(func: anytype) Dynamic {
    return abstractmethod(func);
}

pub fn abstractstaticmethod(func: anytype) Dynamic {
    return abstractmethod(func);
}

pub fn abstractproperty(func: anytype) Dynamic {
    return abstractmethod(func);
}

pub fn update_abstractmethods(cls: anytype) Dynamic {
    _ = cache_token.fetchAdd(1, .acq_rel);
    return Dynamic.fromAny(cls);
}

fn dyn_meta_register(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = cache_token.fetchAdd(1, .acq_rel);
    if (args.len > 1) return args[1];
    if (args.len > 0) return args[0];
    return Dynamic.initNone();
}

pub fn createABCMeta() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("__name__"), Dynamic.initStr("ABCMeta")) catch {};
    _ = d.dictSet(Dynamic.initStr("register"), Dynamic{ .value = .{ .func_type_slice = dyn_meta_register } }) catch {};
    return d;
}

pub fn createABC() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("__name__"), Dynamic.initStr("ABC")) catch {};
    _ = d.dictSet(Dynamic.initStr("register"), Dynamic{ .value = .{ .func_type_slice = dyn_meta_register } }) catch {};
    return d;
}

pub const ABC = Dynamic.initStr("ABC");
pub const ABCMeta = Dynamic.initStr("ABCMeta");

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "ABC")) return createABC();
    if (std.mem.eql(u8, attr, "ABCMeta")) return createABCMeta();
    if (std.mem.eql(u8, attr, "get_cache_token")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(get_cache_token()); } }.f } };
    if (std.mem.eql(u8, attr, "abstractmethod")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return abstractmethod(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "abstractclassmethod")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return abstractclassmethod(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "abstractstaticmethod")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return abstractstaticmethod(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "abstractproperty")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return abstractproperty(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "update_abstractmethods")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return update_abstractmethods(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
