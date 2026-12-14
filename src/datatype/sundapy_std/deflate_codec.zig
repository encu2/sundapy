const std = @import("std");

const HASH_BITS = 15;
const HASH_SIZE: usize = 1 << HASH_BITS;
const HASH_MASK: usize = HASH_SIZE - 1;
const WINDOW_SIZE: usize = 32768;
const MAX_MATCH: usize = 258;
const MIN_MATCH: usize = 3;

const BitWriter = struct {
    alloc: std.mem.Allocator,
    out: *std.ArrayList(u8),
    acc: u64 = 0,
    nbits: u6 = 0,

    fn writeBits(self: *BitWriter, val: u32, count: u5) !void {
        if (count == 0) return;
        self.acc |= (@as(u64, val) << self.nbits);
        self.nbits += count;
        while (self.nbits >= 8) {
            try self.out.append(self.alloc, @truncate(self.acc));
            self.acc >>= 8;
            self.nbits -= 8;
        }
    }

    fn writeBitsRev(self: *BitWriter, code: u16, count: u5) !void {
        var rev: u32 = 0;
        var c: u32 = code;
        var i: u5 = 0;
        while (i < count) : (i += 1) {
            rev = (rev << 1) | (c & 1);
            c >>= 1;
        }
        try self.writeBits(rev, count);
    }

    fn flush(self: *BitWriter) !void {
        if (self.nbits > 0) {
            try self.out.append(self.alloc, @truncate(self.acc));
            self.acc = 0;
            self.nbits = 0;
        }
    }
};

fn emitFixedLitLen(bw: *BitWriter, sym: u16) !void {
    if (sym <= 143) {
        try bw.writeBitsRev(0x30 + sym, 8);
    } else if (sym <= 255) {
        try bw.writeBitsRev(0x190 + (sym - 144), 9);
    } else if (sym <= 279) {
        try bw.writeBitsRev(sym - 256, 7);
    } else {
        try bw.writeBitsRev(0xC0 + (sym - 280), 8);
    }
}

const LEN_BASE = [_]u16{
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
};
const LEN_EXTRA = [_]u5{
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
};

const DIST_BASE = [_]u16{
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
};
const DIST_EXTRA = [_]u5{
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
};

fn emitMatch(bw: *BitWriter, length: usize, dist: usize) !void {
    var li: usize = 0;
    while (li + 1 < LEN_BASE.len and length >= LEN_BASE[li + 1]) : (li += 1) {}
    try emitFixedLitLen(bw, @intCast(257 + li));
    if (LEN_EXTRA[li] > 0) {
        try bw.writeBits(@intCast(length - LEN_BASE[li]), LEN_EXTRA[li]);
    }

    var di: usize = 0;
    while (di + 1 < DIST_BASE.len and dist >= DIST_BASE[di + 1]) : (di += 1) {}
    try bw.writeBitsRev(@intCast(di), 5);
    if (DIST_EXTRA[di] > 0) {
        try bw.writeBits(@intCast(dist - DIST_BASE[di]), DIST_EXTRA[di]);
    }
}

inline fn hash3(src: []const u8, pos: usize) usize {
    const v = (@as(usize, src[pos]) << 10) ^ (@as(usize, src[pos + 1]) << 5) ^ @as(usize, src[pos + 2]);
    return ((v *% 2654435761) >> (32 - HASH_BITS)) & HASH_MASK;
}

fn appendStoredBlocks(alloc: std.mem.Allocator, out: *std.ArrayList(u8), src: []const u8) !void {
    var off: usize = 0;
    while (true) {
        const chunk = @min(src.len - off, 65535);
        const is_final: u8 = if (off + chunk >= src.len) 1 else 0;
        try out.append(alloc, is_final);
        const l16: u16 = @intCast(chunk);
        var hdr: [4]u8 = undefined;
        std.mem.writeInt(u16, hdr[0..2], l16, .little);
        std.mem.writeInt(u16, hdr[2..4], ~l16, .little);
        try out.appendSlice(alloc, &hdr);
        if (chunk > 0) try out.appendSlice(alloc, src[off .. off + chunk]);
        off += chunk;
        if (off >= src.len) break;
    }
}

pub fn compressRawDeflate(alloc: std.mem.Allocator, out: *std.ArrayList(u8), src: []const u8) !void {
    if (src.len < 8) {
        try appendStoredBlocks(alloc, out, src);
        return;
    }

    var comp = std.ArrayList(u8).empty;
    defer comp.deinit(alloc);
    try comp.ensureTotalCapacity(alloc, src.len / 2 + 32);

    const head = try alloc.alloc(i32, HASH_SIZE);
    defer alloc.free(head);
    @memset(head, -1);

    const prev = try alloc.alloc(i32, WINDOW_SIZE);
    defer alloc.free(prev);
    @memset(prev, -1);

    var bw = BitWriter{ .alloc = alloc, .out = &comp };
    // BFINAL=1, BTYPE=01 (fixed Huffman) => 0b011 = 3 in LSB-first 3 bits
    try bw.writeBits(3, 3);

    var pos: usize = 0;
    while (pos < src.len) {
        var best_len: usize = 0;
        var best_dist: usize = 0;

        if (pos + MIN_MATCH <= src.len) {
            const h = hash3(src, pos);
            var cand = head[h];
            prev[pos & (WINDOW_SIZE - 1)] = cand;
            head[h] = @intCast(pos);

            const max_len = @min(MAX_MATCH, src.len - pos);
            var chain: usize = 0;
            while (cand >= 0 and chain < 12) : (chain += 1) {
                const cpos: usize = @intCast(cand);
                if (pos - cpos > WINDOW_SIZE) break;
                const dist = pos - cpos;
                if (src[cpos + best_len] == src[pos + best_len] and src[cpos] == src[pos]) {
                    var mlen: usize = 0;
                    while (mlen < max_len and src[cpos + mlen] == src[pos + mlen]) : (mlen += 1) {}
                    if (mlen >= MIN_MATCH and mlen > best_len) {
                        best_len = mlen;
                        best_dist = dist;
                        if (best_len == max_len) break;
                    }
                }
                const next_c = prev[cpos & (WINDOW_SIZE - 1)];
                if (next_c >= cand) break;
                cand = next_c;
            }
        }

        if (best_len >= MIN_MATCH) {
            try emitMatch(&bw, best_len, best_dist);
            var k: usize = 1;
            while (k < best_len) : (k += 1) {
                const p = pos + k;
                if (p + MIN_MATCH <= src.len) {
                    const hk = hash3(src, p);
                    prev[p & (WINDOW_SIZE - 1)] = head[hk];
                    head[hk] = @intCast(p);
                }
            }
            pos += best_len;
        } else {
            try emitFixedLitLen(&bw, src[pos]);
            pos += 1;
        }
    }

    try emitFixedLitLen(&bw, 256); // End of block
    try bw.flush();

    if (comp.items.len < src.len) {
        try out.appendSlice(alloc, comp.items);
    } else {
        try appendStoredBlocks(alloc, out, src);
    }
}

pub fn compressZlib(alloc: std.mem.Allocator, src: []const u8) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(alloc);
    try out.appendSlice(alloc, &[_]u8{ 0x78, 0x9c });
    try compressRawDeflate(alloc, &out, src);
    var adler_be: [4]u8 = undefined;
    std.mem.writeInt(u32, &adler_be, std.hash.Adler32.hash(src), .big);
    try out.appendSlice(alloc, &adler_be);
    return out.toOwnedSlice(alloc);
}

pub fn decompressZlib(alloc: std.mem.Allocator, src: []const u8) ![]u8 {
    if (src.len < 6) return error.ZlibError;
    var reader: std.Io.Reader = .fixed(src);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var flate = std.compress.flate.Decompress.init(&reader, .zlib, &window);
    return flate.reader.allocRemaining(alloc, .limited(128 * 1024 * 1024)) catch return error.ZlibError;
}

pub fn compressGzip(alloc: std.mem.Allocator, src: []const u8) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(alloc);
    try out.appendSlice(alloc, &[_]u8{ 0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x03 });
    try compressRawDeflate(alloc, &out, src);
    var foot: [8]u8 = undefined;
    std.mem.writeInt(u32, foot[0..4], std.hash.Crc32.hash(src), .little);
    std.mem.writeInt(u32, foot[4..8], @truncate(src.len), .little);
    try out.appendSlice(alloc, &foot);
    return out.toOwnedSlice(alloc);
}

pub fn decompressGzip(alloc: std.mem.Allocator, src: []const u8) ![]u8 {
    if (src.len < 18 or src[0] != 0x1f or src[1] != 0x8b) return error.GzipError;
    var reader: std.Io.Reader = .fixed(src);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var flate = std.compress.flate.Decompress.init(&reader, .gzip, &window);
    return flate.reader.allocRemaining(alloc, .limited(128 * 1024 * 1024)) catch return error.GzipError;
}

test "cleanroom deflate zlib and gzip real compression ratio and roundtrip" {
    const alloc = std.testing.allocator;
    const pat = "SundaPyDEFLATE_";
    var raw: [pat.len * 300]u8 = undefined;
    for (0..300) |i| @memcpy(raw[i * pat.len .. (i + 1) * pat.len], pat);

    const zc = try compressZlib(alloc, &raw);
    defer alloc.free(zc);
    try std.testing.expect(zc.len < raw.len / 2);
    const zd = try decompressZlib(alloc, zc);
    defer alloc.free(zd);
    try std.testing.expectEqualSlices(u8, &raw, zd);

    const gc = try compressGzip(alloc, &raw);
    defer alloc.free(gc);
    try std.testing.expect(gc.len < raw.len / 2);
    const gd = try decompressGzip(alloc, gc);
    defer alloc.free(gd);
    try std.testing.expectEqualSlices(u8, &raw, gd);
}
