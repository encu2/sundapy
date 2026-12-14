const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const posixpath = @import("posixpath.zig");

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        .dict_type => if (d.dictGet(Dynamic.initStr("_path")) catch null) |p| toSlice(p) else "",
        else => "",
    };
}

pub const PathObj = struct {
    raw_path: []const u8,

    pub fn init(p: []const u8) PathObj {
        const alloc = std.heap.c_allocator;
        return .{ .raw_path = alloc.dupe(u8, p) catch "" };
    }

    pub fn name(self: PathObj) Dynamic { return posixpath.basename(Dynamic.initStr(self.raw_path)); }
    pub fn parent(self: PathObj) Dynamic {
        const d = posixpath.dirname(Dynamic.initStr(self.raw_path));
        return Path(d);
    }
    pub fn suffix(self: PathObj) Dynamic {
        const sp = posixpath.splitext(Dynamic.initStr(self.raw_path));
        return sp.getItem(1);
    }
    pub fn stem(self: PathObj) Dynamic {
        const n = toSlice(posixpath.basename(Dynamic.initStr(self.raw_path)));
        const d_idx = std.mem.lastIndexOfScalar(u8, n, '.');
        if (d_idx) |i| {
            if (i > 0) return Dynamic.initStr(n[0..i]);
        }
        return Dynamic.initStr(n);
    }
    pub fn exists(self: PathObj) bool { return posixpath.exists(Dynamic.initStr(self.raw_path)); }
    pub fn is_file(self: PathObj) bool { return posixpath.isfile(Dynamic.initStr(self.raw_path)); }
    pub fn is_dir(self: PathObj) bool { return posixpath.isdir(Dynamic.initStr(self.raw_path)); }

    pub fn read_text(self: PathObj) anyerror!Dynamic {
        if (std.mem.indexOfScalar(u8, self.raw_path, 0) != null) return error.ValueError;
        const alloc = std.heap.c_allocator;
        var threaded = std.Io.Threaded.init(alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        var dir = std.Io.Dir.cwd();
        const content = dir.readFileAlloc(io, self.raw_path, alloc, @enumFromInt(64 * 1024 * 1024)) catch return error.OSError;
        return Dynamic.initStr(content);
    }

    pub fn write_text(self: PathObj, data_arg: anytype) anyerror!i64 {
        if (std.mem.indexOfScalar(u8, self.raw_path, 0) != null) return error.ValueError;
        const data = toSlice(Dynamic.fromAny(data_arg));
        const alloc = std.heap.c_allocator;
        var threaded = std.Io.Threaded.init(alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        var dir = std.Io.Dir.cwd();
        dir.writeFile(io, .{ .sub_path = self.raw_path, .data = data }) catch return error.OSError;
        return @intCast(data.len);
    }

    pub fn read_bytes(self: PathObj) anyerror!Dynamic {
        if (std.mem.indexOfScalar(u8, self.raw_path, 0) != null) return error.ValueError;
        const alloc = std.heap.c_allocator;
        var threaded = std.Io.Threaded.init(alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        var dir = std.Io.Dir.cwd();
        const content = dir.readFileAlloc(io, self.raw_path, alloc, @enumFromInt(64 * 1024 * 1024)) catch return error.OSError;
        return Dynamic{ .value = .{ .bytes_type = content } };
    }

    pub fn write_bytes(self: PathObj, data_arg: anytype) anyerror!i64 {
        return self.write_text(data_arg);
    }

    pub fn resolve(self: PathObj) Dynamic {
        return Path(posixpath.abspath(Dynamic.initStr(self.raw_path)));
    }

    pub fn unlink(self: PathObj) anyerror!void {
        return @import("os.zig").unlink(Dynamic.initStr(self.raw_path));
    }

    pub fn mkdir(self: PathObj) anyerror!void {
        return @import("os.zig").mkdir(Dynamic.initStr(self.raw_path), Dynamic.initInt(0o777));
    }
};

fn pathSelf(args: []const Dynamic) PathObj {
    if (args.len > 0) return .{ .raw_path = toSlice(args[0]) };
    return .{ .raw_path = "." };
}

fn dyn_str(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initStr(pathSelf(args).raw_path);
}

fn dyn_getattr(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return Dynamic.initNone();
    const attr = toSlice(args[1]);
    const p = pathSelf(args);
    if (std.mem.eql(u8, attr, "parent")) {
        const dir = toSlice(posixpath.dirname(Dynamic.initStr(p.raw_path)));
        return Path(if (dir.len == 0) "." else dir);
    }
    return Dynamic.initNone();
}

fn dyn_truediv(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return if (args.len > 0) args[0] else Path(".");
    return Path(posixpath.join(&[_]Dynamic{ Dynamic.initStr(pathSelf(args).raw_path), Dynamic.initStr(toSlice(args[1])) }));
}

fn dyn_joinpath(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return Path(".");
    var cur = Dynamic.initStr(pathSelf(args).raw_path);
    for (args[1..]) |part| {
        cur = posixpath.join(&[_]Dynamic{ cur, Dynamic.initStr(toSlice(part)) });
    }
    return Path(cur);
}

fn dyn_exists(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(pathSelf(args).exists()); }
fn dyn_is_file(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(pathSelf(args).is_file()); }
fn dyn_is_dir(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(pathSelf(args).is_dir()); }
fn dyn_read_text(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return pathSelf(args).read_text(); }
fn dyn_read_bytes(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return pathSelf(args).read_bytes(); }
fn dyn_write_text(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    return Dynamic.initInt(try pathSelf(args).write_text(args[1]));
}
fn dyn_write_bytes(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    return Dynamic.initInt(try pathSelf(args).write_bytes(args[1]));
}
fn dyn_resolve(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return pathSelf(args).resolve(); }
fn dyn_unlink(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { try pathSelf(args).unlink(); return Dynamic.initNone(); }
fn dyn_mkdir(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { try pathSelf(args).mkdir(); return Dynamic.initNone(); }

pub fn Path(p_arg: anytype) Dynamic {
    const raw = toSlice(Dynamic.fromAny(p_arg));
    const norm = toSlice(posixpath.normpath(Dynamic.initStr(if (raw.len == 0) "." else raw)));
    const alloc = std.heap.c_allocator;
    const p = PathObj.init(norm);
    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    _ = d.dictSet(Dynamic.initStr("_path"), Dynamic.initStr(p.raw_path)) catch {};
    _ = d.dictSet(Dynamic.initStr("name"), p.name()) catch {};
    _ = d.dictSet(Dynamic.initStr("stem"), p.stem()) catch {};
    _ = d.dictSet(Dynamic.initStr("suffix"), p.suffix()) catch {};
    _ = d.dictSet(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = dyn_str } }) catch {};
    _ = d.dictSet(Dynamic.initStr("as_posix"), Dynamic{ .value = .{ .func_type_slice = dyn_str } }) catch {};
    _ = d.dictSet(Dynamic.initStr("__getattr__"), Dynamic{ .value = .{ .func_type_slice = dyn_getattr } }) catch {};
    _ = d.dictSet(Dynamic.initStr("__truediv__"), Dynamic{ .value = .{ .func_type_slice = dyn_truediv } }) catch {};
    _ = d.dictSet(Dynamic.initStr("joinpath"), Dynamic{ .value = .{ .func_type_slice = dyn_joinpath } }) catch {};
    _ = d.dictSet(Dynamic.initStr("exists"), Dynamic{ .value = .{ .func_type_slice = dyn_exists } }) catch {};
    _ = d.dictSet(Dynamic.initStr("is_file"), Dynamic{ .value = .{ .func_type_slice = dyn_is_file } }) catch {};
    _ = d.dictSet(Dynamic.initStr("is_dir"), Dynamic{ .value = .{ .func_type_slice = dyn_is_dir } }) catch {};
    _ = d.dictSet(Dynamic.initStr("read_text"), Dynamic{ .value = .{ .func_type_slice = dyn_read_text } }) catch {};
    _ = d.dictSet(Dynamic.initStr("write_text"), Dynamic{ .value = .{ .func_type_slice = dyn_write_text } }) catch {};
    _ = d.dictSet(Dynamic.initStr("read_bytes"), Dynamic{ .value = .{ .func_type_slice = dyn_read_bytes } }) catch {};
    _ = d.dictSet(Dynamic.initStr("write_bytes"), Dynamic{ .value = .{ .func_type_slice = dyn_write_bytes } }) catch {};
    _ = d.dictSet(Dynamic.initStr("resolve"), Dynamic{ .value = .{ .func_type_slice = dyn_resolve } }) catch {};
    _ = d.dictSet(Dynamic.initStr("unlink"), Dynamic{ .value = .{ .func_type_slice = dyn_unlink } }) catch {};
    _ = d.dictSet(Dynamic.initStr("mkdir"), Dynamic{ .value = .{ .func_type_slice = dyn_mkdir } }) catch {};
    return d;
}

pub const PurePath = Path;
pub const PosixPath = Path;
pub const PurePosixPath = Path;

fn dyn_Path(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return Path(".");
    var cur = Dynamic.initStr(toSlice(args[0]));
    for (args[1..]) |part| {
        cur = posixpath.join(&[_]Dynamic{ cur, Dynamic.initStr(toSlice(part)) });
    }
    return Path(cur);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Path")) return Dynamic{ .value = .{ .func_type_slice = dyn_Path } };
    if (std.mem.eql(u8, attr, "PurePath")) return Dynamic{ .value = .{ .func_type_slice = dyn_Path } };
    if (std.mem.eql(u8, attr, "PosixPath")) return Dynamic{ .value = .{ .func_type_slice = dyn_Path } };
    if (std.mem.eql(u8, attr, "PurePosixPath")) return Dynamic{ .value = .{ .func_type_slice = dyn_Path } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
