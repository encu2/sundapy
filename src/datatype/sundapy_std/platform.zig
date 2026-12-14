const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

const UNAME_FIELDS = [6][]const u8{
    "system", "node", "release", "version", "machine", "processor",
};

inline fn kwGet(kwargs: ?Dynamic, key: []const u8) ?Dynamic {
    if (kwargs) |kw| {
        if (kw.value == .dict_type) return kw.value.dict_type.get(Dynamic.initStr(key));
    }
    return null;
}

inline fn asI64(d: Dynamic) !i64 {
    return switch (d.value) {
        .i64_type => |v| v, .i32_type => |v| v, .i16_type => |v| v, .i8_type => |v| v,
        .u64_type => |v| if (v <= std.math.maxInt(i64)) @intCast(v) else error.Overflow,
        .u32_type => |v| v, .u16_type => |v| v, .u8_type => |v| v,
        .bool_type => |v| if (v) 1 else 0,
        else => error.TypeError,
    };
}

inline fn putRaw(d: Dynamic, key: []const u8, val: Dynamic) void {
    d.value.dict_type.put(Dynamic.initStr(key), val) catch {};
}

const UnameData = struct {
    sysname: []const u8,
    nodename: []const u8,
    release: []const u8,
    version: []const u8,
    machine: []const u8,
};

fn fetchUname(uts: *linux.utsname) UnameData {
    const mach_fb: []const u8 = comptime switch (@import("builtin").cpu.arch) {
        .aarch64 => "aarch64",
        .arm => "armv7l",
        .riscv64 => "riscv64",
        .x86 => "i686",
        else => "x86_64",
    };
    const rc = linux.uname(uts);
    if (@as(isize, @bitCast(rc)) < 0) {
        return .{ .sysname = "Linux", .nodename = "localhost", .release = "6.0.0", .version = "#1 SMP", .machine = mach_fb };
    }
    return .{
        .sysname = std.mem.sliceTo(&uts.sysname, 0),
        .nodename = std.mem.sliceTo(&uts.nodename, 0),
        .release = std.mem.sliceTo(&uts.release, 0),
        .version = std.mem.sliceTo(&uts.version, 0),
        .machine = std.mem.sliceTo(&uts.machine, 0),
    };
}

fn un_len(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initInt(6);
}

fn un_getitem(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .dict_type) return error.TypeError;
    const d = args[0].value.dict_type;
    if (args[1].value == .str_type) return d.get(args[1]) orelse error.KeyError;
    var idx = try asI64(args[1]);
    if (idx < 0) idx += 6;
    if (idx < 0 or idx >= 6) return error.IndexError;
    return d.get(Dynamic.initStr(UNAME_FIELDS[@intCast(idx)])) orelse Dynamic.initNone();
}

fn fn_uname(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var uts: linux.utsname = undefined;
    const u = fetchUname(&uts);
    const mach = try alloc.dupe(u8, u.machine);

    const d = Dynamic.initDict(alloc);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "system", Dynamic.initStr(try alloc.dupe(u8, u.sysname)));
    putRaw(d, "node", Dynamic.initStr(try alloc.dupe(u8, u.nodename)));
    putRaw(d, "release", Dynamic.initStr(try alloc.dupe(u8, u.release)));
    putRaw(d, "version", Dynamic.initStr(try alloc.dupe(u8, u.version)));
    putRaw(d, "machine", Dynamic.initStr(mach));
    putRaw(d, "processor", Dynamic.initStr(mach));
    putRaw(d, "__len__", Dynamic{ .value = .{ .func_type_slice = un_len } });
    putRaw(d, "__getitem__", Dynamic{ .value = .{ .func_type_slice = un_getitem } });
    return d;
}

fn fn_system(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var uts: linux.utsname = undefined;
    return Dynamic.initStr(try alloc.dupe(u8, fetchUname(&uts).sysname));
}

fn fn_node(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var uts: linux.utsname = undefined;
    return Dynamic.initStr(try alloc.dupe(u8, fetchUname(&uts).nodename));
}

fn fn_release(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var uts: linux.utsname = undefined;
    return Dynamic.initStr(try alloc.dupe(u8, fetchUname(&uts).release));
}

fn fn_version(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var uts: linux.utsname = undefined;
    return Dynamic.initStr(try alloc.dupe(u8, fetchUname(&uts).version));
}

fn fn_machine(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var uts: linux.utsname = undefined;
    return Dynamic.initStr(try alloc.dupe(u8, fetchUname(&uts).machine));
}

fn fn_processor(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var uts: linux.utsname = undefined;
    return Dynamic.initStr(try alloc.dupe(u8, fetchUname(&uts).machine));
}

fn fn_platform(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const terse_d = if (args.len > 1) args[1] else kwGet(kwargs, "terse") orelse Dynamic.initBool(false);
    var uts: linux.utsname = undefined;
    const u = fetchUname(&uts);
    if (terse_d.toBool()) {
        return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{s}-{s}", .{ u.sysname, u.release }));
    }
    return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{s}-{s}-{s}", .{ u.sysname, u.release, u.machine }));
}

fn fn_architecture(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const bits = if (@sizeOf(usize) == 8) "64bit" else "32bit";
    const items = [_]Dynamic{ Dynamic.initStr(bits), Dynamic.initStr("ELF") };
    return Dynamic.initTuple(alloc, &items);
}

fn fn_python_version(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initStr("3.14.0");
}

fn fn_python_version_tuple(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const items = [_]Dynamic{ Dynamic.initStr("3"), Dynamic.initStr("14"), Dynamic.initStr("0") };
    return Dynamic.initTuple(alloc, &items);
}

fn fn_python_implementation(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initStr("SundaPy");
}

fn fn_python_compiler(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initStr("Zig LLVM");
}

fn readOsReleaseFile(alloc: std.mem.Allocator) ![]u8 {
    const paths = [_][*:0]const u8{ "/etc/os-release", "/usr/lib/os-release" };
    const max_bytes: usize = 1024 * 1024;
    for (paths) |p| {
        const rc = linux.openat(linux.AT.FDCWD, p, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        if (@as(isize, @bitCast(rc)) >= 0) {
            const fd: i32 = @intCast(rc);
            defer _ = linux.close(fd);
            var buf = std.ArrayList(u8).empty;
            errdefer buf.deinit(alloc);
            var chunk: [4096]u8 = undefined;
            while (buf.items.len < max_bytes) {
                const r = linux.read(fd, &chunk, @min(chunk.len, max_bytes - buf.items.len));
                const n = @as(isize, @bitCast(r));
                if (n < 0) {
                    if (linux.errno(r) == .INTR) continue;
                    break;
                }
                if (n == 0) break;
                try buf.appendSlice(alloc, chunk[0..@intCast(n)]);
            }
            return buf.toOwnedSlice(alloc);
        }
    }
    return error.OSError;
}

fn unquoteVal(alloc: std.mem.Allocator, raw: []const u8) ![]u8 {
    var s = std.mem.trim(u8, raw, " \t\r");
    if (s.len >= 2 and ((s[0] == '"' and s[s.len - 1] == '"') or (s[0] == '\'' and s[s.len - 1] == '\''))) {
        s = s[1 .. s.len - 1];
    }
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(alloc);
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\\' and i + 1 < s.len) {
            i += 1;
        }
        try out.append(alloc, s[i]);
    }
    return out.toOwnedSlice(alloc);
}

fn fn_freedesktop_os_release(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const content = try readOsReleaseFile(alloc);
    defer alloc.free(content);

    const d = Dynamic.initDict(alloc);
    putRaw(d, "ID", Dynamic.initStr("linux"));

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (std.mem.indexOfScalar(u8, line, '=')) |eq| {
            const key = std.mem.trim(u8, line[0..eq], " \t");
            if (key.len == 0) continue;
            const val = try unquoteVal(alloc, line[eq + 1 ..]);
            errdefer alloc.free(val);
            putRaw(d, try alloc.dupe(u8, key), Dynamic.initStr(val));
        }
    }
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "uname")) return Dynamic{ .value = .{ .func_type_slice = fn_uname } };
    if (std.mem.eql(u8, attr, "system")) return Dynamic{ .value = .{ .func_type_slice = fn_system } };
    if (std.mem.eql(u8, attr, "node")) return Dynamic{ .value = .{ .func_type_slice = fn_node } };
    if (std.mem.eql(u8, attr, "release")) return Dynamic{ .value = .{ .func_type_slice = fn_release } };
    if (std.mem.eql(u8, attr, "version")) return Dynamic{ .value = .{ .func_type_slice = fn_version } };
    if (std.mem.eql(u8, attr, "machine")) return Dynamic{ .value = .{ .func_type_slice = fn_machine } };
    if (std.mem.eql(u8, attr, "processor")) return Dynamic{ .value = .{ .func_type_slice = fn_processor } };
    if (std.mem.eql(u8, attr, "platform")) return Dynamic{ .value = .{ .func_type_slice = fn_platform } };
    if (std.mem.eql(u8, attr, "architecture")) return Dynamic{ .value = .{ .func_type_slice = fn_architecture } };
    if (std.mem.eql(u8, attr, "python_version")) return Dynamic{ .value = .{ .func_type_slice = fn_python_version } };
    if (std.mem.eql(u8, attr, "python_version_tuple")) return Dynamic{ .value = .{ .func_type_slice = fn_python_version_tuple } };
    if (std.mem.eql(u8, attr, "python_implementation")) return Dynamic{ .value = .{ .func_type_slice = fn_python_implementation } };
    if (std.mem.eql(u8, attr, "python_compiler")) return Dynamic{ .value = .{ .func_type_slice = fn_python_compiler } };
    if (std.mem.eql(u8, attr, "freedesktop_os_release")) return Dynamic{ .value = .{ .func_type_slice = fn_freedesktop_os_release } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
