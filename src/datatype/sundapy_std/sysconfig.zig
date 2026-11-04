const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub fn get_platform() Dynamic {
    var uts: std.os.linux.utsname = undefined;
    const rc = std.os.linux.uname(&uts);
    if (@as(isize, @bitCast(rc)) >= 0) {
        const sys = std.mem.sliceTo(&uts.sysname, 0);
        const mach = std.mem.sliceTo(&uts.machine, 0);
        var buf: [64]u8 = undefined;
        var sys_lower: [32]u8 = undefined;
        const sl = std.ascii.lowerString(&sys_lower, sys);
        const p = std.fmt.bufPrint(&buf, "{s}-{s}", .{ sl, mach }) catch "linux-x86_64";
        const alloc = std.heap.c_allocator;
        return Dynamic.initStr(alloc.dupe(u8, p) catch "linux-x86_64");
    }
    return Dynamic.initStr("linux-x86_64");
}
pub fn get_python_version() Dynamic { return Dynamic.initStr("3.14"); }

pub fn get_paths() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("stdlib"), Dynamic.initStr("/usr/lib/python3.14"));
    _ = d.setSubscript(Dynamic.initStr("platstdlib"), Dynamic.initStr("/usr/lib/python3.14"));
    _ = d.setSubscript(Dynamic.initStr("purelib"), Dynamic.initStr("/usr/lib/python3.14/site-packages"));
    _ = d.setSubscript(Dynamic.initStr("platlib"), Dynamic.initStr("/usr/lib/python3.14/site-packages"));
    _ = d.setSubscript(Dynamic.initStr("include"), Dynamic.initStr("/usr/include/python3.14"));
    _ = d.setSubscript(Dynamic.initStr("scripts"), Dynamic.initStr("/usr/bin"));
    _ = d.setSubscript(Dynamic.initStr("data"), Dynamic.initStr("/usr"));
    return d;
}

pub fn get_config_vars() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("SOABI"), Dynamic.initStr("cpython-314-x86_64-linux-gnu"));
    _ = d.setSubscript(Dynamic.initStr("EXT_SUFFIX"), Dynamic.initStr(".cpython-314-x86_64-linux-gnu.so"));
    return d;
}

pub fn get_config_var(name_arg: anytype) Dynamic {
    const d = Dynamic.fromAny(name_arg);
    const vars = get_config_vars();
    return vars.getSubscript(d);
}

pub fn get_path(name_arg: anytype) Dynamic {
    const d = Dynamic.fromAny(name_arg);
    const paths = get_paths();
    return paths.getSubscript(d);
}

pub fn is_python_build() bool { return false; }

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "get_platform")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return get_platform(); } }.f } };
    if (std.mem.eql(u8, attr, "get_python_version")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return get_python_version(); } }.f } };
    if (std.mem.eql(u8, attr, "get_paths")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return get_paths(); } }.f } };
    if (std.mem.eql(u8, attr, "get_path")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return get_path(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "get_config_vars")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return get_config_vars(); } }.f } };
    if (std.mem.eql(u8, attr, "get_config_var")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return get_config_var(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "is_python_build")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(is_python_build()); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
