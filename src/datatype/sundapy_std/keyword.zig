const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");

pub const keywords = [_][]const u8{
    "False", "None", "True", "and", "as", "assert", "async", "await",
    "break", "class", "continue", "def", "del", "elif", "else", "except",
    "finally", "for", "from", "global", "if", "import", "in", "is",
    "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "try",
    "while", "with", "yield",
};

pub const softkeywords = [_][]const u8{
    "_", "case", "match", "type",
};

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn iskeyword(s_arg: anytype) bool {
    const s = toSlice(Dynamic.fromAny(s_arg));
    for (keywords) |k| {
        if (std.mem.eql(u8, s, k)) return true;
    }
    return false;
}

pub fn issoftkeyword(s_arg: anytype) bool {
    const s = toSlice(Dynamic.fromAny(s_arg));
    for (softkeywords) |k| {
        if (std.mem.eql(u8, s, k)) return true;
    }
    return false;
}

pub fn get_kwlist() anyerror!Dynamic {
    const alloc = arena.alloc;
    var list = std.ArrayList(Dynamic).empty;
    errdefer list.deinit(alloc);
    for (keywords) |k| try list.append(alloc, Dynamic.initStr(k));
    return Dynamic.initListWith(alloc, list);
}

pub fn get_softkwlist() anyerror!Dynamic {
    const alloc = arena.alloc;
    var list = std.ArrayList(Dynamic).empty;
    errdefer list.deinit(alloc);
    for (softkeywords) |k| try list.append(alloc, Dynamic.initStr(k));
    return Dynamic.initListWith(alloc, list);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "iskeyword")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(if (a.len > 0) iskeyword(a[0]) else false); } }.f } };
    if (std.mem.eql(u8, attr, "issoftkeyword")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(if (a.len > 0) issoftkeyword(a[0]) else false); } }.f } };
    if (std.mem.eql(u8, attr, "kwlist")) return get_kwlist() catch Dynamic.initList(arena.alloc);
    if (std.mem.eql(u8, attr, "softkwlist")) return get_softkwlist() catch Dynamic.initList(arena.alloc);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
