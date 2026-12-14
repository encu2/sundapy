const std = @import("std");

const BLOCK_MAX: usize = 128 * 1024;
const HASH_BITS = 14;
const HASH_SIZE: usize = 1 << HASH_BITS;
const HASH_MASK: usize = HASH_SIZE - 1;

const DecEntry = struct {
    sym: u8 = 0,
    nb_bits: u5 = 0,
    baseline: u16 = 0,
};

const EncStep = struct {
    cur_state: u8 = 0,
    bits: u16 = 0,
    nb_bits: u5 = 0,
    valid: bool = false,
};

fn FseTables(comptime accuracy_log: u5, comptime num_syms: usize) type {
    const table_size: usize = @as(usize, 1) << accuracy_log;
    return struct {
        dec: [table_size]DecEntry,
        first_state: [num_syms]u8,
        enc: [num_syms][table_size]EncStep,

        fn build(comptime norm: [num_syms]i16) @This() {
            @setEvalBranchQuota(100000);
            var dec: [table_size]DecEntry = @splat(.{});
            var sym_next: [num_syms]u16 = @splat(0);
            var high: usize = table_size - 1;
            for (norm, 0..) |cnt, s| {
                if (cnt == -1) {
                    dec[high].sym = @intCast(s);
                    high -%= 1;
                    sym_next[s] = 1;
                } else {
                    sym_next[s] = @intCast(cnt);
                }
            }
            const step: usize = (table_size >> 1) + (table_size >> 3) + 3;
            const mask: usize = table_size - 1;
            var pos: usize = 0;
            for (norm, 0..) |cnt, s| {
                if (cnt <= 0) continue;
                var c: usize = 0;
                while (c < @as(usize, @intCast(cnt))) : (c += 1) {
                    dec[pos].sym = @intCast(s);
                    pos = (pos + step) & mask;
                    while (pos > high) pos = (pos + step) & mask;
                }
            }
            for (0..table_size) |i| {
                const s = dec[i].sym;
                const ns = sym_next[s];
                sym_next[s] = ns + 1;
                const nb: u5 = accuracy_log - @as(u5, @intCast(std.math.log2_int(u16, ns)));
                dec[i].nb_bits = nb;
                dec[i].baseline = (ns << nb) - @as(u16, table_size);
            }
            var first_state: [num_syms]u8 = @splat(0);
            var seen: [num_syms]bool = @splat(false);
            var enc: [num_syms][table_size]EncStep = undefined;
            for (0..num_syms) |s| {
                for (0..table_size) |st| enc[s][st] = .{};
            }
            for (0..table_size) |st| {
                const e = dec[st];
                if (!seen[e.sym]) {
                    seen[e.sym] = true;
                    first_state[e.sym] = @intCast(st);
                }
                const span: usize = @as(usize, 1) << e.nb_bits;
                for (0..span) |b| {
                    const nxt = @as(usize, e.baseline) + b;
                    if (nxt < table_size) {
                        enc[e.sym][nxt] = .{
                            .cur_state = @intCast(st),
                            .bits = @intCast(b),
                            .nb_bits = e.nb_bits,
                            .valid = true,
                        };
                    }
                }
            }
            return .{ .dec = dec, .first_state = first_state, .enc = enc };
        }
    };
}

const LL_NORM = [36]i16{
    4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2,
    2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1, -1, -1, -1, -1,
};
const OF_NORM = [29]i16{
    1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1,
};
const ML_NORM = [53]i16{
    1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1, -1, -1,
};

const LL_TBL = FseTables(6, 36).build(LL_NORM);
const OF_TBL = FseTables(5, 29).build(OF_NORM);
const ML_TBL = FseTables(6, 53).build(ML_NORM);

const LL_BASE = [36]u32{
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512, 1024, 2048, 4096,
    8192, 16384, 32768, 65536,
};
const LL_BITS = [36]u5{
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12,
    13, 14, 15, 16,
};

const ML_BASE = [53]u32{
    3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18,
    19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34,
    35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051,
    4099, 8195, 16387, 32771, 65539,
};
const ML_BITS = [53]u5{
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11,
    12, 13, 14, 15, 16,
};

const Seq = struct {
    ll: u32,
    ml: u32,
    of_val: u32,
};

const BitBuf = struct {
    alloc: std.mem.Allocator,
    bytes: std.ArrayList(u8) = .empty,
    acc: u64 = 0,
    nbits: u6 = 0,

    fn deinit(self: *BitBuf) void { self.bytes.deinit(self.alloc); }

    fn push(self: *BitBuf, val: u32, count: u5) !void {
        if (count == 0) return;
        const mask: u64 = (@as(u64, 1) << count) - 1;
        self.acc |= (@as(u64, val) & mask) << self.nbits;
        self.nbits += count;
        while (self.nbits >= 8) {
            try self.bytes.append(self.alloc, @truncate(self.acc));
            self.acc >>= 8;
            self.nbits -= 8;
        }
    }

    fn finish(self: *BitBuf) !void {
        try self.push(1, 1); // RFC 8878 sentinel 1 bit
        if (self.nbits > 0) {
            try self.bytes.append(self.alloc, @truncate(self.acc));
            self.acc = 0;
            self.nbits = 0;
        }
    }
};

fn findCode(comptime base: anytype, val: u32) u8 {
    var i: usize = 0;
    while (i + 1 < base.len and val >= base[i + 1]) : (i += 1) {}
    return @intCast(i);
}

inline fn hash4(src: []const u8, pos: usize) usize {
    const v = std.mem.readInt(u32, src[pos..][0..4], .little);
    return @intCast((v *% 2654435761) >> (32 - HASH_BITS));
}

fn isUniform(slice: []const u8) bool {
    if (slice.len < 4) return false;
    const b0 = slice[0];
    for (slice[1..]) |b| if (b != b0) return false;
    return true;
}

fn appendBlockHeader(alloc: std.mem.Allocator, out: *std.ArrayList(u8), size: usize, btype: u24, is_last: bool) !void {
    const hdr: u24 = (@as(u24, @intCast(size)) << 3) | (btype << 1) | @as(u24, if (is_last) 1 else 0);
    try out.appendSlice(alloc, &[_]u8{ @truncate(hdr), @truncate(hdr >> 8), @truncate(hdr >> 16) });
}

fn encodeCompressedBlock(alloc: std.mem.Allocator, out: *std.ArrayList(u8), chunk: []const u8, is_last: bool) !void {
    if (isUniform(chunk)) {
        try appendBlockHeader(alloc, out, chunk.len, 1, is_last);
        try out.append(alloc, chunk[0]);
        return;
    }
    if (chunk.len < 16) {
        try appendBlockHeader(alloc, out, chunk.len, 0, is_last);
        try out.appendSlice(alloc, chunk);
        return;
    }

    const head = try alloc.alloc(i32, HASH_SIZE);
    defer alloc.free(head);
    @memset(head, -1);

    var literals = std.ArrayList(u8).empty;
    defer literals.deinit(alloc);
    var seqs = std.ArrayList(Seq).empty;
    defer seqs.deinit(alloc);

    var pos: usize = 0;
    var anchor: usize = 0;
    while (pos + 4 <= chunk.len) {
        const h = hash4(chunk, pos);
        const cand = head[h];
        head[h] = @intCast(pos);
        if (cand >= 0) {
            const cpos: usize = @intCast(cand);
            const dist = pos - cpos;
            if (dist > 0 and dist <= BLOCK_MAX and std.mem.eql(u8, chunk[cpos .. cpos + 4], chunk[pos .. pos + 4])) {
                var mlen: usize = 4;
                const limit = @min(chunk.len - pos, 65538);
                while (mlen < limit and chunk[cpos + mlen] == chunk[pos + mlen]) : (mlen += 1) {}
                try literals.appendSlice(alloc, chunk[anchor..pos]);
                try seqs.append(alloc, .{
                    .ll = @intCast(pos - anchor),
                    .ml = @intCast(mlen),
                    .of_val = @intCast(dist + 3),
                });
                pos += mlen;
                anchor = pos;
                continue;
            }
        }
        pos += 1;
    }
    try literals.appendSlice(alloc, chunk[anchor..]);

    if (seqs.items.len == 0) {
        try appendBlockHeader(alloc, out, chunk.len, 0, is_last);
        try out.appendSlice(alloc, chunk);
        return;
    }

    var blk_buf = std.ArrayList(u8).empty;
    defer blk_buf.deinit(alloc);

    // 1. Literals section header (Raw_Literals_Block, type = 0)
    const lsize = literals.items.len;
    if (lsize < 32) {
        try blk_buf.append(alloc, @intCast(lsize << 3));
    } else if (lsize < 4096) {
        const h16: u16 = (@as(u16, @intCast(lsize)) << 4) | 0x04;
        try blk_buf.append(alloc, @truncate(h16));
        try blk_buf.append(alloc, @truncate(h16 >> 8));
    } else {
        const h24: u24 = (@as(u24, @intCast(lsize)) << 4) | 0x0C;
        try blk_buf.appendSlice(alloc, &[_]u8{ @truncate(h24), @truncate(h24 >> 8), @truncate(h24 >> 16) });
    }
    try blk_buf.appendSlice(alloc, literals.items);

    // 2. Sequences section header
    const nseq = seqs.items.len;
    if (nseq < 128) {
        try blk_buf.append(alloc, @intCast(nseq));
    } else if (nseq < 32512) {
        const v: u16 = @intCast(nseq - 128);
        try blk_buf.append(alloc, @intCast(0x80 | (v >> 8)));
        try blk_buf.append(alloc, @truncate(v));
    } else {
        try blk_buf.append(alloc, 255);
        const v: u16 = @intCast(nseq - 0x7F00);
        try blk_buf.append(alloc, @truncate(v));
        try blk_buf.append(alloc, @truncate(v >> 8));
    }
    try blk_buf.append(alloc, 0x00); // Predefined FSE modes for LL, OF, ML

    // 3. Sequences backwards bitstream
    var bb = BitBuf{ .alloc = alloc };
    defer bb.deinit();

    const last = seqs.items[nseq - 1];
    const last_ll_c = findCode(LL_BASE, last.ll);
    const last_ml_c = findCode(ML_BASE, last.ml);
    const last_of_c: u5 = @intCast(std.math.log2_int(u32, last.of_val));
    var ll_st: u8 = LL_TBL.first_state[last_ll_c];
    var ml_st: u8 = ML_TBL.first_state[last_ml_c];
    var of_st: u8 = OF_TBL.first_state[last_of_c];

    try bb.push(last.ll - LL_BASE[last_ll_c], LL_BITS[last_ll_c]);
    try bb.push(last.ml - ML_BASE[last_ml_c], ML_BITS[last_ml_c]);
    try bb.push(last.of_val - (@as(u32, 1) << last_of_c), last_of_c);

    var i: usize = nseq - 1;
    while (i > 0) {
        i -= 1;
        const sq = seqs.items[i];
        const ll_c = findCode(LL_BASE, sq.ll);
        const ml_c = findCode(ML_BASE, sq.ml);
        const of_c: u5 = @intCast(std.math.log2_int(u32, sq.of_val));

        const ll_tr = LL_TBL.enc[ll_c][ll_st];
        const ml_tr = ML_TBL.enc[ml_c][ml_st];
        const of_tr = OF_TBL.enc[of_c][of_st];

        try bb.push(of_tr.bits, of_tr.nb_bits);
        try bb.push(ml_tr.bits, ml_tr.nb_bits);
        try bb.push(ll_tr.bits, ll_tr.nb_bits);

        try bb.push(sq.ll - LL_BASE[ll_c], LL_BITS[ll_c]);
        try bb.push(sq.ml - ML_BASE[ml_c], ML_BITS[ml_c]);
        try bb.push(sq.of_val - (@as(u32, 1) << of_c), of_c);

        ll_st = ll_tr.cur_state;
        ml_st = ml_tr.cur_state;
        of_st = of_tr.cur_state;
    }

    try bb.push(ml_st, 6);
    try bb.push(of_st, 5);
    try bb.push(ll_st, 6);
    try bb.finish();
    try blk_buf.appendSlice(alloc, bb.bytes.items);

    if (blk_buf.items.len < chunk.len) {
        try appendBlockHeader(alloc, out, blk_buf.items.len, 2, is_last);
        try out.appendSlice(alloc, blk_buf.items);
    } else {
        try appendBlockHeader(alloc, out, chunk.len, 0, is_last);
        try out.appendSlice(alloc, chunk);
    }
}

pub fn compressFrame(alloc: std.mem.Allocator, src: []const u8) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(alloc);

    try out.appendSlice(alloc, &[_]u8{ 0x28, 0xb5, 0x2f, 0xfd });
    if (src.len <= 255) {
        try out.append(alloc, 0x20);
        try out.append(alloc, @intCast(src.len));
    } else if (src.len <= 65535 + 256) {
        try out.append(alloc, 0x60);
        var fcs2: [2]u8 = undefined;
        std.mem.writeInt(u16, &fcs2, @intCast(src.len - 256), .little);
        try out.appendSlice(alloc, &fcs2);
    } else if (src.len <= std.math.maxInt(u32)) {
        try out.append(alloc, 0xA0);
        var fcs4: [4]u8 = undefined;
        std.mem.writeInt(u32, &fcs4, @intCast(src.len), .little);
        try out.appendSlice(alloc, &fcs4);
    } else {
        try out.append(alloc, 0xE0);
        var fcs8: [8]u8 = undefined;
        std.mem.writeInt(u64, &fcs8, @intCast(src.len), .little);
        try out.appendSlice(alloc, &fcs8);
    }

    if (src.len == 0) {
        try out.appendSlice(alloc, &[_]u8{ 0x01, 0x00, 0x00 });
    } else {
        var off: usize = 0;
        while (off < src.len) {
            const clen = @min(src.len - off, BLOCK_MAX);
            try encodeCompressedBlock(alloc, &out, src[off .. off + clen], off + clen >= src.len);
            off += clen;
        }
    }
    return out.toOwnedSlice(alloc);
}

test "cleanroom zstd compressed block ratio and std.compress.zstd roundtrip" {
    const alloc = std.testing.allocator;
    const pat = "ABCD1234";
    var raw: [pat.len * 512]u8 = undefined;
    for (0..512) |i| @memcpy(raw[i * pat.len .. (i + 1) * pat.len], pat);

    const comp = try compressFrame(alloc, &raw);
    defer alloc.free(comp);
    try std.testing.expect(comp.len < raw.len / 2);

    var dec_out: std.Io.Writer.Allocating = .init(alloc);
    defer dec_out.deinit();
    var in: std.Io.Reader = .fixed(comp);
    var zstd_stream: std.compress.zstd.Decompress = .init(&in, &.{}, .{});
    while (true) {
        _ = zstd_stream.reader.stream(&dec_out.writer, .limited(1024 * 1024)) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
    }
    const dec = try dec_out.toOwnedSlice();
    defer alloc.free(dec);
    try std.testing.expectEqualSlices(u8, &raw, dec);
}
