const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const genericpath = @import("genericpath.zig");

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn cmp(f1_arg: anytype, f2_arg: anytype, shallow_arg: anytype) bool {
    const f1 = toSlice(Dynamic.fromAny(f1_arg));
    const f2 = toSlice(Dynamic.fromAny(f2_arg));
    _ = shallow_arg;
    const s1 = genericpath.getsize(Dynamic.initStr(f1));
    const s2 = genericpath.getsize(Dynamic.initStr(f2));
    if (s1 != s2) return false;

    const alloc = std.heap.c_allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var cwd = std.Io.Dir.cwd();
    const d1 = cwd.readFileAlloc(io, f1, alloc, @enumFromInt(64 * 1024 * 1024)) catch return false;
    defer alloc.free(d1);
    const d2 = cwd.readFileAlloc(io, f2, alloc, @enumFromInt(64 * 1024 * 1024)) catch return false;
    defer alloc.free(d2);
    return std.mem.eql(u8, d1, d2);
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
        const p1 = std.fmt.allocPrint(alloc, "{s}/{s}", .{ a, name }) catch continue;
        defer alloc.free(p1);
        const p2 = std.fmt.allocPrint(alloc, "{s}/{s}", .{ b, name }) catch continue;
        defer alloc.free(p2);

        if (!genericpath.exists(Dynamic.initStr(p1)) or !genericpath.exists(Dynamic.initStr(p2))) {
            errors_list.append(alloc, item) catch unreachable;
        } else if (cmp(p1, p2, shallow_arg)) {
            match_list.append(alloc, item) catch unreachable;
        } else {
            mismatch_list.append(alloc, item) catch unreachable;
        }
    }

    return Dynamic.initTuple(alloc, &[_]Dynamic{
        Dynamic{ .value = .{ .list_type = .{ .items = match_list } } },
        Dynamic{ .value = .{ .list_type = .{ .items = mismatch_list } } },
        Dynamic{ .value = .{ .list_type = .{ .items = errors_list } } },
    });
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "cmp")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(cmp(a[0], a[1], if (a.len > 2) a[2] else Dynamic.initBool(true))); } }.f } };
    if (std.mem.eql(u8, attr, "cmpfiles")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return cmpfiles(a[0], a[1], a[2], if (a.len > 3) a[3] else Dynamic.initBool(true)); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
