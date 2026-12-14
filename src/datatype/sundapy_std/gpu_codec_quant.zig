const std = @import("std");

// ============================================================================
// High-Ratio Dynamic Range Quantization Codecs (INT8, INT4, FP16, Block-Quant)
// Yields 2x to 8x VRAM reduction with high numerical fidelity
// ============================================================================

pub const BLOCK_SIZE: usize = 16;

// ----------------------------------------------------------------------------
// INT8 Linear Dynamic Range Quantization (4.0x compression)
// ----------------------------------------------------------------------------

fn finiteMinMax(slice: []const f32) struct { min: f32, max: f32, valid: bool } {
    var min_v: f32 = 0.0;
    var max_v: f32 = 0.0;
    var found = false;
    for (slice) |v| {
        if (!std.math.isFinite(v)) continue;
        if (!found) {
            min_v = v;
            max_v = v;
            found = true;
        } else {
            if (v < min_v) min_v = v;
            if (v > max_v) max_v = v;
        }
    }
    return .{ .min = min_v, .max = max_v, .valid = found };
}

pub fn quant8Compress(allocator: std.mem.Allocator, data: []const f32) ![]u8 {
    const count = data.len;
    const count_u32 = std.math.cast(u32, count) orelse return error.InputTooLarge;
    if (count == 0) {
        const out = try allocator.alloc(u8, 12);
        std.mem.writeInt(u32, out[0..4], 0, .little);
        @memset(out[4..12], 0);
        return out;
    }

    const mm = finiteMinMax(data);
    const min_val = mm.min;
    const max_val = mm.max;

    const out_buf = try allocator.alloc(u8, 12 + count);
    errdefer allocator.free(out_buf);

    std.mem.writeInt(u32, out_buf[0..4], count_u32, .little);
    std.mem.writeInt(u32, out_buf[4..8], @bitCast(min_val), .little);
    std.mem.writeInt(u32, out_buf[8..12], @bitCast(max_val), .little);

    const range = max_val - min_val;
    if (!mm.valid or !std.math.isFinite(range) or range <= 1e-12) {
        @memset(out_buf[12 .. 12 + count], 0);
        return out_buf;
    }

    const inv_scale: f32 = 255.0 / range;
    for (data, 0..) |v, idx| {
        if (!std.math.isFinite(v)) {
            out_buf[12 + idx] = 0;
            continue;
        }
        const normalized = (v - min_val) * inv_scale;
        const clamped = if (std.math.isFinite(normalized)) @min(255.0, @max(0.0, normalized)) else 0.0;
        out_buf[12 + idx] = @intFromFloat(@round(clamped));
    }

    return out_buf;
}

pub fn quant8DecompressInto(comp_data: []const u8, out_slice: []f32) !void {
    if (comp_data.len < 12) return error.InvalidData;
    const count: usize = std.mem.readInt(u32, comp_data[0..4], .little);
    if (count > out_slice.len) return error.BufferTooSmall;
    if (count == 0) return;

    const min_u32 = std.mem.readInt(u32, comp_data[4..8], .little);
    const max_u32 = std.mem.readInt(u32, comp_data[8..12], .little);
    const min_val: f32 = @bitCast(min_u32);
    const max_val: f32 = @bitCast(max_u32);

    if (count > comp_data.len - 12) return error.TruncatedStream;
    const payload = comp_data[12 .. 12 + count];

    const range = max_val - min_val;
    if (!std.math.isFinite(range) or range <= 1e-12) {
        @memset(out_slice[0..count], min_val);
        return;
    }

    const scale: f32 = range / 255.0;
    for (payload, 0..) |q, idx| {
        out_slice[idx] = min_val + (@as(f32, @floatFromInt(q)) * scale);
    }
}

// ----------------------------------------------------------------------------
// INT4 Packed Nibble Quantization (8.0x compression)
// ----------------------------------------------------------------------------

pub fn quant4Compress(allocator: std.mem.Allocator, data: []const f32) ![]u8 {
    const count = data.len;
    const count_u32 = std.math.cast(u32, count) orelse return error.InputTooLarge;
    if (count == 0) {
        const out = try allocator.alloc(u8, 12);
        std.mem.writeInt(u32, out[0..4], 0, .little);
        @memset(out[4..12], 0);
        return out;
    }

    const mm = finiteMinMax(data);
    const min_val = mm.min;
    const max_val = mm.max;

    const packed_len = (count / 2) + (count % 2);
    const out_buf = try allocator.alloc(u8, 12 + packed_len);
    errdefer allocator.free(out_buf);

    std.mem.writeInt(u32, out_buf[0..4], count_u32, .little);
    std.mem.writeInt(u32, out_buf[4..8], @bitCast(min_val), .little);
    std.mem.writeInt(u32, out_buf[8..12], @bitCast(max_val), .little);

    const range = max_val - min_val;
    if (!mm.valid or !std.math.isFinite(range) or range <= 1e-12) {
        @memset(out_buf[12 .. 12 + packed_len], 0);
        return out_buf;
    }

    const inv_scale: f32 = 15.0 / range;
    var i: usize = 0;
    while (i < count) : (i += 2) {
        const v0 = data[i];
        const n0 = if (std.math.isFinite(v0)) (v0 - min_val) * inv_scale else 0.0;
        const c0 = if (std.math.isFinite(n0)) @round(@min(15.0, @max(0.0, n0))) else 0.0;
        const q0: u8 = @intFromFloat(c0);

        var q1: u8 = 0;
        if (i + 1 < count) {
            const v1 = data[i + 1];
            const n1 = if (std.math.isFinite(v1)) (v1 - min_val) * inv_scale else 0.0;
            const c1 = if (std.math.isFinite(n1)) @round(@min(15.0, @max(0.0, n1))) else 0.0;
            q1 = @intFromFloat(c1);
        }

        out_buf[12 + (i / 2)] = (q0 & 0x0F) | ((q1 & 0x0F) << 4);
    }

    return out_buf;
}

pub fn quant4DecompressInto(comp_data: []const u8, out_slice: []f32) !void {
    if (comp_data.len < 12) return error.InvalidData;
    const count: usize = std.mem.readInt(u32, comp_data[0..4], .little);
    if (count > out_slice.len) return error.BufferTooSmall;
    if (count == 0) return;

    const min_u32 = std.mem.readInt(u32, comp_data[4..8], .little);
    const max_u32 = std.mem.readInt(u32, comp_data[8..12], .little);
    const min_val: f32 = @bitCast(min_u32);
    const max_val: f32 = @bitCast(max_u32);

    const packed_len = (count / 2) + (count % 2);
    if (packed_len > comp_data.len - 12) return error.TruncatedStream;
    const payload = comp_data[12 .. 12 + packed_len];

    const range = max_val - min_val;
    if (!std.math.isFinite(range) or range <= 1e-12) {
        @memset(out_slice[0..count], min_val);
        return;
    }

    const scale: f32 = range / 15.0;
    var i: usize = 0;
    while (i < count) : (i += 2) {
        const b = payload[i / 2];
        const q0 = b & 0x0F;
        const q1 = (b >> 4) & 0x0F;

        out_slice[i] = min_val + (@as(f32, @floatFromInt(q0)) * scale);
        if (i + 1 < count) {
            out_slice[i + 1] = min_val + (@as(f32, @floatFromInt(q1)) * scale);
        }
    }
}

// ----------------------------------------------------------------------------
// FP16 Half-Precision Codec (2.0x compression, IEEE 754)
// ----------------------------------------------------------------------------

pub fn fp16Compress(allocator: std.mem.Allocator, data: []const f32) ![]u8 {
    const count = data.len;
    const count_u32 = std.math.cast(u32, count) orelse return error.InputTooLarge;
    const payload_bytes = try std.math.mul(usize, count, 2);
    const total_bytes = try std.math.add(usize, 4, payload_bytes);
    const out_buf = try allocator.alloc(u8, total_bytes);
    errdefer allocator.free(out_buf);

    std.mem.writeInt(u32, out_buf[0..4], count_u32, .little);
    for (data, 0..) |v, idx| {
        const h: f16 = @floatCast(v);
        const u: u16 = @bitCast(h);
        std.mem.writeInt(u16, out_buf[4 + idx * 2 ..][0..2], u, .little);
    }
    return out_buf;
}

pub fn fp16DecompressInto(comp_data: []const u8, out_slice: []f32) !void {
    if (comp_data.len < 4) return error.InvalidData;
    const count: usize = std.mem.readInt(u32, comp_data[0..4], .little);
    if (count > out_slice.len) return error.BufferTooSmall;
    if (count > (comp_data.len - 4) / 2) return error.TruncatedStream;

    for (0..count) |idx| {
        const u = std.mem.readInt(u16, comp_data[4 + idx * 2 ..][0..2], .little);
        const h: f16 = @bitCast(u);
        out_slice[idx] = @floatCast(h);
    }
}

// ----------------------------------------------------------------------------
// Block-Floating-Point Micro-scaling Codec (5.33x compression)
// ----------------------------------------------------------------------------

pub fn blockQuantCompress(allocator: std.mem.Allocator, data: []const f32) ![]u8 {
    const count = data.len;
    const count_u32 = std.math.cast(u32, count) orelse return error.InputTooLarge;
    const num_blocks = if (count == 0) 0 else ((count - 1) / BLOCK_SIZE) + 1;
    const blk_bytes = try std.math.mul(usize, num_blocks, 12);
    const total_bytes = try std.math.add(usize, 6, blk_bytes);
    const out_buf = try allocator.alloc(u8, total_bytes);
    errdefer allocator.free(out_buf);

    std.mem.writeInt(u32, out_buf[0..4], count_u32, .little);
    std.mem.writeInt(u16, out_buf[4..6], @intCast(BLOCK_SIZE), .little);

    var offset: usize = 6;
    var b_idx: usize = 0;
    while (b_idx < num_blocks) : (b_idx += 1) {
        const start = b_idx * BLOCK_SIZE;
        const end = @min(start + BLOCK_SIZE, count);
        const blk_slice = data[start..end];

        const mm = finiteMinMax(blk_slice);
        const b_min = mm.min;
        const b_max = mm.max;

        const h_min: f16 = @floatCast(b_min);
        const h_max: f16 = @floatCast(b_max);
        std.mem.writeInt(u16, out_buf[offset .. offset + 2][0..2], @bitCast(h_min), .little);
        std.mem.writeInt(u16, out_buf[offset + 2 .. offset + 4][0..2], @bitCast(h_max), .little);
        offset += 4;

        const b_range = b_max - b_min;
        const valid_range = mm.valid and std.math.isFinite(b_range) and b_range > 1e-12;
        const inv_s: f32 = if (valid_range) 15.0 / b_range else 0.0;

        var k: usize = 0;
        while (k < BLOCK_SIZE) : (k += 2) {
            const v0 = if (start + k < count) data[start + k] else b_min;
            const q0: u8 = if (valid_range and std.math.isFinite(v0)) blk: {
                const n0 = (v0 - b_min) * inv_s;
                break :blk if (std.math.isFinite(n0)) @intFromFloat(@round(@min(15.0, @max(0.0, n0)))) else 0;
            } else 0;

            const v1 = if (start + k + 1 < count) data[start + k + 1] else b_min;
            const q1: u8 = if (valid_range and std.math.isFinite(v1)) blk: {
                const n1 = (v1 - b_min) * inv_s;
                break :blk if (std.math.isFinite(n1)) @intFromFloat(@round(@min(15.0, @max(0.0, n1)))) else 0;
            } else 0;

            out_buf[offset + (k / 2)] = (q0 & 0x0F) | ((q1 & 0x0F) << 4);
        }
        offset += (BLOCK_SIZE / 2);
    }

    return out_buf;
}

pub fn blockQuantDecompressInto(comp_data: []const u8, out_slice: []f32) !void {
    if (comp_data.len < 6) return error.InvalidData;
    const count: usize = std.mem.readInt(u32, comp_data[0..4], .little);
    if (count > out_slice.len) return error.BufferTooSmall;
    if (count == 0) return;

    const blk_size: usize = std.mem.readInt(u16, comp_data[4..6], .little);
    if (blk_size != BLOCK_SIZE) return error.UnsupportedBlockSize;
    const num_blocks = ((count - 1) / blk_size) + 1;
    if (num_blocks > (comp_data.len - 6) / 12) return error.TruncatedStream;

    var offset: usize = 6;
    for (0..num_blocks) |b_idx| {
        if (offset + 12 > comp_data.len) return error.TruncatedStream;
        const u_min = std.mem.readInt(u16, comp_data[offset .. offset + 2][0..2], .little);
        const u_max = std.mem.readInt(u16, comp_data[offset + 2 .. offset + 4][0..2], .little);
        offset += 4;

        const h_min: f16 = @bitCast(u_min);
        const h_max: f16 = @bitCast(u_max);
        const b_min: f32 = @floatCast(h_min);
        const b_max: f32 = @floatCast(h_max);
        const b_range = b_max - b_min;
        const s: f32 = b_range / 15.0;

        const start = b_idx * blk_size;
        var k: usize = 0;
        while (k < blk_size) : (k += 2) {
            const b = comp_data[offset + (k / 2)];
            const q0 = b & 0x0F;
            const q1 = (b >> 4) & 0x0F;

            if (start + k < count) {
                out_slice[start + k] = b_min + (@as(f32, @floatFromInt(q0)) * s);
            }
            if (start + k + 1 < count) {
                out_slice[start + k + 1] = b_min + (@as(f32, @floatFromInt(q1)) * s);
            }
        }
        offset += (blk_size / 2);
    }
}
