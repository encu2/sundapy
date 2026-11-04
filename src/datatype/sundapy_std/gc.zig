const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub var gc_enabled: bool = true;

pub fn enable() void { gc_enabled = true; }
pub fn disable() void { gc_enabled = false; }
pub fn isenabled() bool { return gc_enabled; }
pub fn collect() i64 { return 0; }
pub fn get_count() Dynamic {
    const alloc = std.heap.c_allocator;
    return Dynamic.initTuple(alloc, &[_]Dynamic{ Dynamic.initInt(0), Dynamic.initInt(0), Dynamic.initInt(0) });
}

pub fn get_threshold() Dynamic {
    const alloc = std.heap.c_allocator;
    return Dynamic.initTuple(alloc, &[_]Dynamic{ Dynamic.initInt(700), Dynamic.initInt(10), Dynamic.initInt(10) });
}

fn set_threshold_fn(t0: anytype, t1: anytype, t2: anytype) void {
    _ = t0; _ = t1; _ = t2;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "enable")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { enable(); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "disable")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { disable(); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "isenabled")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(isenabled()); } }.f } };
    if (std.mem.eql(u8, attr, "collect")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(collect()); } }.f } };
    if (std.mem.eql(u8, attr, "get_count")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return get_count(); } }.f } };
    if (std.mem.eql(u8, attr, "get_threshold")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return get_threshold(); } }.f } };
    if (std.mem.eql(u8, attr, "set_threshold")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initNone(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
