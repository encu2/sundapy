const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

inline fn kwGet(kwargs: ?Dynamic, key: []const u8) ?Dynamic {
    if (kwargs) |kw| if (kw.value == .dict_type) return kw.value.dict_type.get(Dynamic.initStr(key));
    return null;
}

fn tempBase() []const u8 {
    if (std.c.getenv("TMPDIR")) |p| {
        const s = std.mem.span(p);
        if (s.len > 0) return s;
    }
    return "/tmp";
}

fn resolveDir(dir_dyn: ?Dynamic) ![]const u8 {
    const raw = if (dir_dyn) |d| (if (toSlice(d).len > 0) toSlice(d) else tempBase()) else tempBase();
    if (std.mem.indexOfScalar(u8, raw, 0) != null) return error.ValueError;
    return if (raw.len > 1 and raw[raw.len - 1] == '/') raw[0 .. raw.len - 1] else raw;
}

fn makeCand(alloc: std.mem.Allocator, dir: []const u8, pfx: []const u8, sfx: []const u8) ![:0]u8 {
    if (std.mem.indexOfScalar(u8, pfx, 0) != null or std.mem.indexOfScalar(u8, sfx, 0) != null) return error.ValueError;
    var raw: [8]u8 = undefined;
    @import("secrets.zig").getEntropy(&raw);
    const hex_bytes = std.fmt.bytesToHex(&raw, .lower);
    return std.fmt.allocPrintSentinel(alloc, "{s}/{s}{s}{s}", .{ dir, pfx, hex_bytes, sfx }, 0);
}

pub fn gettempdir() Dynamic { return Dynamic.initStr(tempBase()); }
pub fn gettempprefix() Dynamic { return Dynamic.initStr("tmp"); }

fn mkdtemp_impl(args: []const Dynamic, kwargs: ?Dynamic) !Dynamic {
    const alloc = std.heap.c_allocator;
    const sfx_d = if (args.len > 0) args[0] else kwGet(kwargs, "suffix");
    const pfx_d = if (args.len > 1) args[1] else kwGet(kwargs, "prefix");
    const sfx = if (sfx_d) |s| toSlice(s) else "";
    const pfx = if (pfx_d) |p| (if (toSlice(p).len > 0) toSlice(p) else "tmp") else "tmp";
    const dir = try resolveDir(if (args.len > 2) args[2] else kwGet(kwargs, "dir"));

    for (0..64) |_| {
        const path_z = try makeCand(alloc, dir, pfx, sfx);
        const rc = @as(isize, @bitCast(linux.mkdir(path_z.ptr, 0o700)));
        if (rc == 0) return Dynamic.initStr(path_z);
        alloc.free(path_z);
        if (-rc == 17) continue;
        return error.OSError;
    }
    return error.FileExistsError;
}

fn mktemp_impl(args: []const Dynamic, kwargs: ?Dynamic) !Dynamic {
    const alloc = std.heap.c_allocator;
    const sfx_d = if (args.len > 0) args[0] else kwGet(kwargs, "suffix");
    const pfx_d = if (args.len > 1) args[1] else kwGet(kwargs, "prefix");
    const sfx = if (sfx_d) |s| toSlice(s) else "";
    const pfx = if (pfx_d) |p| (if (toSlice(p).len > 0) toSlice(p) else "tmp") else "tmp";
    const dir = try resolveDir(if (args.len > 2) args[2] else kwGet(kwargs, "dir"));
    return Dynamic.initStr(try makeCand(alloc, dir, pfx, sfx));
}

fn openExclusiveTmp(alloc: std.mem.Allocator, dir: []const u8, pfx: []const u8, sfx: []const u8) !struct { fd: i32, path: [:0]u8 } {
    for (0..64) |_| {
        const path_z = try makeCand(alloc, dir, pfx, sfx);
        const rc = @as(isize, @bitCast(linux.openat(linux.AT.FDCWD, path_z.ptr, .{ .ACCMODE = .RDWR, .CREAT = true, .EXCL = true, .CLOEXEC = true }, 0o600)));
        if (rc >= 0) return .{ .fd = @intCast(rc), .path = path_z };
        alloc.free(path_z);
        if (-rc == 17) continue;
        return error.OSError;
    }
    return error.FileExistsError;
}

fn mkstemp_impl(args: []const Dynamic, kwargs: ?Dynamic) !Dynamic {
    const alloc = std.heap.c_allocator;
    const sfx_d = if (args.len > 0) args[0] else kwGet(kwargs, "suffix");
    const pfx_d = if (args.len > 1) args[1] else kwGet(kwargs, "prefix");
    const sfx = if (sfx_d) |s| toSlice(s) else "";
    const pfx = if (pfx_d) |p| (if (toSlice(p).len > 0) toSlice(p) else "tmp") else "tmp";
    const dir = try resolveDir(if (args.len > 2) args[2] else kwGet(kwargs, "dir"));
    const res = try openExclusiveTmp(alloc, dir, pfx, sfx);
    const items = try alloc.alloc(Dynamic, 2);
    items[0] = Dynamic.initInt(res.fd);
    items[1] = Dynamic.initStr(res.path);
    return Dynamic{ .value = .{ .tuple_type = .{ .items = items, .allocator = alloc } } };
}

fn ntf_close(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    if (a[0].value.dict_type.get(Dynamic.initStr("_fd"))) |v| {
        if (v.value == .i64_type and v.value.i64_type >= 0 and v.value.i64_type <= std.math.maxInt(i32)) {
            _ = linux.close(@intCast(v.value.i64_type));
            _ = a[0].value.dict_type.put(Dynamic.initStr("_fd"), Dynamic.initInt(-1)) catch {};
            if ((a[0].value.dict_type.get(Dynamic.initStr("_delete")) orelse Dynamic.initBool(true)).toBool()) {
                if (a[0].value.dict_type.get(Dynamic.initStr("name"))) |nd| {
                    var buf: [std.fs.max_path_bytes]u8 = undefined;
                    const s = toSlice(nd);
                    if (s.len > 0 and s.len < buf.len) {
                        @memcpy(buf[0..s.len], s);
                        buf[s.len] = 0;
                        _ = linux.unlink(@ptrCast(&buf));
                    }
                }
            }
        }
    }
    return Dynamic.initNone();
}
fn ntf_enter(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1) return error.TypeError;
    return a[0];
}
fn ntf_exit(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = try ntf_close(al, a, null);
    return Dynamic.initBool(false);
}
fn ntf_fileno(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    return a[0].value.dict_type.get(Dynamic.initStr("_fd")) orelse Dynamic.initInt(-1);
}

fn ntf_impl(kwargs: ?Dynamic) !Dynamic {
    const alloc = std.heap.c_allocator;
    const dir = try resolveDir(kwGet(kwargs, "dir"));
    const pfx = if (kwGet(kwargs, "prefix")) |p| (if (toSlice(p).len > 0) toSlice(p) else "tmp") else "tmp";
    const sfx = if (kwGet(kwargs, "suffix")) |s| toSlice(s) else "";
    const del_flag = (kwGet(kwargs, "delete") orelse Dynamic.initBool(true)).toBool();
    const res = try openExclusiveTmp(alloc, dir, pfx, sfx);
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("name"), Dynamic.initStr(res.path));
    d.setSubscript(Dynamic.initStr("_fd"), Dynamic.initInt(res.fd));
    d.setSubscript(Dynamic.initStr("_delete"), Dynamic.initBool(del_flag));
    d.setSubscript(Dynamic.initStr("fileno"), Dynamic{ .value = .{ .func_type_slice = ntf_fileno } });
    d.setSubscript(Dynamic.initStr("close"), Dynamic{ .value = .{ .func_type_slice = ntf_close } });
    d.setSubscript(Dynamic.initStr("__enter__"), Dynamic{ .value = .{ .func_type_slice = ntf_enter } });
    d.setSubscript(Dynamic.initStr("__exit__"), Dynamic{ .value = .{ .func_type_slice = ntf_exit } });
    return d;
}

pub fn NamedTemporaryFile() anyerror!Dynamic { return ntf_impl(null); }
pub const TemporaryFile = NamedTemporaryFile;

fn td_enter(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    return a[0].value.dict_type.get(Dynamic.initStr("name")) orelse a[0];
}
fn td_cleanup(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    if (a[0].value.dict_type.get(Dynamic.initStr("name"))) |n| {
        const p = toSlice(n);
        if (p.len > 0) {
            var threaded = std.Io.Threaded.init(std.heap.c_allocator, .{});
            defer threaded.deinit();
            std.Io.Dir.cwd().deleteTree(threaded.io(), p) catch {};
        }
    }
    return Dynamic.initNone();
}
fn td_exit(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = try td_cleanup(al, a, null);
    return Dynamic.initBool(false);
}

pub fn TemporaryDirectory() anyerror!Dynamic {
    const dir = try mkdtemp_impl(&.{}, null);
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("__enter__"), Dynamic{ .value = .{ .func_type_slice = td_enter } });
    d.setSubscript(Dynamic.initStr("__exit__"), Dynamic{ .value = .{ .func_type_slice = td_exit } });
    d.setSubscript(Dynamic.initStr("cleanup"), Dynamic{ .value = .{ .func_type_slice = td_cleanup } });
    d.setSubscript(Dynamic.initStr("name"), dir);
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "gettempdir")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return gettempdir(); } }.f } };
    if (std.mem.eql(u8, attr, "gettempprefix")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return gettempprefix(); } }.f } };
    if (std.mem.eql(u8, attr, "mkdtemp")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return mkdtemp_impl(a, kw); } }.f } };
    if (std.mem.eql(u8, attr, "mktemp")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return mktemp_impl(a, kw); } }.f } };
    if (std.mem.eql(u8, attr, "mkstemp")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return mkstemp_impl(a, kw); } }.f } };
    if (std.mem.eql(u8, attr, "NamedTemporaryFile")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return ntf_impl(kw); } }.f } };
    if (std.mem.eql(u8, attr, "TemporaryFile")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return ntf_impl(kw); } }.f } };
    if (std.mem.eql(u8, attr, "TemporaryDirectory")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return TemporaryDirectory(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
