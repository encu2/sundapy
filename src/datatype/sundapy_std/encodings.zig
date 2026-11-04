const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn normalize_encoding(encoding_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(encoding_arg));
    const alloc = std.heap.c_allocator;
    var res = std.ArrayList(u8).empty;
    res.ensureTotalCapacity(alloc, s.len) catch unreachable;
    var need_sep = false;
    for (s) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '.') {
            if (need_sep and res.items.len > 0) {
                res.append(alloc, '_') catch unreachable;
            }
            res.append(alloc, std.ascii.toLower(c)) catch unreachable;
            need_sep = false;
        } else {
            need_sep = true;
        }
    }
    return Dynamic.initStr(res.toOwnedSlice(alloc) catch unreachable);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "normalize_encoding")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return normalize_encoding(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
