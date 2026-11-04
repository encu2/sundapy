const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;

pub const CsvWriter = struct {
    output: std.ArrayList(u8),
    delimiter: u8 = ',',
    quotechar: u8 = '"',
    lineterminator: []const u8 = "\r\n",
    quoting: i64 = 0, // 0 = QUOTE_MINIMAL, 1 = QUOTE_ALL, 2 = QUOTE_NONNUMERIC, 3 = QUOTE_NONE
    alloc: std.mem.Allocator,

    pub fn init(delimiter: u8, quotechar: u8, lineterminator: []const u8, quoting: i64, alloc: std.mem.Allocator) CsvWriter {
        return .{
            .output = std.ArrayList(u8).empty,
            .delimiter = delimiter,
            .quotechar = quotechar,
            .lineterminator = lineterminator,
            .quoting = quoting,
            .alloc = alloc,
        };
    }

    pub fn deinit(self: *CsvWriter) void {
        self.output.deinit(self.alloc);
    }

    pub fn writeField(self: *CsvWriter, field: Dynamic) !void {
        var num_buf: [64]u8 = undefined;
        const str_val: []const u8 = switch (field.value) {
            .str_type => |s| s,
            .bytes_type => |b| b,
            .i8_type => |v| std.fmt.bufPrint(&num_buf, "{d}", .{v}) catch "",
            .i16_type => |v| std.fmt.bufPrint(&num_buf, "{d}", .{v}) catch "",
            .i32_type => |v| std.fmt.bufPrint(&num_buf, "{d}", .{v}) catch "",
            .i64_type => |v| std.fmt.bufPrint(&num_buf, "{d}", .{v}) catch "",
            .float_type => |f| std.fmt.bufPrint(&num_buf, "{d}", .{f}) catch "",
            .bool_type => |b| if (b) "True" else "False",
            .none_type => "",
            else => "",
        };

        const needs_quotes = (self.quoting == 1) or
            (std.mem.indexOfScalar(u8, str_val, self.delimiter) != null) or
            (std.mem.indexOfScalar(u8, str_val, self.quotechar) != null) or
            (std.mem.indexOfScalar(u8, str_val, '\n') != null) or
            (std.mem.indexOfScalar(u8, str_val, '\r') != null);

        if (needs_quotes and self.quoting != 3) {
            try self.output.append(self.alloc, self.quotechar);
            for (str_val) |c| {
                if (c == self.quotechar) {
                    try self.output.append(self.alloc, self.quotechar);
                }
                try self.output.append(self.alloc, c);
            }
            try self.output.append(self.alloc, self.quotechar);
        } else {
            try self.output.appendSlice(self.alloc, str_val);
        }
    }

    pub fn writerow(self: *CsvWriter, row: Dynamic) !void {
        const items = switch (row.value) {
            .list_type => |l| l.items.items,
            .tuple_type => |t| t.items,
            else => return error.TypeError,
        };

        for (items, 0..) |item, idx| {
            try self.writeField(item);
            if (idx < items.len - 1) {
                try self.output.append(self.alloc, self.delimiter);
            }
        }
        try self.output.appendSlice(self.alloc, self.lineterminator);
    }

    pub fn writerows(self: *CsvWriter, rows: Dynamic) !void {
        const rows_items = switch (rows.value) {
            .list_type => |l| l.items.items,
            .tuple_type => |t| t.items,
            else => return error.TypeError,
        };
        for (rows_items) |r| {
            try self.writerow(r);
        }
    }

    pub fn getOutput(self: *CsvWriter) []const u8 {
        return self.output.items;
    }
};
