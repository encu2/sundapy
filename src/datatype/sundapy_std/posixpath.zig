const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const genericpath = @import("genericpath.zig");

pub const curdir = ".";
pub const pardir = "..";
pub const extsep = ".";
pub const sep = "/";
pub const pathsep = ":";
pub const defpath = ".:/bin:/usr/bin";
pub const altsep: ?[]const u8 = null;
pub const devnull = "/dev/null";

pub const exists = genericpath.exists;
pub const isfile = genericpath.isfile;
pub const isdir = genericpath.isdir;
pub const getsize = genericpath.getsize;
pub const commonprefix = genericpath.commonprefix;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn isabs(path: anytype) bool {
    const s = toSlice(Dynamic.fromAny(path));
    return s.len > 0 and s[0] == '/';
}

pub fn split(path: anytype) Dynamic {
    const p = toSlice(Dynamic.fromAny(path));
    const alloc = std.heap.c_allocator;
    const idx = std.mem.lastIndexOfScalar(u8, p, '/');
    if (idx) |i| {
        const head = if (i == 0) "/" else p[0..i];
        const tail = p[i + 1 ..];
        return Dynamic.initTuple(alloc, &[_]Dynamic{ Dynamic.initStr(head), Dynamic.initStr(tail) });
    }
    return Dynamic.initTuple(alloc, &[_]Dynamic{ Dynamic.initStr(""), Dynamic.initStr(p) });
}

pub fn splitext(path: anytype) Dynamic {
    const p = toSlice(Dynamic.fromAny(path));
    const alloc = std.heap.c_allocator;
    const last_slash = std.mem.lastIndexOfScalar(u8, p, '/');
    const start_idx = if (last_slash) |s| s + 1 else 0;
    const base = p[start_idx..];
    const dot_idx = std.mem.lastIndexOfScalar(u8, base, '.');
    if (dot_idx) |d| {
        if (d > 0) {
            const root = p[0 .. start_idx + d];
            const ext = p[start_idx + d ..];
            return Dynamic.initTuple(alloc, &[_]Dynamic{ Dynamic.initStr(root), Dynamic.initStr(ext) });
        }
    }
    return Dynamic.initTuple(alloc, &[_]Dynamic{ Dynamic.initStr(p), Dynamic.initStr("") });
}

pub fn basename(path: anytype) Dynamic {
    const p = toSlice(Dynamic.fromAny(path));
    const idx = std.mem.lastIndexOfScalar(u8, p, '/');
    if (idx) |i| return Dynamic.initStr(p[i + 1 ..]);
    return Dynamic.initStr(p);
}

pub fn dirname(path: anytype) Dynamic {
    const p = toSlice(Dynamic.fromAny(path));
    const idx = std.mem.lastIndexOfScalar(u8, p, '/');
    if (idx) |i| {
        if (i == 0) return Dynamic.initStr("/");
        return Dynamic.initStr(p[0..i]);
    }
    return Dynamic.initStr("");
}

pub fn join2(a: anytype, b: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const sa = toSlice(Dynamic.fromAny(a));
    const sb = toSlice(Dynamic.fromAny(b));
    if (sb.len > 0 and sb[0] == '/') return Dynamic.initStr(sb);
    if (sa.len == 0) return Dynamic.initStr(sb);
    if (sb.len == 0) return Dynamic.initStr(sa);
    const need_slash = sa[sa.len - 1] != '/';
    const joined = (if (need_slash)
        std.fmt.allocPrint(alloc, "{s}/{s}", .{ sa, sb })
    else
        std.fmt.allocPrint(alloc, "{s}{s}", .{ sa, sb })) catch return Dynamic.initStr("");
    return Dynamic.initStr(joined);
}

pub fn joinPath(parts: []const []const u8) Dynamic {
    const alloc = std.heap.c_allocator;
    var result = std.ArrayList(u8).empty;

    for (parts) |part| {
        if (part.len == 0) continue;
        if (part[0] == '/') {
            result.clearRetainingCapacity();
            result.appendSlice(alloc, part) catch {
                result.deinit(alloc);
                return Dynamic.initStr("");
            };
        } else {
            if (result.items.len > 0 and result.items[result.items.len - 1] != '/') {
                result.append(alloc, '/') catch {
                    result.deinit(alloc);
                    return Dynamic.initStr("");
                };
            }
            result.appendSlice(alloc, part) catch {
                result.deinit(alloc);
                return Dynamic.initStr("");
            };
        }
    }
    return Dynamic.initStr(result.toOwnedSlice(alloc) catch {
        result.deinit(alloc);
        return Dynamic.initStr("");
    });
}

pub fn dyn_join(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var parts = std.ArrayList([]const u8).empty;
    defer parts.deinit(alloc);
    for (args) |a| {
        if (a.value == .list_type) {
            for (a.value.list_type.items.items) |item| {
                parts.append(alloc, toSlice(item)) catch return Dynamic.initStr("");
            }
        } else if (a.value == .tuple_type) {
            for (a.value.tuple_type.items) |item| {
                parts.append(alloc, toSlice(item)) catch return Dynamic.initStr("");
            }
        } else {
            parts.append(alloc, toSlice(a)) catch return Dynamic.initStr("");
        }
    }
    return joinPath(parts.items);
}

pub fn join(args: anytype) Dynamic {
    const d = Dynamic.fromAny(args);
    const alloc = std.heap.c_allocator;
    var parts = std.ArrayList([]const u8).empty;
    defer parts.deinit(alloc);
    if (d.value == .list_type) {
        for (d.value.list_type.items.items) |item| {
            parts.append(alloc, toSlice(item)) catch return Dynamic.initStr("");
        }
    } else if (d.value == .tuple_type) {
        for (d.value.tuple_type.items) |item| {
            parts.append(alloc, toSlice(item)) catch return Dynamic.initStr("");
        }
    } else {
        parts.append(alloc, toSlice(d)) catch return Dynamic.initStr("");
    }
    return joinPath(parts.items);
}

pub fn normpath(path: anytype) Dynamic {
    const p = toSlice(Dynamic.fromAny(path));
    if (p.len == 0) return Dynamic.initStr(".");
    const alloc = std.heap.c_allocator;
    const is_absolute = p[0] == '/';
    const two_slashes = p.len >= 2 and p[0] == '/' and p[1] == '/' and (p.len == 2 or p[2] != '/');
    var segments = std.ArrayList([]const u8).empty;
    defer segments.deinit(alloc);

    var iter = std.mem.splitScalar(u8, p, '/');
    while (iter.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) {
            if (segments.items.len > 0 and !std.mem.eql(u8, segments.items[segments.items.len - 1], "..")) {
                _ = segments.pop();
            } else if (!is_absolute) {
                segments.append(alloc, seg) catch return Dynamic.initStr(p);
            }
        } else {
            segments.append(alloc, seg) catch return Dynamic.initStr(p);
        }
    }

    var res = std.ArrayList(u8).empty;
    if (two_slashes) {
        res.appendSlice(alloc, "//") catch {
            res.deinit(alloc);
            return Dynamic.initStr(p);
        };
    } else if (is_absolute) {
        res.append(alloc, '/') catch {
            res.deinit(alloc);
            return Dynamic.initStr(p);
        };
    }
    for (segments.items, 0..) |seg, i| {
        if (i > 0) res.append(alloc, '/') catch {
            res.deinit(alloc);
            return Dynamic.initStr(p);
        };
        res.appendSlice(alloc, seg) catch {
            res.deinit(alloc);
            return Dynamic.initStr(p);
        };
    }
    if (res.items.len == 0) {
        res.deinit(alloc);
        return Dynamic.initStr(if (is_absolute) "/" else ".");
    }
    return Dynamic.initStr(res.toOwnedSlice(alloc) catch {
        res.deinit(alloc);
        return Dynamic.initStr(p);
    });
}

pub fn abspath(path: anytype) Dynamic {
    const p = toSlice(Dynamic.fromAny(path));
    if (p.len > 0 and p[0] == '/') return normpath(p);
    var cwd_buf: [std.fs.max_path_bytes]u8 = undefined;
    const cwd_len = std.os.linux.getcwd(&cwd_buf, cwd_buf.len);
    const signed_len = @as(isize, @bitCast(cwd_len));
    const cwd_slice = if (signed_len > 0) std.mem.sliceTo(cwd_buf[0..@intCast(signed_len)], 0) else "/";
    const alloc = std.heap.c_allocator;
    const combined = std.fmt.allocPrint(alloc, "{s}/{s}", .{ cwd_slice, p }) catch return normpath(p);
    defer alloc.free(combined);
    return normpath(combined);
}

pub fn expanduser(path: anytype) Dynamic {
    const p = toSlice(Dynamic.fromAny(path));
    if (p.len > 0 and p[0] == '~' and (p.len == 1 or p[1] == '/')) {
        const home_raw = std.c.getenv("HOME");
        const home = if (home_raw) |h| std.mem.span(h) else "/root";
        const alloc = std.heap.c_allocator;
        const expanded = std.fmt.allocPrint(alloc, "{s}{s}", .{ home, p[1..] }) catch return Dynamic.initStr(p);
        return Dynamic.initStr(expanded);
    }
    return Dynamic.initStr(p);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "sep")) return Dynamic.initStr(sep);
    if (std.mem.eql(u8, attr, "pathsep")) return Dynamic.initStr(pathsep);
    if (std.mem.eql(u8, attr, "curdir")) return Dynamic.initStr(curdir);
    if (std.mem.eql(u8, attr, "pardir")) return Dynamic.initStr(pardir);
    if (std.mem.eql(u8, attr, "devnull")) return Dynamic.initStr(devnull);
    if (std.mem.eql(u8, attr, "isabs")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initBool(isabs(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "split")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return split(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "splitext")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return splitext(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "basename")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return basename(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "dirname")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return dirname(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "join")) return Dynamic{ .value = .{ .func_type_slice = dyn_join } };
    if (std.mem.eql(u8, attr, "normpath")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return normpath(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "abspath")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return abspath(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "expanduser")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return expanduser(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "exists")) return genericpath.builtin_getattr("exists");
    if (std.mem.eql(u8, attr, "isfile")) return genericpath.builtin_getattr("isfile");
    if (std.mem.eql(u8, attr, "isdir")) return genericpath.builtin_getattr("isdir");
    if (std.mem.eql(u8, attr, "getsize")) return genericpath.builtin_getattr("getsize");
    if (std.mem.eql(u8, attr, "commonprefix")) return genericpath.builtin_getattr("commonprefix");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
