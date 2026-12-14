const std = @import("std");
const builtin = @import("builtin");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const os = @import("os.zig");
const posixpath = @import("posixpath.zig");
const linux = std.os.linux;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn pathBuf(p: []const u8, buf: *[std.fs.max_path_bytes]u8) ?[*:0]const u8 {
    if (p.len == 0 or p.len >= buf.len or std.mem.indexOfScalar(u8, p, 0) != null) return null;
    @memcpy(buf[0..p.len], p);
    buf[p.len] = 0;
    return @ptrCast(buf);
}

pub fn copyfile(src_arg: anytype, dst_arg: anytype) anyerror!Dynamic {
    const src = toSlice(Dynamic.fromAny(src_arg));
    const dst = toSlice(Dynamic.fromAny(dst_arg));
    var sbuf: [std.fs.max_path_bytes]u8 = undefined;
    var dbuf: [std.fs.max_path_bytes]u8 = undefined;
    const sz = pathBuf(src, &sbuf) orelse return error.ValueError;
    const dz = pathBuf(dst, &dbuf) orelse return error.ValueError;

    var sx1: linux.Statx = undefined;
    if (@as(isize, @bitCast(linux.statx(linux.AT.FDCWD, sz, 0, linux.STATX.BASIC_STATS, &sx1))) < 0) return error.FileNotFoundError;
    var sx2: linux.Statx = undefined;
    if (@as(isize, @bitCast(linux.statx(linux.AT.FDCWD, dz, 0, linux.STATX.BASIC_STATS, &sx2))) == 0) {
        if (sx1.dev_major == sx2.dev_major and sx1.dev_minor == sx2.dev_minor and sx1.ino == sx2.ino) return error.OSError;
    }

    const r_rc = linux.openat(linux.AT.FDCWD, sz, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(r_rc)) < 0) return error.OSError;
    const rfd: i32 = @intCast(r_rc);
    defer _ = linux.close(rfd);

    const w_rc = linux.openat(linux.AT.FDCWD, dz, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
    if (@as(isize, @bitCast(w_rc)) < 0) return error.OSError;
    const wfd: i32 = @intCast(w_rc);
    defer _ = linux.close(wfd);

    var chunk: [65536]u8 = undefined;
    while (true) {
        const n = @as(isize, @bitCast(linux.read(rfd, &chunk, chunk.len)));
        if (n < 0) { if (-n == 4) continue; return error.OSError; }
        if (n == 0) break;
        const nu: usize = @intCast(n);
        var off: usize = 0;
        while (off < nu) {
            const w = @as(isize, @bitCast(linux.write(wfd, chunk[off..nu].ptr, nu - off)));
            if (w < 0) { if (-w == 4) continue; return error.OSError; }
            off += @intCast(w);
        }
    }
    return Dynamic.initStr(dst);
}

pub fn copy(src_arg: anytype, dst_arg: anytype) anyerror!Dynamic {
    const dst = toSlice(Dynamic.fromAny(dst_arg));
    if (posixpath.isdir(Dynamic.initStr(dst))) {
        const base = posixpath.basename(Dynamic.fromAny(src_arg));
        const combined = posixpath.join2(dst, toSlice(base));
        return copyfile(src_arg, combined);
    }
    return copyfile(src_arg, dst_arg);
}

pub const copy2 = copy;

pub fn rmtree(path_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    if (p.len == 0 or std.mem.indexOfScalar(u8, p, 0) != null) return error.ValueError;
    const alloc = std.heap.c_allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var cwd = std.Io.Dir.cwd();
    cwd.deleteTree(io, p) catch return error.OSError;
}

pub fn move(src_arg: anytype, dst_arg: anytype) anyerror!Dynamic {
    try os.rename(src_arg, dst_arg);
    return Dynamic.fromAny(dst_arg);
}

fn isExecutableFile(p: []const u8) bool {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const pz = pathBuf(p, &buf) orelse return false;
    var sx: linux.Statx = undefined;
    if (@as(isize, @bitCast(linux.statx(linux.AT.FDCWD, pz, 0, linux.STATX.BASIC_STATS, &sx))) != 0) return false;
    if ((sx.mode & linux.S.IFMT) != linux.S.IFREG) return false;
    return @as(isize, @bitCast(linux.access(pz, 1))) == 0;
}

pub fn which(cmd_arg: anytype) Dynamic {
    const cmd = toSlice(Dynamic.fromAny(cmd_arg));
    if (cmd.len == 0 or std.mem.indexOfScalar(u8, cmd, 0) != null) return Dynamic.initNone();
    if (std.mem.indexOfScalar(u8, cmd, '/') != null) {
        return if (isExecutableFile(cmd)) Dynamic.initStr(cmd) else Dynamic.initNone();
    }
    const path_env_raw = std.c.getenv("PATH");
    const path_env = if (path_env_raw) |pe| std.mem.span(pe) else "/bin:/usr/bin";
    const alloc = std.heap.c_allocator;
    var it = std.mem.splitScalar(u8, path_env, ':');
    while (it.next()) |dir| {
        const d = if (dir.len == 0) "." else dir;
        if (std.mem.indexOfScalar(u8, d, 0) != null) continue;
        const candidate = std.fmt.allocPrint(alloc, "{s}/{s}", .{ d, cmd }) catch continue;
        if (isExecutableFile(candidate)) return Dynamic.initStr(candidate);
        alloc.free(candidate);
    }
    return Dynamic.initNone();
}

const Statfs64 = extern struct { f_type: isize, f_bsize: isize, f_blocks: u64, f_bfree: u64, f_bavail: u64, f_files: u64, f_ffree: u64, f_fsid: [2]i32, f_namelen: isize, f_frsize: isize, f_flags: isize, f_spare: [4]isize };
const Statfs32_64 = extern struct { f_type: u32, f_bsize: u32, f_blocks: u64 align(4), f_bfree: u64 align(4), f_bavail: u64 align(4), f_files: u64 align(4), f_ffree: u64 align(4), f_fsid: [2]i32, f_namelen: u32, f_frsize: u32, f_flags: u32, f_spare: [4]u32 };

fn clampBytes(blocks: u64, bsize: u64) i64 {
    const prod = @as(u128, blocks) * @as(u128, bsize);
    return @intCast(@min(prod, @as(u128, std.math.maxInt(i64))));
}

pub fn disk_usage(path_arg: anytype) anyerror!Dynamic {
    const p = toSlice(Dynamic.fromAny(path_arg));
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const pz = pathBuf(p, &buf) orelse return error.ValueError;
    var total_b: u64 = 0;
    var free_b: u64 = 0;
    var avail_b: u64 = 0;
    var bsize: u64 = 4096;
    if (@sizeOf(usize) == 8) {
        var st: Statfs64 = undefined;
        while (true) {
            const rc = @as(isize, @bitCast(linux.syscall2(.statfs, @intFromPtr(pz), @intFromPtr(&st))));
            if (rc < 0) { if (-rc == 4) continue; return error.OSError; }
            break;
        }
        bsize = @intCast(if (st.f_frsize > 0) st.f_frsize else if (st.f_bsize > 0) st.f_bsize else 4096);
        total_b = st.f_blocks; free_b = st.f_bfree; avail_b = st.f_bavail;
    } else {
        var st: Statfs32_64 = undefined;
        const st_sz: usize = if (builtin.cpu.arch == .arm or builtin.cpu.arch == .x86) 84 else @sizeOf(Statfs32_64);
        while (true) {
            const rc = @as(isize, @bitCast(linux.syscall3(.statfs64, @intFromPtr(pz), st_sz, @intFromPtr(&st))));
            if (rc < 0) { if (-rc == 4) continue; return error.OSError; }
            break;
        }
        bsize = if (st.f_frsize > 0) st.f_frsize else if (st.f_bsize > 0) st.f_bsize else 4096;
        total_b = st.f_blocks; free_b = st.f_bfree; avail_b = st.f_bavail;
    }
    const used_b = if (total_b >= free_b) total_b - free_b else 0;
    return Dynamic.initTuple(std.heap.c_allocator, &[_]Dynamic{
        Dynamic.initInt(clampBytes(total_b, bsize)),
        Dynamic.initInt(clampBytes(used_b, bsize)),
        Dynamic.initInt(clampBytes(avail_b, bsize)),
    });
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "copyfile")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return copyfile(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "copy")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return copy(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "copy2")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return copy2(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "rmtree")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; try rmtree(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "move")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return move(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "which")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return which(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "disk_usage")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return disk_usage(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
