const std = @import("std");
const builtin = @import("builtin");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const arena = @import("datatype/arena.zig");

pub var version: []const u8 = "3.14.0 (SundaPy Native Pure Zig AOT)";
pub const platform = "linux";
pub const byteorder = "little";
pub const maxsize: i64 = std.math.maxInt(isize);
pub const executable = "/usr/bin/sundapy";
pub var hexversion: i64 = 0x030e00f0;
pub var abiflags: []const u8 = "";
pub var version_info: Dynamic = Dynamic.initNone();
pub var implementation: Dynamic = Dynamic.initNone();
pub var flags: Dynamic = Dynamic.initNone();
pub var stdout: Dynamic = Dynamic.initNone();
pub var stderr: Dynamic = Dynamic.initNone();

pub const PyVersionInfo = struct {
    major: i64 = 3,
    minor: i64 = 14,
    patch: i64 = 0,
    free_threaded: bool = false,
};

var cached_ver: PyVersionInfo = .{};

fn getEnvOpt(name: [*:0]const u8) ?[]const u8 {
    if (comptime builtin.link_libc) {
        if (std.c.getenv(name)) |v| return std.mem.span(v);
    }
    return null;
}

pub fn parsePythonVersionStr(raw_in: []const u8) ?PyVersionInfo {
    const trimmed = std.mem.trim(u8, raw_in, " \t\r\n");
    if (trimmed.len == 0) return null;
    var s = trimmed;
    var free_t = false;
    if (s.len > 0 and (s[s.len - 1] == 't' or s[s.len - 1] == 'T')) {
        free_t = true;
        s = s[0 .. s.len - 1];
    }
    if (std.mem.startsWith(u8, s, "cp") and s.len >= 5) {
        const maj = std.fmt.parseInt(i64, s[2..3], 10) catch return null;
        const min = std.fmt.parseInt(i64, s[3..], 10) catch return null;
        if (maj == 3 and min >= 10 and min <= 16) return .{ .major = maj, .minor = min, .patch = 0, .free_threaded = free_t };
        return null;
    }
    var it = std.mem.splitScalar(u8, s, '.');
    const maj_s = it.next() orelse return null;
    const min_s = it.next() orelse return null;
    const pat_s = it.next();
    const maj = std.fmt.parseInt(i64, maj_s, 10) catch return null;
    const min = std.fmt.parseInt(i64, min_s, 10) catch return null;
    const pat: i64 = if (pat_s) |ps| (std.fmt.parseInt(i64, ps, 10) catch 0) else 0;
    if (maj != 3 or min < 10 or min > 16) return null;
    return .{ .major = maj, .minor = min, .patch = pat, .free_threaded = free_t };
}

fn readEnvFileVersion(path_z: [*:0]const u8) ?PyVersionInfo {
    const fd_rc = std.os.linux.open(path_z, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_rc);
    if (fd_i < 0) return null;
    const fd: i32 = @intCast(fd_i);
    defer _ = std.os.linux.close(fd);
    var buf: [4096]u8 = undefined;
    var total: usize = 0;
    while (total < buf.len) {
        const rr = std.os.linux.read(fd, buf[total..].ptr, buf.len - total);
        const ri: isize = @bitCast(rr);
        if (ri < 0) {
            if (std.os.linux.errno(rr) == .INTR) continue;
            break;
        }
        if (ri == 0) break;
        total += @intCast(ri);
    }
    var info: ?PyVersionInfo = null;
    var ft_override: ?bool = null;
    var lines = std.mem.splitScalar(u8, buf[0..total], '\n');
    while (lines.next()) |line| {
        const clean = std.mem.trim(u8, line, " \t\r");
        if (clean.len == 0 or clean[0] == '#') continue;
        const eq = std.mem.indexOfScalar(u8, clean, '=') orelse continue;
        const k = std.mem.trim(u8, clean[0..eq], " \t");
        const v = std.mem.trim(u8, clean[eq + 1 ..], " \t");
        if (std.mem.eql(u8, k, "py_ver") or std.mem.eql(u8, k, "py_abi")) {
            if (parsePythonVersionStr(v)) |parsed| info = parsed;
        } else if (std.mem.eql(u8, k, "free_threaded")) {
            ft_override = std.mem.eql(u8, v, "1") or std.mem.eql(u8, v, "true");
        }
    }
    if (info) |*vi| {
        if (ft_override) |ft| vi.free_threaded = ft;
        return vi.*;
    }
    return null;
}

fn detectPythonVersion() PyVersionInfo {
    var info: ?PyVersionInfo = null;
    if (getEnvOpt("SUNDAPY_PYTHON_VERSION")) |v| info = parsePythonVersionStr(v);
    if (info == null) {
        if (getEnvOpt("SUNDAPY_PYLIB")) |lib_dir| {
            var pbuf: [512]u8 = undefined;
            const z = std.fmt.bufPrint(&pbuf, "{s}/.sundapy_env\x00", .{lib_dir}) catch null;
            if (z) |pz| info = readEnvFileVersion(@ptrCast(pz.ptr));
        }
    }
    if (info == null) info = readEnvFileVersion(".cache/pyLibrary/.sundapy_env");
    var res = info orelse PyVersionInfo{};
    if (getEnvOpt("PYTHON_GIL")) |gs| {
        if (std.mem.eql(u8, gs, "0")) res.free_threaded = true;
        if (std.mem.eql(u8, gs, "1")) res.free_threaded = false;
    }
    return res;
}

fn makeStreamObj(alloc: std.mem.Allocator, fd: i32) !Dynamic {
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("_fd"), Dynamic.initInt(fd));
    try d.dictSet(Dynamic.initStr("encoding"), Dynamic.initStr("utf-8"));
    try d.dictSet(Dynamic.initStr("write"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return error.TypeError;
            const is_err = if (args[0].value == .dict_type) blk: {
                if (args[0].value.dict_type.get(Dynamic.initStr("_fd"))) |v| break :blk v.toInt() == 2;
                break :blk false;
            } else false;
            const s = switch (args[1].value) {
                .str_type => |st| st,
                .bytes_type => |bt| bt,
                else => return error.TypeError,
            };
            if (is_err) dynamic.writeStderr(s) else dynamic.writeStdout(s);
            return Dynamic.initInt(@intCast(s.len));
        }
    }.f } });
    try d.dictSet(Dynamic.initStr("flush"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            const is_err = if (args.len > 0 and args[0].value == .dict_type) blk: {
                if (args[0].value.dict_type.get(Dynamic.initStr("_fd"))) |v| break :blk v.toInt() == 2;
                break :blk false;
            } else false;
            if (is_err) dynamic.flushStderr() else {
                @import("datatype/rt_strict_ops.zig")._sundapy_strict_flush();
                dynamic.flushStdout();
            }
            return Dynamic.initNone();
        }
    }.f } });
    try d.dictSet(Dynamic.initStr("fileno"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                if (args[0].value.dict_type.get(Dynamic.initStr("_fd"))) |v| return v;
            }
            return Dynamic.initInt(1);
        }
    }.f } });
    return d;
}

pub fn getPyVersionInfo() PyVersionInfo { ensureCached(); return cached_ver; }
pub fn get_version() Dynamic { ensureCached(); return Dynamic.initStr(version); }
pub fn get_hexversion() i64 { ensureCached(); return hexversion; }
pub fn get_implementation() Dynamic { ensureCached(); return implementation; }
pub fn _is_gil_enabled() bool { ensureCached(); return !cached_ver.free_threaded; }
pub fn get_version_info() Dynamic { ensureCached(); return version_info; }
pub fn getdefaultencoding() Dynamic { return Dynamic.initStr("utf-8"); }
pub fn getfilesystemencoding() Dynamic { return Dynamic.initStr("utf-8"); }

fn ensureCached() void {
    if (cached_init) return;
    cached_init = true;
    const alloc = arena.default_alloc;
    var arg_list = std.ArrayList(Dynamic).empty;
    var cmd_buf: [16384]u8 = undefined;
    const fd_rc = std.os.linux.open("/proc/self/cmdline", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_rc);
    if (fd_i >= 0) {
        const fd: i32 = @intCast(fd_i);
        defer _ = std.os.linux.close(fd);
        var total: usize = 0;
        while (total < cmd_buf.len) {
            const rr = std.os.linux.read(fd, cmd_buf[total..].ptr, cmd_buf.len - total);
            const ri: isize = @bitCast(rr);
            if (ri < 0) {
                if (std.os.linux.errno(rr) == .INTR) continue;
                break;
            }
            if (ri == 0) break;
            total += @intCast(ri);
        }
        var it = std.mem.splitScalar(u8, cmd_buf[0..total], 0);
        var count: usize = 0;
        while (it.next()) |part| {
            if (part.len == 0) continue;
            if (count >= 1024) break;
            const duped = alloc.dupe(u8, part) catch break;
            arg_list.append(alloc, Dynamic.initStr(duped)) catch {
                alloc.free(duped);
                break;
            };
            count += 1;
        }
    }
    if (arg_list.items.len == 0) _ = arg_list.append(alloc, Dynamic.initStr("sundapy")) catch {};
    argv = Dynamic.initListWith(alloc, arg_list);

    var p_list = std.ArrayList(Dynamic).empty;
    _ = p_list.append(alloc, Dynamic.initStr(".")) catch {};
    _ = p_list.append(alloc, Dynamic.initStr(".cache/src")) catch {};
    _ = p_list.append(alloc, Dynamic.initStr(".cache/pyLibrary")) catch {};
    path = Dynamic.initListWith(alloc, p_list);
    modules = Dynamic.initDict(alloc);

    cached_ver = detectPythonVersion();
    abiflags = if (cached_ver.free_threaded) "t" else "";
    hexversion = (cached_ver.major << 24) | (cached_ver.minor << 16) | (cached_ver.patch << 8) | 0xF0;
    version_info = Dynamic.initTuple(alloc, &[_]Dynamic{
        Dynamic.initInt(cached_ver.major), Dynamic.initInt(cached_ver.minor),
        Dynamic.initInt(cached_ver.patch), Dynamic.initStr("final"), Dynamic.initInt(0),
    });
    const ft_str: []const u8 = if (cached_ver.free_threaded) " free-threading build" else "";
    version = std.fmt.allocPrint(alloc, "{d}.{d}.{d}{s} (SundaPy Native Pure Zig AOT)", .{ cached_ver.major, cached_ver.minor, cached_ver.patch, ft_str }) catch "3.14.0 (SundaPy Native Pure Zig AOT)";
    const cache_tag = std.fmt.allocPrint(alloc, "cpython-{d}{d}{s}", .{ cached_ver.major, cached_ver.minor, abiflags }) catch "cpython-314";
    const multiarch: []const u8 = switch (builtin.cpu.arch) {
        .aarch64 => "aarch64-linux-gnu",
        .arm => "arm-linux-gnueabihf",
        .riscv64 => "riscv64-linux-gnu",
        .x86 => "i386-linux-gnu",
        else => "x86_64-linux-gnu",
    };
    if (Dynamic.tryInitDict(alloc)) |imp| {
        imp.dictSet(Dynamic.initStr("name"), Dynamic.initStr("cpython")) catch {};
        imp.dictSet(Dynamic.initStr("cache_tag"), Dynamic.initStr(cache_tag)) catch {};
        imp.dictSet(Dynamic.initStr("version"), version_info) catch {};
        imp.dictSet(Dynamic.initStr("hexversion"), Dynamic.initInt(hexversion)) catch {};
        imp.dictSet(Dynamic.initStr("_multiarch"), Dynamic.initStr(multiarch)) catch {};
        implementation = imp;
    } else |_| {}
    if (Dynamic.tryInitDict(alloc)) |fl| {
        fl.dictSet(Dynamic.initStr("utf8_mode"), Dynamic.initInt(1)) catch {};
        fl.dictSet(Dynamic.initStr("dev_mode"), Dynamic.initBool(false)) catch {};
        fl.dictSet(Dynamic.initStr("isolated"), Dynamic.initInt(0)) catch {};
        fl.dictSet(Dynamic.initStr("optimize"), Dynamic.initInt(0)) catch {};
        fl.dictSet(Dynamic.initStr("debug"), Dynamic.initInt(0)) catch {};
        flags = fl;
    } else |_| {}
    stdout = makeStreamObj(alloc, 1) catch Dynamic.initNone();
    stderr = makeStreamObj(alloc, 2) catch Dynamic.initNone();
}

pub fn get_argv() Dynamic { ensureCached(); return argv; }
pub fn get_path() Dynamic { ensureCached(); return path; }
pub fn get_modules() Dynamic { ensureCached(); return modules; }
pub fn get_flags() Dynamic { ensureCached(); return flags; }
pub fn get_stdout() Dynamic { ensureCached(); return stdout; }
pub fn get_stderr() Dynamic { ensureCached(); return stderr; }

pub fn exit(code_arg: anytype) noreturn {
    @import("datatype/rt_strict_ops.zig")._sundapy_strict_flush();
    dynamic.flushStdout();
    dynamic.flushStderr();
    const d = Dynamic.fromAny(code_arg);
    switch (d.value) {
        .none_type => std.process.exit(0),
        .i64_type => |v| std.process.exit(@truncate(@as(u64, @bitCast(v)))),
        .i32_type => |v| std.process.exit(@truncate(@as(u32, @bitCast(v)))),
        .u8_type => |v| std.process.exit(v),
        .bool_type => |v| std.process.exit(@intFromBool(v)),
        .str_type => |s| {
            dynamic.writeStderr(s);
            dynamic.writeStderr("\n");
            dynamic.flushStderr();
            std.process.exit(1);
        },
        else => std.process.exit(1),
    }
}

pub fn getsizeof(_: anytype) i64 { return 64; }
pub fn getrefcount(_: anytype) i64 { return 1; }
pub fn intern(s_arg: anytype) Dynamic { return Dynamic.fromAny(s_arg); }
pub fn getrecursionlimit() i64 { return 100000; }
pub fn setrecursionlimit(_: anytype) void {}
pub fn exc_info() Dynamic {
    return Dynamic.initTuple(arena.alloc, &[_]Dynamic{ Dynamic.initNone(), Dynamic.initNone(), Dynamic.initNone() });
}

var trace_fn: Dynamic = Dynamic.initNone();
pub fn settrace(fn_arg: anytype) void { trace_fn = Dynamic.fromAny(fn_arg); }
pub fn gettrace() Dynamic { return trace_fn; }

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "version")) return get_version();
    if (std.mem.eql(u8, attr, "version_info")) return get_version_info();
    if (std.mem.eql(u8, attr, "hexversion")) return Dynamic.initInt(get_hexversion());
    if (std.mem.eql(u8, attr, "implementation")) return get_implementation();
    if (std.mem.eql(u8, attr, "flags")) return get_flags();
    if (std.mem.eql(u8, attr, "stdout")) return get_stdout();
    if (std.mem.eql(u8, attr, "stderr")) return get_stderr();
    if (std.mem.eql(u8, attr, "abiflags")) return blk: { ensureCached(); break :blk Dynamic.initStr(abiflags); };
    if (std.mem.eql(u8, attr, "_is_gil_enabled")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(_is_gil_enabled()); } }.f } };
    if (std.mem.eql(u8, attr, "getdefaultencoding")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return getdefaultencoding(); } }.f } };
    if (std.mem.eql(u8, attr, "getfilesystemencoding")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return getfilesystemencoding(); } }.f } };
    if (std.mem.eql(u8, attr, "platform")) return Dynamic.initStr(platform);
    if (std.mem.eql(u8, attr, "byteorder")) return Dynamic.initStr(byteorder);
    if (std.mem.eql(u8, attr, "maxsize")) return Dynamic.initInt(maxsize);
    if (std.mem.eql(u8, attr, "executable")) return Dynamic.initStr(executable);
    if (std.mem.eql(u8, attr, "argv")) return get_argv();
    if (std.mem.eql(u8, attr, "path")) return get_path();
    if (std.mem.eql(u8, attr, "modules")) return get_modules();
    if (std.mem.eql(u8, attr, "exit")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { exit(if (a.len > 0) a[0] else Dynamic.initInt(0)); } }.f } };
    if (std.mem.eql(u8, attr, "getsizeof")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initInt(getsizeof(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "getrefcount")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initInt(getrefcount(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "intern")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return intern(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "getrecursionlimit")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getrecursionlimit()); } }.f } };
    if (std.mem.eql(u8, attr, "setrecursionlimit")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; setrecursionlimit(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "exc_info")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return exc_info(); } }.f } };
    if (std.mem.eql(u8, attr, "settrace")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { settrace(if (a.len > 0) a[0] else Dynamic.initNone()); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "gettrace")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return gettrace(); } }.f } };
    return Dynamic.initNone();
}

var cached_init: bool = false;
pub var modules: Dynamic = Dynamic.initNone();
pub var argv: Dynamic = Dynamic.initNone();
pub var path: Dynamic = Dynamic.initNone();

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void { ensureCached(); }
