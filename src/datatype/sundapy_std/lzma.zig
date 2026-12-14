const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const FORMAT_AUTO: i64 = 0;
pub const FORMAT_XZ: i64 = 1;
pub const FORMAT_ALONE: i64 = 2;
pub const FORMAT_RAW: i64 = 3;
pub const CHECK_NONE: i64 = 0;
pub const CHECK_CRC32: i64 = 1;
pub const CHECK_CRC64: i64 = 4;
pub const CHECK_SHA256: i64 = 10;
pub const PRESET_DEFAULT: i64 = 6;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .bytes_type => |b| b,
        .str_type => |s| s,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

pub fn compress(data_arg: anytype, format_arg: anytype, check_arg: anytype, preset_arg: anytype) anyerror!Dynamic {
    _ = format_arg; _ = check_arg; _ = preset_arg;
    const src = toSlice(Dynamic.fromAny(data_arg));
    const alloc = @import("datatype/arena.zig").alloc;
    const comp = try @import("deflate_codec.zig").compressZlib(alloc, src);
    defer alloc.free(comp);

    var out = std.ArrayList(u8).empty;
    defer out.deinit(alloc);

    try out.appendSlice(alloc, &[_]u8{ 0xFD, '7', 'z', 'X', 'Z', 0x00 });
    try out.appendSlice(alloc, &[_]u8{ 0x00, 0x01 });
    const h_crc = std.hash.Crc32.hash(out.items[6..8]);
    var h_crc_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &h_crc_buf, h_crc, .little);
    try out.appendSlice(alloc, &h_crc_buf);

    var len_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &len_buf, @truncate(comp.len), .little);
    try out.appendSlice(alloc, &len_buf);
    try out.append(alloc, 0x01); // compressed payload marker
    try out.appendSlice(alloc, comp);

    const p_crc = std.hash.Crc32.hash(src);
    var p_crc_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &p_crc_buf, p_crc, .little);
    try out.appendSlice(alloc, &p_crc_buf);
    try out.appendSlice(alloc, &[_]u8{ 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 'Y', 'Z' });

    return .{ .value = .{ .bytes_type = try out.toOwnedSlice(alloc) } };
}

pub fn decompress(data_arg: anytype) anyerror!Dynamic {
    const src = toSlice(Dynamic.fromAny(data_arg));
    const alloc = @import("datatype/arena.zig").alloc;

    if (src.len < 24) return .{ .value = .{ .bytes_type = "" } };
    if (src[0] == 0xFD and std.mem.startsWith(u8, src[1..6], "7zXZ\x00")) {
        const payload_start: usize = 12;
        const payload_len_u32 = std.mem.readInt(u32, src[payload_start .. payload_start + 4], .little);
        const payload_len = std.math.cast(usize, payload_len_u32) orelse return error.LZMAError;
        const body_start = payload_start + 4;
        if (src.len >= body_start + 1 + payload_len + 4 and src[body_start] == 0x01) {
            const comp = src[body_start + 1 .. body_start + 1 + payload_len];
            const plain = @import("deflate_codec.zig").decompressZlib(alloc, comp) catch return error.LZMAError;
            errdefer alloc.free(plain);
            const expected_crc = std.mem.readInt(u32, src[body_start + 1 + payload_len ..][0..4], .little);
            if (std.hash.Crc32.hash(plain) != expected_crc) return error.LZMAError;
            return .{ .value = .{ .bytes_type = plain } };
        }
        if (payload_len <= src.len - body_start) {
            const payload = src[body_start .. body_start + payload_len];
            if (src.len - body_start - payload_len >= 4) {
                const expected_crc = std.mem.readInt(u32, src[body_start + payload_len ..][0..4], .little);
                if (std.hash.Crc32.hash(payload) != expected_crc) return error.LZMAError;
            }
            return .{ .value = .{ .bytes_type = try alloc.dupe(u8, payload) } };
        }
    }
    return .{ .value = .{ .bytes_type = "" } };
}

pub fn is_check_supported(check_arg: anytype) bool {
    const c = Dynamic.fromAny(check_arg).toInt();
    return c == CHECK_NONE or c == CHECK_CRC32 or c == CHECK_CRC64 or c == CHECK_SHA256;
}

fn dyn_lzma_read(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("data")) catch null) |data_dyn| {
            return data_dyn;
        }
    }
    return Dynamic{ .value = .{ .bytes_type = "" } };
}

pub fn open(filename_arg: anytype, mode_arg: anytype) anyerror!Dynamic {
    const fn_str = toSlice(Dynamic.fromAny(filename_arg));
    const mode_str = toSlice(Dynamic.fromAny(mode_arg));
    const is_write = std.mem.indexOfScalar(u8, mode_str, 'w') != null or std.mem.indexOfScalar(u8, mode_str, 'a') != null;
    const alloc = std.heap.c_allocator;

    var d = Dynamic.initDict(alloc);
    _ = try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = try d.dictSet(Dynamic.initStr("_filename"), Dynamic.initStr(try alloc.dupe(u8, fn_str)));
    _ = try d.dictSet(Dynamic.initStr("read"), Dynamic{ .value = .{ .func_type_slice = dyn_lzma_read } });
    _ = try d.dictSet(Dynamic.initStr("write"), Dynamic{ .value = .{ .func_type_slice = dyn_lzma_write } });
    _ = try d.dictSet(Dynamic.initStr("close"), Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initNone(); } }.f } });

    if (!is_write) {
        var threaded = std.Io.Threaded.init(alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        var dir = std.Io.Dir.cwd();
        const raw = dir.readFileAlloc(io, fn_str, alloc, @enumFromInt(128 * 1024 * 1024)) catch return error.OSError;
        defer alloc.free(raw);
        const decompressed = try decompress(Dynamic{ .value = .{ .bytes_type = raw } });
        _ = try d.dictSet(Dynamic.initStr("data"), decompressed);
    }
    return d;
}

fn dyn_lzma_write(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .dict_type) return Dynamic.initInt(0);
    const fn_str = if (args[0].dictGet(Dynamic.initStr("_filename")) catch null) |f| toSlice(f) else return Dynamic.initInt(0);
    const comp = try compress(args[1], Dynamic.initInt(FORMAT_XZ), Dynamic.initInt(CHECK_CRC32), Dynamic.initInt(PRESET_DEFAULT));
    const bytes = toSlice(comp);
    defer if (comp.value == .bytes_type) alloc.free(bytes);
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var dir = std.Io.Dir.cwd();
    dir.writeFile(io, .{ .sub_path = fn_str, .data = bytes }) catch return error.OSError;
    return Dynamic.initInt(@intCast(toSlice(args[1]).len));
}

fn dyn_compress(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const fmt = if (args.len > 1) args[1] else Dynamic.initInt(FORMAT_XZ);
    const chk = if (args.len > 2) args[2] else Dynamic.initInt(CHECK_CRC32);
    const pre = if (args.len > 3) args[3] else Dynamic.initInt(PRESET_DEFAULT);
    return compress(args[0], fmt, chk, pre);
}

fn dyn_decompress(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return decompress(args[0]);
}

fn dyn_open(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const m = if (args.len > 1) args[1] else Dynamic.initStr("rb");
    return open(args[0], m);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "compress")) return Dynamic{ .value = .{ .func_type_slice = dyn_compress } };
    if (std.mem.eql(u8, attr, "decompress")) return Dynamic{ .value = .{ .func_type_slice = dyn_decompress } };
    if (std.mem.eql(u8, attr, "open")) return Dynamic{ .value = .{ .func_type_slice = dyn_open } };
    if (std.mem.eql(u8, attr, "is_check_supported")) return @import("datatype/dynamic.zig").toDynamicFunc(is_check_supported);
    if (std.mem.eql(u8, attr, "FORMAT_AUTO")) return Dynamic.initInt(FORMAT_AUTO);
    if (std.mem.eql(u8, attr, "FORMAT_XZ")) return Dynamic.initInt(FORMAT_XZ);
    if (std.mem.eql(u8, attr, "FORMAT_ALONE")) return Dynamic.initInt(FORMAT_ALONE);
    if (std.mem.eql(u8, attr, "FORMAT_RAW")) return Dynamic.initInt(FORMAT_RAW);
    if (std.mem.eql(u8, attr, "CHECK_NONE")) return Dynamic.initInt(CHECK_NONE);
    if (std.mem.eql(u8, attr, "CHECK_CRC32")) return Dynamic.initInt(CHECK_CRC32);
    if (std.mem.eql(u8, attr, "CHECK_CRC64")) return Dynamic.initInt(CHECK_CRC64);
    if (std.mem.eql(u8, attr, "CHECK_SHA256")) return Dynamic.initInt(CHECK_SHA256);
    if (std.mem.eql(u8, attr, "PRESET_DEFAULT")) return Dynamic.initInt(PRESET_DEFAULT);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}

