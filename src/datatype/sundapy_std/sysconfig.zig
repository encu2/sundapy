const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const sys_mod = @import("sys.zig");

pub fn get_platform() Dynamic {
    const fb: []const u8 = comptime switch (@import("builtin").cpu.arch) {
        .aarch64 => "linux-aarch64",
        .arm => "linux-arm",
        .riscv64 => "linux-riscv64",
        .x86 => "linux-i386",
        else => "linux-x86_64",
    };
    var uts: std.os.linux.utsname = undefined;
    const rc = std.os.linux.uname(&uts);
    if (@as(isize, @bitCast(rc)) >= 0) {
        const sys = std.mem.sliceTo(&uts.sysname, 0);
        const mach = std.mem.sliceTo(&uts.machine, 0);
        var buf: [128]u8 = undefined;
        var sys_lower: [64]u8 = undefined;
        const sys_trunc = sys[0..@min(sys.len, sys_lower.len)];
        const sl = std.ascii.lowerString(sys_lower[0..sys_trunc.len], sys_trunc);
        const p = std.fmt.bufPrint(&buf, "{s}-{s}", .{ sl, mach }) catch fb;
        const alloc = std.heap.c_allocator;
        return Dynamic.initStr(alloc.dupe(u8, p) catch fb);
    }
    return Dynamic.initStr(fb);
}
pub fn get_python_version() Dynamic {
    const v = sys_mod.getPyVersionInfo();
    const alloc = std.heap.c_allocator;
    return Dynamic.initStr(std.fmt.allocPrint(alloc, "{d}.{d}", .{ v.major, v.minor }) catch "3.14");
}

pub fn get_paths() Dynamic {
    const alloc = std.heap.c_allocator;
    const v = sys_mod.getPyVersionInfo();
    const t: []const u8 = if (v.free_threaded) "t" else "";
    const ver_str = std.fmt.allocPrint(alloc, "{d}.{d}", .{ v.major, v.minor }) catch "3.14";
    const inc_ver = std.fmt.allocPrint(alloc, "{d}.{d}{s}", .{ v.major, v.minor, t }) catch "3.14";
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("stdlib"), Dynamic.initStr(std.fmt.allocPrint(alloc, "/usr/lib/python{s}", .{ver_str}) catch "/usr/lib/python3.14"));
    _ = d.setSubscript(Dynamic.initStr("platstdlib"), Dynamic.initStr(std.fmt.allocPrint(alloc, "/usr/lib/python{s}", .{ver_str}) catch "/usr/lib/python3.14"));
    _ = d.setSubscript(Dynamic.initStr("purelib"), Dynamic.initStr(std.fmt.allocPrint(alloc, "/usr/lib/python{s}/site-packages", .{ver_str}) catch "/usr/lib/python3.14/site-packages"));
    _ = d.setSubscript(Dynamic.initStr("platlib"), Dynamic.initStr(std.fmt.allocPrint(alloc, "/usr/lib/python{s}/site-packages", .{ver_str}) catch "/usr/lib/python3.14/site-packages"));
    _ = d.setSubscript(Dynamic.initStr("include"), Dynamic.initStr(std.fmt.allocPrint(alloc, "/usr/include/python{s}", .{inc_ver}) catch "/usr/include/python3.14"));
    _ = d.setSubscript(Dynamic.initStr("scripts"), Dynamic.initStr("/usr/bin"));
    _ = d.setSubscript(Dynamic.initStr("data"), Dynamic.initStr("/usr"));
    return d;
}

pub fn get_config_vars() Dynamic {
    const alloc = std.heap.c_allocator;
    const v = sys_mod.getPyVersionInfo();
    const t: []const u8 = if (v.free_threaded) "t" else "";
    var d = Dynamic.initDict(alloc);
    const arch_str: []const u8 = switch (@import("builtin").cpu.arch) {
        .aarch64 => "aarch64-linux-gnu",
        .arm => "arm-linux-gnueabihf",
        .riscv64 => "riscv64-linux-gnu",
        .x86 => "i386-linux-gnu",
        else => "x86_64-linux-gnu",
    };
    const soabi = std.fmt.allocPrint(alloc, "cpython-{d}{d}{s}-{s}", .{ v.major, v.minor, t, arch_str }) catch "cpython-314-x86_64-linux-gnu";
    const ext_suffix = std.fmt.allocPrint(alloc, ".{s}.so", .{soabi}) catch ".cpython-314-x86_64-linux-gnu.so";
    const py_short = std.fmt.allocPrint(alloc, "{d}.{d}", .{ v.major, v.minor }) catch "3.14";
    _ = d.setSubscript(Dynamic.initStr("SOABI"), Dynamic.initStr(soabi));
    _ = d.setSubscript(Dynamic.initStr("EXT_SUFFIX"), Dynamic.initStr(ext_suffix));
    _ = d.setSubscript(Dynamic.initStr("py_version_short"), Dynamic.initStr(py_short));
    _ = d.setSubscript(Dynamic.initStr("Py_GIL_DISABLED"), Dynamic.initInt(if (v.free_threaded) 1 else 0));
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
    if (std.mem.eql(u8, attr, "get_path")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return get_path(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "get_config_vars")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return get_config_vars(); } }.f } };
    if (std.mem.eql(u8, attr, "get_config_var")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return get_config_var(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "is_python_build")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(is_python_build()); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
