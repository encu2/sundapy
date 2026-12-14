const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .bytes_type => |b| b,
        .str_type => |s| s,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

const OpStep = struct {
    name: []const u8,
    arg: Dynamic,
    next_pos: usize,
};

fn writeAllStdout(data: []const u8) void {
    var off: usize = 0;
    while (off < data.len) {
        const rc = std.os.linux.write(1, data.ptr + off, data.len - off);
        const err = std.os.linux.errno(rc);
        if (err == .INTR or err == .AGAIN) continue;
        if (err != .SUCCESS or rc == 0) break;
        off += rc;
    }
}

fn decodeOp(src: []const u8, pos: usize) OpStep {
    const op = src[pos];
    var cur = pos + 1;
    const avail = src.len - cur;
    switch (op) {
        0x80 => {
            const v: i64 = if (avail >= 1) src[cur] else 0;
            return .{ .name = "PROTO", .arg = Dynamic.initInt(v), .next_pos = cur + @min(avail, 1) };
        },
        0x95 => return .{ .name = "FRAME", .arg = Dynamic.initInt(if (avail >= 8) @bitCast(std.mem.readInt(u64, src[cur..][0..8], .little)) else 0), .next_pos = cur + @min(avail, 8) },
        '.' => return .{ .name = "STOP", .arg = Dynamic.initNone(), .next_pos = cur },
        'N' => return .{ .name = "NONE", .arg = Dynamic.initNone(), .next_pos = cur },
        0x88 => return .{ .name = "NEWTRUE", .arg = Dynamic.initBool(true), .next_pos = cur },
        0x89 => return .{ .name = "NEWFALSE", .arg = Dynamic.initBool(false), .next_pos = cur },
        'K' => {
            const v: i64 = if (avail >= 1) src[cur] else 0;
            return .{ .name = "BININT1", .arg = Dynamic.initInt(v), .next_pos = cur + @min(avail, 1) };
        },
        'M' => {
            const v: i64 = if (avail >= 2) std.mem.readInt(u16, src[cur..][0..2], .little) else 0;
            return .{ .name = "BININT2", .arg = Dynamic.initInt(v), .next_pos = cur + @min(avail, 2) };
        },
        'J' => {
            const v: i64 = if (avail >= 4) std.mem.readInt(i32, src[cur..][0..4], .little) else 0;
            return .{ .name = "BININT", .arg = Dynamic.initInt(v), .next_pos = cur + @min(avail, 4) };
        },
        0x8a => {
            const n: usize = if (avail >= 1) src[cur] else 0;
            const take_hdr = @min(avail, 1);
            cur += take_hdr;
            const body_avail = src.len - cur;
            const take = @min(body_avail, n);
            var v: i64 = 0;
            if (take > 0 and take <= 8) {
                const fill: u8 = if ((src[cur + take - 1] & 0x80) != 0) 0xff else 0x00;
                var buf: [8]u8 = @splat(fill);
                @memcpy(buf[0..take], src[cur .. cur + take]);
                v = std.mem.readInt(i64, &buf, .little);
            }
            return .{ .name = "LONG1", .arg = Dynamic.initInt(v), .next_pos = cur + take };
        },
        'G' => {
            const u: u64 = if (avail >= 8) std.mem.readInt(u64, src[cur..][0..8], .big) else 0;
            return .{ .name = "BINFLOAT", .arg = Dynamic.initFloat(@bitCast(u)), .next_pos = cur + @min(avail, 8) };
        },
        0x8c => {
            const n: usize = if (avail >= 1) src[cur] else 0;
            cur += @min(avail, 1);
            const take = @min(src.len - cur, n);
            return .{ .name = "SHORT_BINUNICODE", .arg = Dynamic.initStr(src[cur .. cur + take]), .next_pos = cur + take };
        },
        'X' => {
            const n: usize = if (avail >= 4) (std.math.cast(usize, std.mem.readInt(u32, src[cur..][0..4], .little)) orelse src.len) else 0;
            cur += @min(avail, 4);
            const take = @min(src.len - cur, n);
            return .{ .name = "BINUNICODE", .arg = Dynamic.initStr(src[cur .. cur + take]), .next_pos = cur + take };
        },
        'C' => {
            const n: usize = if (avail >= 1) src[cur] else 0;
            cur += @min(avail, 1);
            const take = @min(src.len - cur, n);
            return .{ .name = "SHORT_BINBYTES", .arg = Dynamic{ .value = .{ .bytes_type = src[cur .. cur + take] } }, .next_pos = cur + take };
        },
        'B' => {
            const n: usize = if (avail >= 4) (std.math.cast(usize, std.mem.readInt(u32, src[cur..][0..4], .little)) orelse src.len) else 0;
            cur += @min(avail, 4);
            const take = @min(src.len - cur, n);
            return .{ .name = "BINBYTES", .arg = Dynamic{ .value = .{ .bytes_type = src[cur .. cur + take] } }, .next_pos = cur + take };
        },
        ']' => return .{ .name = "EMPTY_LIST", .arg = Dynamic.initNone(), .next_pos = cur },
        'a' => return .{ .name = "APPEND", .arg = Dynamic.initNone(), .next_pos = cur },
        '}' => return .{ .name = "EMPTY_DICT", .arg = Dynamic.initNone(), .next_pos = cur },
        's' => return .{ .name = "SETITEM", .arg = Dynamic.initNone(), .next_pos = cur },
        ')' => return .{ .name = "EMPTY_TUPLE", .arg = Dynamic.initNone(), .next_pos = cur },
        '(' => return .{ .name = "MARK", .arg = Dynamic.initNone(), .next_pos = cur },
        't' => return .{ .name = "TUPLE", .arg = Dynamic.initNone(), .next_pos = cur },
        0x94 => return .{ .name = "MEMOIZE", .arg = Dynamic.initNone(), .next_pos = cur },
        else => return .{ .name = "UNKNOWN", .arg = Dynamic.initInt(op), .next_pos = cur },
    }
}

pub fn dis(pickle_arg: anytype, out_arg: anytype) anyerror!void {
    const src = toSlice(Dynamic.fromAny(pickle_arg));
    const out_d = Dynamic.fromAny(out_arg);
    const alloc = std.heap.c_allocator;
    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(alloc);

    var pos: usize = 0;
    while (pos < src.len) {
        const step = decodeOp(src, pos);
        const arg_s: []const u8 = if (step.arg.isNone()) "" else blk: {
            const repr_d = step.arg.builtin_repr(alloc);
            break :blk if (repr_d.value == .str_type) repr_d.value.str_type else "";
        };
        const line = try std.fmt.allocPrint(alloc, "{d:4}: {s:<16} {s}\n", .{ pos, step.name, arg_s });
        defer alloc.free(line);
        try buf.appendSlice(alloc, line);
        pos = step.next_pos;
        if (std.mem.eql(u8, step.name, "STOP")) break;
    }
    if (!out_d.isNone()) {
        const write_fn = out_d.builtin_getattr("write");
        if (!write_fn.isNone()) {
            _ = try write_fn.builtin_call(alloc, &[_]Dynamic{Dynamic.initStr(buf.items)}, null);
            return;
        }
    }
    writeAllStdout(buf.items);
}

pub fn genops(pickle_arg: anytype) anyerror!Dynamic {
    const src = toSlice(Dynamic.fromAny(pickle_arg));
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    errdefer list.deinit(alloc);

    var pos: usize = 0;
    while (pos < src.len) {
        const step = decodeOp(src, pos);
        const tup = Dynamic.initTuple(alloc, &[_]Dynamic{
            Dynamic.initStr(step.name),
            step.arg,
            Dynamic.initInt(@intCast(pos)),
        });
        try list.append(alloc, tup);
        pos = step.next_pos;
        if (std.mem.eql(u8, step.name, "STOP")) break;
    }
    return Dynamic.initList(list);
}

pub fn optimize(pickle_arg: anytype) Dynamic {
    return Dynamic.fromAny(pickle_arg);
}

fn dyn_dis(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const out_f = if (args.len > 1) args[1] else Dynamic.initNone();
    try dis(args[0], out_f);
    return Dynamic.initNone();
}

fn dyn_genops(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return genops(args[0]);
}

fn dyn_optimize(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return optimize(args[0]);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "dis")) return Dynamic{ .value = .{ .func_type_slice = dyn_dis } };
    if (std.mem.eql(u8, attr, "genops")) return Dynamic{ .value = .{ .func_type_slice = dyn_genops } };
    if (std.mem.eql(u8, attr, "optimize")) return Dynamic{ .value = .{ .func_type_slice = dyn_optimize } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
