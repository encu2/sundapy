const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const HIGHEST_PROTOCOL: i64 = 5;
pub const DEFAULT_PROTOCOL: i64 = 4;

const PROTO: u8 = 0x80;
const STOP: u8 = '.';
const NONE: u8 = 'N';
const NEWTRUE: u8 = 0x88;
const NEWFALSE: u8 = 0x89;
const BININT1: u8 = 'K';
const BININT2: u8 = 'M';
const BININT: u8 = 'J';
const BINFLOAT: u8 = 'G';
const LONG1: u8 = 0x8a;
const SHORT_BINBYTES: u8 = 'C';
const BINBYTES: u8 = 'B';
const SHORT_BINUNICODE: u8 = 0x8c;
const BINUNICODE: u8 = 'X';
const EMPTY_LIST: u8 = ']';
const APPEND: u8 = 'a';
const EMPTY_DICT: u8 = '}';
const SETITEM: u8 = 's';
const EMPTY_TUPLE: u8 = ')';
const MARK: u8 = '(';
const TUPLE: u8 = 't';

const MAX_PICKLE_DEPTH: usize = 256;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .bytes_type => |b| b,
        .str_type => |s| s,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

fn appendIntLe(comptime T: type, out: *std.ArrayList(u8), alloc: std.mem.Allocator, val: T) !void {
    var buf: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &buf, val, .little);
    try out.appendSlice(alloc, &buf);
}

fn writePickleVal(d: Dynamic, out: *std.ArrayList(u8), alloc: std.mem.Allocator, depth: usize) !void {
    if (depth >= MAX_PICKLE_DEPTH) return error.RecursionError;
    switch (d.value) {
        .none_type => try out.append(alloc, NONE),
        .bool_type => |b| try out.append(alloc, if (b) NEWTRUE else NEWFALSE),
        .i64_type => |i| {
            if (i >= 0 and i <= 255) {
                try out.append(alloc, BININT1);
                try out.append(alloc, @intCast(i));
            } else if (i >= 0 and i <= 65535) {
                try out.append(alloc, BININT2);
                try appendIntLe(u16, out, alloc, @intCast(i));
            } else if (i >= -2147483648 and i <= 2147483647) {
                try out.append(alloc, BININT);
                try appendIntLe(i32, out, alloc, @intCast(i));
            } else {
                try out.append(alloc, LONG1);
                try out.append(alloc, 8);
                try appendIntLe(i64, out, alloc, i);
            }
        },
        .float_type => |f| {
            try out.append(alloc, BINFLOAT);
            var f_be: [8]u8 = undefined;
            const u64_val: u64 = @bitCast(f);
            std.mem.writeInt(u64, &f_be, u64_val, .big);
            try out.appendSlice(alloc, &f_be);
        },
        .str_type => |s| {
            if (s.len <= 255) {
                try out.append(alloc, SHORT_BINUNICODE);
                try out.append(alloc, @intCast(s.len));
                try out.appendSlice(alloc, s);
            } else {
                if (s.len > std.math.maxInt(u32)) return error.OverflowError;
                try out.append(alloc, BINUNICODE);
                try appendIntLe(u32, out, alloc, @intCast(s.len));
                try out.appendSlice(alloc, s);
            }
        },
        .bytes_type => |b| {
            if (b.len <= 255) {
                try out.append(alloc, SHORT_BINBYTES);
                try out.append(alloc, @intCast(b.len));
                try out.appendSlice(alloc, b);
            } else {
                if (b.len > std.math.maxInt(u32)) return error.OverflowError;
                try out.append(alloc, BINBYTES);
                try appendIntLe(u32, out, alloc, @intCast(b.len));
                try out.appendSlice(alloc, b);
            }
        },
        .list_type => |l| {
            try out.append(alloc, EMPTY_LIST);
            for (l.items.items) |item| {
                try writePickleVal(item, out, alloc, depth + 1);
                try out.append(alloc, APPEND);
            }
        },
        .tuple_type => |t| {
            try out.append(alloc, MARK);
            for (t.items) |item| {
                try writePickleVal(item, out, alloc, depth + 1);
            }
            try out.append(alloc, TUPLE);
        },
        .dict_type => |dt| {
            try out.append(alloc, EMPTY_DICT);
            var iter = dt.map.iterator();
            while (iter.next()) |entry| {
                try writePickleVal(entry.value_ptr.key, out, alloc, depth + 1);
                try writePickleVal(entry.value_ptr.value, out, alloc, depth + 1);
                try out.append(alloc, SETITEM);
            }
        },
        else => try out.append(alloc, NONE),
    }
}

pub fn dumps(obj_arg: anytype, proto_arg: anytype) anyerror!Dynamic {
    const proto = Dynamic.fromAny(proto_arg).toInt();
    const d = Dynamic.fromAny(obj_arg);
    const alloc = std.heap.c_allocator;

    var out = std.ArrayList(u8).empty;
    defer out.deinit(alloc);

    try out.append(alloc, PROTO);
    try out.append(alloc, @intCast(@min(@max(proto, 0), 5)));
    try writePickleVal(d, &out, alloc, 0);
    try out.append(alloc, STOP);

    return Dynamic{ .value = .{ .bytes_type = try out.toOwnedSlice(alloc) } };
}

pub fn loads(data_arg: anytype) anyerror!Dynamic {
    const src = toSlice(Dynamic.fromAny(data_arg));
    const alloc = std.heap.c_allocator;
    if (src.len == 0) return Dynamic.initNone();

    var stack = std.ArrayList(Dynamic).empty;
    defer stack.deinit(alloc);

    var mark_stack = std.ArrayList(usize).empty;
    defer mark_stack.deinit(alloc);

    var idx: usize = 0;
    while (idx < src.len) {
        const op = src[idx];
        idx += 1;

        switch (op) {
            PROTO => {
                if (idx >= src.len) return error.UnpicklingError;
                idx += 1; // skip proto version byte
            },
            STOP => {
                if (stack.items.len > 0) return stack.pop().?;
                return Dynamic.initNone();
            },
            NONE => try stack.append(alloc, Dynamic.initNone()),
            NEWTRUE => try stack.append(alloc, Dynamic.initBool(true)),
            NEWFALSE => try stack.append(alloc, Dynamic.initBool(false)),
            BININT1 => {
                if (idx >= src.len) return error.UnpicklingError;
                try stack.append(alloc, Dynamic.initInt(src[idx]));
                idx += 1;
            },
            BININT2 => {
                if (src.len - idx < 2) return error.UnpicklingError;
                const v = std.mem.readInt(u16, src[idx..][0..2], .little);
                idx += 2;
                try stack.append(alloc, Dynamic.initInt(v));
            },
            BININT => {
                if (src.len - idx < 4) return error.UnpicklingError;
                const v = std.mem.readInt(i32, src[idx..][0..4], .little);
                idx += 4;
                try stack.append(alloc, Dynamic.initInt(v));
            },
            LONG1 => {
                if (idx >= src.len) return error.UnpicklingError;
                const n: usize = src[idx];
                idx += 1;
                if (n > src.len - idx or n > 8) return error.UnpicklingError;
                if (n == 0) {
                    try stack.append(alloc, Dynamic.initInt(0));
                } else {
                    const fill: u8 = if ((src[idx + n - 1] & 0x80) != 0) 0xff else 0x00;
                    var buf: [8]u8 = @splat(fill);
                    @memcpy(buf[0..n], src[idx .. idx + n]);
                    try stack.append(alloc, Dynamic.initInt(std.mem.readInt(i64, &buf, .little)));
                }
                idx += n;
            },
            BINFLOAT => {
                if (src.len - idx < 8) return error.UnpicklingError;
                const u64_v = std.mem.readInt(u64, src[idx..][0..8], .big);
                idx += 8;
                const f: f64 = @bitCast(u64_v);
                try stack.append(alloc, Dynamic.initFloat(f));
            },
            SHORT_BINUNICODE => {
                if (idx >= src.len) return error.UnpicklingError;
                const len: usize = src[idx];
                idx += 1;
                if (len > src.len - idx) return error.UnpicklingError;
                const s = src[idx .. idx + len];
                idx += len;
                try stack.append(alloc, Dynamic.initStr(try alloc.dupe(u8, s)));
            },
            BINUNICODE => {
                if (src.len - idx < 4) return error.UnpicklingError;
                const len_u32 = std.mem.readInt(u32, src[idx..][0..4], .little);
                idx += 4;
                const len = std.math.cast(usize, len_u32) orelse return error.UnpicklingError;
                if (len > src.len - idx) return error.UnpicklingError;
                const s = src[idx .. idx + len];
                idx += len;
                try stack.append(alloc, Dynamic.initStr(try alloc.dupe(u8, s)));
            },
            SHORT_BINBYTES => {
                if (idx >= src.len) return error.UnpicklingError;
                const len: usize = src[idx];
                idx += 1;
                if (len > src.len - idx) return error.UnpicklingError;
                const b = src[idx .. idx + len];
                idx += len;
                try stack.append(alloc, Dynamic{ .value = .{ .bytes_type = try alloc.dupe(u8, b) } });
            },
            BINBYTES => {
                if (src.len - idx < 4) return error.UnpicklingError;
                const len_u32 = std.mem.readInt(u32, src[idx..][0..4], .little);
                idx += 4;
                const len = std.math.cast(usize, len_u32) orelse return error.UnpicklingError;
                if (len > src.len - idx) return error.UnpicklingError;
                const b = src[idx .. idx + len];
                idx += len;
                try stack.append(alloc, Dynamic{ .value = .{ .bytes_type = try alloc.dupe(u8, b) } });
            },
            EMPTY_LIST => {
                try stack.append(alloc, Dynamic.initList(std.ArrayList(Dynamic).empty));
            },
            APPEND => {
                if (stack.items.len < 2) return error.UnpicklingError;
                const list = &stack.items[stack.items.len - 2];
                if (list.value != .list_type) return error.UnpicklingError;
                const item = stack.pop().?;
                try list.value.list_type.items.append(alloc, item);
            },
            EMPTY_DICT => {
                const dict = Dynamic.initDict(alloc);
                try stack.append(alloc, dict);
            },
            SETITEM => {
                if (stack.items.len < 3) return error.UnpicklingError;
                var dict = stack.items[stack.items.len - 3];
                if (dict.value != .dict_type) return error.UnpicklingError;
                const val = stack.pop().?;
                const key = stack.pop().?;
                _ = try dict.setDynamicItem(key, val);
            },
            MARK => {
                try mark_stack.append(alloc, stack.items.len);
            },
            TUPLE => {
                const m = mark_stack.pop() orelse return error.UnpicklingError;
                if (m > stack.items.len) return error.UnpicklingError;
                const count = stack.items.len - m;
                const items = try alloc.alloc(Dynamic, count);
                errdefer alloc.free(items);
                var i: usize = 0;
                while (i < count) : (i += 1) {
                    items[i] = stack.items[m + i];
                }
                stack.shrinkRetainingCapacity(m);
                try stack.append(alloc, Dynamic{ .value = .{ .tuple_type = .{ .items = items, .allocator = alloc } } });
            },
            EMPTY_TUPLE => {
                try stack.append(alloc, Dynamic{ .value = .{ .tuple_type = .{ .items = &[_]Dynamic{}, .allocator = null } } });
            },
            else => return error.UnpicklingError,
        }
    }

    if (stack.items.len > 0) return stack.pop().?;
    return Dynamic.initNone();
}

pub fn dump(obj_arg: anytype, file_arg: anytype, proto_arg: anytype) anyerror!void {
    const bytes = try dumps(obj_arg, proto_arg);
    const alloc = std.heap.c_allocator;
    defer if (bytes.value == .bytes_type) alloc.free(bytes.value.bytes_type);
    var f = Dynamic.fromAny(file_arg);
    const write_fn = f.builtin_getattr("write");
    _ = write_fn.builtin_call(alloc, &[_]Dynamic{bytes}, null) catch {};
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
    const proto = if (args.len > 1) args[1] else Dynamic.initInt(DEFAULT_PROTOCOL);
    return dumps(args[0], proto);
}

fn dyn_loads(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return loads(args[0]);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "dumps")) return Dynamic{ .value = .{ .func_type_slice = dyn_dumps } };
    if (std.mem.eql(u8, attr, "loads")) return Dynamic{ .value = .{ .func_type_slice = dyn_loads } };
    if (std.mem.eql(u8, attr, "HIGHEST_PROTOCOL")) return Dynamic.initInt(HIGHEST_PROTOCOL);
    if (std.mem.eql(u8, attr, "DEFAULT_PROTOCOL")) return Dynamic.initInt(DEFAULT_PROTOCOL);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
