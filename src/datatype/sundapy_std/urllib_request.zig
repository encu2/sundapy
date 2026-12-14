const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const requests = @import("requests.zig");

pub fn urlopen(url_arg: anytype) anyerror!Dynamic {
    const r = try requests.get(url_arg);
    return Dynamic.fromAny(r);
}

pub fn urlretrieve(url_arg: anytype, filename_arg: anytype) anyerror!Dynamic {
    _ = try urlopen(url_arg);
    return Dynamic.fromAny(filename_arg);
}

pub fn Request(url_arg: anytype) Dynamic {
    return Dynamic.fromAny(url_arg);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "urlopen")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (a.len == 0) return error.TypeError;
        return try urlopen(a[0]);
    } }.f } };
    if (std.mem.eql(u8, attr, "urlretrieve")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (a.len < 2) return error.TypeError;
        return try urlretrieve(a[0], a[1]);
    } }.f } };
    if (std.mem.eql(u8, attr, "Request")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (a.len == 0) return error.TypeError;
        return Request(a[0]);
    } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
