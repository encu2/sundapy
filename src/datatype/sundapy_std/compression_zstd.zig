const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");
const buffer_mod = @import("datatype/dynamic/buffer.zig");
const encoder = @import("zstd_encoder.zig");

pub const COMPRESSION_LEVEL_DEFAULT: i64 = 3;
pub const zstd_version = "1.5.7";
const MAX_DECOMPRESS_BYTES: usize = 256 * 1024 * 1024;

fn toSlice(d: Dynamic) []const u8 {
    return buffer_mod.extractRawBytes(d) orelse "";
}

pub fn compress(data_arg: anytype, level_arg: anytype) anyerror!Dynamic {
    _ = level_arg;
    const src = toSlice(Dynamic.fromAny(data_arg));
    const out = try encoder.compressFrame(arena.alloc, src);
    return .{ .value = .{ .bytes_type = out } };
}

pub fn decompress(data_arg: anytype) anyerror!Dynamic {
    const src = toSlice(Dynamic.fromAny(data_arg));
    if (src.len < 4) return error.ZstdError;
    const alloc = arena.alloc;

    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();

    var in: std.Io.Reader = .fixed(src);
    var zstd_stream: std.compress.zstd.Decompress = .init(&in, &.{}, .{});
    var total: usize = 0;
    while (true) {
        const lim: std.Io.Limit = .limited(MAX_DECOMPRESS_BYTES - total + 1);
        const n = zstd_stream.reader.stream(&out.writer, lim) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return error.ZstdError,
        };
        total += n;
        if (total > MAX_DECOMPRESS_BYTES) return error.ZstdError;
    }
    return .{ .value = .{ .bytes_type = try out.toOwnedSlice() } };
}

pub fn get_frame_info(data_arg: anytype) anyerror!Dynamic {
    const src = toSlice(Dynamic.fromAny(data_arg));
    if (src.len < 5) return error.ZstdError;
    const magic = std.mem.readInt(u32, src[0..4], .little);
    if (magic != 0xFD2FB528) return error.ZstdError;
    const fhd = src[4];
    const single_seg = (fhd & 0x20) != 0;
    const has_checksum = (fhd & 0x04) != 0;
    const fcs_flag = (fhd >> 6) & 3;
    const dict_flag = fhd & 3;
    var pos: usize = 5;
    if (!single_seg) {
        if (pos >= src.len) return error.ZstdError;
        pos += 1;
    }
    var dict_id: i64 = 0;
    const did_bytes: usize = switch (dict_flag) { 0 => 0, 1 => 1, 2 => 2, else => 4 };
    if (pos + did_bytes > src.len) return error.ZstdError;
    if (did_bytes == 1) dict_id = src[pos] else if (did_bytes == 2) dict_id = std.mem.readInt(u16, src[pos..][0..2], .little) else if (did_bytes == 4) dict_id = std.mem.readInt(u32, src[pos..][0..4], .little);
    pos += did_bytes;

    var decompressed_size = Dynamic.initNone();
    if (fcs_flag == 0 and single_seg) {
        if (pos >= src.len) return error.ZstdError;
        decompressed_size = Dynamic.initInt(src[pos]);
    } else if (fcs_flag == 1) {
        if (pos + 2 > src.len) return error.ZstdError;
        decompressed_size = Dynamic.initInt(@as(i64, std.mem.readInt(u16, src[pos..][0..2], .little)) + 256);
    } else if (fcs_flag == 2) {
        if (pos + 4 > src.len) return error.ZstdError;
        decompressed_size = Dynamic.initInt(std.mem.readInt(u32, src[pos..][0..4], .little));
    } else if (fcs_flag == 3) {
        if (pos + 8 > src.len) return error.ZstdError;
        const v = std.mem.readInt(u64, src[pos..][0..8], .little);
        if (v <= std.math.maxInt(i64)) decompressed_size = Dynamic.initInt(@intCast(v));
    }

    const alloc = arena.alloc;
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("decompressed_size"), decompressed_size);
    try d.dictSet(Dynamic.initStr("dictionary_id"), Dynamic.initInt(dict_id));
    try d.dictSet(Dynamic.initStr("has_checksum"), Dynamic.initBool(has_checksum));
    return d;
}

fn compCompress(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .dict_type) return error.TypeError;
    const chunk = toSlice(args[1]);
    var buf = args[0].value.dict_type.get(Dynamic.initStr("_buf")) orelse Dynamic.initList(alloc);
    if (buf.value == .list_type) {
        for (chunk) |b| try buf.value.list_type.items.append(alloc, Dynamic.initInt(b));
        try args[0].value.dict_type.put(Dynamic.initStr("_buf"), buf);
    }
    return .{ .value = .{ .bytes_type = "" } };
}

fn compFlush(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1 or args[0].value != .dict_type) return error.TypeError;
    const s = args[0].value.dict_type;
    const lvl = s.get(Dynamic.initStr("_level")) orelse Dynamic.initInt(COMPRESSION_LEVEL_DEFAULT);
    const buf = s.get(Dynamic.initStr("_buf")) orelse return compress("", lvl);
    if (buf.value != .list_type) return compress("", lvl);
    const raw = try alloc.alloc(u8, buf.value.list_type.items.items.len);
    defer alloc.free(raw);
    for (buf.value.list_type.items.items, 0..) |item, i| raw[i] = @truncate(@as(u64, @bitCast(item.toInt())));
    try s.put(Dynamic.initStr("_buf"), Dynamic.initList(alloc));
    return compress(Dynamic{ .value = .{ .bytes_type = raw } }, lvl);
}

pub fn ZstdCompressor(level_arg: anytype) anyerror!Dynamic {
    const alloc = arena.alloc;
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("_level"), Dynamic.fromAny(level_arg));
    try d.dictSet(Dynamic.initStr("_buf"), Dynamic.initList(alloc));
    try d.dictSet(Dynamic.initStr("compress"), .{ .value = .{ .func_type_slice = compCompress } });
    try d.dictSet(Dynamic.initStr("flush"), .{ .value = .{ .func_type_slice = compFlush } });
    return d;
}

pub fn ZstdDecompressor() anyerror!Dynamic {
    const alloc = arena.alloc;
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("eof"), Dynamic.initBool(false));
    try d.dictSet(Dynamic.initStr("decompress"), .{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (ag.len < 2 or ag[0].value != .dict_type) return error.TypeError;
            const out = try decompress(ag[1]);
            try ag[0].value.dict_type.put(Dynamic.initStr("eof"), Dynamic.initBool(true));
            return out;
        }
    }.f } });
    return d;
}

var cached_zstd_mod: ?Dynamic = null;

pub fn get_module_dict() Dynamic {
    if (cached_zstd_mod) |d| return d;
    const alloc = arena.default_alloc;
    var d = Dynamic.tryInitDict(alloc) catch return Dynamic.initNone();
    d.setSubscript(Dynamic.initStr("COMPRESSION_LEVEL_DEFAULT"), Dynamic.initInt(COMPRESSION_LEVEL_DEFAULT));
    d.setSubscript(Dynamic.initStr("zstd_version"), Dynamic.initStr(zstd_version));
    d.setSubscript(Dynamic.initStr("zstd_version_info"), Dynamic.initTuple(alloc, &[_]Dynamic{ Dynamic.initInt(1), Dynamic.initInt(5), Dynamic.initInt(7) }));
    d.setSubscript(Dynamic.initStr("compress"), builtin_getattr("compress"));
    d.setSubscript(Dynamic.initStr("decompress"), builtin_getattr("decompress"));
    d.setSubscript(Dynamic.initStr("get_frame_info"), builtin_getattr("get_frame_info"));
    d.setSubscript(Dynamic.initStr("ZstdCompressor"), builtin_getattr("ZstdCompressor"));
    d.setSubscript(Dynamic.initStr("ZstdDecompressor"), builtin_getattr("ZstdDecompressor"));
    cached_zstd_mod = d;
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "COMPRESSION_LEVEL_DEFAULT")) return Dynamic.initInt(COMPRESSION_LEVEL_DEFAULT);
    if (std.mem.eql(u8, attr, "zstd_version")) return Dynamic.initStr(zstd_version);
    if (std.mem.eql(u8, attr, "zstd_version_info")) return Dynamic.initTuple(arena.default_alloc, &[_]Dynamic{ Dynamic.initInt(1), Dynamic.initInt(5), Dynamic.initInt(7) });
    if (std.mem.eql(u8, attr, "ZstdError")) return Dynamic.initStr("compression.zstd.ZstdError");
    if (std.mem.eql(u8, attr, "compress")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return compress(a[0], if (a.len > 1) a[1] else Dynamic.initInt(COMPRESSION_LEVEL_DEFAULT)); } }.f } };
    if (std.mem.eql(u8, attr, "decompress")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return decompress(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "get_frame_info")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return get_frame_info(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "ZstdCompressor")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return ZstdCompressor(if (a.len > 0) a[0] else Dynamic.initInt(COMPRESSION_LEVEL_DEFAULT)); } }.f } };
    if (std.mem.eql(u8, attr, "ZstdDecompressor")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return ZstdDecompressor(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
