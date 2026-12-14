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
        .i32_type => |v| v,
        .i16_type => |v| v,
        .i8_type => |v| v,
        .u32_type => |v| v,
        .u16_type => |v| v,
        .u8_type => |v| v,
        .u64_type => |v| if (v <= std.math.maxInt(i64)) @intCast(v) else std.math.maxInt(i64),
        .bool_type => |v| @intFromBool(v),
        else => 0,
    };
}

pub fn getcwd() anyerror!Dynamic {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const rc = std.os.linux.getcwd(&buf, buf.len);
    const signed_rc = @as(isize, @bitCast(rc));
    if (signed_rc > 0) {
        const slice = std.mem.sliceTo(buf[0..@intCast(signed_rc)], 0);
        const alloc = @import("datatype/arena.zig").alloc;
        return Dynamic.initStr(try alloc.dupe(u8, slice));
    }
    return Dynamic.initStr("/");
}

fn checkPathZ(p: []const u8, buf: *[std.fs.max_path_bytes]u8) anyerror![*:0]const u8 {
    if (p.len >= buf.len or std.mem.indexOfScalar(u8, p, 0) != null) return error.ValueError;
    @memcpy(buf[0..p.len], p);
    buf[p.len] = 0;
    return @ptrCast(buf);
}

pub fn chdir(path_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const z = try checkPathZ(p, &buf);
    const rc = std.os.linux.chdir(z);
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub fn listdir(path_arg: anytype) Dynamic {
    const p_raw = toSlice(Dynamic.fromAny(path_arg));
    const p = if (p_raw.len == 0) "." else p_raw;
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    if (std.mem.indexOfScalar(u8, p, 0) != null) {
        return Dynamic.initList(list);
    }

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();

    if (std.fs.path.isAbsolute(p)) {
        var dir = std.Io.Dir.openDirAbsolute(io, p, .{ .iterate = true }) catch {
            return Dynamic.initList(list);
        };
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            const duped = alloc.dupe(u8, entry.name) catch break;
            list.append(alloc, Dynamic.initStr(duped)) catch {
                alloc.free(duped);
                break;
            };
        }
        return Dynamic.initList(list);
    } else {
        var rel_dir = std.Io.Dir.cwd().openDir(io, p, .{ .iterate = true }) catch {
            return Dynamic.initList(list);
        };
        defer rel_dir.close(io);
        var it = rel_dir.iterate();
        while (it.next(io) catch null) |entry| {
            const duped = alloc.dupe(u8, entry.name) catch break;
            list.append(alloc, Dynamic.initStr(duped)) catch {
                alloc.free(duped);
                break;
            };
        }
        return Dynamic.initList(list);
    }
}

pub fn mkdir(path_arg: anytype, mode_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    const m_i64 = toI64(Dynamic.fromAny(mode_arg));
    if (m_i64 < 0 or m_i64 > std.math.maxInt(u32)) return error.ValueError;
    const m: u32 = @intCast(m_i64);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const z = try checkPathZ(p, &buf);
    const rc = std.os.linux.mkdir(z, if (m == 0) 0o777 else m);
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub fn remove(path_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const z = try checkPathZ(p, &buf);
    const rc = std.os.linux.unlink(z);
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub const unlink = remove;

pub fn rmdir(path_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const z = try checkPathZ(p, &buf);
    const rc = std.os.linux.rmdir(z);
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub fn rename(src_arg: anytype, dst_arg: anytype) anyerror!void {
    const s = toSlice(Dynamic.fromAny(src_arg));
    const d = toSlice(Dynamic.fromAny(dst_arg));
    var s_buf: [std.fs.max_path_bytes]u8 = undefined;
    var d_buf: [std.fs.max_path_bytes]u8 = undefined;
    const sz = try checkPathZ(s, &s_buf);
    const dz = try checkPathZ(d, &d_buf);
    const rc = std.os.linux.rename(sz, dz);
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub const replace = rename;

pub fn getenv(key_arg: anytype, default_arg: anytype) Dynamic {
    const key = toSlice(Dynamic.fromAny(key_arg));
    const def = Dynamic.fromAny(default_arg);
    if (key.len == 0 or key.len > 65536 or std.mem.indexOfScalar(u8, key, 0) != null) return def;
    const alloc = std.heap.c_allocator;
    var buf: [256]u8 = undefined;
    var heap_key: ?[:0]u8 = null;
    defer if (heap_key) |hk| alloc.free(hk);
    const ptr: [*:0]const u8 = if (key.len < buf.len) blk: {
        @memcpy(buf[0..key.len], key);
        buf[key.len] = 0;
        break :blk buf[0..key.len :0];
    } else blk: {
        const z = alloc.dupeSentinel(u8, key, 0) catch return def;
        heap_key = z;
        break :blk z.ptr;
    };
    if (std.c.getenv(ptr)) |val| {
        const span = std.mem.span(val);
        return Dynamic.initStr(alloc.dupe(u8, span) catch span);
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

pub fn process_cpu_count(logical_arg: anytype) i64 {
    const logical = Dynamic.fromAny(logical_arg);
    const want_logical = if (logical.isNone()) true else logical.toBool();
    if (want_logical) {
        var mask: std.os.linux.cpu_set_t = std.mem.zeroes(std.os.linux.cpu_set_t);
        const rc = std.os.linux.sched_getaffinity(0, @sizeOf(std.os.linux.cpu_set_t), &mask);
        if (rc == 0) {
            const avail = std.os.linux.CPU_COUNT(mask);
            if (avail > 0) return @intCast(avail);
        }
    }
    return cpu_count();
}

pub fn urandom(n_arg: anytype) Dynamic {
    const n_i64 = toI64(Dynamic.fromAny(n_arg));
    if (n_i64 <= 0) return Dynamic{ .value = .{ .bytes_type = "" } };
    const max_urandom: usize = 16 * 1024 * 1024;
    if (n_i64 > @as(i64, @intCast(max_urandom))) return Dynamic{ .value = .{ .bytes_type = "" } };
    const n: usize = @intCast(n_i64);
    const alloc = std.heap.c_allocator;
    const buf = alloc.alloc(u8, n) catch return Dynamic{ .value = .{ .bytes_type = "" } };
    @import("secrets.zig").getEntropy(buf);
    return Dynamic{ .value = .{ .bytes_type = buf } };
}

pub fn system(cmd_arg: anytype) i64 {
    const cmd = toSlice(Dynamic.fromAny(cmd_arg));
    if (std.mem.indexOfScalar(u8, cmd, 0) != null) return -1;
    const alloc = std.heap.c_allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    const res = std.process.run(alloc, io, .{
        .argv = &[_][]const u8{ "/bin/sh", "-c", cmd },
    }) catch return -1;
    defer alloc.free(res.stdout);
    defer alloc.free(res.stderr);
    return switch (res.term) {
        .exited => |c| @intCast(c),
        .signal => |s| -@as(i64, @intCast(@intFromEnum(s))),
        .stopped => |s| -@as(i64, @intCast(@intFromEnum(s))),
        .unknown => |u| @intCast(u),
    };
}

pub fn pipe() Dynamic { return @import("posix.zig").pipe(); }
pub const kill = @import("posix.zig").kill;
pub const sched_getaffinity = @import("posix.zig").sched_getaffinity;
pub const sched_setaffinity = @import("posix.zig").sched_setaffinity;
pub const sched_getcpu = @import("posix.zig").sched_getcpu;
pub const get_numa_node = @import("posix.zig").get_numa_node;
pub const numa_node_count = @import("posix.zig").numa_node_count;

pub fn close(fd_arg: anytype) void {
    const fd_i64 = toI64(Dynamic.fromAny(fd_arg));
    if (fd_i64 < 0 or fd_i64 > std.math.maxInt(i32)) return;
    _ = std.os.linux.close(@intCast(fd_i64));
}

pub fn read(fd_arg: anytype, n_arg: anytype) Dynamic {
    const fd_i64 = toI64(Dynamic.fromAny(fd_arg));
    const n_i64 = toI64(Dynamic.fromAny(n_arg));
    if (fd_i64 < 0 or fd_i64 > std.math.maxInt(i32) or n_i64 <= 0) {
        return Dynamic{ .value = .{ .bytes_type = "" } };
    }
    const max_read: i64 = 64 * 1024 * 1024;
    const fd: i32 = @intCast(fd_i64);
    const n: usize = @intCast(@min(n_i64, max_read));
    const alloc = std.heap.c_allocator;
    const buf = alloc.alloc(u8, n) catch return Dynamic{ .value = .{ .bytes_type = "" } };
    while (true) {
        const rc = std.os.linux.read(fd, buf.ptr, n);
        const signed_rc = @as(isize, @bitCast(rc));
        if (signed_rc < 0 and std.os.linux.errno(rc) == .INTR) continue;
        if (signed_rc > 0) {
            const read_len: usize = @intCast(signed_rc);
            if (read_len < n) {
                if (!alloc.resize(buf, read_len)) {
                    if (alloc.dupe(u8, buf[0..read_len])) |shrunk| {
                        alloc.free(buf);
                        return Dynamic{ .value = .{ .bytes_type = shrunk } };
                    } else |_| {}
                }
            }
            return Dynamic{ .value = .{ .bytes_type = buf[0..read_len] } };
        }
        alloc.free(buf);
        return Dynamic{ .value = .{ .bytes_type = "" } };
    }
}

pub fn write(fd_arg: anytype, data_arg: anytype) i64 {
    const fd_i64 = toI64(Dynamic.fromAny(fd_arg));
    if (fd_i64 < 0 or fd_i64 > std.math.maxInt(i32)) return -1;
    const fd: i32 = @intCast(fd_i64);
    const data = toSlice(Dynamic.fromAny(data_arg));
    while (true) {
        const rc = std.os.linux.write(fd, data.ptr, data.len);
        const signed_rc = @as(isize, @bitCast(rc));
        if (signed_rc < 0 and std.os.linux.errno(rc) == .INTR) continue;
        return if (signed_rc >= 0) @intCast(signed_rc) else -1;
    }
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
    if (std.mem.eql(u8, attr, "chdir")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; try chdir(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "listdir")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return listdir(if (a.len > 0) a[0] else Dynamic.initStr(".")); } }.f } };
    if (std.mem.eql(u8, attr, "mkdir")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; try mkdir(a[0], if (a.len > 1) a[1] else Dynamic.initInt(0o777)); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "remove") or std.mem.eql(u8, attr, "unlink")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; try remove(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "rmdir")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; try rmdir(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "rename") or std.mem.eql(u8, attr, "replace")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; try rename(a[0], a[1]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "getenv")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return getenv(a[0], if (a.len > 1) a[1] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "cpu_count")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(cpu_count()); } }.f } };
    if (std.mem.eql(u8, attr, "process_cpu_count")) return Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
            var logical = Dynamic.initBool(true);
            if (a.len > 0) logical = a[0];
            if (kw) |k| if (k.value == .dict_type) {
                if (k.value.dict_type.get(Dynamic.initStr("logical"))) |v| logical = v;
            };
            return Dynamic.initInt(process_cpu_count(logical));
        }
    }.f } };
    if (std.mem.eql(u8, attr, "urandom")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return urandom(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "system")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initInt(system(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "getpid")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getpid()); } }.f } };
    if (std.mem.eql(u8, attr, "getppid")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getppid()); } }.f } };
    if (std.mem.eql(u8, attr, "getuid")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getuid()); } }.f } };
    if (std.mem.eql(u8, attr, "getgid")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getgid()); } }.f } };
    if (std.mem.eql(u8, attr, "pipe")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return pipe(); } }.f } };
    if (std.mem.eql(u8, attr, "close")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; close(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "read")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return read(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "write")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return Dynamic.initInt(write(a[0], a[1])); } }.f } };
    if (std.mem.eql(u8, attr, "kill") or std.mem.eql(u8, attr, "sched_getaffinity") or std.mem.eql(u8, attr, "sched_setaffinity") or std.mem.eql(u8, attr, "sched_getcpu") or std.mem.eql(u8, attr, "get_numa_node") or std.mem.eql(u8, attr, "numa_node_count")) return @import("posix.zig").builtin_getattr(attr);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
