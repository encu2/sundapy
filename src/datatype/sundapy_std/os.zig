const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
pub const path = @import("os_path.zig");

pub const name = "posix";
pub const sep = "/";
pub const linesep = "\n";
pub const pathsep = ":";
pub const curdir = ".";
pub const pardir = "..";
pub const devnull = "/dev/null";

pub const O_RDONLY: i64 = 0;
pub const O_WRONLY: i64 = 1;
pub const O_RDWR: i64 = 2;
pub const O_CREAT: i64 = 64;
pub const O_EXCL: i64 = 128;
pub const O_TRUNC: i64 = 512;
pub const O_APPEND: i64 = 1024;

pub const F_OK: i64 = 0;
pub const X_OK: i64 = 1;
pub const W_OK: i64 = 2;
pub const R_OK: i64 = 4;

pub const SEEK_SET: i64 = 0;
pub const SEEK_CUR: i64 = 1;
pub const SEEK_END: i64 = 2;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn toI64(d: Dynamic) i64 {
    return switch (d.value) {
        .i64_type => |v| v,
        else => 0,
    };
}

pub fn getcwd() Dynamic {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const rc = std.os.linux.getcwd(&buf, buf.len);
    const signed_rc = @as(isize, @bitCast(rc));
    if (signed_rc > 0) {
        const slice = std.mem.sliceTo(buf[0..@intCast(signed_rc)], 0);
        const alloc = std.heap.c_allocator;
        return Dynamic.initStr(alloc.dupe(u8, slice) catch unreachable);
    }
    return Dynamic.initStr("/");
}

pub fn chdir(path_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (p.len >= buf.len) return error.ValueError;
    @memcpy(buf[0..p.len], p); buf[p.len] = 0;
    const rc = std.os.linux.chdir(@ptrCast(&buf));
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub fn listdir(path_arg: anytype) Dynamic {
    const p_raw = toSlice(Dynamic.fromAny(path_arg));
    const p = if (p_raw.len == 0) "." else p_raw;
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();

    if (std.fs.path.isAbsolute(p)) {
        var dir = std.Io.Dir.openDirAbsolute(io, p, .{ .iterate = true }) catch {
            return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
        };
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            list.append(alloc, Dynamic.initStr(alloc.dupe(u8, entry.name) catch unreachable)) catch unreachable;
        }
        return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
    } else {
        var rel_dir = std.Io.Dir.cwd().openDir(io, p, .{ .iterate = true }) catch {
            return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
        };
        defer rel_dir.close(io);
        var it = rel_dir.iterate();
        while (it.next(io) catch null) |entry| {
            list.append(alloc, Dynamic.initStr(alloc.dupe(u8, entry.name) catch unreachable)) catch unreachable;
        }
        return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
    }
}

pub fn mkdir(path_arg: anytype, mode_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    const m: u32 = @intCast(toI64(Dynamic.fromAny(mode_arg)));
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (p.len >= buf.len) return error.ValueError;
    @memcpy(buf[0..p.len], p); buf[p.len] = 0;
    const rc = std.os.linux.mkdir(@ptrCast(&buf), if (m == 0) 0o777 else m);
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub fn remove(path_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (p.len >= buf.len) return error.ValueError;
    @memcpy(buf[0..p.len], p); buf[p.len] = 0;
    const rc = std.os.linux.unlink(@ptrCast(&buf));
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub const unlink = remove;

pub fn rmdir(path_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (p.len >= buf.len) return error.ValueError;
    @memcpy(buf[0..p.len], p); buf[p.len] = 0;
    const rc = std.os.linux.rmdir(@ptrCast(&buf));
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub fn rename(src_arg: anytype, dst_arg: anytype) anyerror!void {
    const s = toSlice(Dynamic.fromAny(src_arg));
    const d = toSlice(Dynamic.fromAny(dst_arg));
    var s_buf: [std.fs.max_path_bytes]u8 = undefined;
    var d_buf: [std.fs.max_path_bytes]u8 = undefined;
    if (s.len >= s_buf.len or d.len >= d_buf.len) return error.ValueError;
    @memcpy(s_buf[0..s.len], s); s_buf[s.len] = 0;
    @memcpy(d_buf[0..d.len], d); d_buf[d.len] = 0;
    const rc = std.os.linux.rename(@ptrCast(&s_buf), @ptrCast(&d_buf));
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub const replace = rename;

pub fn getenv(key_arg: anytype, default_arg: anytype) Dynamic {
    const key = toSlice(Dynamic.fromAny(key_arg));
    const def = Dynamic.fromAny(default_arg);
    var buf: [256]u8 = undefined;
    if (key.len < buf.len) {
        @memcpy(buf[0..key.len], key);
        buf[key.len] = 0;
        const ptr: [*:0]const u8 = buf[0..key.len :0];
        if (std.c.getenv(ptr)) |val| {
            const alloc = std.heap.c_allocator;
            const span = std.mem.span(val);
            return Dynamic.initStr(alloc.dupe(u8, span) catch span);
        }
    }
    return def;
}

pub fn getpid() i64 { return @intCast(std.os.linux.getpid()); }
pub fn getppid() i64 { return @intCast(std.os.linux.getppid()); }
pub fn getuid() i64 { return @intCast(std.os.linux.getuid()); }
pub fn getgid() i64 { return @intCast(std.os.linux.getgid()); }

pub fn cpu_count() i64 {
    const cnt = std.Thread.getCpuCount() catch 1;
    return @intCast(cnt);
}

pub fn urandom(n_arg: anytype) Dynamic {
    const n: usize = @intCast(@max(0, toI64(Dynamic.fromAny(n_arg))));
    const alloc = std.heap.c_allocator;
    const buf = alloc.alloc(u8, n) catch unreachable;
    @import("secrets.zig").getEntropy(buf);
    return Dynamic{ .value = .{ .bytes_type = buf } };
}

pub fn system(cmd_arg: anytype) i64 {
    const cmd = toSlice(Dynamic.fromAny(cmd_arg));
    const alloc = std.heap.c_allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    const res = std.process.run(alloc, io, .{
        .argv = &[_][]const u8{ "/bin/sh", "-c", cmd },
    }) catch return -1;
    defer alloc.free(res.stdout);
    defer alloc.free(res.stderr);
    return @intCast(res.term.exited);
}

pub fn pipe() Dynamic { return @import("posix.zig").pipe(); }

pub fn close(fd_arg: anytype) void {
    const fd: i32 = @intCast(toI64(Dynamic.fromAny(fd_arg)));
    _ = std.os.linux.close(fd);
}

pub fn read(fd_arg: anytype, n_arg: anytype) Dynamic {
    const fd: i32 = @intCast(toI64(Dynamic.fromAny(fd_arg)));
    const n: usize = @intCast(@max(0, toI64(Dynamic.fromAny(n_arg))));
    const alloc = std.heap.c_allocator;
    const buf = alloc.alloc(u8, n) catch unreachable;
    const rc = std.os.linux.read(fd, buf.ptr, n);
    const signed_rc = @as(isize, @bitCast(rc));
    if (signed_rc > 0) {
        return Dynamic{ .value = .{ .bytes_type = buf[0..@intCast(signed_rc)] } };
    }
    return Dynamic{ .value = .{ .bytes_type = "" } };
}

pub fn write(fd_arg: anytype, data_arg: anytype) i64 {
    const fd: i32 = @intCast(toI64(Dynamic.fromAny(fd_arg)));
    const data = toSlice(Dynamic.fromAny(data_arg));
    const rc = std.os.linux.write(fd, data.ptr, data.len);
    const signed_rc = @as(isize, @bitCast(rc));
    return if (signed_rc >= 0) @intCast(signed_rc) else -1;
}

var path_mod_dict: ?Dynamic = null;

pub fn get_path_module() Dynamic {
    if (path_mod_dict) |d| return d;
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    const p = @import("posixpath.zig");
    d.setSubscript(Dynamic.initStr("join"), p.builtin_getattr("join"));
    d.setSubscript(Dynamic.initStr("split"), p.builtin_getattr("split"));
    d.setSubscript(Dynamic.initStr("splitext"), p.builtin_getattr("splitext"));
    d.setSubscript(Dynamic.initStr("basename"), p.builtin_getattr("basename"));
    d.setSubscript(Dynamic.initStr("dirname"), p.builtin_getattr("dirname"));
    d.setSubscript(Dynamic.initStr("exists"), p.builtin_getattr("exists"));
    d.setSubscript(Dynamic.initStr("isfile"), p.builtin_getattr("isfile"));
    d.setSubscript(Dynamic.initStr("isdir"), p.builtin_getattr("isdir"));
    d.setSubscript(Dynamic.initStr("abspath"), p.builtin_getattr("abspath"));
    d.setSubscript(Dynamic.initStr("isabs"), p.builtin_getattr("isabs"));
    d.setSubscript(Dynamic.initStr("getsize"), p.builtin_getattr("getsize"));
    d.setSubscript(Dynamic.initStr("normpath"), p.builtin_getattr("normpath"));
    d.setSubscript(Dynamic.initStr("commonprefix"), p.builtin_getattr("commonprefix"));
    d.setSubscript(Dynamic.initStr("expanduser"), p.builtin_getattr("expanduser"));
    d.setSubscript(Dynamic.initStr("sep"), Dynamic.initStr(p.sep));
    path_mod_dict = d;
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "name")) return Dynamic.initStr(name);
    if (std.mem.eql(u8, attr, "sep")) return Dynamic.initStr(sep);
    if (std.mem.eql(u8, attr, "linesep")) return Dynamic.initStr(linesep);
    if (std.mem.eql(u8, attr, "pathsep")) return Dynamic.initStr(pathsep);
    if (std.mem.eql(u8, attr, "curdir")) return Dynamic.initStr(curdir);
    if (std.mem.eql(u8, attr, "pardir")) return Dynamic.initStr(pardir);
    if (std.mem.eql(u8, attr, "devnull")) return Dynamic.initStr(devnull);
    if (std.mem.eql(u8, attr, "path")) return get_path_module();
    if (std.mem.eql(u8, attr, "getcwd")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return getcwd(); } }.f } };
    if (std.mem.eql(u8, attr, "listdir")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return listdir(if (a.len > 0) a[0] else Dynamic.initStr(".")); } }.f } };
    if (std.mem.eql(u8, attr, "getenv")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return getenv(a[0], if (a.len > 1) a[1] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "cpu_count")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(cpu_count()); } }.f } };
    if (std.mem.eql(u8, attr, "urandom")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return urandom(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "system")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(system(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "getpid")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getpid()); } }.f } };
    if (std.mem.eql(u8, attr, "pipe")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return pipe(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
