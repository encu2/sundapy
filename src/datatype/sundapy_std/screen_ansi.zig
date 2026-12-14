const std = @import("std");
const gpu_types = @import("datatype/gpu_types.zig");
const GpuBuffer = gpu_types.GpuBuffer;
const metrics = @import("screen_metrics.zig");
const scale_util = @import("screen_scale.zig");

// ============================================================================
// Screen GUI Terminal ANSI TrueColor 24-bit Renderer
// ============================================================================

pub var ansi_render_buf: [256 * 1024]u8 = undefined;

inline fn safeByte(v: f32) u8 {
    if (!std.math.isFinite(v)) return 0;
    return @intFromFloat(std.math.clamp(v, 0.0, 255.0));
}

pub fn renderAnsiBuffer(buf: *GpuBuffer, w: usize, h: usize) void {
    if (w == 0 or h < 2) return;
    var out_pos: usize = 0;
    const home_seq = "\x1b[H";
    @memcpy(ansi_render_buf[out_pos..][0..home_seq.len], home_seq);
    out_pos += home_seq.len;

    const is_float_rgb = scale_util.detectFloatRgb(buf.data, w, h);
    const src32: [*]const u32 = @ptrCast(@alignCast(buf.data.ptr));
    const effective_h = (h / 2) * 2;
    var y: usize = 0;
    while (y < effective_h) : (y += 2) {
        const y_w = std.math.mul(usize, y, w) catch break;
        const y1_w = std.math.mul(usize, y + 1, w) catch break;
        var x: usize = 0;
        while (x < w) : (x += 1) {
            var tr: u8 = 0;
            var tg: u8 = 0;
            var tb: u8 = 0;
            var br: u8 = 0;
            var bg: u8 = 0;
            var bb: u8 = 0;
            if (is_float_rgb) {
                const top_idx = std.math.mul(usize, y_w +| x, 3) catch break;
                const bot_idx = std.math.mul(usize, y1_w +| x, 3) catch break;
                if (buf.data.len >= 3 and top_idx <= buf.data.len - 3) {
                    tr = safeByte(buf.data[top_idx]);
                    tg = safeByte(buf.data[top_idx + 1]);
                    tb = safeByte(buf.data[top_idx + 2]);
                }
                if (buf.data.len >= 3 and bot_idx <= buf.data.len - 3) {
                    br = safeByte(buf.data[bot_idx]);
                    bg = safeByte(buf.data[bot_idx + 1]);
                    bb = safeByte(buf.data[bot_idx + 2]);
                }
            } else {
                const ti = y_w +| x;
                const bi = y1_w +| x;
                if (ti < buf.data.len) {
                    const p = src32[ti];
                    tr = @truncate((p >> 16) & 0xFF);
                    tg = @truncate((p >> 8) & 0xFF);
                    tb = @truncate(p & 0xFF);
                }
                if (bi < buf.data.len) {
                    const p = src32[bi];
                    br = @truncate((p >> 16) & 0xFF);
                    bg = @truncate((p >> 8) & 0xFF);
                    bb = @truncate(p & 0xFF);
                }
            }

            const pixel_ansi = std.fmt.bufPrint(
                ansi_render_buf[out_pos..],
                "\x1b[38;2;{d};{d};{d}m\x1b[48;2;{d};{d};{d}m▀",
                .{ tr, tg, tb, br, bg, bb },
            ) catch break;
            out_pos += pixel_ansi.len;
        }

        if (out_pos + 10 >= ansi_render_buf.len) break;
        ansi_render_buf[out_pos] = '\x1b';
        ansi_render_buf[out_pos + 1] = '[';
        ansi_render_buf[out_pos + 2] = '0';
        ansi_render_buf[out_pos + 3] = 'm';
        ansi_render_buf[out_pos + 4] = '\n';
        out_pos += 5;
    }

    const cpu_pct = metrics.updateCpuStats();
    const mem_stats = metrics.readMemoryStats();
    const gpu_pct = metrics.getGpuUsagePct();

    const hud_str = std.fmt.bufPrint(
        ansi_render_buf[out_pos..],
        "\x1b[1;36m╔══════════════════════════════════════════════════════════════════════════════╗\x1b[0m\n" ++
            "\x1b[1;36m║\x1b[0m \x1b[1;33mSUNDAPY 4D GPU ENGINE\x1b[0m | \x1b[1;32mFPS: {d:5.1}\x1b[0m | Render: \x1b[1;35m{d:4.2}ms\x1b[0m | Show: \x1b[1;35m{d:4.2}ms\x1b[0m   \x1b[1;36m║\x1b[0m\n" ++
            "\x1b[1;36m║\x1b[0m \x1b[1;32mGPU: {d:4.1}%\x1b[0m | \x1b[1;34mCPU: {d:4.1}%\x1b[0m | \x1b[1;37mRAM: {d:5.1} MB (RSS)\x1b[0m | Frame: \x1b[1;33m{d:5}\x1b[0m              \x1b[1;36m║\x1b[0m\n" ++
            "\x1b[1;36m╚══════════════════════════════════════════════════════════════════════════════╝\x1b[0m\n",
        .{
            metrics.last_fps,
            metrics.last_render_time_ms,
            metrics.last_show_time_ms,
            gpu_pct,
            cpu_pct,
            mem_stats[0],
            metrics.frame_counter,
        },
    ) catch "";
    out_pos += hud_str.len;

    var sent: usize = 0;
    while (sent < out_pos) {
        const rc: isize = @bitCast(std.os.linux.write(1, ansi_render_buf[sent..out_pos].ptr, out_pos - sent));
        if (rc > 0) {
            sent += @intCast(rc);
        } else if (rc == -4 or rc == -11) {
            continue;
        } else break;
    }
}
