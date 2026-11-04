const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const version = "3.14.0 (SundaPy Native Pure Zig AOT)";
pub const platform = "linux";
pub const byteorder = "little";
pub const maxsize: i64 = 9223372036854775807;
pub const executable = "/usr/bin/sundapy";

pub fn get_version_info() Dynamic {
    const alloc = std.heap.c_allocator;
    return Dynamic.initTuple(alloc, &[_]Dynamic{
        Dynamic.initInt(3),
        Dynamic.initInt(14),
        Dynamic.initInt(0),
        Dynamic.initStr("final"),
        Dynamic.initInt(0),
    });
}

pub fn get_argv() Dynamic {
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    list.append(alloc, Dynamic.initStr("sundapy")) catch unreachable;
    return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
}

pub fn get_path() Dynamic {
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    list.append(alloc, Dynamic.initStr(".")) catch unreachable;
    list.append(alloc, Dynamic.initStr(".cache/src")) catch unreachable;
    list.append(alloc, Dynamic.initStr(".cache/pyLibrary")) catch unreachable;
    return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
}

pub fn get_modules() Dynamic {
    const alloc = std.heap.c_allocator;
    return Dynamic.initDict(alloc);
}

pub fn exit(code_arg: anytype) noreturn {
    const d = Dynamic.fromAny(code_arg);
    const code: u8 = if (d.value == .i64_type) @truncate(@as(u64, @bitCast(d.value.i64_type))) else 0;
    std.process.exit(code);
}

pub fn getsizeof(obj_arg: anytype) i64 {
    _ = obj_arg;
    return 64;
}

pub fn getrefcount(obj_arg: anytype) i64 {
    _ = obj_arg;
    return 1;
}

pub fn intern(s_arg: anytype) Dynamic {
    return Dynamic.fromAny(s_arg);
}

pub fn getrecursionlimit() i64 {
    return 100000;
}

pub fn setrecursionlimit(limit_arg: anytype) void {
    _ = limit_arg;
}

pub fn exc_info() Dynamic {
    const alloc = std.heap.c_allocator;
    return Dynamic.initTuple(alloc, &[_]Dynamic{
        Dynamic.initNone(),
        Dynamic.initNone(),
        Dynamic.initNone(),
    });
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "version")) return Dynamic.initStr(version);
    if (std.mem.eql(u8, attr, "version_info")) return get_version_info();
    if (std.mem.eql(u8, attr, "platform")) return Dynamic.initStr(platform);
    if (std.mem.eql(u8, attr, "byteorder")) return Dynamic.initStr(byteorder);
    if (std.mem.eql(u8, attr, "maxsize")) return Dynamic.initInt(maxsize);
    if (std.mem.eql(u8, attr, "executable")) return Dynamic.initStr(executable);
    if (std.mem.eql(u8, attr, "argv")) return get_argv();
    if (std.mem.eql(u8, attr, "path")) return get_path();
    if (std.mem.eql(u8, attr, "modules")) return get_modules();
    if (std.mem.eql(u8, attr, "exit")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { exit(if (a.len > 0) a[0] else Dynamic.initInt(0)); } }.f } };
    if (std.mem.eql(u8, attr, "getsizeof")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getsizeof(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "getrefcount")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getrefcount(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "intern")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return intern(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "getrecursionlimit")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getrecursionlimit()); } }.f } };
    if (std.mem.eql(u8, attr, "setrecursionlimit")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { setrecursionlimit(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "exc_info")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return exc_info(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
