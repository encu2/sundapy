const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const S_IFMT: i64 = 0o170000;
pub const S_IFSOCK: i64 = 0o140000;
pub const S_IFLNK: i64 = 0o120000;
pub const S_IFREG: i64 = 0o100000;
pub const S_IFBLK: i64 = 0o060000;
pub const S_IFDIR: i64 = 0o040000;
pub const S_IFCHR: i64 = 0o020000;
pub const S_IFIFO: i64 = 0o010000;

pub const S_ISUID: i64 = 0o4000;
pub const S_ISGID: i64 = 0o2000;
pub const S_ENFMT: i64 = S_ISGID;
pub const S_ISVTX: i64 = 0o1000;

pub const S_IREAD: i64 = 0o0400;
pub const S_IWRITE: i64 = 0o0200;
pub const S_IEXEC: i64 = 0o0100;

pub const S_IRWXU: i64 = 0o0700;
pub const S_IRUSR: i64 = 0o0400;
pub const S_IWUSR: i64 = 0o0200;
pub const S_IXUSR: i64 = 0o0100;

pub const S_IRWXG: i64 = 0o0070;
pub const S_IRGRP: i64 = 0o0040;
pub const S_IWGRP: i64 = 0o0020;
pub const S_IXGRP: i64 = 0o0010;

pub const S_IRWXO: i64 = 0o0007;
pub const S_IROTH: i64 = 0o0004;
pub const S_IWOTH: i64 = 0o0002;
pub const S_IXOTH: i64 = 0o0001;

pub const ST_MODE: usize = 0;
pub const ST_INO: usize = 1;
pub const ST_DEV: usize = 2;
pub const ST_NLINK: usize = 3;
pub const ST_UID: usize = 4;
pub const ST_GID: usize = 5;
pub const ST_SIZE: usize = 6;
pub const ST_ATIME: usize = 7;
pub const ST_MTIME: usize = 8;
pub const ST_CTIME: usize = 9;

fn getMode(mode_arg: anytype) i64 {
    const d = Dynamic.fromAny(mode_arg);
    return switch (d.value) {
        .i64_type => |v| v,
        .i32_type => |v| v,
        .i16_type => |v| v,
        .i8_type => |v| v,
        .u32_type => |v| v,
        .u16_type => |v| v,
        .u8_type => |v| v,
        .u64_type => |v| if (v <= std.math.maxInt(i64)) @intCast(v) else 0,
        .bool_type => |v| @intFromBool(v),
        else => 0,
    };
}

pub fn S_ISDIR(mode: anytype) bool { return (getMode(mode) & S_IFMT) == S_IFDIR; }
pub fn S_ISCHR(mode: anytype) bool { return (getMode(mode) & S_IFMT) == S_IFCHR; }
pub fn S_ISBLK(mode: anytype) bool { return (getMode(mode) & S_IFMT) == S_IFBLK; }
pub fn S_ISREG(mode: anytype) bool { return (getMode(mode) & S_IFMT) == S_IFREG; }
pub fn S_ISFIFO(mode: anytype) bool { return (getMode(mode) & S_IFMT) == S_IFIFO; }
pub fn S_ISLNK(mode: anytype) bool { return (getMode(mode) & S_IFMT) == S_IFLNK; }
pub fn S_ISSOCK(mode: anytype) bool { return (getMode(mode) & S_IFMT) == S_IFSOCK; }

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "S_IFMT")) return Dynamic.initInt(S_IFMT);
    if (std.mem.eql(u8, attr, "S_IFDIR")) return Dynamic.initInt(S_IFDIR);
    if (std.mem.eql(u8, attr, "S_IFCHR")) return Dynamic.initInt(S_IFCHR);
    if (std.mem.eql(u8, attr, "S_IFBLK")) return Dynamic.initInt(S_IFBLK);
    if (std.mem.eql(u8, attr, "S_IFREG")) return Dynamic.initInt(S_IFREG);
    if (std.mem.eql(u8, attr, "S_IFIFO")) return Dynamic.initInt(S_IFIFO);
    if (std.mem.eql(u8, attr, "S_IFLNK")) return Dynamic.initInt(S_IFLNK);
    if (std.mem.eql(u8, attr, "S_IFSOCK")) return Dynamic.initInt(S_IFSOCK);
    if (std.mem.eql(u8, attr, "S_ISUID")) return Dynamic.initInt(S_ISUID);
    if (std.mem.eql(u8, attr, "S_ISGID")) return Dynamic.initInt(S_ISGID);
    if (std.mem.eql(u8, attr, "S_ENFMT")) return Dynamic.initInt(S_ENFMT);
    if (std.mem.eql(u8, attr, "S_ISVTX")) return Dynamic.initInt(S_ISVTX);
    if (std.mem.eql(u8, attr, "S_IREAD")) return Dynamic.initInt(S_IREAD);
    if (std.mem.eql(u8, attr, "S_IWRITE")) return Dynamic.initInt(S_IWRITE);
    if (std.mem.eql(u8, attr, "S_IEXEC")) return Dynamic.initInt(S_IEXEC);
    if (std.mem.eql(u8, attr, "S_IRWXU")) return Dynamic.initInt(S_IRWXU);
    if (std.mem.eql(u8, attr, "S_IRUSR")) return Dynamic.initInt(S_IRUSR);
    if (std.mem.eql(u8, attr, "S_IWUSR")) return Dynamic.initInt(S_IWUSR);
    if (std.mem.eql(u8, attr, "S_IXUSR")) return Dynamic.initInt(S_IXUSR);
    if (std.mem.eql(u8, attr, "S_IRWXG")) return Dynamic.initInt(S_IRWXG);
    if (std.mem.eql(u8, attr, "S_IRGRP")) return Dynamic.initInt(S_IRGRP);
    if (std.mem.eql(u8, attr, "S_IWGRP")) return Dynamic.initInt(S_IWGRP);
    if (std.mem.eql(u8, attr, "S_IXGRP")) return Dynamic.initInt(S_IXGRP);
    if (std.mem.eql(u8, attr, "S_IRWXO")) return Dynamic.initInt(S_IRWXO);
    if (std.mem.eql(u8, attr, "S_IROTH")) return Dynamic.initInt(S_IROTH);
    if (std.mem.eql(u8, attr, "S_IWOTH")) return Dynamic.initInt(S_IWOTH);
    if (std.mem.eql(u8, attr, "S_IXOTH")) return Dynamic.initInt(S_IXOTH);
    if (std.mem.eql(u8, attr, "ST_MODE")) return Dynamic.initInt(@intCast(ST_MODE));
    if (std.mem.eql(u8, attr, "ST_INO")) return Dynamic.initInt(@intCast(ST_INO));
    if (std.mem.eql(u8, attr, "ST_DEV")) return Dynamic.initInt(@intCast(ST_DEV));
    if (std.mem.eql(u8, attr, "ST_NLINK")) return Dynamic.initInt(@intCast(ST_NLINK));
    if (std.mem.eql(u8, attr, "ST_UID")) return Dynamic.initInt(@intCast(ST_UID));
    if (std.mem.eql(u8, attr, "ST_GID")) return Dynamic.initInt(@intCast(ST_GID));
    if (std.mem.eql(u8, attr, "ST_SIZE")) return Dynamic.initInt(@intCast(ST_SIZE));
    if (std.mem.eql(u8, attr, "ST_ATIME")) return Dynamic.initInt(@intCast(ST_ATIME));
    if (std.mem.eql(u8, attr, "ST_MTIME")) return Dynamic.initInt(@intCast(ST_MTIME));
    if (std.mem.eql(u8, attr, "ST_CTIME")) return Dynamic.initInt(@intCast(ST_CTIME));
    if (std.mem.eql(u8, attr, "S_ISDIR")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initBool(S_ISDIR(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "S_ISREG")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initBool(S_ISREG(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "S_ISLNK")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initBool(S_ISLNK(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "S_ISCHR")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initBool(S_ISCHR(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "S_ISBLK")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initBool(S_ISBLK(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "S_ISFIFO")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initBool(S_ISFIFO(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "S_ISSOCK")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initBool(S_ISSOCK(a[0])); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
