const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const version: i64 = 4;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .bytes_type => |b| b,
        .str_type => |s| s,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

const MAX_MARSHAL_DEPTH: usize = 256;

fn writeIntLe(comptime T: type, out: *std.ArrayList(u8), alloc: std.mem.Allocator, val: T) !void {
    var buf: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &buf, val, .little);
    try out.appendSlice(alloc, &buf);
}

fn writeMarshalVal(d: Dynamic, out: *std.ArrayList(u8), alloc: std.mem.Allocator, depth: usize) !void {
    if (depth >= MAX_MARSHAL_DEPTH) return error.RecursionError;
    switch (d.value) {
        .none_type => {
            try out.append(alloc, 'N');
        },
        .bool_type => |b| {
            try out.append(alloc, if (b) 'T' else 'F');
        },
        .i64_type => |i| {
            if (i >= -2147483648 and i <= 2147483647) {
                try out.append(alloc, 'i');
                try writeIntLe(i32, out, alloc, @intCast(i));
            } else {
                try out.append(alloc, 'I');
                try writeIntLe(i64, out, alloc, i);
            }
        },
        .float_type => |f| {
            try out.append(alloc, 'g');
            try writeIntLe(u64, out, alloc, @bitCast(f));
        },
        .str_type => |s| {
            if (s.len > std.math.maxInt(u32)) return error.OverflowError;
            try out.append(alloc, 'u');
            try writeIntLe(u32, out, alloc, @intCast(s.len));
            try out.appendSlice(alloc, s);
        },
        .bytes_type => |b| {
            if (b.len > std.math.maxInt(u32)) return error.OverflowError;
            try out.append(alloc, 's');
            try writeIntLe(u32, out, alloc, @intCast(b.len));
            try out.appendSlice(alloc, b);
        },
        .list_type => |l| {
            if (l.items.items.len > std.math.maxInt(u32)) return error.OverflowError;
            try out.append(alloc, '[');
            try writeIntLe(u32, out, alloc, @intCast(l.items.items.len));
            for (l.items.items) |item| {
                try writeMarshalVal(item, out, alloc, depth + 1);
            }
        },
        .tuple_type => |t| {
            if (t.items.len > std.math.maxInt(u32)) return error.OverflowError;
            try out.append(alloc, '(');
            try writeIntLe(u32, out, alloc, @intCast(t.items.len));
            for (t.items) |item| {
                try writeMarshalVal(item, out, alloc, depth + 1);
            }
        },
        .dict_type => |dt| {
            try out.append(alloc, '{');
            var iter = dt.map.iterator();
            while (iter.next()) |entry| {
                try writeMarshalVal(entry.value_ptr.key, out, alloc, depth + 1);
                try writeMarshalVal(entry.value_ptr.value, out, alloc, depth + 1);
            }
            try out.append(alloc, '0'); // End of dict marker
        },
        else => {
            try out.append(alloc, 'N');
        },
    }
}

pub fn dumps(val_arg: anytype, version_arg: anytype) anyerror!Dynamic {
    _ = version_arg;
    const d = Dynamic.fromAny(val_arg);
    const alloc = std.heap.c_allocator;

    var out = std.ArrayList(u8).empty;
    defer out.deinit(alloc);

    try writeMarshalVal(d, &out, alloc, 0);
    return Dynamic{ .value = .{ .bytes_type = try out.toOwnedSlice(alloc) } };
}

fn readMarshalVal(src: []const u8, idx: *usize, alloc: std.mem.Allocator, depth: usize) !Dynamic {
    if (depth >= MAX_MARSHAL_DEPTH) return error.MarshalError;
    if (idx.* >= src.len) return error.MarshalError;
    const tag = src[idx.*];
    idx.* += 1;

    switch (tag) {
        'N' => return Dynamic.initNone(),
        'T' => return Dynamic.initBool(true),
        'F' => return Dynamic.initBool(false),
        'i' => {
            if (src.len - idx.* < 4) return error.MarshalError;
            const val = std.mem.readInt(i32, src[idx.*..][0..4], .little);
            idx.* += 4;
            return Dynamic.initInt(val);
        },
        'I' => {
            if (src.len - idx.* < 8) return error.MarshalError;
            const val = std.mem.readInt(i64, src[idx.*..][0..8], .little);
            idx.* += 8;
            return Dynamic.initInt(val);
        },
        'g' => {
            if (src.len - idx.* < 8) return error.MarshalError;
            const val: f64 = @bitCast(std.mem.readInt(u64, src[idx.*..][0..8], .little));
            idx.* += 8;
            return Dynamic.initFloat(val);
        },
        'u' => {
            if (src.len - idx.* < 4) return error.MarshalError;
            const len_u32 = std.mem.readInt(u32, src[idx.*..][0..4], .little);
            idx.* += 4;
            const len = std.math.cast(usize, len_u32) orelse return error.MarshalError;
            if (len > src.len - idx.*) return error.MarshalError;
            const s = src[idx.* .. idx.* + len];
            idx.* += len;
            return Dynamic.initStr(try alloc.dupe(u8, s));
        },
        's' => {
            if (src.len - idx.* < 4) return error.MarshalError;
            const len_u32 = std.mem.readInt(u32, src[idx.*..][0..4], .little);
            idx.* += 4;
            const len = std.math.cast(usize, len_u32) orelse return error.MarshalError;
            if (len > src.len - idx.*) return error.MarshalError;
            const b = src[idx.* .. idx.* + len];
            idx.* += len;
            return Dynamic{ .value = .{ .bytes_type = try alloc.dupe(u8, b) } };
        },
        '[' => {
            if (src.len - idx.* < 4) return error.MarshalError;
            const count_u32 = std.mem.readInt(u32, src[idx.*..][0..4], .little);
            idx.* += 4;
            const count = std.math.cast(usize, count_u32) orelse return error.MarshalError;
            if (count > src.len - idx.*) return error.MarshalError;
            var list = std.ArrayList(Dynamic).empty;
            errdefer list.deinit(alloc);
            try list.ensureTotalCapacity(alloc, count);
            var i: usize = 0;
            while (i < count) : (i += 1) {
                const elem = try readMarshalVal(src, idx, alloc, depth + 1);
                try list.append(alloc, elem);
            }
            return Dynamic.initList(list);
        },
        '(' => {
            if (src.len - idx.* < 4) return error.MarshalError;
            const count_u32 = std.mem.readInt(u32, src[idx.*..][0..4], .little);
            idx.* += 4;
            const count = std.math.cast(usize, count_u32) orelse return error.MarshalError;
            if (count > src.len - idx.*) return error.MarshalError;
            const items = try alloc.alloc(Dynamic, count);
            errdefer alloc.free(items);
            var i: usize = 0;
            while (i < count) : (i += 1) {
                items[i] = try readMarshalVal(src, idx, alloc, depth + 1);
            }
            return Dynamic{ .value = .{ .tuple_type = .{ .items = items, .allocator = alloc } } };
        },
        '{' => {
            var dict = Dynamic.initDict(alloc);
            while (true) {
                if (idx.* >= src.len) return error.MarshalError;
                if (src[idx.*] == '0') {
                    idx.* += 1;
                    break;
                }
                const k = try readMarshalVal(src, idx, alloc, depth + 1);
                const v = try readMarshalVal(src, idx, alloc, depth + 1);
                _ = try dict.setDynamicItem(k, v);
            }
            return dict;
        },
        else => return error.MarshalError,
    }
}

pub fn loads(bytes_arg: anytype) anyerror!Dynamic {
    const src = toSlice(Dynamic.fromAny(bytes_arg));
    const alloc = std.heap.c_allocator;
    var idx: usize = 0;
    return readMarshalVal(src, &idx, alloc, 0);
}

pub fn dump(val_arg: anytype, file_arg: anytype, version_arg: anytype) anyerror!void {
    const b = try dumps(val_arg, version_arg);
    var f = Dynamic.fromAny(file_arg);
    const alloc = std.heap.c_allocator;
    const write_fn = f.builtin_getattr("write");
    _ = write_fn.builtin_call(alloc, &[_]Dynamic{b}, null) catch {};
}

pub fn load(file_arg: anytype) anyerror!Dynamic {
    var f = Dynamic.fromAny(file_arg);
    const alloc = std.heap.c_allocator;
    const read_fn = f.builtin_getattr("read");
    const data = read_fn.builtin_call(alloc, &[_]Dynamic{}, null) catch Dynamic.initNone();
    return loads(data);
}

fn dyn_dumps(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const v = if (args.len > 1) args[1] else Dynamic.initInt(version);
    return dumps(args[0], v);
}

fn dyn_loads(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return loads(args[0]);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "dumps")) return Dynamic{ .value = .{ .func_type_slice = dyn_dumps } };
    if (std.mem.eql(u8, attr, "loads")) return Dynamic{ .value = .{ .func_type_slice = dyn_loads } };
    if (std.mem.eql(u8, attr, "version")) return Dynamic.initInt(version);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
