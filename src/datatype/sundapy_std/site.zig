const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub fn getsitepackages() Dynamic {
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    list.append(alloc, Dynamic.initStr(".cache/pyLibrary")) catch unreachable;
    list.append(alloc, Dynamic.initStr("/usr/lib/python3.14/site-packages")) catch unreachable;
    return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
}

pub fn getusersitepackages() Dynamic {
    const alloc = std.heap.c_allocator;
    const home_raw = std.c.getenv("HOME");
    const home_env: []const u8 = if (home_raw) |h| std.mem.span(h) else "/tmp";
    const path = std.fmt.allocPrint(alloc, "{s}/.local/lib/python3.14/site-packages", .{home_env}) catch "/tmp/.local/lib/python3.14/site-packages";
    return Dynamic.initStr(path);
}

pub fn main() void {}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "getsitepackages")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return getsitepackages(); } }.f } };
    if (std.mem.eql(u8, attr, "getusersitepackages")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return getusersitepackages(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
