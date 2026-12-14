const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;

pub const Endianness = enum {
    little,
    big,
};

pub const Field = struct {
    code: u8,
    count: usize,
    size: usize,
};

pub fn parseEndian(fmt: []const u8) struct { Endianness, usize } {
    if (fmt.len == 0) return .{ .little, 0 };
    return switch (fmt[0]) {
        '<' => .{ .little, 1 },
        '>', '!' => .{ .big, 1 },
        '=' => .{ if (@import("builtin").target.cpu.arch.endian() == .little) .little else .big, 1 },
        '@' => .{ if (@import("builtin").target.cpu.arch.endian() == .little) .little else .big, 1 },
        else => .{ if (@import("builtin").target.cpu.arch.endian() == .little) .little else .big, 0 },
    };
}

pub fn unitSize(code: u8) usize {
    return switch (code) {
        'x', 'c', 'b', 'B', '?' => 1,
        'h', 'H' => 2,
        'i', 'I', 'l', 'L', 'f' => 4,
        'q', 'Q', 'd' => 8,
        's', 'p' => 1,
        else => 0,
    };
}

pub const FormatToken = struct {
    code: u8,
    count: usize,
    next_idx: usize,
};

pub fn nextToken(fmt: []const u8, start_idx: usize) !?FormatToken {
    var i = start_idx;
    while (i < fmt.len and (fmt[i] == ' ' or fmt[i] == '\t' or fmt[i] == '\n' or fmt[i] == '\r')) : (i += 1) {}
    if (i >= fmt.len) return null;
    var count: usize = 0;
    var has_count = false;
    while (i < fmt.len and fmt[i] >= '0' and fmt[i] <= '9') : (i += 1) {
        count = std.math.mul(usize, count, 10) catch return error.OverflowError;
        count = std.math.add(usize, count, fmt[i] - '0') catch return error.OverflowError;
        has_count = true;
    }
    if (!has_count) count = 1;
    if (i >= fmt.len) return error.ValueError;
    const code = fmt[i];
    if (code != 's' and code != 'p' and unitSize(code) == 0) return error.ValueError;
    return .{ .code = code, .count = count, .next_idx = i + 1 };
}

pub fn calcsizeChecked(fmt: []const u8) !usize {
    const endian_info = parseEndian(fmt);
    var i = endian_info[1];
    var total: usize = 0;
    while (try nextToken(fmt, i)) |tok| {
        i = tok.next_idx;
        const u = unitSize(tok.code);
        const field_bytes = std.math.mul(usize, tok.count, u) catch return error.OverflowError;
        total = std.math.add(usize, total, field_bytes) catch return error.OverflowError;
    }
    return total;
}

pub fn calcsize(fmt: []const u8) usize {
    return calcsizeChecked(fmt) catch 0;
}

pub fn packField(code: u8, val: Dynamic, out: []u8, endian: Endianness) void {
    const end: std.lang.Endian = if (endian == .little) .little else .big;
    switch (code) {
        'x' => out[0] = 0,
        'c' => {
            const s = switch (val.value) {
                .str_type => |str| str,
                .bytes_type => |b| b,
                else => "",
            };
            out[0] = if (s.len > 0) s[0] else 0;
        },
        '?' => {
            out[0] = if (val.toBool()) 1 else 0;
        },
        'b' => {
            const v: i8 = @truncate(val.asInt());
            out[0] = @bitCast(v);
        },
        'B' => {
            const v: u8 = @truncate(@as(u64, @bitCast(val.asInt())));
            out[0] = v;
        },
        'h' => {
            const v: i16 = @truncate(val.asInt());
            std.mem.writeInt(i16, out[0..2], v, end);
        },
        'H' => {
            const v: u16 = @truncate(@as(u64, @bitCast(val.asInt())));
            std.mem.writeInt(u16, out[0..2], v, end);
        },
        'i', 'l' => {
            const v: i32 = @truncate(val.asInt());
            std.mem.writeInt(i32, out[0..4], v, end);
        },
        'I', 'L' => {
            const v: u32 = @truncate(@as(u64, @bitCast(val.asInt())));
            std.mem.writeInt(u32, out[0..4], v, end);
        },
        'q' => {
            std.mem.writeInt(i64, out[0..8], val.asInt(), end);
        },
        'Q' => {
            std.mem.writeInt(u64, out[0..8], @as(u64, @bitCast(val.asInt())), end);
        },
        'f' => {
            const f: f32 = @floatCast(val.asFloat());
            std.mem.writeInt(u32, out[0..4], @as(u32, @bitCast(f)), end);
        },
        'd' => {
            const d: f64 = val.asFloat();
            std.mem.writeInt(u64, out[0..8], @as(u64, @bitCast(d)), end);
        },
        else => {},
    }
}

pub fn unpackField(code: u8, src: []const u8, endian: Endianness) Dynamic {
    const end: std.lang.Endian = if (endian == .little) .little else .big;
    return switch (code) {
        'x' => Dynamic.initNone(),
        'c' => Dynamic{ .value = .{ .bytes_type = src[0..1] } },
        '?' => Dynamic.initBool(src[0] != 0),
        'b' => Dynamic.initInt(@as(i64, @as(i8, @bitCast(src[0])))),
        'B' => Dynamic.initInt(@as(i64, src[0])),
        'h' => Dynamic.initInt(std.mem.readInt(i16, src[0..2], end)),
        'H' => Dynamic.initInt(@as(i64, std.mem.readInt(u16, src[0..2], end))),
        'i', 'l' => Dynamic.initInt(std.mem.readInt(i32, src[0..4], end)),
        'I', 'L' => Dynamic.initInt(@as(i64, std.mem.readInt(u32, src[0..4], end))),
        'q' => Dynamic.initInt(std.mem.readInt(i64, src[0..8], end)),
        'Q' => Dynamic.initInt(@as(i64, @bitCast(std.mem.readInt(u64, src[0..8], end)))),
        'f' => Dynamic.initFloat(@floatCast(@as(f32, @bitCast(std.mem.readInt(u32, src[0..4], end))))),
        'd' => Dynamic.initFloat(@as(f64, @bitCast(std.mem.readInt(u64, src[0..8], end)))),
        else => Dynamic.initNone(),
    };
}
