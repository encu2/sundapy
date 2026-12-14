const std = @import("std");
const gpu_types = @import("datatype/gpu_types.zig");
const GpuBuffer = gpu_types.GpuBuffer;
const input = @import("screen_input.zig");
const pool = @import("screen_buffer_pool.zig");
const dirty = @import("screen_dirty.zig");
pub const types = @import("screen_x11_types.zig");
pub const init_mod = @import("screen_x11_init.zig");

// Re-export state variables & constants
pub const IPC_PRIVATE = types.IPC_PRIVATE;
pub const IPC_CREAT = types.IPC_CREAT;
pub const IPC_RMID = types.IPC_RMID;

pub var x11_fd = &types.x11_fd;
pub var x11_connected = &types.x11_connected;
pub var x11_win_id = &types.x11_win_id;
pub var x11_gc_id = &types.x11_gc_id;
pub var x11_win_w = &types.x11_win_w;
pub var x11_win_h = &types.x11_win_h;
pub var x11_scale = &types.x11_scale;
pub var x11_img_buf = &types.x11_img_buf;
pub var x11_heap_buf = &types.x11_heap_buf;
pub var x11_shm_supported = &types.x11_shm_supported;
pub var x11_shm_active = &types.x11_shm_active;
pub var x11_shm_opcode = &types.x11_shm_opcode;
pub var x11_shmseg_id = &types.x11_shmseg_id;
pub var x11_shm_id = &types.x11_shm_id;
pub var x11_shm_addr = &types.x11_shm_addr;
pub var wm_protocols = &types.wm_protocols;
pub var wm_delete_window = &types.wm_delete_window;

pub const initX11Window = init_mod.initX11Window;
pub const readXauthCookie = types.readXauthCookie;
pub const readFull = types.readFull;
pub const internAtom = types.internAtom;

pub fn setInputFocus() void {
    if (!types.x11_connected or types.x11_fd < 0) return;
    var focus_buf: [12]u8 = undefined;
    focus_buf[0] = 42;
    focus_buf[1] = 1;
    std.mem.writeInt(u16, focus_buf[2..4], 3, .little);
    std.mem.writeInt(u32, focus_buf[4..8], types.x11_win_id, .little);
    std.mem.writeInt(u32, focus_buf[8..12], 0, .little);
    _ = types.writeFull(types.x11_fd, &focus_buf);
}

pub fn processX11Event(ev_buf: *const [32]u8, is_running_ptr: *bool) void {
    const ev_code = ev_buf[0] & 0x7f;
    @import("screen_x11_present.zig").handleExtendedX11Event(ev_buf);
    if (ev_code == 33) {
        const msg_type = std.mem.readInt(u32, ev_buf[8..12], .little);
        const data0 = std.mem.readInt(u32, ev_buf[16..20], .little);
        if (msg_type == types.wm_protocols and data0 == types.wm_delete_window) {
            is_running_ptr.* = false;
        }
    } else if (ev_code == 2) {
        input.key_states[ev_buf[1]] = true;
    } else if (ev_code == 3) {
        input.key_states[ev_buf[1]] = false;
    } else if (ev_code == 4) {
        setInputFocus();
    } else if (ev_code == 12 or ev_code == 22) {
        // Expose or ConfigureNotify resize: force complete redraw
        dirty.markAllDirty();
    }
}

pub fn renderX11Buffer(buf: *GpuBuffer, w: usize, h: usize, is_running_ptr: *bool) void {
    if (!types.x11_connected or types.x11_fd < 0 or w == 0 or h == 0) return;
    const dest = types.x11_img_buf orelse return;
    const scale = types.x11_scale;
    const win_w = types.x11_win_w;
    const win_h = types.x11_win_h;
    const win_pixels = @as(usize, win_w) * @as(usize, win_h);
    if (win_w == 0 or win_h == 0 or dest.len < win_pixels * 4) return;
    if (@intFromPtr(dest.ptr) % @alignOf(u32) != 0) return;

    const dst32: [*]u32 = @ptrCast(@alignCast(dest.ptr));
    @import("screen_scale.zig").blitToXrgb(dst32, win_w, win_h, buf.data, w, h, scale);

    // Compute dirty regions against previous buffer for partial update scanout
    const prev32 = pool.getPrevBuffer32();
    if (prev32.len == @as(usize, win_w) * win_h) {
        _ = dirty.computeDirtyTiles(dst32, prev32.ptr, win_w, win_h);
    } else {
        dirty.markAllDirty();
    }

    // Perform scanout only if there are dirty regions
    if (!dirty.isClean()) {
        const bbox = dirty.getBoundingBox() orelse dirty.DirtyRect{
            .x = 0,
            .y = 0,
            .w = win_w,
            .h = win_h,
        };

        if (types.x11_shm_active) {
            var shm_pi: [40]u8 = undefined;
            shm_pi[0] = types.x11_shm_opcode;
            shm_pi[1] = 3;
            std.mem.writeInt(u16, shm_pi[2..4], 10, .little);
            std.mem.writeInt(u32, shm_pi[4..8], types.x11_win_id, .little);
            std.mem.writeInt(u32, shm_pi[8..12], types.x11_gc_id, .little);
            std.mem.writeInt(u16, shm_pi[12..14], win_w, .little);
            std.mem.writeInt(u16, shm_pi[14..16], win_h, .little);
            std.mem.writeInt(u16, shm_pi[16..18], bbox.x, .little);
            std.mem.writeInt(u16, shm_pi[18..20], bbox.y, .little);
            std.mem.writeInt(u16, shm_pi[20..22], bbox.w, .little);
            std.mem.writeInt(u16, shm_pi[22..24], bbox.h, .little);
            std.mem.writeInt(u16, shm_pi[24..26], bbox.x, .little);
            std.mem.writeInt(u16, shm_pi[26..28], bbox.y, .little);
            shm_pi[28] = 24;
            shm_pi[29] = 2;
            shm_pi[30] = 0;
            shm_pi[31] = 0;
            std.mem.writeInt(u32, shm_pi[32..36], types.x11_shmseg_id, .little);
            const shm_offset = pool.getScanoutShmOffset();
            std.mem.writeInt(u32, shm_pi[36..40], shm_offset, .little);
            _ = types.writeFull(types.x11_fd, &shm_pi);
        } else {
            const row_bytes: usize = @as(usize, win_w) * 4;
            const rows_per_chunk: u16 = @intCast(std.math.clamp((65535 * 4 - 24) / @max(4, row_bytes), 1, 32));
            var y_cur = @min(win_h, bbox.y);
            const y_end = @min(win_h, bbox.y +| bbox.h);
            while (y_cur < y_end) : (y_cur += rows_per_chunk) {
                const chunk_h = @min(rows_per_chunk, y_end - y_cur);
                const chunk_bytes: usize = row_bytes * chunk_h;
                const pi_hdr_len = 24;
                const total_pi_len: u16 = @intCast((pi_hdr_len + chunk_bytes) / 4);

                var pi_hdr: [24]u8 = undefined;
                pi_hdr[0] = 72; // PutImage
                pi_hdr[1] = 2; // ZPixmap
                std.mem.writeInt(u16, pi_hdr[2..4], total_pi_len, .little);
                std.mem.writeInt(u32, pi_hdr[4..8], types.x11_win_id, .little);
                std.mem.writeInt(u32, pi_hdr[8..12], types.x11_gc_id, .little);
                std.mem.writeInt(u16, pi_hdr[12..14], win_w, .little);
                std.mem.writeInt(u16, pi_hdr[14..16], chunk_h, .little);
                std.mem.writeInt(u16, pi_hdr[16..18], 0, .little);
                std.mem.writeInt(u16, pi_hdr[18..20], y_cur, .little);
                pi_hdr[20] = 0;
                pi_hdr[21] = 24;
                pi_hdr[22] = 0;
                pi_hdr[23] = 0;

                if (!types.writeFull(types.x11_fd, &pi_hdr)) break;
                const data_offset = @as(usize, y_cur) * row_bytes;
                if (!types.writeFull(types.x11_fd, dest[data_offset .. data_offset + chunk_bytes])) break;
            }
        }
    }

    // Zero-allocation buffer rotation & swap
    pool.swapBuffers();
    types.x11_img_buf = pool.getBackBuffer();
    dirty.clearDirty();

    var ev_buf: [64]u8 = undefined;
    var ev_iters: usize = 0;
    while (ev_iters < 512) : (ev_iters += 1) {
        const ev_rc = @as(isize, @bitCast(std.os.linux.recvfrom(types.x11_fd, &ev_buf, 32, std.os.linux.MSG.DONTWAIT, null, null)));
        if (ev_rc == -4) continue;
        if (ev_rc < 32) break;
        processX11Event(ev_buf[0..32], is_running_ptr);
    }
}

pub fn closeX11Window() void {
    input.restoreTerminal();
    pool.deinitPool(std.heap.c_allocator);

    if (types.x11_connected and types.x11_fd >= 0) {
        if (types.x11_shm_active) {
            var detach_buf: [8]u8 = undefined;
            detach_buf[0] = types.x11_shm_opcode;
            detach_buf[1] = 2;
            std.mem.writeInt(u16, detach_buf[2..4], 2, .little);
            std.mem.writeInt(u32, detach_buf[4..8], types.x11_shmseg_id, .little);
            _ = types.writeFull(types.x11_fd, &detach_buf);
        }

        var destroy_buf: [8]u8 = undefined;
        destroy_buf[0] = 4;
        destroy_buf[1] = 0;
        std.mem.writeInt(u16, destroy_buf[2..4], 2, .little);
        std.mem.writeInt(u32, destroy_buf[4..8], types.x11_win_id, .little);
        _ = types.writeFull(types.x11_fd, &destroy_buf);
        _ = std.os.linux.close(types.x11_fd);
        types.x11_fd = -1;
    }
    if (types.x11_shm_addr) |addr| {
        _ = types.shmdt(addr);
        types.x11_shm_addr = null;
    }
    if (types.x11_heap_buf) |b| {
        std.heap.c_allocator.free(b);
        types.x11_heap_buf = null;
    }
    types.x11_img_buf = null;
    types.x11_shm_active = false;
    types.x11_connected = false;
}
