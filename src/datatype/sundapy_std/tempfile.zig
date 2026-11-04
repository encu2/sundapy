const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

inline fn kwGet(kwargs: ?Dynamic, key: []const u8) ?Dynamic {
    if (kwargs) |kw| {
        if (kw.value == .dict_type) return kw.value.dict_type.get(Dynamic.initStr(key));
    }
    return null;
}

pub fn gettempdir() Dynamic {
    const tmp_raw = std.c.getenv("TMPDIR");
    const tmp = if (tmp_raw) |p| std.mem.span(p) else "/tmp";
    return Dynamic.initStr(tmp);
}

pub fn gettempprefix() Dynamic {
    return Dynamic.initStr("tmp");
}

fn mkdtemp_impl(args: []const Dynamic, kwargs: ?Dynamic) Dynamic {
    const alloc = std.heap.c_allocator;
    const sfx_dyn = if (args.len > 0) args[0] else kwGet(kwargs, "suffix");
    const pfx_dyn = if (args.len > 1) args[1] else kwGet(kwargs, "prefix");
    const dir_dyn = if (args.len > 2) args[2] else kwGet(kwargs, "dir");

    const sfx = if (sfx_dyn) |s| toSlice(s) else "";
    const pfx = if (pfx_dyn) |p| (if (toSlice(p).len > 0) toSlice(p) else "tmp") else "tmp";
    const dir = if (dir_dyn) |d| (if (toSlice(d).len > 0) toSlice(d) else "/tmp") else "/tmp";

    var raw: [8]u8 = undefined;
    @import("secrets.zig").getEntropy(&raw);
    const hex_bytes = std.fmt.bytesToHex(&raw, .lower);
    const path = std.fmt.allocPrint(alloc, "{s}/{s}{s}{s}", .{ dir, pfx, hex_bytes, sfx }) catch unreachable;
    const path_z = alloc.dupeZ(u8, path) catch unreachable;
    _ = std.os.linux.mkdir(path_z.ptr, 0o700);
    return Dynamic.initStr(path_z);
}

fn mktemp_impl(args: []const Dynamic, kwargs: ?Dynamic) Dynamic {
    const alloc = std.heap.c_allocator;
    const sfx_dyn = if (args.len > 0) args[0] else kwGet(kwargs, "suffix");
    const pfx_dyn = if (args.len > 1) args[1] else kwGet(kwargs, "prefix");
    const dir_dyn = if (args.len > 2) args[2] else kwGet(kwargs, "dir");

    const sfx = if (sfx_dyn) |s| toSlice(s) else "";
    const pfx = if (pfx_dyn) |p| (if (toSlice(p).len > 0) toSlice(p) else "tmp") else "tmp";
    const dir = if (dir_dyn) |d| (if (toSlice(d).len > 0) toSlice(d) else "/tmp") else "/tmp";

    var raw: [8]u8 = undefined;
    @import("secrets.zig").getEntropy(&raw);
    const hex_bytes = std.fmt.bytesToHex(&raw, .lower);
    const path = std.fmt.allocPrint(alloc, "{s}/{s}{s}{s}", .{ dir, pfx, hex_bytes, sfx }) catch unreachable;
    const path_z = alloc.dupeZ(u8, path) catch unreachable;
    return Dynamic.initStr(path_z);
}

fn mkstemp_impl(args: []const Dynamic, kwargs: ?Dynamic) Dynamic {
    const alloc = std.heap.c_allocator;
    const sfx_dyn = if (args.len > 0) args[0] else kwGet(kwargs, "suffix");
    const pfx_dyn = if (args.len > 1) args[1] else kwGet(kwargs, "prefix");
    const dir_dyn = if (args.len > 2) args[2] else kwGet(kwargs, "dir");

    const sfx = if (sfx_dyn) |s| toSlice(s) else "";
    const pfx = if (pfx_dyn) |p| (if (toSlice(p).len > 0) toSlice(p) else "tmp") else "tmp";
    const dir = if (dir_dyn) |d| (if (toSlice(d).len > 0) toSlice(d) else "/tmp") else "/tmp";

    var raw: [8]u8 = undefined;
    @import("secrets.zig").getEntropy(&raw);
    const hex_bytes = std.fmt.bytesToHex(&raw, .lower);
    const path = std.fmt.allocPrint(alloc, "{s}/{s}{s}{s}", .{ dir, pfx, hex_bytes, sfx }) catch unreachable;
    const path_z = alloc.dupeZ(u8, path) catch unreachable;
    const fd = std.os.linux.open(path_z.ptr, .{ .ACCMODE = .RDWR, .CREAT = true, .EXCL = true }, 0o600);
    const ifd: i32 = @intCast(@as(isize, @bitCast(fd)));

    const items = alloc.alloc(Dynamic, 2) catch unreachable;
    items[0] = Dynamic.initInt(ifd);
    items[1] = Dynamic.initStr(path_z);
    return Dynamic{ .value = .{ .tuple_type = .{ .items = items, .allocator = alloc } } };
}

pub fn NamedTemporaryFile() Dynamic {
    const alloc = std.heap.c_allocator;
    var raw: [8]u8 = undefined;
    @import("secrets.zig").getEntropy(&raw);
    const hex_bytes = std.fmt.bytesToHex(&raw, .lower);
    const hex = std.fmt.allocPrint(alloc, "/tmp/tmp_{s}", .{hex_bytes}) catch unreachable;
    const hex_z = alloc.dupeZ(u8, hex) catch unreachable;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("name"), Dynamic.initStr(hex_z));
    return d;
}

pub const TemporaryFile = NamedTemporaryFile;

fn td_enter(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1) return error.TypeError;
    return a[0].value.dict_type.get(Dynamic.initStr("name")) orelse a[0];
}

fn td_exit(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1) return error.TypeError;
    if (a[0].value.dict_type.get(Dynamic.initStr("name"))) |n| {
        const p = toSlice(n);
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        if (p.len < buf.len) {
            @memcpy(buf[0..p.len], p);
            buf[p.len] = 0;
            _ = std.os.linux.rmdir(@ptrCast(&buf));
        }
    }
    return Dynamic.initBool(false);
}

pub fn TemporaryDirectory() Dynamic {
    const dir = mkdtemp_impl(&.{}, null);
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("__enter__"), Dynamic{ .value = .{ .func_type_slice = td_enter } });
    d.setSubscript(Dynamic.initStr("__exit__"), Dynamic{ .value = .{ .func_type_slice = td_exit } });
    d.setSubscript(Dynamic.initStr("name"), dir);
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "gettempdir")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return gettempdir(); } }.f } };
    if (std.mem.eql(u8, attr, "gettempprefix")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return gettempprefix(); } }.f } };
    if (std.mem.eql(u8, attr, "mkdtemp")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return mkdtemp_impl(a, kw); } }.f } };
    if (std.mem.eql(u8, attr, "mktemp")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return mktemp_impl(a, kw); } }.f } };
    if (std.mem.eql(u8, attr, "mkstemp")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return mkstemp_impl(a, kw); } }.f } };
    if (std.mem.eql(u8, attr, "NamedTemporaryFile")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return NamedTemporaryFile(); } }.f } };
    if (std.mem.eql(u8, attr, "TemporaryFile")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return TemporaryFile(); } }.f } };
    if (std.mem.eql(u8, attr, "TemporaryDirectory")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return TemporaryDirectory(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
