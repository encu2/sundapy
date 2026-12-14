const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn isfunction(obj: anytype) bool {
    const d = Dynamic.fromAny(obj);
    return d.isFunction();
}

pub fn ismethod(obj: anytype) bool {
    const d = Dynamic.fromAny(obj);
    return d.isFunction();
}

pub fn isclass(obj: anytype) bool {
    const d = Dynamic.fromAny(obj);
    if (d.value != .dict_type) return false;
    const s = d.value.dict_type;
    return s.get(Dynamic.initStr("__name__")) != null or s.get(Dynamic.initStr("__init__")) != null or s.get(Dynamic.initStr("__class__")) != null;
}

pub fn ismodule(obj: anytype) bool {
    _ = obj;
    return false;
}

pub fn isroutine(obj: anytype) bool {
    return isfunction(obj);
}

pub fn getsource(obj: anytype) Dynamic {
    _ = obj;
    return Dynamic.initStr("# Native AOT compiled function\n");
}

pub fn signature(obj: anytype) Dynamic {
    _ = obj;
    return Dynamic.initStr("(*args, **kwargs)");
}

pub fn cleandoc(doc_arg: anytype) Dynamic {
    const raw = toSlice(Dynamic.fromAny(doc_arg));
    const alloc = std.heap.c_allocator;
    if (raw.len == 0) return Dynamic.initStr("");

    var lines = std.ArrayList([]const u8).empty;
    var line_it = std.mem.splitScalar(u8, raw, '\n');
    while (line_it.next()) |line| {
        lines.append(alloc, line) catch {};
    }
    if (lines.items.len == 0) return Dynamic.initStr("");

    var min_indent: usize = std.math.maxInt(usize);
    if (lines.items.len > 1) {
        for (lines.items[1..]) |line| {
            const trimmed = std.mem.trimStart(u8, line, " \t");
            if (trimmed.len > 0) {
                const indent = line.len - trimmed.len;
                if (indent < min_indent) min_indent = indent;
            }
        }
    }
    if (min_indent == std.math.maxInt(usize)) min_indent = 0;

    var cleaned = std.ArrayList([]const u8).empty;
    const first_trimmed = std.mem.trimStart(u8, lines.items[0], " \t");
    cleaned.append(alloc, first_trimmed) catch {};

    if (lines.items.len > 1) {
        for (lines.items[1..]) |line| {
            if (line.len >= min_indent) {
                cleaned.append(alloc, line[min_indent..]) catch {};
            } else {
                cleaned.append(alloc, std.mem.trimStart(u8, line, " \t")) catch {};
            }
        }
    }

    var start_idx: usize = 0;
    while (start_idx < cleaned.items.len and std.mem.trim(u8, cleaned.items[start_idx], " \t\r").len == 0) : (start_idx += 1) {}
    var end_idx: usize = cleaned.items.len;
    while (end_idx > start_idx and std.mem.trim(u8, cleaned.items[end_idx - 1], " \t\r").len == 0) : (end_idx -= 1) {}

    var buf = std.ArrayList(u8).empty;
    for (cleaned.items[start_idx..end_idx], 0..) |line, i| {
        if (i > 0) buf.append(alloc, '\n') catch {};
        buf.appendSlice(alloc, line) catch {};
    }
    return Dynamic.initStr(buf.toOwnedSlice(alloc) catch "");
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "isfunction")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initBool(isfunction(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "ismethod")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initBool(ismethod(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "isclass")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initBool(isclass(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "isroutine")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initBool(isroutine(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "getsource")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return getsource(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "signature")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return signature(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "cleandoc")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return cleandoc(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
