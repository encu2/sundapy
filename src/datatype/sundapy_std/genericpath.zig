const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn getStatx(p: []const u8, sx: *std.os.linux.Statx) bool {
    if (p.len == 0 or std.mem.indexOfScalar(u8, p, 0) != null) return false;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (p.len >= buf.len) return false;
    @memcpy(buf[0..p.len], p);
    buf[p.len] = 0;
    const rc = std.os.linux.statx(std.os.linux.AT.FDCWD, @ptrCast(&buf), 0, @bitCast(@as(u32, 0x7ff)), sx);
    return @as(isize, @bitCast(rc)) == 0;
}

pub fn exists(path: anytype) bool {
    var sx: std.os.linux.Statx = undefined;
    return getStatx(toSlice(Dynamic.fromAny(path)), &sx);
}

pub fn isfile(path: anytype) bool {
    var sx: std.os.linux.Statx = undefined;
    if (!getStatx(toSlice(Dynamic.fromAny(path)), &sx)) return false;
    return (sx.mode & std.os.linux.S.IFMT) == std.os.linux.S.IFREG;
}

pub fn isdir(path: anytype) bool {
    var sx: std.os.linux.Statx = undefined;
    if (!getStatx(toSlice(Dynamic.fromAny(path)), &sx)) return false;
    return (sx.mode & std.os.linux.S.IFMT) == std.os.linux.S.IFDIR;
}

pub fn getsize(path: anytype) i64 {
    var sx: std.os.linux.Statx = undefined;
    if (!getStatx(toSlice(Dynamic.fromAny(path)), &sx)) return 0;
    return @intCast(@min(sx.size, @as(u64, std.math.maxInt(i64))));
}

pub fn commonprefix(m: anytype) Dynamic {
    const seq = Dynamic.fromAny(m);
    const count = seq.len();
    if (count == 0) return Dynamic.initStr("");
    const first = toSlice(seq.getItem(0));
    var prefix_len: usize = first.len;
    var i: usize = 1;
    while (i < count) : (i += 1) {
        const item = toSlice(seq.getItem(i));
        var j: usize = 0;
        while (j < prefix_len and j < item.len and first[j] == item[j]) : (j += 1) {}
        prefix_len = j;
    }
    return Dynamic.initStr(first[0..prefix_len]);
}

fn dyn_exists(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return Dynamic.initBool(exists(args[0]));
}

fn dyn_isfile(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return Dynamic.initBool(isfile(args[0]));
}

fn dyn_isdir(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return Dynamic.initBool(isdir(args[0]));
}

fn dyn_getsize(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return Dynamic.initInt(getsize(args[0]));
}

fn dyn_commonprefix(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return commonprefix(args[0]);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "exists")) return Dynamic{ .value = .{ .func_type_slice = dyn_exists } };
    if (std.mem.eql(u8, attr, "isfile")) return Dynamic{ .value = .{ .func_type_slice = dyn_isfile } };
    if (std.mem.eql(u8, attr, "isdir")) return Dynamic{ .value = .{ .func_type_slice = dyn_isdir } };
    if (std.mem.eql(u8, attr, "getsize")) return Dynamic{ .value = .{ .func_type_slice = dyn_getsize } };
    if (std.mem.eql(u8, attr, "commonprefix")) return Dynamic{ .value = .{ .func_type_slice = dyn_commonprefix } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
