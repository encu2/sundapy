const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const fnmatch = @import("fnmatch.zig");
const posixpath = @import("posixpath.zig");
const os = @import("os.zig");

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn glob(pathname_arg: anytype, recursive_arg: anytype) Dynamic {
    _ = recursive_arg;
    const pathname = toSlice(Dynamic.fromAny(pathname_arg));
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;

    const dir_part = posixpath.dirname(Dynamic.initStr(pathname));
    const base_part = posixpath.basename(Dynamic.initStr(pathname));
    const dir_str = toSlice(dir_part);
    const pat_str = toSlice(base_part);

    const actual_dir = if (dir_str.len == 0) "." else dir_str;
    const entries = os.listdir(Dynamic.initStr(actual_dir));
    const count = entries.len();
    var i: usize = 0;
    while (i < count) : (i += 1) {
        const item = entries.getItem(i);
        const name = toSlice(item);
        if (fnmatch.fnmatchcase(name, pat_str)) {
            if (dir_str.len > 0) {
                const combined = std.fmt.allocPrint(alloc, "{s}/{s}", .{ dir_str, name }) catch continue;
                list.append(alloc, Dynamic.initStr(combined)) catch unreachable;
            } else {
                list.append(alloc, Dynamic.initStr(alloc.dupe(u8, name) catch unreachable)) catch unreachable;
            }
        }
    }
    return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
}

pub const iglob = glob;

pub fn escape(pathname_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(pathname_arg));
    if (std.mem.indexOfAny(u8, s, "*?[") == null) return Dynamic.initStr(s);
    const alloc = std.heap.c_allocator;
    var res = std.ArrayList(u8).empty;
    res.ensureTotalCapacity(alloc, s.len + 8) catch unreachable;
    for (s) |c| {
        if (c == '*' or c == '?' or c == '[') {
            res.append(alloc, '[') catch unreachable;
            res.append(alloc, c) catch unreachable;
            res.append(alloc, ']') catch unreachable;
        } else {
            res.append(alloc, c) catch unreachable;
        }
    }
    return Dynamic.initStr(res.toOwnedSlice(alloc) catch unreachable);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "glob")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return glob(a[0], if (a.len > 1) a[1] else Dynamic.initBool(false)); } }.f } };
    if (std.mem.eql(u8, attr, "iglob")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return iglob(a[0], if (a.len > 1) a[1] else Dynamic.initBool(false)); } }.f } };
    if (std.mem.eql(u8, attr, "escape")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return escape(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
