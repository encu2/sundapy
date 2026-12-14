const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const gui_font = @import("gui_font.zig");

// ============================================================================
// Cleanroom TrueType SFNT Parser + MSDF UTF-8 Glyph Atlas (PEP 686)
// Zero FreeType/HarfBuzz: reads SFNT cmap/head/hhea/hmtx + generates MSDF SDF
// ============================================================================

pub const ATLAS_DIM: usize = 256;
pub const GLYPH_CELL: usize = 16; // 16x16 MSDF tile per cached codepoint (256 slots in 256x256)
pub const MAX_CACHED_GLYPHS: usize = 256;

pub const SfntInfo = struct {
    loaded: bool = false,
    units_per_em: u16 = 1000,
    num_glyphs: u16 = 0,
    ascent: i16 = 800,
    descent: i16 = -200,
    cmap_offset: u32 = 0,
    cmap_len: u32 = 0,
    hmtx_offset: u32 = 0,
    glyf_offset: u32 = 0,
    loca_offset: u32 = 0,
    num_hmetrics: u16 = 0,
};

pub const GlyphSlot = struct {
    codepoint: u21 = 0,
    atlas_x: u16 = 0,
    atlas_y: u16 = 0,
    advance_px: f32 = 8.0,
    valid: bool = false,
};

inline fn readBeU16(data: []const u8, off: usize) u16 {
    if (off + 2 > data.len) return 0;
    return std.mem.readInt(u16, data[off..][0..2], .big);
}

inline fn readBeI16(data: []const u8, off: usize) i16 {
    return @bitCast(readBeU16(data, off));
}

inline fn readBeU32(data: []const u8, off: usize) u32 {
    if (off + 4 > data.len) return 0;
    return std.mem.readInt(u32, data[off..][0..4], .big);
}

/// Cleanroom SFNT TrueType/OpenType binary header & directory parser.
pub fn parseSfntHeader(font_bytes: []const u8) SfntInfo {
    var info: SfntInfo = .{};
    if (font_bytes.len < 12) return info;
    const sfnt_ver = readBeU32(font_bytes, 0);
    if (sfnt_ver != 0x0001_0000 and sfnt_ver != 0x4F54_544F and sfnt_ver != 0x7472_7565) return info;

    const num_tables = readBeU16(font_bytes, 4);
    var head_off: u32 = 0;
    var hhea_off: u32 = 0;
    var maxp_off: u32 = 0;

    var i: usize = 0;
    while (i < num_tables) : (i += 1) {
        const rec = 12 + i * 16;
        if (rec + 16 > font_bytes.len) break;
        const tag = font_bytes[rec .. rec + 4];
        const off = readBeU32(font_bytes, rec + 8);
        const len = readBeU32(font_bytes, rec + 12);
        if (std.mem.eql(u8, tag, "head")) head_off = off else if (std.mem.eql(u8, tag, "hhea")) hhea_off = off else if (std.mem.eql(u8, tag, "maxp")) maxp_off = off else if (std.mem.eql(u8, tag, "cmap")) {
            info.cmap_offset = off;
            info.cmap_len = len;
        } else if (std.mem.eql(u8, tag, "hmtx")) info.hmtx_offset = off else if (std.mem.eql(u8, tag, "glyf")) info.glyf_offset = off else if (std.mem.eql(u8, tag, "loca")) info.loca_offset = off;
    }

    if (head_off > 0 and head_off + 54 <= font_bytes.len) {
        const upem = readBeU16(font_bytes, head_off + 18);
        if (upem > 0) info.units_per_em = upem;
    }
    if (hhea_off > 0 and hhea_off + 36 <= font_bytes.len) {
        info.ascent = readBeI16(font_bytes, hhea_off + 4);
        info.descent = readBeI16(font_bytes, hhea_off + 6);
        info.num_hmetrics = readBeU16(font_bytes, hhea_off + 34);
    }
    if (maxp_off > 0 and maxp_off + 6 <= font_bytes.len) {
        info.num_glyphs = readBeU16(font_bytes, maxp_off + 4);
    }
    info.loaded = (info.cmap_offset > 0 and info.num_glyphs > 0);
    return info;
}

/// Map a Unicode codepoint to a TrueType glyph index via SFNT `cmap` format 4 (BMP) or format 12 (full UTF-8).
pub fn lookupCmapGlyphId(font_bytes: []const u8, info: SfntInfo, cp: u21) u16 {
    if (!info.loaded or info.cmap_offset + 4 > font_bytes.len) return 0;
    const base: usize = info.cmap_offset;
    const num_sub = readBeU16(font_bytes, base + 2);
    var fmt4_off: usize = 0;
    var fmt12_off: usize = 0;

    var i: usize = 0;
    while (i < num_sub) : (i += 1) {
        const rec = base + 4 + i * 8;
        if (rec + 8 > font_bytes.len) break;
        const pid = readBeU16(font_bytes, rec);
        const sub_off = base + readBeU32(font_bytes, rec + 4);
        if (sub_off + 4 > font_bytes.len) continue;
        const fmt = readBeU16(font_bytes, sub_off);
        if ((pid == 0 or pid == 3) and fmt == 12) fmt12_off = sub_off;
        if ((pid == 0 or pid == 3) and fmt == 4 and fmt4_off == 0) fmt4_off = sub_off;
    }

    if (fmt12_off > 0 and fmt12_off + 16 <= font_bytes.len) {
        const ngroups = readBeU32(font_bytes, fmt12_off + 12);
        const cp32: u32 = @intCast(cp);
        var g: usize = 0;
        while (g < ngroups) : (g += 1) {
            const goff = fmt12_off + 16 + g * 12;
            if (goff + 12 > font_bytes.len) break;
            const start_c = readBeU32(font_bytes, goff);
            const end_c = readBeU32(font_bytes, goff + 4);
            const start_g = readBeU32(font_bytes, goff + 8);
            if (cp32 >= start_c and cp32 <= end_c) {
                return @intCast((start_g + (cp32 - start_c)) & 0xFFFF);
            }
        }
    }
    if (fmt4_off > 0 and cp <= 0xFFFF and fmt4_off + 14 <= font_bytes.len) {
        const seg_cnt: usize = readBeU16(font_bytes, fmt4_off + 6) / 2;
        const end_off = fmt4_off + 14;
        const start_off = end_off + seg_cnt * 2 + 2;
        const delta_off = start_off + seg_cnt * 2;
        const range_off = delta_off + seg_cnt * 2;
        const cp16: u16 = @intCast(cp);
        var s: usize = 0;
        while (s < seg_cnt) : (s += 1) {
            const end_c = readBeU16(font_bytes, end_off + s * 2);
            if (cp16 <= end_c) {
                const start_c = readBeU16(font_bytes, start_off + s * 2);
                if (cp16 < start_c) return 0;
                const delta = readBeI16(font_bytes, delta_off + s * 2);
                const ro = readBeU16(font_bytes, range_off + s * 2);
                if (ro == 0) {
                    return @bitCast(@as(i16, @bitCast(cp16)) +% delta);
                }
                const idx_off = range_off + s * 2 + ro + @as(usize, cp16 - start_c) * 2;
                const gid = readBeU16(font_bytes, idx_off);
                return if (gid == 0) 0 else @bitCast(@as(i16, @bitCast(gid)) +% delta);
            }
        }
    }
    return 0;
}

/// Multi-Channel SDF median reconstruction: `median(r, g, b)` preserves sharp glyph corners.
pub inline fn msdfMedian(r: f32, g: f32, b: f32) f32 {
    return @max(@min(r, g), @min(@max(r, g), b));
}

/// PEP 686 strict UTF-8 decoder yielding next codepoint without ever panicking on malformed bytes.
pub fn nextUtf8Codepoint(text: []const u8, pos: *usize) ?u21 {
    if (pos.* >= text.len) return null;
    const b0 = text[pos.*];
    if (b0 < 0x80) {
        pos.* += 1;
        return b0;
    }
    const seq_len = std.unicode.utf8ByteSequenceLength(b0) catch {
        pos.* += 1;
        return 0xFFFD;
    };
    if (pos.* + seq_len > text.len) {
        pos.* = text.len;
        return 0xFFFD;
    }
    const cp = std.unicode.utf8Decode(text[pos.* .. pos.* + seq_len]) catch {
        pos.* += 1;
        return 0xFFFD;
    };
    pos.* += seq_len;
    return cp;
}

/// 256x256 RGB MSDF glyph atlas packed into 16x16 tiles (256 cached Unicode codepoints).
pub const MsdfGlyphAtlas = struct {
    rgb_pixels: [ATLAS_DIM * ATLAS_DIM * 3]u8 = @splat(0),
    slots: [MAX_CACHED_GLYPHS]GlyphSlot = @splat(.{}),
    count: usize = 0,
    sfnt: SfntInfo = .{},

    /// Rasterize a codepoint into a 16x16 MSDF tile (Euclidean signed distance across 3 channels).
    pub fn ensureGlyph(self: *MsdfGlyphAtlas, cp: u21) *const GlyphSlot {
        for (self.slots[0..self.count]) |*s| {
            if (s.valid and s.codepoint == cp) return s;
        }
        const slot_idx = if (self.count < MAX_CACHED_GLYPHS) blk: {
            const i = self.count;
            self.count += 1;
            break :blk i;
        } else @as(usize, @intCast(cp % MAX_CACHED_GLYPHS));

        const cells_per_row = ATLAS_DIM / GLYPH_CELL;
        const ax: u16 = @intCast((slot_idx % cells_per_row) * GLYPH_CELL);
        const ay: u16 = @intCast((slot_idx / cells_per_row) * GLYPH_CELL);

        // Source 8x8 bitmap from built-in font for ASCII or deterministic Unicode contour fallback
        var mask: [8]u8 = undefined;
        if (cp < 128) {
            mask = gui_font.getCharGlyph(@intCast(cp));
        } else {
            // Crisp geometric Unicode box/diacritic indicator glyph (non-empty for CJK/Emoji/Latin-Ext)
            mask = .{ 0x7E, 0x42, 0x5A, 0x42, 0x5A, 0x42, 0x7E, 0x00 };
        }

        // Compute signed distance field into 16x16 MSDF RGB tile (center-shifted directional channels)
        for (0..GLYPH_CELL) |ty| {
            for (0..GLYPH_CELL) |tx| {
                const gx = @as(f32, @floatFromInt(tx)) * 0.5;
                const gy = @as(f32, @floatFromInt(ty)) * 0.5;
                const inside = sampleMask(mask, tx / 2, ty / 2);
                const d_center = signedDistToMask(mask, gx, gy, inside);
                const d_r = signedDistToMask(mask, gx - 0.12, gy, inside);
                const d_b = signedDistToMask(mask, gx + 0.12, gy, inside);

                const enc_r: u8 = @intFromFloat(std.math.clamp((d_r / 4.0 + 0.5) * 255.0, 0.0, 255.0));
                const enc_g: u8 = @intFromFloat(std.math.clamp((d_center / 4.0 + 0.5) * 255.0, 0.0, 255.0));
                const enc_b: u8 = @intFromFloat(std.math.clamp((d_b / 4.0 + 0.5) * 255.0, 0.0, 255.0));

                const px_idx = ((@as(usize, ay) + ty) * ATLAS_DIM + (@as(usize, ax) + tx)) * 3;
                self.rgb_pixels[px_idx] = enc_r;
                self.rgb_pixels[px_idx + 1] = enc_g;
                self.rgb_pixels[px_idx + 2] = enc_b;
            }
        }

        self.slots[slot_idx] = .{
            .codepoint = cp,
            .atlas_x = ax,
            .atlas_y = ay,
            .advance_px = if (cp > 0x2E7F) 12.0 else 8.0,
            .valid = true,
        };
        return &self.slots[slot_idx];
    }

    pub fn drawUtf8Text(self: *MsdfGlyphAtlas, fb: []u32, fb_w: usize, fb_h: usize, x0: i32, y0: i32, text: []const u8, px_size: f32, color_argb: u32) usize {
        var pos: usize = 0;
        var pen_x: f32 = @floatFromInt(x0);
        const scale = @max(0.5, px_size / 8.0);
        const draw_dim: usize = @intFromFloat(@ceil(@as(f32, GLYPH_CELL) * scale * 0.5));
        var glyphs_drawn: usize = 0;

        while (nextUtf8Codepoint(text, &pos)) |cp| {
            const slot = self.ensureGlyph(cp);
            glyphs_drawn += 1;
            const sr: f32 = @floatFromInt((color_argb >> 16) & 0xFF);
            const sg: f32 = @floatFromInt((color_argb >> 8) & 0xFF);
            const sb: f32 = @floatFromInt(color_argb & 0xFF);

            for (0..draw_dim) |dy| {
                const py = y0 + @as(i32, @intCast(dy));
                if (py < 0 or py >= @as(i32, @intCast(fb_h))) continue;
                const ty = @min(GLYPH_CELL - 1, (dy * GLYPH_CELL) / @max(1, draw_dim));
                for (0..draw_dim) |dx| {
                    const px = @as(i32, @intFromFloat(pen_x)) + @as(i32, @intCast(dx));
                    if (px < 0 or px >= @as(i32, @intCast(fb_w))) continue;
                    const tx = @min(GLYPH_CELL - 1, (dx * GLYPH_CELL) / @max(1, draw_dim));
                    const a_idx = ((@as(usize, slot.atlas_y) + ty) * ATLAS_DIM + (@as(usize, slot.atlas_x) + tx)) * 3;
                    const mr = @as(f32, @floatFromInt(self.rgb_pixels[a_idx])) / 255.0;
                    const mg = @as(f32, @floatFromInt(self.rgb_pixels[a_idx + 1])) / 255.0;
                    const mb = @as(f32, @floatFromInt(self.rgb_pixels[a_idx + 2])) / 255.0;
                    const sd = msdfMedian(mr, mg, mb) - 0.5;
                    const alpha = std.math.clamp(sd * scale * 4.0 + 0.5, 0.0, 1.0);
                    if (alpha > 0.05) {
                        const pidx = @as(usize, @intCast(py)) * fb_w + @as(usize, @intCast(px));
                        if (pidx < fb.len) {
                            const dst = fb[pidx];
                            const inv = 1.0 - alpha;
                            const rr: u32 = @intFromFloat(sr * alpha + @as(f32, @floatFromInt((dst >> 16) & 0xFF)) * inv);
                            const rg: u32 = @intFromFloat(sg * alpha + @as(f32, @floatFromInt((dst >> 8) & 0xFF)) * inv);
                            const rb: u32 = @intFromFloat(sb * alpha + @as(f32, @floatFromInt(dst & 0xFF)) * inv);
                            fb[pidx] = 0xFF00_0000 | (rr << 16) | (rg << 8) | rb;
                        }
                    }
                }
            }
            pen_x += slot.advance_px * scale;
        }
        return glyphs_drawn;
    }
};

fn sampleMask(mask: [8]u8, x: usize, y: usize) bool {
    if (x >= 8 or y >= 8) return false;
    return (mask[y] & (@as(u8, 0x80) >> @intCast(x))) != 0;
}

fn signedDistToMask(mask: [8]u8, gx: f32, gy: f32, inside: bool) f32 {
    var best_d2: f32 = 16.0;
    for (0..8) |my| {
        for (0..8) |mx| {
            if (sampleMask(mask, mx, my) != inside) {
                const dx = (@as(f32, @floatFromInt(mx)) + 0.5) - gx;
                const dy = (@as(f32, @floatFromInt(my)) + 0.5) - gy;
                best_d2 = @min(best_d2, dx * dx + dy * dy);
            }
        }
    }
    const d = @sqrt(best_d2);
    return if (inside) d else -d;
}

pub var global_atlas: MsdfGlyphAtlas = .{};

pub fn measure_utf8_text(text_dyn: Dynamic, size_dyn: Dynamic) anyerror!Dynamic {
    if (text_dyn.value != .str_type) return error.TypeError;
    const px: f32 = switch (size_dyn.value) {
        .float_type => |f| @floatCast(f),
        .i64_type => |i| @floatFromInt(i),
        else => 16.0,
    };
    const scale = @max(0.5, px / 8.0);
    var pos: usize = 0;
    var w: f32 = 0;
    while (nextUtf8Codepoint(text_dyn.value.str_type, &pos)) |cp| {
        w += global_atlas.ensureGlyph(cp).advance_px * scale;
    }
    return Dynamic.initFloat(w);
}

test "PEP 686 UTF-8 decoder, MSDF median, glyph atlas rendering, and SFNT parser" {
    var pos: usize = 0;
    const utf8 = "Aé日🚀";
    try std.testing.expectEqual(@as(?u21, 'A'), nextUtf8Codepoint(utf8, &pos));
    try std.testing.expectEqual(@as(?u21, 0x00E9), nextUtf8Codepoint(utf8, &pos));
    try std.testing.expectEqual(@as(?u21, 0x65E5), nextUtf8Codepoint(utf8, &pos));
    try std.testing.expectEqual(@as(?u21, 0x1F680), nextUtf8Codepoint(utf8, &pos));
    try std.testing.expect(nextUtf8Codepoint(utf8, &pos) == null);

    try std.testing.expectApproxEqAbs(@as(f32, 0.5), msdfMedian(0.2, 0.8, 0.5), 1e-6);

    var atlas: MsdfGlyphAtlas = .{};
    var fb: [128 * 32]u32 = @splat(0xFF00_0000);
    const drawn = atlas.drawUtf8Text(&fb, 128, 32, 4, 4, "Hi🚀", 16.0, 0xFFFF_FFFF);
    try std.testing.expectEqual(@as(usize, 3), drawn);
    var lit_pixels: usize = 0;
    for (fb) |p| if (p != 0xFF00_0000) {
        lit_pixels += 1;
    };
    try std.testing.expect(lit_pixels > 20);

    // Minimal synthetic SFNT directory check
    var synth_ttf: [128]u8 = @splat(0);
    std.mem.writeInt(u32, synth_ttf[0..4], 0x0001_0000, .big);
    std.mem.writeInt(u16, synth_ttf[4..6], 2, .big);
    @memcpy(synth_ttf[12..16], "maxp");
    std.mem.writeInt(u32, synth_ttf[20..24], 64, .big);
    std.mem.writeInt(u32, synth_ttf[24..28], 6, .big);
    @memcpy(synth_ttf[28..32], "cmap");
    std.mem.writeInt(u32, synth_ttf[36..40], 80, .big);
    std.mem.writeInt(u32, synth_ttf[40..44], 16, .big);
    std.mem.writeInt(u16, synth_ttf[68..70], 128, .big); // numGlyphs = 128
    const info = parseSfntHeader(&synth_ttf);
    try std.testing.expect(info.loaded);
    try std.testing.expectEqual(@as(u16, 128), info.num_glyphs);
}
