const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const gpu_types = @import("datatype/gpu_types.zig");
const GpuBuffer = gpu_types.GpuBuffer;

// ============================================================================
// GPU 2D SDF / Instanced Batch Command Pipeline + SIMD Dirty-Rect Fallback
// Analytic anti-aliased rounded rects, circles, capsules, borders & shadows
// ============================================================================

pub const MAX_SDF_PRIMITIVES: usize = 4096;

pub const SdfKind = enum(u32) {
    rounded_rect = 0,
    circle = 1,
    capsule_line = 2,
    border_rect = 3,
    soft_shadow = 4,
};

/// 48-byte GPU/SIMD-friendly instanced 2D SDF primitive descriptor.
pub const SdfPrimitive = extern struct {
    kind: u32 = 0,
    color_abgr: u32 = 0xFFFF_FFFF,
    x0: f32 = 0,
    y0: f32 = 0,
    x1: f32 = 0, // width for rect/shadow, end_x for capsule, radius for circle
    y1: f32 = 0, // height for rect/shadow, end_y for capsule
    radius: f32 = 0, // corner radius or stroke half-width
    softness: f32 = 1.0, // AA feather or shadow blur radius
    clip_x: f32 = 0,
    clip_y: f32 = 0,
    clip_w: f32 = 1e6,
    clip_h: f32 = 1e6,
};

pub const DirtyBounds = struct {
    x0: i32 = 0,
    y0: i32 = 0,
    x1: i32 = 0,
    y1: i32 = 0,
    valid: bool = false,

    pub fn expand(self: *DirtyBounds, x0: i32, y0: i32, x1: i32, y1: i32) void {
        if (!self.valid) {
            self.x0 = x0;
            self.y0 = y0;
            self.x1 = x1;
            self.y1 = y1;
            self.valid = true;
        } else {
            self.x0 = @min(self.x0, x0);
            self.y0 = @min(self.y0, y0);
            self.x1 = @max(self.x1, x1);
            self.y1 = @max(self.y1, y1);
        }
    }
};

const F4 = @Vector(4, f32);

inline fn splat4(v: f32) F4 {
    return @splat(v);
}

/// Vectorized 4-pixel-wide signed distance evaluation for rounded box.
inline fn sdfRoundedBox4(px: F4, py: F4, cx: f32, cy: f32, hx: f32, hy: f32, r: f32) F4 {
    const qx = @abs(px - splat4(cx)) - splat4(@max(0.0, hx - r));
    const qy = @abs(py - splat4(cy)) - splat4(@max(0.0, hy - r));
    const ox = @max(qx, splat4(0.0));
    const oy = @max(qy, splat4(0.0));
    const outside = @sqrt(ox * ox + oy * oy);
    const inside = @min(@max(qx, qy), splat4(0.0));
    return outside + inside - splat4(r);
}

inline fn sdfCircle4(px: F4, py: F4, cx: f32, cy: f32, r: f32) F4 {
    const dx = px - splat4(cx);
    const dy = py - splat4(cy);
    return @sqrt(dx * dx + dy * dy) - splat4(r);
}

inline fn sdfCapsule4(px: F4, py: F4, ax: f32, ay: f32, bx: f32, by: f32, r: f32) F4 {
    const pax = px - splat4(ax);
    const pay = py - splat4(ay);
    const bax = bx - ax;
    const bay = by - ay;
    const denom = @max(1e-6, bax * bax + bay * bay);
    const h = std.math.clamp((pax * splat4(bax) + pay * splat4(bay)) / splat4(denom), splat4(0.0), splat4(1.0));
    const dx = pax - splat4(bax) * h;
    const dy = pay - splat4(bay) * h;
    return @sqrt(dx * dx + dy * dy) - splat4(r);
}

inline fn blendPixel(dst_argb: u32, src_abgr: u32, cov: f32) u32 {
    const a_src: f32 = @as(f32, @floatFromInt((src_abgr >> 24) & 0xFF)) / 255.0;
    const alpha = std.math.clamp(cov * a_src, 0.0, 1.0);
    if (alpha <= 0.002) return dst_argb;

    const sr: f32 = @floatFromInt(src_abgr & 0xFF);
    const sg: f32 = @floatFromInt((src_abgr >> 8) & 0xFF);
    const sb: f32 = @floatFromInt((src_abgr >> 16) & 0xFF);
    if (alpha >= 0.998) {
        const ri: u32 = @intFromFloat(sr);
        const gi: u32 = @intFromFloat(sg);
        const bi: u32 = @intFromFloat(sb);
        return 0xFF00_0000 | (ri << 16) | (gi << 8) | bi;
    }

    const inv = 1.0 - alpha;
    const dr: f32 = @floatFromInt((dst_argb >> 16) & 0xFF);
    const dg: f32 = @floatFromInt((dst_argb >> 8) & 0xFF);
    const db: f32 = @floatFromInt(dst_argb & 0xFF);
    const rr: u32 = @intFromFloat(std.math.clamp(sr * alpha + dr * inv, 0.0, 255.0));
    const rg: u32 = @intFromFloat(std.math.clamp(sg * alpha + dg * inv, 0.0, 255.0));
    const rb: u32 = @intFromFloat(std.math.clamp(sb * alpha + db * inv, 0.0, 255.0));
    return 0xFF00_0000 | (rr << 16) | (rg << 8) | rb;
}

pub const SdfBatchPipeline = struct {
    items: [MAX_SDF_PRIMITIVES]SdfPrimitive = undefined,
    count: usize = 0,
    dirty: DirtyBounds = .{},

    pub fn begin(self: *SdfBatchPipeline) void {
        self.count = 0;
        self.dirty = .{};
    }

    pub fn push(self: *SdfBatchPipeline, prim: SdfPrimitive) bool {
        if (self.count >= MAX_SDF_PRIMITIVES) return false;
        self.items[self.count] = prim;
        self.count += 1;
        const pad: i32 = @intFromFloat(@ceil(prim.softness + prim.radius + 2.0));
        switch (@as(SdfKind, @enumFromInt(prim.kind))) {
            .rounded_rect, .border_rect, .soft_shadow => {
                const bx0: i32 = @intFromFloat(@floor(prim.x0));
                const by0: i32 = @intFromFloat(@floor(prim.y0));
                const bx1: i32 = @intFromFloat(@ceil(prim.x0 + prim.x1));
                const by1: i32 = @intFromFloat(@ceil(prim.y0 + prim.y1));
                self.dirty.expand(bx0 - pad, by0 - pad, bx1 + pad, by1 + pad);
            },
            .circle => {
                const cx: i32 = @intFromFloat(@floor(prim.x0));
                const cy: i32 = @intFromFloat(@floor(prim.y0));
                const r: i32 = @as(i32, @intFromFloat(@ceil(prim.x1))) + pad;
                self.dirty.expand(cx - r, cy - r, cx + r, cy + r);
            },
            .capsule_line => {
                const bx0: i32 = @intFromFloat(@floor(@min(prim.x0, prim.x1)));
                const by0: i32 = @intFromFloat(@floor(@min(prim.y0, prim.y1)));
                const bx1: i32 = @intFromFloat(@ceil(@max(prim.x0, prim.x1)));
                const by1: i32 = @intFromFloat(@ceil(@max(prim.y0, prim.y1)));
                self.dirty.expand(bx0 - pad, by0 - pad, bx1 + pad, by1 + pad);
            },
        }
        return true;
    }

    /// SIMD 4-pixel-wide dirty-rect software rasterizer (fallback when no GPU SDF swapchain is active).
    pub fn rasterizeSimd(self: *const SdfBatchPipeline, pixels: []u32, width: usize, height: usize) void {
        if (self.count == 0 or !self.dirty.valid or width == 0 or height == 0) return;
        const w_i: i32 = @intCast(width);
        const h_i: i32 = @intCast(height);

        for (self.items[0..self.count]) |p| {
            const pad: i32 = @intFromFloat(@ceil(p.softness + p.radius + 2.0));
            const kind: SdfKind = @enumFromInt(p.kind);
            var rx0: i32 = 0;
            var ry0: i32 = 0;
            var rx1: i32 = w_i;
            var ry1: i32 = h_i;
            switch (kind) {
                .rounded_rect, .border_rect, .soft_shadow => {
                    rx0 = @as(i32, @intFromFloat(@floor(p.x0))) - pad;
                    ry0 = @as(i32, @intFromFloat(@floor(p.y0))) - pad;
                    rx1 = @as(i32, @intFromFloat(@ceil(p.x0 + p.x1))) + pad;
                    ry1 = @as(i32, @intFromFloat(@ceil(p.y0 + p.y1))) + pad;
                },
                .circle => {
                    const r = @as(i32, @intFromFloat(@ceil(p.x1))) + pad;
                    rx0 = @as(i32, @intFromFloat(@floor(p.x0))) - r;
                    ry0 = @as(i32, @intFromFloat(@floor(p.y0))) - r;
                    rx1 = @as(i32, @intFromFloat(@ceil(p.x0))) + r;
                    ry1 = @as(i32, @intFromFloat(@ceil(p.y0))) + r;
                },
                .capsule_line => {
                    rx0 = @as(i32, @intFromFloat(@floor(@min(p.x0, p.x1)))) - pad;
                    ry0 = @as(i32, @intFromFloat(@floor(@min(p.y0, p.y1)))) - pad;
                    rx1 = @as(i32, @intFromFloat(@ceil(@max(p.x0, p.x1)))) + pad;
                    ry1 = @as(i32, @intFromFloat(@ceil(@max(p.y0, p.y1)))) + pad;
                },
            }

            const cx0 = @max(0, @max(rx0, @as(i32, @intFromFloat(@floor(p.clip_x)))));
            const cy0 = @max(0, @max(ry0, @as(i32, @intFromFloat(@floor(p.clip_y)))));
            const cx1 = @min(w_i, @min(rx1, @as(i32, @intFromFloat(@ceil(p.clip_x + p.clip_w)))));
            const cy1 = @min(h_i, @min(ry1, @as(i32, @intFromFloat(@ceil(p.clip_y + p.clip_h)))));
            if (cx0 >= cx1 or cy0 >= cy1) continue;

            const soft = @max(0.5, p.softness);
            const inv_soft = splat4(1.0 / soft);
            const half_w = p.x1 * 0.5;
            const half_h = p.y1 * 0.5;
            const center_x = p.x0 + half_w;
            const center_y = p.y0 + half_h;

            var y: i32 = cy0;
            while (y < cy1) : (y += 1) {
                const row_off = @as(usize, @intCast(y)) * width;
                const py_v = splat4(@as(f32, @floatFromInt(y)) + 0.5);
                var x: i32 = cx0;
                while (x < cx1) : (x += 4) {
                    const fx: f32 = @floatFromInt(x);
                    const px_v: F4 = .{ fx + 0.5, fx + 1.5, fx + 2.5, fx + 3.5 };
                    const dist_v: F4 = switch (kind) {
                        .rounded_rect, .soft_shadow => sdfRoundedBox4(px_v, py_v, center_x, center_y, half_w, half_h, p.radius),
                        .border_rect => @abs(sdfRoundedBox4(px_v, py_v, center_x, center_y, half_w, half_h, p.radius)) - splat4(1.0),
                        .circle => sdfCircle4(px_v, py_v, p.x0, p.y0, p.x1),
                        .capsule_line => sdfCapsule4(px_v, py_v, p.x0, p.y0, p.x1, p.y1, p.radius),
                    };
                    const cov_v = std.math.clamp(splat4(0.5) - dist_v * inv_soft, splat4(0.0), splat4(1.0));
                    inline for (0..4) |lane| {
                        const lx = x + @as(i32, lane);
                        if (lx < cx1) {
                            const cov = cov_v[lane];
                            if (cov > 0.002) {
                                const pidx = row_off + @as(usize, @intCast(lx));
                                if (pidx < pixels.len) {
                                    pixels[pidx] = blendPixel(pixels[pidx], p.color_abgr, cov);
                                }
                            }
                        }
                    }
                }
            }
        }
    }
};

pub var global_sdf: SdfBatchPipeline = .{};

pub fn sdf_begin() anyerror!Dynamic {
    global_sdf.begin();
    return Dynamic.initNone();
}

pub fn sdf_rounded_rect(x: f32, y: f32, w: f32, h: f32, radius: f32, r: u8, g: u8, b: u8, a: u8) bool {
    const abgr: u32 = (@as(u32, a) << 24) | (@as(u32, b) << 16) | (@as(u32, g) << 8) | @as(u32, r);
    return global_sdf.push(.{
        .kind = @intFromEnum(SdfKind.rounded_rect),
        .color_abgr = abgr,
        .x0 = x,
        .y0 = y,
        .x1 = w,
        .y1 = h,
        .radius = radius,
        .softness = 1.0,
    });
}

pub fn sdf_render_to_buffer(buf_dyn: Dynamic, w_dyn: Dynamic, h_dyn: Dynamic) anyerror!Dynamic {
    if (buf_dyn.value != .gpu_buffer_type) return error.TypeError;
    const buf: *GpuBuffer = @ptrCast(@alignCast(buf_dyn.value.gpu_buffer_type));
    const w: usize = if (w_dyn.value == .i64_type) @intCast(std.math.clamp(w_dyn.value.i64_type, 1, 16384)) else 256;
    const h: usize = if (h_dyn.value == .i64_type) @intCast(std.math.clamp(h_dyn.value.i64_type, 1, 16384)) else 256;
    const px: [*]u32 = @ptrCast(@alignCast(buf.data.ptr));
    global_sdf.rasterizeSimd(px[0..@min(w * h, buf.data.len)], w, h);
    return Dynamic.initInt(@intCast(global_sdf.count));
}

test "SdfBatchPipeline SIMD rounded-rect, circle AA, and dirty bounds" {
    var pipe: SdfBatchPipeline = .{};
    pipe.begin();
    try std.testing.expect(pipe.push(.{
        .kind = @intFromEnum(SdfKind.rounded_rect),
        .color_abgr = 0xFF00_80FF, // R=255, G=128, B=0, A=255
        .x0 = 10,
        .y0 = 10,
        .x1 = 40,
        .y1 = 30,
        .radius = 8,
    }));
    try std.testing.expect(pipe.push(.{
        .kind = @intFromEnum(SdfKind.circle),
        .color_abgr = 0xFFFF_0000, // R=0, G=0, B=255, A=255
        .x0 = 48,
        .y0 = 48,
        .x1 = 10,
    }));

    var fb: [64 * 64]u32 = @splat(0xFF00_0000);
    pipe.rasterizeSimd(&fb, 64, 64);

    // Center of rounded rect (30, 25) should be solid orange (ARGB = 0xFFFF8000)
    try std.testing.expectEqual(@as(u32, 0xFFFF_8000), fb[25 * 64 + 30]);
    // Outer corner of bounding box (10, 10) rounded away by r=8 -> stays black!
    try std.testing.expectEqual(@as(u32, 0xFF00_0000), fb[10 * 64 + 10]);
    // Center of circle (48, 48) should be solid blue (ARGB = 0xFF0000FF)
    try std.testing.expectEqual(@as(u32, 0xFF00_00FF), fb[48 * 64 + 48]);
}
