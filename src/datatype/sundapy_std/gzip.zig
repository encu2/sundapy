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

pub fn compress(data_arg: anytype, compresslevel_arg: anytype) anyerror!Dynamic {
    _ = compresslevel_arg;
    const src = toSlice(Dynamic.fromAny(data_arg));
    const alloc = std.heap.c_allocator;

    var out = std.ArrayList(u8).empty;
    defer out.deinit(alloc);
    try out.ensureTotalCapacity(alloc, src.len + (src.len / 65535 + 1) * 5 + 18);

    // Gzip 10-byte header: ID1=0x1f, ID2=0x8b, CM=8, FLG=0, MTIME=0, XFL=2 (max compress), OS=3 (Unix)
    try out.appendSlice(alloc, &[_]u8{ 0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x03 });

    // Stored deflate blocks
    var offset: usize = 0;
    while (offset < src.len or src.len == 0) {
        const chunk_len = @min(src.len - offset, 65535);
        const is_final: u8 = if (offset + chunk_len >= src.len) 1 else 0;

        try out.append(alloc, is_final);

        const len_u16: u16 = @intCast(chunk_len);
        const nlen_u16: u16 = ~len_u16;
        var hdr_le: [4]u8 = undefined;
        std.mem.writeInt(u16, hdr_le[0..2], len_u16, .little);
        std.mem.writeInt(u16, hdr_le[2..4], nlen_u16, .little);
        try out.appendSlice(alloc, &hdr_le);
        if (chunk_len > 0) {
            try out.appendSlice(alloc, src[offset .. offset + chunk_len]);
        }
        offset += chunk_len;
        if (offset >= src.len) break;
    }

    // Gzip footer: CRC-32 (4 bytes LE) and ISIZE (4 bytes LE)
    const crc = std.hash.crc.Crc32.hash(src);
    var crc_le: [4]u8 = undefined;
    std.mem.writeInt(u32, &crc_le, crc, .little);
    try out.appendSlice(alloc, &crc_le);

    const input_size: u32 = @truncate(src.len);
    var isize_le: [4]u8 = undefined;
    std.mem.writeInt(u32, &isize_le, input_size, .little);
    try out.appendSlice(alloc, &isize_le);

    return Dynamic{ .value = .{ .bytes_type = try out.toOwnedSlice(alloc) } };
}

pub fn decompress(data_arg: anytype) anyerror!Dynamic {
    const src = toSlice(Dynamic.fromAny(data_arg));
    const alloc = std.heap.c_allocator;

    if (src.len < 18) return Dynamic{ .value = .{ .bytes_type = "" } };
    if (src[0] != 0x1f or src[1] != 0x8b) return error.GzipError;

    // Check if stored deflate blocks
    var out = std.ArrayList(u8).empty;
    defer out.deinit(alloc);

    var offset: usize = 10; // skip 10-byte header
    while (offset + 5 <= src.len - 8) {
        const header = src[offset];
        const is_final = (header & 1) != 0;
        const btype = (header >> 1) & 3;

        if (btype == 0) {
            offset += 1;
            if (offset + 4 > src.len - 8) break;
            const len_u16 = std.mem.readInt(u16, src[offset..][0..2], .little);
            offset += 4;
            if (offset + len_u16 > src.len - 8) break;
            try out.appendSlice(alloc, src[offset .. offset + len_u16]);
            offset += len_u16;
            if (is_final) break;
        } else {
            // General decompress fallback
            var reader: std.Io.Reader = .fixed(src);
            var decompress_buf: [std.compress.flate.max_window_len]u8 = undefined;
            var flate = std.compress.flate.Decompress.init(&reader, .gzip, &decompress_buf);
            const decompressed = flate.reader.allocRemaining(alloc, .limited(128 * 1024 * 1024)) catch return error.GzipError;
            return Dynamic{ .value = .{ .bytes_type = decompressed } };
        }
    }

    return Dynamic{ .value = .{ .bytes_type = try out.toOwnedSlice(alloc) } };
}

pub const GzipFile = struct {
    data: []const u8,
    pos: usize = 0,

    pub fn read(self: *GzipFile, size_arg: anytype) Dynamic {
        const d = Dynamic.fromAny(size_arg);
        const req_len = d.toInt();
        const alloc = std.heap.c_allocator;

        if (self.pos >= self.data.len) return Dynamic{ .value = .{ .bytes_type = "" } };
        const end_pos = if (req_len < 0 or self.pos + @as(usize, @intCast(req_len)) > self.data.len)
            self.data.len
        else
            self.pos + @as(usize, @intCast(req_len));

        const chunk = self.data[self.pos..end_pos];
        self.pos = end_pos;
        return Dynamic{ .value = .{ .bytes_type = alloc.dupe(u8, chunk) catch chunk } };
    }
};

pub fn open(filename_arg: anytype, mode_arg: anytype, compresslevel_arg: anytype) anyerror!Dynamic {
    _ = compresslevel_arg;
    const fn_str = toSlice(Dynamic.fromAny(filename_arg));
    const mode_str = toSlice(Dynamic.fromAny(mode_arg));
    const is_write = std.mem.indexOfScalar(u8, mode_str, 'w') != null or std.mem.indexOfScalar(u8, mode_str, 'a') != null;
    const alloc = std.heap.c_allocator;

    var d = Dynamic.initDict(alloc);
    _ = try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = try d.dictSet(Dynamic.initStr("_filename"), Dynamic.initStr(try alloc.dupe(u8, fn_str)));
    _ = try d.dictSet(Dynamic.initStr("read"), Dynamic{ .value = .{ .func_type_slice = dyn_gf_read } });
    _ = try d.dictSet(Dynamic.initStr("write"), Dynamic{ .value = .{ .func_type_slice = dyn_gf_write } });
    _ = try d.dictSet(Dynamic.initStr("close"), Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initNone(); } }.f } });

    if (!is_write) {
        var threaded = std.Io.Threaded.init(alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        var dir = std.Io.Dir.cwd();
        const raw = dir.readFileAlloc(io, fn_str, alloc, @enumFromInt(128 * 1024 * 1024)) catch return error.OSError;
        defer alloc.free(raw);
        const decompressed = try decompress(Dynamic{ .value = .{ .bytes_type = raw } });
        const gf = try alloc.create(GzipFile);
        gf.* = .{ .data = toSlice(decompressed) };
        _ = try d.dictSet(Dynamic.initStr("_ptr"), Dynamic.initObject(gf));
    }
    return d;
}

fn dyn_gf_write(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .dict_type) return Dynamic.initInt(0);
    const fn_str = if (args[0].dictGet(Dynamic.initStr("_filename")) catch null) |f| toSlice(f) else return Dynamic.initInt(0);
    const comp = try compress(args[1], Dynamic.initInt(9));
    const bytes = toSlice(comp);
    defer if (comp.value == .bytes_type) alloc.free(bytes);
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var dir = std.Io.Dir.cwd();
    dir.writeFile(io, .{ .sub_path = fn_str, .data = bytes }) catch return error.OSError;
    return Dynamic.initInt(@intCast(toSlice(args[1]).len));
}

fn dyn_gf_read(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |ptr_dyn| {
            if (ptr_dyn.value == .py_obj_type) {
                const gf: *GzipFile = @ptrCast(@alignCast(ptr_dyn.value.py_obj_type));
                const s = if (args.len > 1) args[1] else Dynamic.initInt(-1);
                return gf.read(s);
            }
        }
    }
    return Dynamic{ .value = .{ .bytes_type = "" } };
}

fn dyn_compress(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const lvl = if (args.len > 1) args[1] else Dynamic.initInt(9);
    return compress(args[0], lvl);
}

fn dyn_decompress(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return decompress(args[0]);
}

fn dyn_open(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const m = if (args.len > 1) args[1] else Dynamic.initStr("rb");
    const lvl = if (args.len > 2) args[2] else Dynamic.initInt(9);
    return open(args[0], m, lvl);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "compress")) return Dynamic{ .value = .{ .func_type_slice = dyn_compress } };
    if (std.mem.eql(u8, attr, "decompress")) return Dynamic{ .value = .{ .func_type_slice = dyn_decompress } };
    if (std.mem.eql(u8, attr, "open")) return Dynamic{ .value = .{ .func_type_slice = dyn_open } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
