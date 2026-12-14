const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const csv_reader = @import("csv_reader.zig");
const csv_writer = @import("csv_writer.zig");

pub const QUOTE_MINIMAL: i64 = 0;
pub const QUOTE_ALL: i64 = 1;
pub const QUOTE_NONNUMERIC: i64 = 2;
pub const QUOTE_NONE: i64 = 3;

fn extractSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

pub fn reader(csv_input: anytype) anyerror!Dynamic {
    return reader_options(csv_input, Dynamic.initNone(), Dynamic.initNone());
}

pub fn reader_options(csv_input: anytype, delimiter_arg: anytype, quotechar_arg: anytype) anyerror!Dynamic {
    const s = extractSlice(Dynamic.fromAny(csv_input));
    const delim_dyn = Dynamic.fromAny(delimiter_arg);
    const quote_dyn = Dynamic.fromAny(quotechar_arg);

    var delimiter: u8 = ',';
    if (!delim_dyn.isNone()) {
        const ds = extractSlice(delim_dyn);
        if (ds.len > 0) delimiter = ds[0];
    }
    var quotechar: u8 = '"';
    if (!quote_dyn.isNone()) {
        const qs = extractSlice(quote_dyn);
        if (qs.len > 0) quotechar = qs[0];
    }

    const alloc = std.heap.c_allocator;
    var r = csv_reader.CsvReader.init(s, delimiter, quotechar, alloc);
    return r.allRows();
}

pub const Writer = struct {
    writer_engine: csv_writer.CsvWriter,

    pub fn init(delimiter: u8, quotechar: u8, lineterminator: []const u8, quoting: i64) Writer {
        const alloc = std.heap.c_allocator;
        return .{
            .writer_engine = csv_writer.CsvWriter.init(delimiter, quotechar, lineterminator, quoting, alloc),
        };
    }

    pub fn writerow(self: *Writer, row: Dynamic) !Dynamic {
        try self.writer_engine.writerow(row);
        return Dynamic.initNone();
    }

    pub fn writerows(self: *Writer, rows: Dynamic) !Dynamic {
        try self.writer_engine.writerows(rows);
        return Dynamic.initNone();
    }

    pub fn get_value(self: *Writer) anyerror!Dynamic {
        const alloc = @import("datatype/arena.zig").alloc;
        const out = try alloc.dupe(u8, self.writer_engine.getOutput());
        return Dynamic.initStr(out);
    }
};

pub fn writer(_: anytype, delimiter_arg: anytype, quotechar_arg: anytype, lineterminator_arg: anytype, quoting_arg: anytype) anyerror!Writer {
    const delim_dyn = Dynamic.fromAny(delimiter_arg);
    const quote_dyn = Dynamic.fromAny(quotechar_arg);
    const term_dyn = Dynamic.fromAny(lineterminator_arg);
    const quot_dyn = Dynamic.fromAny(quoting_arg);

    var delimiter: u8 = ',';
    if (!delim_dyn.isNone()) {
        const ds = extractSlice(delim_dyn);
        if (ds.len > 0) delimiter = ds[0];
    }
    var quotechar: u8 = '"';
    if (!quote_dyn.isNone()) {
        const qs = extractSlice(quote_dyn);
        if (qs.len > 0) quotechar = qs[0];
    }
    var term: []const u8 = "\r\n";
    if (!term_dyn.isNone()) {
        const ts = extractSlice(term_dyn);
        if (ts.len > 0) term = ts;
    }
    const quoting: i64 = if (quot_dyn.value == .i64_type) quot_dyn.value.i64_type else 0;

    return Writer.init(delimiter, quotechar, term, quoting);
}

pub const DictWriter = struct {
    writer_inst: Writer,
    fieldnames: std.ArrayList(Dynamic),
    alloc: std.mem.Allocator,

    pub fn init(writer_inst: Writer, fieldnames: std.ArrayList(Dynamic), alloc: std.mem.Allocator) DictWriter {
        return .{
            .writer_inst = writer_inst,
            .fieldnames = fieldnames,
            .alloc = alloc,
        };
    }

    pub fn writeheader(self: *DictWriter) !Dynamic {
        var hdr = std.ArrayList(Dynamic).empty;
        defer hdr.deinit(self.alloc);
        for (self.fieldnames.items) |f| {
            try hdr.append(self.alloc, f);
        }
        return self.writer_inst.writerow(Dynamic.initList(hdr));
    }

    pub fn writerow(self: *DictWriter, row_dict: Dynamic) !Dynamic {
        var row = std.ArrayList(Dynamic).empty;
        defer row.deinit(self.alloc);
        for (self.fieldnames.items) |f| {
            const v = if (row_dict.value == .dict_type) (row_dict.value.dict_type.get(f) orelse Dynamic.initNone()) else Dynamic.initNone();
            try row.append(self.alloc, v);
        }
        return self.writer_inst.writerow(Dynamic.initList(row));
    }

    pub fn writerows(self: *DictWriter, rows: Dynamic) !Dynamic {
        const items = switch (rows.value) {
            .list_type => |l| l.items.items,
            .tuple_type => |t| t.items,
            else => return error.TypeError,
        };
        for (items) |r| {
            _ = try self.writerow(r);
        }
        return Dynamic.initNone();
    }

    pub fn get_value(self: *DictWriter) anyerror!Dynamic {
        return self.writer_inst.get_value();
    }
};

pub fn DictReader(csv_input: anytype, fieldnames_arg: anytype) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    const all_rows = try reader_options(csv_input, Dynamic.initNone(), Dynamic.initNone());
    if (all_rows.value != .list_type) return Dynamic.initList(std.ArrayList(Dynamic).empty);

    const rows_list = all_rows.value.list_type.items.items;
    if (rows_list.len == 0) return Dynamic.initList(std.ArrayList(Dynamic).empty);

    var fnames = std.ArrayList(Dynamic).empty;
    defer fnames.deinit(alloc);

    const fn_dyn = Dynamic.fromAny(fieldnames_arg);
    var start_row: usize = 0;
    if (!fn_dyn.isNone() and fn_dyn.value == .list_type) {
        for (fn_dyn.value.list_type.items.items) |f| {
            try fnames.append(alloc, f);
        }
    } else {
        start_row = 1;
        const header_row = rows_list[0];
        if (header_row.value == .list_type) {
            for (header_row.value.list_type.items.items) |f| {
                try fnames.append(alloc, f);
            }
        }
    }

    var dict_list = std.ArrayList(Dynamic).empty;
    errdefer dict_list.deinit(alloc);

    for (rows_list[start_row..]) |r| {
        if (r.value != .list_type) continue;
        const r_items = r.value.list_type.items.items;
        var d = Dynamic.initDict(alloc);
        for (fnames.items, 0..) |fn_key, idx| {
            const val = if (idx < r_items.len) r_items[idx] else Dynamic.initNone();
            try d.value.dict_type.put(fn_key, val);
        }
        try dict_list.append(alloc, d);
    }
    return Dynamic.initList(dict_list);
}

fn dyn_reader(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    const delim = if (args.len > 1) args[1] else Dynamic.initNone();
    const quote = if (args.len > 2) args[2] else Dynamic.initNone();
    return reader_options(args[0], delim, quote);
}

fn dyn_writer(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    const target = if (args.len > 0) args[0] else Dynamic.initNone();
    const delim = if (args.len > 1) args[1] else Dynamic.initNone();
    const quote = if (args.len > 2) args[2] else Dynamic.initNone();
    const term = if (args.len > 3) args[3] else Dynamic.initNone();
    const quot = if (args.len > 4) args[4] else Dynamic.initNone();
    return Dynamic.fromAny(try writer(target, delim, quote, term, quot));
}

fn dyn_dictreader(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    const fnames = if (args.len > 1) args[1] else Dynamic.initNone();
    return DictReader(args[0], fnames);
}

fn dyn_dictwriter(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = kwargs;
    if (args.len < 2) return error.TypeError;
    var fnames = std.ArrayList(Dynamic).empty;
    if (args[1].value == .list_type) {
        for (args[1].value.list_type.items.items) |f| {
            try fnames.append(alloc, f);
        }
    }
    const w = try writer(args[0], Dynamic.initNone(), Dynamic.initNone(), Dynamic.initNone(), Dynamic.initNone());
    const dw = DictWriter.init(w, fnames, alloc);
    return Dynamic.fromAny(dw);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "reader")) return Dynamic{ .value = .{ .func_type_slice = dyn_reader } };
    if (std.mem.eql(u8, attr, "writer")) return Dynamic{ .value = .{ .func_type_slice = dyn_writer } };
    if (std.mem.eql(u8, attr, "DictReader")) return Dynamic{ .value = .{ .func_type_slice = dyn_dictreader } };
    if (std.mem.eql(u8, attr, "DictWriter")) return Dynamic{ .value = .{ .func_type_slice = dyn_dictwriter } };
    if (std.mem.eql(u8, attr, "QUOTE_MINIMAL")) return Dynamic.initInt(QUOTE_MINIMAL);
    if (std.mem.eql(u8, attr, "QUOTE_ALL")) return Dynamic.initInt(QUOTE_ALL);
    if (std.mem.eql(u8, attr, "QUOTE_NONNUMERIC")) return Dynamic.initInt(QUOTE_NONNUMERIC);
    if (std.mem.eql(u8, attr, "QUOTE_NONE")) return Dynamic.initInt(QUOTE_NONE);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
