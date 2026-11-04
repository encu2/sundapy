const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const engine = @import("struct_engine.zig");

fn extractSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

pub fn calcsize(fmt_arg: anytype) anyerror!Dynamic {
    const fmt = extractSlice(Dynamic.fromAny(fmt_arg));
    return Dynamic.initInt(@intCast(engine.calcsize(fmt)));
}

pub fn packSlice(alloc: std.mem.Allocator, fmt: []const u8, values: []const Dynamic) ![]const u8 {
    const total = engine.calcsize(fmt);
    const buf = try alloc.alloc(u8, total);
    @memset(buf, 0);

    const endian_info = engine.parseEndian(fmt);
    const endian = endian_info[0];
    var i = endian_info[1];
    var val_idx: usize = 0;
    var out_offset: usize = 0;

    while (i < fmt.len) {
        var count: usize = 0;
        var has_count = false;
        while (i < fmt.len and fmt[i] >= '0' and fmt[i] <= '9') : (i += 1) {
            count = count * 10 + (fmt[i] - '0');
            has_count = true;
        }
        if (!has_count) count = 1;
        if (i >= fmt.len) break;
        const code = fmt[i];
        i += 1;

        if (code == 's') {
            const val = if (val_idx < values.len) values[val_idx] else Dynamic.initNone();
            val_idx += 1;
            const slice = extractSlice(val);
            const copy_len = @min(count, slice.len);
            @memcpy(buf[out_offset .. out_offset + copy_len], slice[0..copy_len]);
            out_offset += count;
        } else if (code == 'p') {
            const val = if (val_idx < values.len) values[val_idx] else Dynamic.initNone();
            val_idx += 1;
            const slice = extractSlice(val);
            if (count > 0) {
                const max_str = count - 1;
                const copy_len: u8 = @truncate(@min(max_str, slice.len));
                buf[out_offset] = copy_len;
                @memcpy(buf[out_offset + 1 .. out_offset + 1 + copy_len], slice[0..copy_len]);
            }
            out_offset += count;
        } else if (code == 'x') {
            out_offset += count;
        } else {
            const sz = engine.unitSize(code);
            for (0..count) |_| {
                const val = if (val_idx < values.len) values[val_idx] else Dynamic.initNone();
                val_idx += 1;
                engine.packField(code, val, buf[out_offset .. out_offset + sz], endian);
                out_offset += sz;
            }
        }
    }
    return buf;
}

pub fn unpackSlice(alloc: std.mem.Allocator, fmt: []const u8, src: []const u8) !std.ArrayList(Dynamic) {
    const endian_info = engine.parseEndian(fmt);
    const endian = endian_info[0];
    var i = endian_info[1];
    var in_offset: usize = 0;

    var list = std.ArrayList(Dynamic).empty;

    while (i < fmt.len) {
        var count: usize = 0;
        var has_count = false;
        while (i < fmt.len and fmt[i] >= '0' and fmt[i] <= '9') : (i += 1) {
            count = count * 10 + (fmt[i] - '0');
            has_count = true;
        }
        if (!has_count) count = 1;
        if (i >= fmt.len) break;
        const code = fmt[i];
        i += 1;

        if (code == 's') {
            if (in_offset + count > src.len) return error.ValueError;
            const bytes_slice = src[in_offset .. in_offset + count];
            try list.append(alloc, Dynamic{ .value = .{ .bytes_type = try alloc.dupe(u8, bytes_slice) } });
            in_offset += count;
        } else if (code == 'p') {
            if (in_offset + count > src.len) return error.ValueError;
            const p_len = @min(src[in_offset], count - 1);
            const str_slice = src[in_offset + 1 .. in_offset + 1 + p_len];
            try list.append(alloc, Dynamic{ .value = .{ .bytes_type = try alloc.dupe(u8, str_slice) } });
            in_offset += count;
        } else if (code == 'c') {
            for (0..count) |_| {
                if (in_offset + 1 > src.len) return error.ValueError;
                const char_bytes = try alloc.dupe(u8, src[in_offset .. in_offset + 1]);
                try list.append(alloc, Dynamic{ .value = .{ .bytes_type = char_bytes } });
                in_offset += 1;
            }
        } else if (code == 'x') {
            in_offset += count;
        } else {
            const sz = engine.unitSize(code);
            for (0..count) |_| {
                if (in_offset + sz > src.len) return error.ValueError;
                const dyn_val = engine.unpackField(code, src[in_offset .. in_offset + sz], endian);
                try list.append(alloc, dyn_val);
                in_offset += sz;
            }
        }
    }
    return list;
}

pub fn packIntoSlice(fmt: []const u8, buf: []u8, offset: usize, values: []const Dynamic) !void {
    const total = engine.calcsize(fmt);
    if (offset + total > buf.len) return error.ValueError;
    const dest = buf[offset .. offset + total];
    @memset(dest, 0);

    const endian_info = engine.parseEndian(fmt);
    const endian = endian_info[0];
    var i = endian_info[1];
    var val_idx: usize = 0;
    var out_offset: usize = 0;

    while (i < fmt.len) {
        var count: usize = 0;
        var has_count = false;
        while (i < fmt.len and fmt[i] >= '0' and fmt[i] <= '9') : (i += 1) {
            count = count * 10 + (fmt[i] - '0');
            has_count = true;
        }
        if (!has_count) count = 1;
        if (i >= fmt.len) break;
        const code = fmt[i];
        i += 1;

        if (code == 's') {
            const val = if (val_idx < values.len) values[val_idx] else Dynamic.initNone();
            val_idx += 1;
            const slice = extractSlice(val);
            const copy_len = @min(count, slice.len);
            @memcpy(dest[out_offset .. out_offset + copy_len], slice[0..copy_len]);
            out_offset += count;
        } else if (code == 'p') {
            const val = if (val_idx < values.len) values[val_idx] else Dynamic.initNone();
            val_idx += 1;
            const slice = extractSlice(val);
            if (count > 0) {
                const max_str = count - 1;
                const copy_len: u8 = @truncate(@min(max_str, slice.len));
                dest[out_offset] = copy_len;
                @memcpy(dest[out_offset + 1 .. out_offset + 1 + copy_len], slice[0..copy_len]);
            }
            out_offset += count;
        } else if (code == 'x') {
            out_offset += count;
        } else {
            const sz = engine.unitSize(code);
            for (0..count) |_| {
                const val = if (val_idx < values.len) values[val_idx] else Dynamic.initNone();
                val_idx += 1;
                engine.packField(code, val, dest[out_offset .. out_offset + sz], endian);
                out_offset += sz;
            }
        }
    }
}

fn dyn_pack(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = kwargs;
    if (args.len == 0) return error.TypeError;
    const fmt = extractSlice(args[0]);
    const values = args[1..];
    const packed_bytes = try packSlice(alloc, fmt, values);
    return Dynamic{ .value = .{ .bytes_type = packed_bytes } };
}

fn dyn_pack_into(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len < 3) return error.TypeError;
    const fmt = extractSlice(args[0]);
    const buf_dyn = args[1];
    const dest_slice: []u8 = switch (buf_dyn.value) {
        .bytearray_type => |ba| ba.list.items,
        else => return error.TypeError,
    };
    const offset: usize = if (args[2].value == .i64_type) @intCast(@max(0, args[2].value.i64_type)) else 0;
    try packIntoSlice(fmt, dest_slice, offset, args[3..]);
    return Dynamic.initNone();
}

fn dyn_unpack(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = kwargs;
    if (args.len < 2) return error.TypeError;
    const fmt = extractSlice(args[0]);
    const src = extractSlice(args[1]);
    const expected = engine.calcsize(fmt);
    if (src.len != expected) return error.ValueError;
    const list = try unpackSlice(alloc, fmt, src);
    const tuple = try @import("datatype/sequence/list.zig").Tuple.init(alloc, list.items);
    return Dynamic{ .value = .{ .tuple_type = tuple } };
}

fn dyn_calcsize(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    return calcsize(args[0]);
}

fn dyn_unpack_from(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = kwargs;
    if (args.len < 2) return error.TypeError;
    const fmt = extractSlice(args[0]);
    const src = extractSlice(args[1]);
    const offset: usize = if (args.len > 2 and args[2].value == .i64_type) @intCast(@max(0, args[2].value.i64_type)) else 0;
    if (offset > src.len) return error.ValueError;
    const sub = src[offset..];
    const expected = engine.calcsize(fmt);
    if (sub.len < expected) return error.ValueError;
    const list = try unpackSlice(alloc, fmt, sub[0..expected]);
    const tuple = try @import("datatype/sequence/list.zig").Tuple.init(alloc, list.items);
    return Dynamic{ .value = .{ .tuple_type = tuple } };
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "pack")) return Dynamic{ .value = .{ .func_type_slice = dyn_pack } };
    if (std.mem.eql(u8, attr, "pack_into")) return Dynamic{ .value = .{ .func_type_slice = dyn_pack_into } };
    if (std.mem.eql(u8, attr, "unpack")) return Dynamic{ .value = .{ .func_type_slice = dyn_unpack } };
    if (std.mem.eql(u8, attr, "calcsize")) return Dynamic{ .value = .{ .func_type_slice = dyn_calcsize } };
    if (std.mem.eql(u8, attr, "unpack_from")) return Dynamic{ .value = .{ .func_type_slice = dyn_unpack_from } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
