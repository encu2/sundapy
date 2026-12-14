const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const genericpath = @import("genericpath.zig");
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

fn readFull(fd: i32, buf: []u8) !usize {
    var got: usize = 0;
    while (got < buf.len) {
        const n = @as(isize, @bitCast(linux.read(fd, buf[got..].ptr, buf.len - got)));
        if (n < 0) { if (-n == 4) continue; return error.OSError; }
        if (n == 0) break;
        got += @intCast(n);
    }
    return got;
}

pub fn cmp(f1_arg: anytype, f2_arg: anytype, shallow_arg: anytype) bool {
    const f1 = toSlice(Dynamic.fromAny(f1_arg));
    const f2 = toSlice(Dynamic.fromAny(f2_arg));
    _ = shallow_arg;
    var b1_p: [std.fs.max_path_bytes]u8 = undefined;
    var b2_p: [std.fs.max_path_bytes]u8 = undefined;
    const z1 = pathBuf(f1, &b1_p) orelse return false;
    const z2 = pathBuf(f2, &b2_p) orelse return false;

    var sx1: linux.Statx = undefined;
    var sx2: linux.Statx = undefined;
    if (@as(isize, @bitCast(linux.statx(linux.AT.FDCWD, z1, 0, linux.STATX.BASIC_STATS, &sx1))) < 0) return false;
    if (@as(isize, @bitCast(linux.statx(linux.AT.FDCWD, z2, 0, linux.STATX.BASIC_STATS, &sx2))) < 0) return false;
    if ((sx1.mode & linux.S.IFMT) != linux.S.IFREG or (sx2.mode & linux.S.IFMT) != linux.S.IFREG) return false;
    if (sx1.size != sx2.size) return false;
    if (sx1.dev_major == sx2.dev_major and sx1.dev_minor == sx2.dev_minor and sx1.ino == sx2.ino) return true;
    if (sx1.size == 0) return true;

    const r1 = linux.openat(linux.AT.FDCWD, z1, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(r1)) < 0) return false;
    const fd1: i32 = @intCast(r1);
    defer _ = linux.close(fd1);

    const r2 = linux.openat(linux.AT.FDCWD, z2, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(r2)) < 0) return false;
    const fd2: i32 = @intCast(r2);
    defer _ = linux.close(fd2);

    var c1: [65536]u8 = undefined;
    var c2: [65536]u8 = undefined;
    while (true) {
        const n1 = readFull(fd1, &c1) catch return false;
        const n2 = readFull(fd2, &c2) catch return false;
        if (n1 != n2 or !std.mem.eql(u8, c1[0..n1], c2[0..n2])) return false;
        if (n1 == 0) return true;
    }
}

pub fn cmpfiles(a_arg: anytype, b_arg: anytype, common_arg: anytype, shallow_arg: anytype) Dynamic {
    const a = toSlice(Dynamic.fromAny(a_arg));
    const b = toSlice(Dynamic.fromAny(b_arg));
    const common = Dynamic.fromAny(common_arg);
    const alloc = std.heap.c_allocator;

    var match_list = std.ArrayList(Dynamic).empty;
    var mismatch_list = std.ArrayList(Dynamic).empty;
    var errors_list = std.ArrayList(Dynamic).empty;

    const count = common.len();
    var i: usize = 0;
    while (i < count) : (i += 1) {
        const item = common.getItem(i);
        const name = toSlice(item);
        if (std.mem.indexOfScalar(u8, name, 0) != null) {
            errors_list.append(alloc, item) catch continue;
            continue;
        }
        const p1 = std.fmt.allocPrint(alloc, "{s}/{s}", .{ a, name }) catch continue;
        defer alloc.free(p1);
        const p2 = std.fmt.allocPrint(alloc, "{s}/{s}", .{ b, name }) catch continue;
        defer alloc.free(p2);

        if (!genericpath.exists(Dynamic.initStr(p1)) or !genericpath.exists(Dynamic.initStr(p2))) {
            errors_list.append(alloc, item) catch continue;
        } else if (cmp(p1, p2, shallow_arg)) {
            match_list.append(alloc, item) catch continue;
        } else {
            mismatch_list.append(alloc, item) catch continue;
        }
    }

    return Dynamic.initTuple(alloc, &[_]Dynamic{
        Dynamic.initList(match_list),
        Dynamic.initList(mismatch_list),
        Dynamic.initList(errors_list),
    });
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "cmp")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return Dynamic.initBool(cmp(a[0], a[1], if (a.len > 2) a[2] else Dynamic.initBool(true))); } }.f } };
    if (std.mem.eql(u8, attr, "cmpfiles")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 3) return error.TypeError; return cmpfiles(a[0], a[1], a[2], if (a.len > 3) a[3] else Dynamic.initBool(true)); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
