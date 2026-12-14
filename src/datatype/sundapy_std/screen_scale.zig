const std = @import("std");

// ============================================================================
// Shared Display Sizing, Pixel-Format Detection & Fast XRGB8888 Blitter
// Used by both pure-Zig Wayland (wl_shm) and X11 (MIT-SHM / PutImage) backends.
// Zero external dependencies, zero heap allocations per frame.
// ============================================================================

pub const DisplaySize = struct {
    w: u16,
    h: u16,
    /// Exact integer upscale factor when `src_w * scale == w and src_h * scale == h`, else `1`.
    scale: usize,
};

/// Compute a proportional, monitor-aware window size `(w, h)` from a logical
/// framebuffer `(src_w, src_h)` and logical display resolution `(mon_w, mon_h)`.
/// - Small buffers (e.g. 80x40 4D, 320x180 ocean, 320x240 GUI) upscale by an
///   integer factor relative to the monitor so pixels stay crisp and legible.
/// - Large buffers (e.g. 2560x1440 Earth on a 1080p/HiDPI screen) downscale
///   preserving exact aspect ratio so the window stays inside ~85% of the screen.
/// - Pass `mon_w == 0` or `mon_h == 0` when display geometry is unavailable.
pub fn computeDisplaySize(src_w: usize, src_h: usize, mon_w: usize, mon_h: usize) DisplaySize {
    const sw = std.math.clamp(src_w, 1, 16384);
    const sh = std.math.clamp(src_h, 1, 16384);

    const has_mon = (mon_w >= 320 and mon_h >= 240);
    const max_w: usize = if (has_mon) @max(@as(usize, 320), (mon_w * 85) / 100) else 1280;
    const max_h: usize = if (has_mon) @max(@as(usize, 240), (mon_h * 85) / 100) else 720;

    // 1. Oversized framebuffer: fit inside (max_w, max_h) preserving aspect ratio.
    if (sw > max_w or sh > max_h) {
        const lhs: u128 = @as(u128, sw) * @as(u128, max_h);
        const rhs: u128 = @as(u128, max_w) * @as(u128, sh);
        var out_w: usize = undefined;
        var out_h: usize = undefined;
        if (lhs >= rhs) {
            out_w = max_w;
            out_h = @max(@as(usize, 1), @as(usize, @intCast((@as(u128, sh) * @as(u128, max_w)) / @as(u128, sw))));
        } else {
            out_h = max_h;
            out_w = @max(@as(usize, 1), @as(usize, @intCast((@as(u128, sw) * @as(u128, max_h)) / @as(u128, sh))));
        }
        return .{
            .w = @intCast(std.math.clamp(out_w, 16, 16384)),
            .h = @intCast(std.math.clamp(out_h, 16, 16384)),
            .scale = 1,
        };
    }

    // 2. Small framebuffer: integer upscale relative to display (capped for fast software blit).
    const up_w: usize = if (has_mon)
        @min(max_w, @min(@as(usize, 1600), @max(@as(usize, 960), (mon_w * 72) / 100)))
    else
        1280;
    const up_h: usize = if (has_mon)
        @min(max_h, @min(@as(usize, 1000), @max(@as(usize, 600), (mon_h * 72) / 100)))
    else
        720;

    const sx = up_w / sw;
    const sy = up_h / sh;
    const scale: usize = @max(@as(usize, 1), @min(sx, sy));
    return .{
        .w = @intCast(std.math.clamp(sw *| scale, 16, 16384)),
        .h = @intCast(std.math.clamp(sh *| scale, 16, 16384)),
        .scale = scale,
    };
}

pub inline fn safeByteU32(v: f32) u32 {
    if (!std.math.isFinite(v)) return 0;
    return @intFromFloat(std.math.clamp(v, 0.0, 255.0));
}

/// Distinguish packed `0xFFRRGGBB` `u32` pixels (1 word/px, e.g. `gpu.render_3d_earth`)
/// from interleaved `[R, G, B]` `f32` pixels (3 floats/px, e.g. `gpu.render_4d_object`,
/// ocean waves, `GUIEngine`). Valid `[0.0, 255.0]` IEEE-754 `f32` values never have
/// top byte `0xFF` (which denotes negative values `<= -1.7e38`, `-inf`, or `-NaN`).
pub fn detectFloatRgb(data: []const f32, w: usize, h: usize) bool {
    const pixels = std.math.mul(usize, w, h) catch return false;
    const rgb_floats = std.math.mul(usize, pixels, 3) catch return false;
    if (pixels == 0 or data.len < rgb_floats) return false;

    const src32: [*]const u32 = @ptrCast(@alignCast(data.ptr));
    var ff_hits: usize = 0;
    var non_ff_hits: usize = 0;
    var last_ff: u32 = 0;

    const head_n = @min(pixels, 16);
    for (0..head_n) |i| {
        const word = src32[i];
        if (word == 0) continue;
        if ((word >> 24) == 0xFF) {
            ff_hits += 1;
            last_ff = word;
        } else {
            non_ff_hits += 1;
        }
    }

    // Also inspect center and evenly-spaced samples across [head_n..pixels) so a
    // zeroed top-left border does not hide packed ARGB, and a stray `-inf`/`-NaN`
    // (`0xFF800000`/`0xFFC00000`) in a float RGB buffer does not flip the whole frame.
    const center = (h / 2) * w + (w / 2);
    if (center >= head_n and center < pixels) {
        const word = src32[center];
        if (word != 0) {
            if ((word >> 24) == 0xFF) {
                ff_hits += 1;
                last_ff = word;
            } else {
                non_ff_hits += 1;
            }
        }
    }

    const samples: usize = 64;
    if (pixels > head_n) {
        const step = @max(@as(usize, 1), pixels / samples);
        var idx: usize = head_n;
        var checked: usize = 0;
        while (idx < pixels and checked < samples) : ({
            idx += step;
            checked += 1;
        }) {
            if (idx == center) continue;
            const word = src32[idx];
            if (word == 0) continue;
            if ((word >> 24) == 0xFF) {
                ff_hits += 1;
                last_ff = word;
            } else {
                non_ff_hits += 1;
            }
        }
    }
    if (ff_hits == 0 or ff_hits <= non_ff_hits) return true;
    // A single isolated `-inf` or quiet `-NaN` in an otherwise all-zero buffer is float RGB.
    if (ff_hits == 1 and non_ff_hits == 0 and (last_ff == 0xFF80_0000 or last_ff == 0xFFC0_0000)) return true;
    return false;
}

inline fn packFloatPixel(data: []const f32, base: usize) u32 {
    const r = safeByteU32(data[base]);
    const g = safeByteU32(data[base + 1]);
    const b = safeByteU32(data[base + 2]);
    return 0xFF00_0000 | (r << 16) | (g << 8) | b;
}

/// Blit a `GpuBuffer` float/packed-ARGB slice into a `dst_w x dst_h` XRGB8888 target.
/// Supports 1:1 memcpy, exact integer upscale with scanline duplication, and general
/// aspect-preserving fixed-point 32.32 nearest-neighbor downscale/upscale (with black
/// letterbox/pillarbox bars when window aspect differs from source aspect).
pub fn blitToXrgb(
    dst32: [*]u32,
    dst_w: usize,
    dst_h: usize,
    data: []const f32,
    src_w: usize,
    src_h: usize,
    int_scale: usize,
) void {
    if (dst_w == 0 or dst_h == 0 or src_w == 0 or src_h == 0 or data.len == 0) return;

    const src32: [*]const u32 = @ptrCast(@alignCast(data.ptr));
    const is_float_rgb = detectFloatRgb(data, src_w, src_h);
    const dst_pixels = dst_w * dst_h;

    // Path 1: 1:1 fast path
    if (src_w == dst_w and src_h == dst_h) {
        if (!is_float_rgb) {
            const n = @min(dst_pixels, data.len);
            @memcpy(dst32[0..n], src32[0..n]);
            if (n < dst_pixels) @memset(dst32[n..dst_pixels], 0xFF00_0000);
        } else {
            const n = @min(dst_pixels, data.len / 3);
            for (0..n) |i| dst32[i] = packFloatPixel(data, i * 3);
            if (n < dst_pixels) @memset(dst32[n..dst_pixels], 0xFF00_0000);
        }
        return;
    }

    // Path 2: Exact integer upscale fast path (convert each source row once, memcpy repeats)
    if (int_scale > 1 and src_w *| int_scale == dst_w and src_h *| int_scale == dst_h) {
        for (0..src_h) |sy| {
            const first_y = sy * int_scale;
            const first_row = dst32[first_y * dst_w .. (first_y + 1) * dst_w];
            const srow = sy * src_w;
            for (0..src_w) |sx| {
                const pix: u32 = if (is_float_rgb) blk: {
                    const si = (srow + sx) * 3;
                    break :blk if (si + 2 < data.len) packFloatPixel(data, si) else 0xFF00_0000;
                } else blk: {
                    const si = srow + sx;
                    break :blk if (si < data.len) (src32[si] | 0xFF00_0000) else 0xFF00_0000;
                };
                const px = sx * int_scale;
                @memset(first_row[px .. px + int_scale], pix);
            }
            for (1..int_scale) |dy| {
                const rep_off = (first_y + dy) * dst_w;
                @memcpy(dst32[rep_off .. rep_off + dst_w], first_row);
            }
        }
        return;
    }

    // Path 3: General aspect-preserving fixed-point 32.32 scaling (handles downscale & resize)
    const lhs: u128 = @as(u128, src_w) * @as(u128, dst_h);
    const rhs: u128 = @as(u128, dst_w) * @as(u128, src_h);
    var rw: usize = dst_w;
    var rh: usize = dst_h;
    if (lhs > rhs) {
        rh = @max(@as(usize, 1), @as(usize, @intCast((@as(u128, src_h) * @as(u128, dst_w)) / @as(u128, src_w))));
    } else if (rhs > lhs) {
        rw = @max(@as(usize, 1), @as(usize, @intCast((@as(u128, src_w) * @as(u128, dst_h)) / @as(u128, src_h))));
    }
    const ox: usize = (dst_w - rw) / 2;
    const oy: usize = (dst_h - rh) / 2;

    if (oy > 0) @memset(dst32[0 .. oy * dst_w], 0xFF00_0000);
    if (oy + rh < dst_h) @memset(dst32[(oy + rh) * dst_w .. dst_pixels], 0xFF00_0000);

    const step_x: u64 = (@as(u64, @intCast(src_w)) << 32) / @as(u64, @intCast(rw));
    const step_y: u64 = (@as(u64, @intCast(src_h)) << 32) / @as(u64, @intCast(rh));

    var prev_sy: usize = std.math.maxInt(usize);
    var prev_dy: usize = 0;
    var acc_y: u64 = step_y >> 1;
    for (0..rh) |ry| {
        const dy = oy + ry;
        const row_off = dy * dst_w;
        const sy = @min(src_h - 1, @as(usize, @intCast(acc_y >> 32)));
        acc_y += step_y;

        if (sy == prev_sy) {
            const prev_off = prev_dy * dst_w;
            @memcpy(dst32[row_off .. row_off + dst_w], dst32[prev_off .. prev_off + dst_w]);
            continue;
        }
        if (ox > 0) @memset(dst32[row_off .. row_off + ox], 0xFF00_0000);
        if (ox + rw < dst_w) @memset(dst32[row_off + ox + rw .. row_off + dst_w], 0xFF00_0000);

        const srow = sy * src_w;
        var acc_x: u64 = step_x >> 1;
        if (!is_float_rgb) {
            for (0..rw) |rx| {
                const sx = @min(src_w - 1, @as(usize, @intCast(acc_x >> 32)));
                acc_x += step_x;
                const si = srow + sx;
                dst32[row_off + ox + rx] = if (si < data.len) (src32[si] | 0xFF00_0000) else 0xFF00_0000;
            }
        } else {
            for (0..rw) |rx| {
                const sx = @min(src_w - 1, @as(usize, @intCast(acc_x >> 32)));
                acc_x += step_x;
                const si = (srow + sx) * 3;
                dst32[row_off + ox + rx] = if (si + 2 < data.len) packFloatPixel(data, si) else 0xFF00_0000;
            }
        }
        prev_sy = sy;
        prev_dy = dy;
    }
}

test "computeDisplaySize scales 4D, ocean, and earth proportionally" {
    // 1080p logical display
    const d4 = computeDisplaySize(80, 40, 1920, 1080);
    try std.testing.expectEqual(@as(usize, 17), d4.scale);
    try std.testing.expectEqual(@as(u16, 1360), d4.w);
    try std.testing.expectEqual(@as(u16, 680), d4.h);

    const ocean = computeDisplaySize(320, 180, 1920, 1080);
    try std.testing.expectEqual(@as(usize, 4), ocean.scale);
    try std.testing.expectEqual(@as(u16, 1280), ocean.w);
    try std.testing.expectEqual(@as(u16, 720), ocean.h);

    const earth = computeDisplaySize(2560, 1440, 1920, 1080);
    try std.testing.expectEqual(@as(usize, 1), earth.scale);
    try std.testing.expectEqual(@as(u16, 1632), earth.w);
    try std.testing.expectEqual(@as(u16, 918), earth.h);

    // 1080p @ 1.5x HiDPI (logical 1280x720)
    const earth_hidpi = computeDisplaySize(2560, 1440, 1280, 720);
    try std.testing.expect(earth_hidpi.w <= 1088 and earth_hidpi.h <= 612);
    try std.testing.expectEqual(@as(u16, 1088), earth_hidpi.w);
    try std.testing.expectEqual(@as(u16, 612), earth_hidpi.h);

    // Fallback when display geometry unknown
    const fb_ocean = computeDisplaySize(320, 180, 0, 0);
    try std.testing.expectEqual(@as(u16, 1280), fb_ocean.w);
    try std.testing.expectEqual(@as(u16, 720), fb_ocean.h);
    const fb_4d = computeDisplaySize(80, 40, 0, 0);
    try std.testing.expectEqual(@as(u16, 1280), fb_4d.w);
    try std.testing.expectEqual(@as(u16, 640), fb_4d.h);
    const fb_earth = computeDisplaySize(2560, 1440, 0, 0);
    try std.testing.expectEqual(@as(u16, 1280), fb_earth.w);
    try std.testing.expectEqual(@as(u16, 720), fb_earth.h);
}

test "detectFloatRgb distinguishes packed 0xFFRRGGBB inside w*h*3 buffer from float RGB" {
    const w: usize = 8;
    const h: usize = 4;
    var buf: [w * h * 3]f32 = @splat(0.0);

    // Float RGB in [0, 255]
    buf[0] = 12.5;
    buf[1] = 200.0;
    buf[2] = 255.0;
    try std.testing.expect(detectFloatRgb(&buf, w, h));

    // Packed ARGB written by gpu_earth (only first w*h u32 words populated, bottom 2/3 zero)
    @memset(&buf, 0.0);
    const words: [*]u32 = @ptrCast(@alignCast(&buf));
    for (0..w * h) |i| words[i] = 0xFF102030;
    try std.testing.expect(!detectFloatRgb(&buf, w, h));

    // Packed ARGB even when top-left pixels are zeroed (center pixel populated)
    @memset(&buf, 0.0);
    words[(h / 2) * w + (w / 2)] = 0xFF445566;
    try std.testing.expect(!detectFloatRgb(&buf, w, h));

    // Float RGB with stray -inf or -NaN must NOT flip classification to packed ARGB
    @memset(&buf, 100.0);
    buf[0] = -std.math.inf(f32);
    try std.testing.expect(detectFloatRgb(&buf, w, h));
    buf[0] = @bitCast(@as(u32, 0xFFC0_0000));
    buf[3] = @bitCast(@as(u32, 0xFF80_0000));
    try std.testing.expect(detectFloatRgb(&buf, w, h));

    // All-zero float buffer with a single quiet -NaN
    @memset(&buf, 0.0);
    buf[0] = @bitCast(@as(u32, 0xFFC0_0000));
    try std.testing.expect(detectFloatRgb(&buf, w, h));

    // Reused buffer: packed ARGB in [0..w*h) with stale float RGB tail
    @memset(&buf, 128.0);
    for (0..w * h) |i| words[i] = 0xFF0A141E;
    try std.testing.expect(!detectFloatRgb(&buf, w, h));
}

test "blitToXrgb handles packed ARGB downscale without 3x tiling or black bottom" {
    const sw: usize = 4;
    const sh: usize = 4;
    var src: [sw * sh * 3]f32 = @splat(0.0);
    const words: [*]u32 = @ptrCast(@alignCast(&src));
    for (0..sw * sh) |i| {
        const y: u32 = @intCast(i / sw);
        words[i] = 0xFF00_0000 | ((y * 60 + 10) << 16) | 0x0000_8040;
    }

    var dst_same: [sw * sh]u32 = @splat(0);
    blitToXrgb(&dst_same, sw, sh, &src, sw, sh, 1);
    try std.testing.expectEqual(@as(u32, 0xFFBE8040), dst_same[3 * sw + 2]);

    var dst_down: [2 * 2]u32 = @splat(0);
    blitToXrgb(&dst_down, 2, 2, &src, sw, sh, 1);
    try std.testing.expect((dst_down[3] & 0xFFFF) == 0x8040);
    try std.testing.expect((dst_down[3] >> 16) & 0xFF > 100);
}

test "blitToXrgb integer upscale fills entire destination cleanly" {
    var src = [_]f32{ 255.0, 0.0, 0.0, 0.0, 255.0, 0.0, 0.0, 0.0, 255.0, std.math.nan(f32), 128.0, 300.0 };
    var dst: [4 * 4]u32 = @splat(0);
    blitToXrgb(&dst, 4, 4, &src, 2, 2, 2);
    try std.testing.expectEqual(@as(u32, 0xFFFF0000), dst[0]);
    try std.testing.expectEqual(@as(u32, 0xFFFF0000), dst[5]);
    try std.testing.expectEqual(@as(u32, 0xFF00FF00), dst[2]);
    try std.testing.expectEqual(@as(u32, 0xFF0000FF), dst[8]);
    // NaN clamped safely to 0, 300 clamped safely to 255
    try std.testing.expectEqual(@as(u32, 0xFF0080FF), dst[15]);
}
