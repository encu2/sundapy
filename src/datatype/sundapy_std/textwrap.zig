const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn toI64(d: Dynamic) i64 {
    return switch (d.value) {
        .i64_type => |v| v,
        else => 70,
    };
}

pub fn wrap(text_arg: anytype, width_arg: anytype) anyerror!Dynamic {
    const text = toSlice(Dynamic.fromAny(text_arg));
    const width: usize = @intCast(@max(1, toI64(Dynamic.fromAny(width_arg))));
    const alloc = arena.alloc;
    var list = std.ArrayList(Dynamic).empty;
    errdefer list.deinit(alloc);

    var cur_line = std.ArrayList(u8).empty;
    defer cur_line.deinit(alloc);

    var tok_it = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (tok_it.next()) |word| {
        if (cur_line.items.len == 0) {
            var rem = word;
            while (rem.len > width) {
                try list.append(alloc, Dynamic.initStr(try alloc.dupe(u8, rem[0..width])));
                rem = rem[width..];
            }
            try cur_line.appendSlice(alloc, rem);
        } else if (cur_line.items.len + 1 + word.len <= width) {
            try cur_line.append(alloc, ' ');
            try cur_line.appendSlice(alloc, word);
        } else {
            try list.append(alloc, Dynamic.initStr(try alloc.dupe(u8, cur_line.items)));
            cur_line.clearRetainingCapacity();
            var rem = word;
            while (rem.len > width) {
                try list.append(alloc, Dynamic.initStr(try alloc.dupe(u8, rem[0..width])));
                rem = rem[width..];
            }
            try cur_line.appendSlice(alloc, rem);
        }
    }
    if (cur_line.items.len > 0) {
        try list.append(alloc, Dynamic.initStr(try alloc.dupe(u8, cur_line.items)));
    }
    return Dynamic.initListWith(alloc, list);
}

pub fn fill(text_arg: anytype, width_arg: anytype) anyerror!Dynamic {
    var lines = try wrap(text_arg, width_arg);
    const alloc = arena.alloc;
    defer {
        for (lines.value.list_type.items.items) |it| {
            if (it.value == .str_type) alloc.free(it.value.str_type);
        }
        lines.deinit();
    }
    var res = std.ArrayList(u8).empty;
    errdefer res.deinit(alloc);
    const n = lines.len();
    var i: usize = 0;
    while (i < n) : (i += 1) {
        if (i > 0) try res.append(alloc, '\n');
        try res.appendSlice(alloc, toSlice(lines.getItem(i)));
    }
    return Dynamic.initStr(try res.toOwnedSlice(alloc));
}

pub fn dedent(text_arg: anytype) anyerror!Dynamic {
    const text = toSlice(Dynamic.fromAny(text_arg));
    var min_indent: ?usize = null;
    var has_ws_only = false;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (line.len == 0) continue;
        var ind: usize = 0;
        while (ind < line.len and (line[ind] == ' ' or line[ind] == '\t')) ind += 1;
        if (ind == line.len) {
            has_ws_only = true;
            continue;
        }
        if (min_indent == null or ind < min_indent.?) min_indent = ind;
    }
    const cut = min_indent orelse 0;
    if (cut == 0 and !has_ws_only) return Dynamic.initStr(text);

    const alloc = arena.alloc;
    var res = std.ArrayList(u8).empty;
    errdefer res.deinit(alloc);
    try res.ensureTotalCapacity(alloc, text.len);
    var line_it = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (line_it.next()) |line| {
        if (!first) try res.append(alloc, '\n');
        first = false;
        const trimmed = std.mem.trimStart(u8, line, " \t");
        if (trimmed.len == 0) continue;
        if (line.len >= cut) {
            try res.appendSlice(alloc, line[cut..]);
        } else {
            try res.appendSlice(alloc, line);
        }
    }
    return Dynamic.initStr(try res.toOwnedSlice(alloc));
}

pub fn indent(text_arg: anytype, prefix_arg: anytype) anyerror!Dynamic {
    const text = toSlice(Dynamic.fromAny(text_arg));
    const prefix = toSlice(Dynamic.fromAny(prefix_arg));
    const alloc = arena.alloc;
    var res = std.ArrayList(u8).empty;
    errdefer res.deinit(alloc);
    var it = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (it.next()) |line| {
        if (!first) try res.append(alloc, '\n');
        first = false;
        if (std.mem.trim(u8, line, " \t\r").len > 0) try res.appendSlice(alloc, prefix);
        try res.appendSlice(alloc, line);
    }
    return Dynamic.initStr(try res.toOwnedSlice(alloc));
}

pub fn shorten(text_arg: anytype, width_arg: anytype) anyerror!Dynamic {
    const text = toSlice(Dynamic.fromAny(text_arg));
    const width: usize = @intCast(@max(3, toI64(Dynamic.fromAny(width_arg))));
    const alloc = arena.alloc;
    var collapsed = std.ArrayList(u8).empty;
    errdefer collapsed.deinit(alloc);
    var col_it = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (col_it.next()) |w| {
        if (collapsed.items.len > 0) try collapsed.append(alloc, ' ');
        try collapsed.appendSlice(alloc, w);
    }
    if (collapsed.items.len <= width) {
        return Dynamic.initStr(try collapsed.toOwnedSlice(alloc));
    }
    defer collapsed.deinit(alloc);
    const placeholder = if (width >= 6) " [...]" else "...";
    const max_content = width - placeholder.len;
    var res = std.ArrayList(u8).empty;
    errdefer res.deinit(alloc);
    var tok_it = std.mem.tokenizeScalar(u8, collapsed.items, ' ');
    while (tok_it.next()) |word| {
        const needed = if (res.items.len == 0) word.len else res.items.len + 1 + word.len;
        if (needed > max_content) break;
        if (res.items.len > 0) try res.append(alloc, ' ');
        try res.appendSlice(alloc, word);
    }
    if (res.items.len == 0) {
        return Dynamic.initStr(try alloc.dupe(u8, std.mem.trimStart(u8, placeholder, " ")));
    }
    try res.appendSlice(alloc, placeholder);
    return Dynamic.initStr(try res.toOwnedSlice(alloc));
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "wrap")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return wrap(a[0], if (a.len > 1) a[1] else Dynamic.initInt(70)); } }.f } };
    if (std.mem.eql(u8, attr, "fill")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return fill(a[0], if (a.len > 1) a[1] else Dynamic.initInt(70)); } }.f } };
    if (std.mem.eql(u8, attr, "dedent")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return dedent(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "indent")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return indent(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "shorten")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return shorten(a[0], if (a.len > 1) a[1] else Dynamic.initInt(70)); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
