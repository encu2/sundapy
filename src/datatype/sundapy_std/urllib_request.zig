const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const requests = @import("requests.zig");

pub fn urlopen(url_arg: anytype) Dynamic {
    const r = requests.get(url_arg) catch {
        const alloc = std.heap.c_allocator;
        var d = Dynamic.initDict(alloc);
        _ = d.setSubscript(Dynamic.initStr("status_code"), Dynamic.initInt(404));
        _ = d.setSubscript(Dynamic.initStr("text"), Dynamic.initStr(""));
        return d;
    };
    return Dynamic.fromAny(r);
}

pub fn urlretrieve(url_arg: anytype, filename_arg: anytype) Dynamic {
    _ = url_arg;
    return Dynamic.fromAny(filename_arg);
}

pub fn Request(url_arg: anytype) Dynamic {
    return Dynamic.fromAny(url_arg);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "urlopen")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return urlopen(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "urlretrieve")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return urlretrieve(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "Request")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Request(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
