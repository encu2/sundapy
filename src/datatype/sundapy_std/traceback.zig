const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub fn print_exc() void {
    std.debug.print("Traceback (most recent call last):\n  (native call stack active)\n", .{});
}

pub fn format_exc() Dynamic {
    return Dynamic.initStr("Traceback (most recent call last):\n  (native call stack active)\n");
}

pub fn print_stack() void {
    std.debug.print("Traceback:\n  (stack active)\n", .{});
}

pub fn format_stack() Dynamic {
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    list.append(alloc, Dynamic.initStr("  File \"<string>\", line 1, in <module>\n")) catch unreachable;
    return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "print_exc")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { print_exc(); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "format_exc")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return format_exc(); } }.f } };
    if (std.mem.eql(u8, attr, "print_stack")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { print_stack(); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "format_stack")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return format_stack(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
