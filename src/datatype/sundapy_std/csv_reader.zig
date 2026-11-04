const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;

pub const CsvReader = struct {
    src: []const u8,
    pos: usize = 0,
    delimiter: u8 = ',',
    quotechar: u8 = '"',
    doublequote: bool = true,
    escapechar: ?u8 = null,
    alloc: std.mem.Allocator,

    pub fn init(src: []const u8, delimiter: u8, quotechar: u8, alloc: std.mem.Allocator) CsvReader {
        return .{
            .src = src,
            .pos = 0,
            .delimiter = delimiter,
            .quotechar = quotechar,
            .alloc = alloc,
        };
    }

    pub fn nextRow(self: *CsvReader) !?Dynamic {
        if (self.pos >= self.src.len) return null;

        var row = std.ArrayList(Dynamic).empty;
        errdefer row.deinit(self.alloc);

        var current_field = std.ArrayList(u8).empty;
        defer current_field.deinit(self.alloc);

        var in_quotes = false;
        var row_done = false;
        var field_started = false;

        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            self.pos += 1;

            if (in_quotes) {
                if (c == self.quotechar) {
                    if (self.doublequote and self.pos < self.src.len and self.src[self.pos] == self.quotechar) {
                        try current_field.append(self.alloc, self.quotechar);
                        self.pos += 1; // eat second quote
                    } else {
                        in_quotes = false;
                    }
                } else if (self.escapechar != null and c == self.escapechar.?) {
                    if (self.pos < self.src.len) {
                        try current_field.append(self.alloc, self.src[self.pos]);
                        self.pos += 1;
                    }
                } else {
                    try current_field.append(self.alloc, c);
                }
            } else {
                if (c == self.quotechar and current_field.items.len == 0) {
                    in_quotes = true;
                    field_started = true;
                } else if (c == self.delimiter) {
                    const field_str = try self.alloc.dupe(u8, current_field.items);
                    try row.append(self.alloc, Dynamic.initStr(field_str));
                    current_field.clearRetainingCapacity();
                    field_started = true;
                } else if (c == '\r') {
                    if (self.pos < self.src.len and self.src[self.pos] == '\n') {
                        self.pos += 1;
                    }
                    row_done = true;
                    break;
                } else if (c == '\n') {
                    row_done = true;
                    break;
                } else {
                    try current_field.append(self.alloc, c);
                    field_started = true;
                }
            }
        }

        if (field_started or current_field.items.len > 0) {
            const last_field = try self.alloc.dupe(u8, current_field.items);
            try row.append(self.alloc, Dynamic.initStr(last_field));
        } else if (!row_done and row.items.len == 0 and self.pos >= self.src.len) {
            row.deinit(self.alloc);
            return null;
        }

        return Dynamic.initList(row);
    }

    pub fn allRows(self: *CsvReader) !Dynamic {
        var all = std.ArrayList(Dynamic).empty;
        errdefer all.deinit(self.alloc);

        while (try self.nextRow()) |r| {
            try all.append(self.alloc, r);
        }
        return Dynamic.initList(all);
    }
};
