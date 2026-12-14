const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn pformat(obj_arg: anytype) Dynamic {
    const d = Dynamic.fromAny(obj_arg);
    const alloc = std.heap.c_allocator;
    return d.builtin_repr(alloc);
}

pub fn pprint(obj_arg: anytype) void {
    const s = toSlice(pformat(obj_arg));
    const alloc = std.heap.c_allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    const stdout = std.Io.File.stdout();
    stdout.writeStreamingAll(io, s) catch {};
    stdout.writeStreamingAll(io, "\n") catch {};
}

pub fn saferepr(obj_arg: anytype) Dynamic { return pformat(obj_arg); }
pub fn isreadable(obj_arg: anytype) bool { _ = obj_arg; return true; }
pub fn isrecursive(obj_arg: anytype) bool { _ = obj_arg; return false; }

fn pp_pformat(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return Dynamic.initStr("");
    return pformat(a[1]);
}

fn pp_pprint(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len >= 2) pprint(a[1]);
    return Dynamic.initNone();
}

pub fn PrettyPrinter() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("pformat"), Dynamic{ .value = .{ .func_type_slice = pp_pformat } });
    d.setSubscript(Dynamic.initStr("pprint"), Dynamic{ .value = .{ .func_type_slice = pp_pprint } });
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "pprint")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; pprint(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "pformat")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return pformat(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "saferepr")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return saferepr(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "PrettyPrinter")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return PrettyPrinter(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
