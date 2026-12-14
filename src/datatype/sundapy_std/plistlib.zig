const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const FMT_XML: i64 = 1;
pub const FMT_BINARY: i64 = 2;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

const MAX_PLIST_DEPTH: usize = 256;

fn appendXmlEscaped(alloc: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    for (s) |c| {
        switch (c) {
            '&' => try out.appendSlice(alloc, "&amp;"),
            '<' => try out.appendSlice(alloc, "&lt;"),
            '>' => try out.appendSlice(alloc, "&gt;"),
            '"' => try out.appendSlice(alloc, "&quot;"),
            else => try out.append(alloc, c),
        }
    }
}

fn writeXmlVal(d: Dynamic, out: *std.ArrayList(u8), alloc: std.mem.Allocator, depth: usize) !void {
    if (depth >= MAX_PLIST_DEPTH) return error.RecursionError;
    switch (d.value) {
        .none_type => {
            try out.appendSlice(alloc, "<string></string>");
        },
        .bool_type => |b| {
            if (b) try out.appendSlice(alloc, "<true/>") else try out.appendSlice(alloc, "<false/>");
        },
        .i64_type => |i| {
            var buf: [32]u8 = undefined;
            const s = std.fmt.bufPrint(&buf, "<integer>{d}</integer>", .{i}) catch "<integer>0</integer>";
            try out.appendSlice(alloc, s);
        },
        .float_type => |f| {
            var buf: [64]u8 = undefined;
            const s = std.fmt.bufPrint(&buf, "<real>{d}</real>", .{f}) catch "<real>0.0</real>";
            try out.appendSlice(alloc, s);
        },
        .str_type => |s| {
            try out.appendSlice(alloc, "<string>");
            try appendXmlEscaped(alloc, out, s);
            try out.appendSlice(alloc, "</string>");
        },
        .bytes_type => |b| {
            try out.appendSlice(alloc, "<data>");
            const b64 = @import("base64.zig").b64encode(Dynamic{ .value = .{ .bytes_type = b } });
            try out.appendSlice(alloc, toSlice(try b64));
            try out.appendSlice(alloc, "</data>");
        },
        .list_type => |l| {
            try out.appendSlice(alloc, "<array>\n");
            for (l.items.items) |item| {
                try writeXmlVal(item, out, alloc, depth + 1);
                try out.append(alloc, '\n');
            }
            try out.appendSlice(alloc, "</array>");
        },
        .dict_type => |dt| {
            try out.appendSlice(alloc, "<dict>\n");
            var iter = dt.map.iterator();
            while (iter.next()) |entry| {
                try out.appendSlice(alloc, "<key>");
                try appendXmlEscaped(alloc, out, toSlice(entry.value_ptr.key));
                try out.appendSlice(alloc, "</key>\n");
                try writeXmlVal(entry.value_ptr.value, out, alloc, depth + 1);
                try out.append(alloc, '\n');
            }
            try out.appendSlice(alloc, "</dict>");
        },
        else => {
            try out.appendSlice(alloc, "<string></string>");
        },
    }
}

pub fn dumps(val_arg: anytype, fmt_arg: anytype) anyerror!Dynamic {
    _ = fmt_arg;
    const d = Dynamic.fromAny(val_arg);
    const alloc = std.heap.c_allocator;
    var out = std.ArrayList(u8).empty;
    defer out.deinit(alloc);

    try out.appendSlice(alloc, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
    try out.appendSlice(alloc, "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n");
    try out.appendSlice(alloc, "<plist version=\"1.0\">\n");
    try writeXmlVal(d, &out, alloc, 0);
    try out.appendSlice(alloc, "\n</plist>\n");

    return Dynamic{ .value = .{ .bytes_type = try out.toOwnedSlice(alloc) } };
}

fn containsIgnoreCase(haystack: []const u8, needle_lower: []const u8) bool {
    if (needle_lower.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle_lower.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle_lower.len], needle_lower)) return true;
    }
    return false;
}

pub fn loads(data_arg: anytype) anyerror!Dynamic {
    const data = toSlice(Dynamic.fromAny(data_arg));
    if (containsIgnoreCase(data, "<!entity")) return error.InvalidFileException;
    const alloc = std.heap.c_allocator;
    var root_dict = Dynamic.initDict(alloc);

    var idx: usize = 0;
    while (std.mem.indexOfPos(u8, data, idx, "<key>")) |k_start| {
        const k_val_start = k_start + 5;
        const k_end = std.mem.indexOfPos(u8, data, k_val_start, "</key>") orelse break;
        const cur_key = data[k_val_start..k_end];
        idx = k_end + 6;

        const next_tag_start = std.mem.indexOfPos(u8, data, idx, "<") orelse break;
        const next_tag_end = std.mem.indexOfPos(u8, data, next_tag_start, ">") orelse break;
        const tag = data[next_tag_start + 1 .. next_tag_end];
        idx = next_tag_end + 1;

        if (std.mem.eql(u8, tag, "true/")) {
            _ = try root_dict.setDynamicItem(Dynamic.initStr(cur_key), Dynamic.initBool(true));
        } else if (std.mem.eql(u8, tag, "false/")) {
            _ = try root_dict.setDynamicItem(Dynamic.initStr(cur_key), Dynamic.initBool(false));
        } else if (std.mem.eql(u8, tag, "string")) {
            const end_str = std.mem.indexOfPos(u8, data, idx, "</string>") orelse break;
            _ = try root_dict.setDynamicItem(Dynamic.initStr(cur_key), Dynamic.initStr(data[idx..end_str]));
            idx = end_str + 9;
        } else if (std.mem.eql(u8, tag, "integer")) {
            const end_str = std.mem.indexOfPos(u8, data, idx, "</integer>") orelse break;
            const i = std.fmt.parseInt(i64, data[idx..end_str], 10) catch 0;
            _ = try root_dict.setDynamicItem(Dynamic.initStr(cur_key), Dynamic.initInt(i));
            idx = end_str + 10;
        } else if (std.mem.eql(u8, tag, "real")) {
            const end_str = std.mem.indexOfPos(u8, data, idx, "</real>") orelse break;
            const f = std.fmt.parseFloat(f64, data[idx..end_str]) catch 0.0;
            _ = try root_dict.setDynamicItem(Dynamic.initStr(cur_key), Dynamic.initFloat(f));
            idx = end_str + 7;
        }
    }

    return root_dict;
}

pub fn dump(val_arg: anytype, fp_arg: anytype, fmt_arg: anytype) anyerror!void {
    const bytes = try dumps(val_arg, fmt_arg);
    var fp = Dynamic.fromAny(fp_arg);
    const alloc = std.heap.c_allocator;
    const write_fn = fp.builtin_getattr("write");
    _ = write_fn.builtin_call(alloc, &[_]Dynamic{bytes}, null) catch {};
}

pub fn load(fp_arg: anytype) anyerror!Dynamic {
    var fp = Dynamic.fromAny(fp_arg);
    const alloc = std.heap.c_allocator;
    const read_fn = fp.builtin_getattr("read");
    const data = read_fn.builtin_call(alloc, &[_]Dynamic{}, null) catch Dynamic.initNone();
    return loads(data);
}

fn dyn_dumps(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const fmt = if (args.len > 1) args[1] else Dynamic.initInt(FMT_XML);
    return dumps(args[0], fmt);
}

fn dyn_loads(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return loads(args[0]);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "dumps")) return Dynamic{ .value = .{ .func_type_slice = dyn_dumps } };
    if (std.mem.eql(u8, attr, "loads")) return Dynamic{ .value = .{ .func_type_slice = dyn_loads } };
    if (std.mem.eql(u8, attr, "FMT_XML")) return Dynamic.initInt(FMT_XML);
    if (std.mem.eql(u8, attr, "FMT_BINARY")) return Dynamic.initInt(FMT_BINARY);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
