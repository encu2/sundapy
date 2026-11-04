const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;

pub fn writeIndent(writer: anytype, indent_level: usize, indent_spaces: usize) !void {
    if (indent_spaces == 0) return;
    const total = indent_level * indent_spaces;
    for (0..total) |_| {
        try writer.writeByte(' ');
    }
}

pub fn escapeString(s: []const u8, writer: anytype) !void {
    try writer.writeByte('"');
    for (s) |c| {
        switch (c) {
            '"' => try writer.writeAll("\\\""),
            '\\' => try writer.writeAll("\\\\"),
            '\n' => try writer.writeAll("\\n"),
            '\r' => try writer.writeAll("\\r"),
            '\t' => try writer.writeAll("\\t"),
            0x08 => try writer.writeAll("\\b"),
            0x0C => try writer.writeAll("\\f"),
            else => {
                if (c < 0x20) {
                    try writer.print("\\u{x:0>4}", .{c});
                } else {
                    try writer.writeByte(c);
                }
            },
        }
    }
    try writer.writeByte('"');
}

pub fn encodeValue(val: Dynamic, writer: anytype, alloc: std.mem.Allocator, indent_level: usize, indent_spaces: usize) !void {
    switch (val.value) {
        .none_type => try writer.writeAll("null"),
        .bool_type => |b| try writer.writeAll(if (b) "true" else "false"),
        .i8_type => |v| try writer.print("{d}", .{v}),
        .i16_type => |v| try writer.print("{d}", .{v}),
        .i32_type => |v| try writer.print("{d}", .{v}),
        .i64_type => |v| try writer.print("{d}", .{v}),
        .i128_type => |v| try writer.print("{d}", .{v}),
        .u8_type => |v| try writer.print("{d}", .{v}),
        .u16_type => |v| try writer.print("{d}", .{v}),
        .u32_type => |v| try writer.print("{d}", .{v}),
        .u64_type => |v| try writer.print("{d}", .{v}),
        .u128_type => |v| try writer.print("{d}", .{v}),
        .float_type => |f| {
            if (std.math.isNan(f)) {
                try writer.writeAll("NaN");
            } else if (std.math.isInf(f)) {
                try writer.writeAll(if (f < 0) "-Infinity" else "Infinity");
            } else {
                var fbuf: [64]u8 = undefined;
                const s = std.fmt.bufPrint(&fbuf, "{d}", .{f}) catch "0.0";
                try writer.writeAll(s);
                if (std.mem.indexOfScalar(u8, s, '.') == null and std.mem.indexOfAny(u8, s, "eE") == null) {
                    try writer.writeAll(".0");
                }
            }
        },
        .str_type => |s| try escapeString(s, writer),
        .bytes_type => |b| try escapeString(b, writer),
        .list_type => |l| {
            if (l.items.items.len == 0) {
                try writer.writeAll("[]");
                return;
            }
            try writer.writeByte('[');
            if (indent_spaces > 0) try writer.writeByte('\n');
            for (l.items.items, 0..) |item, idx| {
                if (indent_spaces > 0) try writeIndent(writer, indent_level + 1, indent_spaces);
                try encodeValue(item, writer, alloc, indent_level + 1, indent_spaces);
                if (idx < l.items.items.len - 1) {
                    try writer.writeByte(',');
                }
                if (indent_spaces > 0) {
                    try writer.writeByte('\n');
                } else if (idx < l.items.items.len - 1) {
                    try writer.writeByte(' ');
                }
            }
            if (indent_spaces > 0) try writeIndent(writer, indent_level, indent_spaces);
            try writer.writeByte(']');
        },
        .tuple_type => |t| {
            if (t.items.len == 0) {
                try writer.writeAll("[]");
                return;
            }
            try writer.writeByte('[');
            if (indent_spaces > 0) try writer.writeByte('\n');
            for (t.items, 0..) |item, idx| {
                if (indent_spaces > 0) try writeIndent(writer, indent_level + 1, indent_spaces);
                try encodeValue(item, writer, alloc, indent_level + 1, indent_spaces);
                if (idx < t.items.len - 1) {
                    try writer.writeByte(',');
                }
                if (indent_spaces > 0) {
                    try writer.writeByte('\n');
                } else if (idx < t.items.len - 1) {
                    try writer.writeByte(' ');
                }
            }
            if (indent_spaces > 0) try writeIndent(writer, indent_level, indent_spaces);
            try writer.writeByte(']');
        },
        .dict_type => |d| {
            const count = d.count();
            if (count == 0) {
                try writer.writeAll("{}");
                return;
            }
            try writer.writeByte('{');
            if (indent_spaces > 0) try writer.writeByte('\n');

            var it = d.map.iterator();
            var idx: usize = 0;
            while (it.next()) |entry| : (idx += 1) {
                if (indent_spaces > 0) try writeIndent(writer, indent_level + 1, indent_spaces);
                const k_dyn = entry.value_ptr.key;
                var key_buf: [64]u8 = undefined;
                const k_str = switch (k_dyn.value) {
                    .str_type => |s| s,
                    .bytes_type => |b| b,
                    .i8_type => |v| std.fmt.bufPrint(&key_buf, "{d}", .{v}) catch "",
                    .i16_type => |v| std.fmt.bufPrint(&key_buf, "{d}", .{v}) catch "",
                    .i32_type => |v| std.fmt.bufPrint(&key_buf, "{d}", .{v}) catch "",
                    .i64_type => |v| std.fmt.bufPrint(&key_buf, "{d}", .{v}) catch "",
                    .i128_type => |v| std.fmt.bufPrint(&key_buf, "{d}", .{v}) catch "",
                    .u8_type => |v| std.fmt.bufPrint(&key_buf, "{d}", .{v}) catch "",
                    .u16_type => |v| std.fmt.bufPrint(&key_buf, "{d}", .{v}) catch "",
                    .u32_type => |v| std.fmt.bufPrint(&key_buf, "{d}", .{v}) catch "",
                    .u64_type => |v| std.fmt.bufPrint(&key_buf, "{d}", .{v}) catch "",
                    .u128_type => |v| std.fmt.bufPrint(&key_buf, "{d}", .{v}) catch "",
                    .float_type => |f| std.fmt.bufPrint(&key_buf, "{d}", .{f}) catch "",
                    .bool_type => |b| if (b) "true" else "false",
                    else => "",
                };
                try escapeString(k_str, writer);
                try writer.writeAll(": ");
                try encodeValue(entry.value_ptr.value, writer, alloc, indent_level + 1, indent_spaces);
                if (idx < count - 1) {
                    try writer.writeByte(',');
                }
                if (indent_spaces > 0) {
                    try writer.writeByte('\n');
                } else if (idx < count - 1) {
                    try writer.writeByte(' ');
                }
            }
            if (indent_spaces > 0) try writeIndent(writer, indent_level, indent_spaces);
            try writer.writeByte('}');
        },
        else => try writer.writeAll("null"),
    }
}
