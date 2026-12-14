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
    const sz = try engine.calcsizeChecked(fmt);
    const sz_i64 = std.math.cast(i64, sz) orelse return error.OverflowError;
    return Dynamic.initInt(sz_i64);
}

fn writeFieldsToBuf(fmt: []const u8, dest: []u8, values: []const Dynamic) !void {
    @memset(dest, 0);
    const endian_info = engine.parseEndian(fmt);
    const endian = endian_info[0];
    var i = endian_info[1];
    var val_idx: usize = 0;
    var out_offset: usize = 0;

    while (try engine.nextToken(fmt, i)) |tok| {
        i = tok.next_idx;
        if (tok.code == 's') {
            const val = if (val_idx < values.len) values[val_idx] else Dynamic.initNone();
            val_idx += 1;
            const slice = extractSlice(val);
            const copy_len = @min(tok.count, slice.len);
            @memcpy(dest[out_offset .. out_offset + copy_len], slice[0..copy_len]);
            out_offset += tok.count;
        } else if (tok.code == 'p') {
            const val = if (val_idx < values.len) values[val_idx] else Dynamic.initNone();
            val_idx += 1;
            const slice = extractSlice(val);
            if (tok.count > 0) {
                const max_str = @min(tok.count - 1, 255);
                const copy_len: u8 = @intCast(@min(max_str, slice.len));
                dest[out_offset] = copy_len;
                @memcpy(dest[out_offset + 1 .. out_offset + 1 + copy_len], slice[0..copy_len]);
            }
            out_offset += tok.count;
        } else if (tok.code == 'x') {
            out_offset += tok.count;
        } else {
            const sz = engine.unitSize(tok.code);
            for (0..tok.count) |_| {
                const val = if (val_idx < values.len) values[val_idx] else Dynamic.initNone();
                val_idx += 1;
                engine.packField(tok.code, val, dest[out_offset .. out_offset + sz], endian);
                out_offset += sz;
            }
        }
    }
}

pub fn packSlice(alloc: std.mem.Allocator, fmt: []const u8, values: []const Dynamic) ![]const u8 {
    const total = try engine.calcsizeChecked(fmt);
    const buf = try alloc.alloc(u8, total);
    errdefer alloc.free(buf);
    try writeFieldsToBuf(fmt, buf, values);
    return buf;
}

pub fn unpackSlice(alloc: std.mem.Allocator, fmt: []const u8, src: []const u8) !std.ArrayList(Dynamic) {
    const endian_info = engine.parseEndian(fmt);
    const endian = endian_info[0];
    var i = endian_info[1];
    var in_offset: usize = 0;

    var list = std.ArrayList(Dynamic).empty;
    errdefer list.deinit(alloc);

    while (try engine.nextToken(fmt, i)) |tok| {
        i = tok.next_idx;
        if (tok.code == 's') {
            if (tok.count > src.len - in_offset) return error.ValueError;
            const bytes_slice = src[in_offset .. in_offset + tok.count];
            try list.append(alloc, Dynamic{ .value = .{ .bytes_type = try alloc.dupe(u8, bytes_slice) } });
            in_offset += tok.count;
        } else if (tok.code == 'p') {
            if (tok.count > src.len - in_offset) return error.ValueError;
            if (tok.count == 0) {
                try list.append(alloc, Dynamic{ .value = .{ .bytes_type = "" } });
            } else {
                const p_len = @min(@as(usize, src[in_offset]), @min(tok.count - 1, 255));
                const str_slice = src[in_offset + 1 .. in_offset + 1 + p_len];
                try list.append(alloc, Dynamic{ .value = .{ .bytes_type = try alloc.dupe(u8, str_slice) } });
            }
            in_offset += tok.count;
        } else if (tok.code == 'c') {
            if (tok.count > src.len - in_offset) return error.ValueError;
            for (0..tok.count) |_| {
                const char_bytes = try alloc.dupe(u8, src[in_offset .. in_offset + 1]);
                try list.append(alloc, Dynamic{ .value = .{ .bytes_type = char_bytes } });
                in_offset += 1;
            }
        } else if (tok.code == 'x') {
            if (tok.count > src.len - in_offset) return error.ValueError;
            in_offset += tok.count;
        } else {
            const sz = engine.unitSize(tok.code);
            const need = std.math.mul(usize, tok.count, sz) catch return error.ValueError;
            if (need > src.len - in_offset) return error.ValueError;
            for (0..tok.count) |_| {
                const dyn_val = engine.unpackField(tok.code, src[in_offset .. in_offset + sz], endian);
                try list.append(alloc, dyn_val);
                in_offset += sz;
            }
        }
    }
    return list;
}

pub fn packIntoSlice(fmt: []const u8, buf: []u8, offset: usize, values: []const Dynamic) !void {
    const total = try engine.calcsizeChecked(fmt);
    if (offset > buf.len or total > buf.len - offset) return error.ValueError;
    const dest = buf[offset .. offset + total];
    try writeFieldsToBuf(fmt, dest, values);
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
    const offset_i64 = args[2].toInt();
    if (offset_i64 < 0) return error.ValueError;
    const offset = std.math.cast(usize, offset_i64) orelse return error.ValueError;
    try packIntoSlice(fmt, dest_slice, offset, args[3..]);
    return Dynamic.initNone();
}

fn dyn_unpack(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = kwargs;
    if (args.len < 2) return error.TypeError;
    const fmt = extractSlice(args[0]);
    const src = extractSlice(args[1]);
    const expected = try engine.calcsizeChecked(fmt);
    if (src.len != expected) return error.ValueError;
    var list = try unpackSlice(alloc, fmt, src);
    defer list.deinit(alloc);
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
    const offset: usize = if (args.len > 2) blk: {
        const ov = args[2].toInt();
        if (ov < 0) return error.ValueError;
        break :blk std.math.cast(usize, ov) orelse return error.ValueError;
    } else 0;
    if (offset > src.len) return error.ValueError;
    const sub = src[offset..];
    const expected = try engine.calcsizeChecked(fmt);
    if (sub.len < expected) return error.ValueError;
    var list = try unpackSlice(alloc, fmt, sub[0..expected]);
    defer list.deinit(alloc);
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
