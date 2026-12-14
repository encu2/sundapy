const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const posixpath = @import("posixpath.zig");

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn isSafeResourcePath(res: []const u8) bool {
    if (res.len == 0 or res[0] == '/') return false;
    if (std.mem.indexOfScalar(u8, res, 0) != null) return false;
    var seg_it = std.mem.splitScalar(u8, res, '/');
    while (seg_it.next()) |seg| {
        if (std.mem.eql(u8, seg, "..")) return false;
    }
    return true;
}

pub fn get_data(package_arg: anytype, resource_arg: anytype) anyerror!Dynamic {
    const pkg = toSlice(Dynamic.fromAny(package_arg));
    const res = toSlice(Dynamic.fromAny(resource_arg));
    if (std.mem.indexOfScalar(u8, pkg, 0) != null or !isSafeResourcePath(res)) return error.OSError;
    const alloc = std.heap.c_allocator;

    var full_path = std.ArrayList(u8).empty;
    defer full_path.deinit(alloc);

    if (pkg.len > 0) {
        if (!isSafeResourcePath(pkg)) return error.OSError;
        try full_path.appendSlice(alloc, pkg);
        try full_path.append(alloc, '/');
    }
    try full_path.appendSlice(alloc, res);

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var dir = std.Io.Dir.cwd();
    const content = dir.readFileAlloc(io, full_path.items, alloc, @enumFromInt(64 * 1024 * 1024)) catch return error.OSError;
    return Dynamic{ .value = .{ .bytes_type = content } };
}

pub fn walk_packages(path_arg: anytype, prefix_arg: anytype) Dynamic {
    return iter_modules(path_arg, prefix_arg);
}

pub fn iter_modules(path_arg: anytype, prefix_arg: anytype) Dynamic {
    const p_str = toSlice(Dynamic.fromAny(path_arg));
    const prefix = toSlice(Dynamic.fromAny(prefix_arg));
    const alloc = std.heap.c_allocator;

    var list = std.ArrayList(Dynamic).empty;
    const search_dir = if (p_str.len > 0) p_str else ".";

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();

    var dir = std.Io.Dir.cwd().openDir(io, search_dir, .{ .iterate = true }) catch {
        return Dynamic.initList(list);
    };
    defer dir.close(io);

    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.name.len > 0 and entry.name[0] == '.') continue;
        var name_buf = std.ArrayList(u8).empty;
        defer name_buf.deinit(alloc);

        if (prefix.len > 0) name_buf.appendSlice(alloc, prefix) catch continue;

        if (entry.kind == .directory) {
            name_buf.appendSlice(alloc, entry.name) catch continue;
            const tup = Dynamic.initTuple(alloc, &[_]Dynamic{
                Dynamic.initNone(),
                Dynamic.initStr(alloc.dupe(u8, name_buf.items) catch ""),
                Dynamic.initBool(true),
            });
            list.append(alloc, tup) catch continue;
        } else if (std.mem.endsWith(u8, entry.name, ".py")) {
            const base = entry.name[0 .. entry.name.len - 3];
            name_buf.appendSlice(alloc, base) catch continue;
            const tup = Dynamic.initTuple(alloc, &[_]Dynamic{
                Dynamic.initNone(),
                Dynamic.initStr(alloc.dupe(u8, name_buf.items) catch ""),
                Dynamic.initBool(false),
            });
            list.append(alloc, tup) catch continue;
        }
    }
    return Dynamic.initList(list);
}

pub fn extend_path(path_arg: anytype, name_arg: anytype) Dynamic {
    _ = name_arg;
    return Dynamic.fromAny(path_arg);
}

pub fn read_code(stream_arg: anytype) Dynamic {
    _ = stream_arg;
    return Dynamic.initNone();
}

pub fn get_loader(name_arg: anytype) Dynamic {
    _ = name_arg;
    return Dynamic.initNone();
}

pub fn find_loader(name_arg: anytype) Dynamic {
    _ = name_arg;
    return Dynamic.initNone();
}

fn dyn_get_data(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    if (args.len < 2) return error.TypeError;
    return get_data(args[0], args[1]);
}

fn dyn_iter_modules(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    const p = if (args.len > 0) args[0] else Dynamic.initStr("");
    const pref = if (args.len > 1) args[1] else Dynamic.initStr("");
    return iter_modules(p, pref);
}

fn dyn_walk_packages(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    const p = if (args.len > 0) args[0] else Dynamic.initStr("");
    const pref = if (args.len > 1) args[1] else Dynamic.initStr("");
    return walk_packages(p, pref);
}

fn dyn_extend_path(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    if (args.len == 0) return Dynamic.initNone();
    const name = if (args.len > 1) args[1] else Dynamic.initStr("");
    return extend_path(args[0], name);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "get_data")) return Dynamic{ .value = .{ .func_type_slice = dyn_get_data } };
    if (std.mem.eql(u8, attr, "iter_modules")) return Dynamic{ .value = .{ .func_type_slice = dyn_iter_modules } };
    if (std.mem.eql(u8, attr, "walk_packages")) return Dynamic{ .value = .{ .func_type_slice = dyn_walk_packages } };
    if (std.mem.eql(u8, attr, "extend_path")) return Dynamic{ .value = .{ .func_type_slice = dyn_extend_path } };
    if (std.mem.eql(u8, attr, "read_code")) return @import("datatype/dynamic.zig").toDynamicFunc(read_code);
    if (std.mem.eql(u8, attr, "get_loader")) return @import("datatype/dynamic.zig").toDynamicFunc(get_loader);
    if (std.mem.eql(u8, attr, "find_loader")) return @import("datatype/dynamic.zig").toDynamicFunc(find_loader);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
