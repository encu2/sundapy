const std = @import("std");
const builtin = @import("builtin");
const gpu_types = @import("datatype/gpu_types.zig");
const GpuBuffer = gpu_types.GpuBuffer;
const p = @import("screen_wayland_proto.zig");
const scale_util = @import("screen_scale.zig");
const gui_input = @import("gui_input.zig");

// ============================================================================
// Cleanroom Pure-Zig Wayland Client (wl_shm + dmabuf/Vulkan hook + HiDPI)
// Connects to $XDG_RUNTIME_DIR/$WAYLAND_DISPLAY or /run/user/$UID/wayland-0
// ============================================================================

pub const connectWaylandSocket = p.connectWaylandSocket;
pub const resolveWaylandSocketPath = p.resolveWaylandSocketPath;

pub const WaylandState = struct {
    fd: i32 = -1,
    connected: bool = false,
    next_id: u32 = 2,
    registry_id: u32 = 0,
    sync_cb_id: u32 = 0,
    compositor_id: u32 = 0,
    compositor_ver: u32 = 1,
    shm_id: u32 = 0,
    xdg_wm_base_id: u32 = 0,
    seat_id: u32 = 0,
    output_id: u32 = 0,
    dmabuf_id: u32 = 0,
    frac_scale_mgr_id: u32 = 0,
    data_dev_mgr_id: u32 = 0,
    surface_id: u32 = 0,
    xdg_surface_id: u32 = 0,
    xdg_toplevel_id: u32 = 0,
    frac_scale_id: u32 = 0,
    pointer_id: u32 = 0,
    keyboard_id: u32 = 0,
    shm_fd: i32 = -1,
    shm_pool_id: u32 = 0,
    buffer_ids: [2]u32 = .{ 0, 0 },
    buf_busy: [2]bool = .{ false, false },
    shm_map: ?[]align(std.heap.page_size_min) u8 = null,
    active_buf: usize = 0,
    width: u32 = 0,
    height: u32 = 0,
    logical_w: u32 = 0,
    logical_h: u32 = 0,
    stride: u32 = 0,
    scale: usize = 1,
    buf_scale: u32 = 1,
    applied_buf_scale: u32 = 1,
    out_phys_w: u32 = 0,
    out_phys_h: u32 = 0,
    out_scale: u32 = 1,
    pending_cfg_w: u32 = 0,
    pending_cfg_h: u32 = 0,
    has_pending_cfg: bool = false,
    resize_pending: bool = false,
    dpi_scale: f32 = 1.0,
    has_pref_scale: bool = false,
    configured: bool = false,
    sync_done: bool = false,
    has_dmabuf: bool = false,
    has_frac_scale: bool = false,
    globals_seen: u32 = 0,
    rx_carry: [1024]u8 = undefined,
    rx_carry_len: usize = 0,
    rx_skip_rem: usize = 0,

    fn allocId(self: *WaylandState) u32 { const id = self.next_id; self.next_id += 1; return id; }

    pub fn bindGlobal(self: *WaylandState, name_id: u32, iface: []const u8, ver: u32) u32 {
        const new_id = self.allocId();
        var mb = p.MsgBuilder.init(self.registry_id, p.WL_REGISTRY_BIND);
        mb.putU32(name_id); mb.putString(iface); mb.putU32(ver); mb.putU32(new_id);
        _ = p.sendBytes(self.fd, mb.finish());
        return new_id;
    }
};

pub var wl_state: WaylandState = .{};

fn readU32(b: []const u8, off: usize) u32 { return std.mem.readInt(u32, b[off..][0..4], .little); }
fn readI32(b: []const u8, off: usize) i32 { return std.mem.readInt(i32, b[off..][0..4], .little); }

fn dispatchEvent(st: *WaylandState, hdr: p.MsgHeader, payload: []const u8, is_running: *bool) void {
    if (hdr.obj_id == p.WL_DISPLAY_ID) {
        if (hdr.opcode == p.WL_DISPLAY_EV_ERROR) is_running.* = false;
        return;
    }
    if (hdr.obj_id == st.sync_cb_id and hdr.opcode == p.WL_CALLBACK_EV_DONE) {
        st.sync_done = true;
        return;
    }
    if (hdr.obj_id == st.registry_id and hdr.opcode == p.WL_REGISTRY_EV_GLOBAL) {
        if (payload.len < 8) return;
        const name_id = readU32(payload, 0);
        var off: usize = 4;
        const iface = p.decodeString(payload, &off) orelse return;
        if (off + 4 > payload.len) return;
        const ver = readU32(payload, off);
        st.globals_seen += 1;
        if (std.mem.eql(u8, iface, "wl_compositor") and st.compositor_id == 0) {
            st.compositor_ver = @min(ver, 4);
            st.compositor_id = st.bindGlobal(name_id, iface, st.compositor_ver);
        } else if (std.mem.eql(u8, iface, "wl_shm") and st.shm_id == 0) {
            st.shm_id = st.bindGlobal(name_id, iface, 1);
        } else if (std.mem.eql(u8, iface, "xdg_wm_base") and st.xdg_wm_base_id == 0) {
            st.xdg_wm_base_id = st.bindGlobal(name_id, iface, @min(ver, 2));
        } else if (std.mem.eql(u8, iface, "wl_seat") and st.seat_id == 0) {
            st.seat_id = st.bindGlobal(name_id, iface, @min(ver, 5));
        } else if (std.mem.eql(u8, iface, "wl_output") and st.output_id == 0) {
            st.output_id = st.bindGlobal(name_id, iface, @min(ver, 3));
        } else if (std.mem.eql(u8, iface, "zwp_linux_dmabuf_v1") and st.dmabuf_id == 0) {
            st.dmabuf_id = st.bindGlobal(name_id, iface, @min(ver, 3));
            st.has_dmabuf = true;
        } else if (std.mem.eql(u8, iface, "wp_fractional_scale_manager_v1") and st.frac_scale_mgr_id == 0) {
            st.frac_scale_mgr_id = st.bindGlobal(name_id, iface, 1);
            st.has_frac_scale = true;
        } else if (std.mem.eql(u8, iface, "wl_data_device_manager") and st.data_dev_mgr_id == 0) {
            st.data_dev_mgr_id = st.bindGlobal(name_id, iface, @min(ver, 3));
        }
        return;
    }
    if (hdr.obj_id == st.output_id and st.output_id != 0) {
        if (hdr.opcode == p.WL_OUTPUT_EV_MODE and payload.len >= 12) {
            const mw = readI32(payload, 4);
            const mh = readI32(payload, 8);
            if ((readU32(payload, 0) & p.WL_OUTPUT_MODE_CURRENT) != 0 and mw > 0 and mh > 0) {
                st.out_phys_w = @intCast(mw);
                st.out_phys_h = @intCast(mh);
            }
        } else if (hdr.opcode == p.WL_OUTPUT_EV_SCALE and payload.len >= 4) {
            const sf = readI32(payload, 0);
            if (sf > 0) {
                st.out_scale = @intCast(sf);
                if (!st.has_pref_scale) st.dpi_scale = @floatFromInt(st.out_scale);
                if (st.logical_w >= 16 and st.logical_h >= 16 and p.computeBufferScale(st.compositor_ver, st.out_scale, st.logical_w, st.logical_h) != st.buf_scale) {
                    if (!st.has_pending_cfg) {
                        st.pending_cfg_w = st.logical_w;
                        st.pending_cfg_h = st.logical_h;
                    }
                    st.resize_pending = true;
                }
            }
        }
        return;
    }
    if (hdr.opcode == p.WL_BUFFER_EV_RELEASE and hdr.obj_id != 0) {
        if (hdr.obj_id == st.buffer_ids[0]) { st.buf_busy[0] = false; return; }
        if (hdr.obj_id == st.buffer_ids[1]) { st.buf_busy[1] = false; return; }
    }
    if (hdr.obj_id == st.xdg_wm_base_id and hdr.opcode == p.XDG_WM_BASE_EV_PING and payload.len >= 4) {
        _ = p.sendU32(st.fd, st.xdg_wm_base_id, p.XDG_WM_BASE_PONG, readU32(payload, 0));
    } else if (hdr.obj_id == st.xdg_surface_id and hdr.opcode == p.XDG_SURFACE_EV_CONFIGURE and payload.len >= 4) {
        _ = p.sendU32(st.fd, st.xdg_surface_id, p.XDG_SURFACE_ACK_CONFIGURE, readU32(payload, 0));
        st.configured = true;
        if (st.has_pending_cfg) {
            st.has_pending_cfg = false;
            if (st.logical_w != 0 and (st.pending_cfg_w != st.logical_w or st.pending_cfg_h != st.logical_h)) st.resize_pending = true;
            gui_input.global_input.onResize(st.pending_cfg_w, st.pending_cfg_h, st.dpi_scale);
        }
    } else if (hdr.obj_id == st.xdg_toplevel_id) {
        if (hdr.opcode == p.XDG_TOPLEVEL_EV_CLOSE) {
            is_running.* = false;
        } else if (hdr.opcode == p.XDG_TOPLEVEL_EV_CONFIGURE and payload.len >= 8) {
            const nw = readI32(payload, 0);
            const nh = readI32(payload, 4);
            if (nw >= 16 and nh >= 16) {
                st.pending_cfg_w = @intCast(std.math.clamp(nw, 16, 8192));
                st.pending_cfg_h = @intCast(std.math.clamp(nh, 16, 8192));
                st.has_pending_cfg = true;
            }
        }
    } else if (hdr.obj_id == st.frac_scale_id and hdr.opcode == p.WP_FRAC_EV_PREFERRED_SCALE and payload.len >= 4) {
        const scale120 = readU32(payload, 0);
        if (scale120 > 0) {
            st.dpi_scale = @as(f32, @floatFromInt(scale120)) / 120.0;
            st.has_pref_scale = true;
            gui_input.global_input.onResize(st.logical_w, st.logical_h, st.dpi_scale);
        }
    } else if (hdr.obj_id == st.pointer_id) {
        if (hdr.opcode == p.WL_POINTER_EV_MOTION and payload.len >= 12) {
            gui_input.global_input.onMouseMove(p.wlFixedToF32(readI32(payload, 4)), p.wlFixedToF32(readI32(payload, 8)));
        } else if (hdr.opcode == p.WL_POINTER_EV_BUTTON and payload.len >= 16) {
            const btn = readU32(payload, 8);
            const mapped: u8 = if (btn >= 0x110 and btn <= 0x114) @intCast(btn - 0x110) else 0;
            gui_input.global_input.onMouseButton(mapped, readU32(payload, 12) != 0);
        } else if (hdr.opcode == p.WL_POINTER_EV_AXIS and payload.len >= 12) {
            const val = p.wlFixedToF32(readI32(payload, 8));
            if (readU32(payload, 4) == 0) gui_input.global_input.onMouseWheel(0, val) else gui_input.global_input.onMouseWheel(val, 0);
        }
    } else if (hdr.obj_id == st.keyboard_id and hdr.opcode == p.WL_KEYBOARD_EV_KEY and payload.len >= 16) {
        gui_input.global_input.onKeyEvdev(readU32(payload, 8), readU32(payload, 12) != 0);
    }
}

pub fn pumpWaylandEvents(st: *WaylandState, is_running: *bool, blocking_timeout_ms: i32) void {
    if (comptime builtin.target.os.tag != .linux) return;
    if (!st.connected or st.fd < 0) return;
    if (blocking_timeout_ms > 0) {
        var pfd = [_]std.posix.pollfd{.{ .fd = st.fd, .events = std.posix.POLL.IN, .revents = 0 }};
        _ = std.posix.poll(&pfd, blocking_timeout_ms) catch return;
    }

    var rx_buf: [9216]u8 = undefined;
    var loops: usize = 0;
    while (loops < 16) : (loops += 1) {
        const carry = @min(st.rx_carry_len, st.rx_carry.len);
        if (carry > 0) @memcpy(rx_buf[0..carry], st.rx_carry[0..carry]);
        const rc: isize = @bitCast(std.os.linux.recvfrom(st.fd, rx_buf[carry..].ptr, rx_buf.len - carry, std.os.linux.MSG.DONTWAIT, null, null));
        if (rc == -4) continue;
        if (rc <= 0) break;
        const n: usize = carry + @as(usize, @intCast(rc));
        st.rx_carry_len = 0;
        var pos: usize = 0;
        if (st.rx_skip_rem > 0) {
            const drop = @min(st.rx_skip_rem, n);
            pos = drop;
            st.rx_skip_rem -= drop;
        }
        while (pos + 8 <= n) {
            const word1 = readU32(&rx_buf, pos + 4);
            const size: usize = word1 >> 16;
            if (size < 8) { pos = n; break; }
            if (pos + size > n) {
                if (size > st.rx_carry.len) { st.rx_skip_rem = (pos + size) - n; pos = n; }
                break;
            }
            const hdr = p.MsgHeader{ .obj_id = readU32(&rx_buf, pos), .opcode = @truncate(word1 & 0xFFFF), .size = @intCast(size) };
            dispatchEvent(st, hdr, rx_buf[pos + 8 .. pos + size], is_running);
            pos += size;
        }
        const rem = n - pos;
        if (rem > 0 and rem <= st.rx_carry.len) { @memcpy(st.rx_carry[0..rem], rx_buf[pos..n]); st.rx_carry_len = rem; }
    }
}

fn destroyShmBuffers(st: *WaylandState) void {
    if (st.connected and st.fd >= 0) {
        for (&st.buffer_ids) |*bid| {
            if (bid.* != 0) { _ = p.sendEmpty(st.fd, bid.*, p.WL_BUFFER_DESTROY); bid.* = 0; }
        }
        if (st.shm_pool_id != 0) { _ = p.sendEmpty(st.fd, st.shm_pool_id, p.WL_SHM_POOL_DESTROY); st.shm_pool_id = 0; }
    }
    if (comptime builtin.target.os.tag == .linux) {
        if (st.shm_map) |m| { _ = std.os.linux.munmap(m.ptr, m.len); st.shm_map = null; }
        if (st.shm_fd >= 0) { _ = std.os.linux.close(st.shm_fd); st.shm_fd = -1; }
    }
}

fn setupShmBuffers(st: *WaylandState, log_w: u32, log_h: u32) bool {
    const bscale = p.computeBufferScale(st.compositor_ver, st.out_scale, log_w, log_h);
    const w = std.math.mul(u32, log_w, bscale) catch return false;
    const h = std.math.mul(u32, log_h, bscale) catch return false;
    const stride = std.math.mul(u32, w, 4) catch return false;
    const frame_bytes = std.math.mul(usize, stride, h) catch return false;
    const pool_bytes = std.math.mul(usize, frame_bytes, 2) catch return false;
    const pool_i32 = std.math.cast(i32, pool_bytes) orelse return false;
    const mapped = p.mapShmMemfd(pool_bytes) orelse return false;

    destroyShmBuffers(st);
    st.shm_fd = mapped.fd; st.shm_map = mapped.map;
    st.logical_w = log_w; st.logical_h = log_h; st.buf_scale = bscale;
    st.width = w; st.height = h; st.stride = stride;
    st.active_buf = 0; st.buf_busy = .{ false, false };

    st.shm_pool_id = st.allocId();
    var cp = p.MsgBuilder.init(st.shm_id, p.WL_SHM_CREATE_POOL);
    cp.putU32(st.shm_pool_id); cp.putI32(pool_i32);
    if (!p.sendMsgWithFd(st.fd, cp.finish(), mapped.fd)) { destroyShmBuffers(st); return false; }

    for (0..2) |bi| {
        st.buffer_ids[bi] = st.allocId();
        if (!p.sendCreateShmBuffer(st.fd, st.shm_pool_id, st.buffer_ids[bi], bi * frame_bytes, w, h, stride)) { destroyShmBuffers(st); return false; }
    }
    if (st.compositor_ver >= 3 and st.buf_scale != st.applied_buf_scale) {
        if (p.sendSetBufferScale(st.fd, st.surface_id, st.buf_scale)) st.applied_buf_scale = st.buf_scale;
    }
    return true;
}

pub fn initWaylandWindow(width: usize, height: usize, title: []const u8) bool {
    if (comptime builtin.target.os.tag != .linux) return false;
    if (p.getEnvSlice("WAYLAND_DISPLAY") == null) return false;
    if (p.getEnvSlice("SUNDAPY_GUI_BACKEND")) |be| {
        if (std.mem.eql(u8, be, "x11") or std.mem.eql(u8, be, "ansi")) return false;
    }
    const fd = connectWaylandSocket() orelse return false;
    wl_state = .{ .fd = fd, .connected = true, .next_id = 2 };

    wl_state.registry_id = wl_state.allocId();
    if (!p.sendU32(fd, p.WL_DISPLAY_ID, p.WL_DISPLAY_GET_REGISTRY, wl_state.registry_id)) { closeWaylandWindow(); return false; }
    wl_state.sync_cb_id = wl_state.allocId();
    _ = p.sendU32(fd, p.WL_DISPLAY_ID, p.WL_DISPLAY_SYNC, wl_state.sync_cb_id);

    var running = true;
    var tries: usize = 0;
    while (!wl_state.sync_done and tries < 20 and running) : (tries += 1) pumpWaylandEvents(&wl_state, &running, 25);
    if (wl_state.compositor_id == 0 or wl_state.shm_id == 0 or wl_state.xdg_wm_base_id == 0) { closeWaylandWindow(); return false; }

    wl_state.surface_id = wl_state.allocId();
    _ = p.sendU32(fd, wl_state.compositor_id, p.WL_COMPOSITOR_CREATE_SURFACE, wl_state.surface_id);
    wl_state.xdg_surface_id = wl_state.allocId();
    _ = p.sendU32x2(fd, wl_state.xdg_wm_base_id, p.XDG_WM_BASE_GET_XDG_SURFACE, wl_state.xdg_surface_id, wl_state.surface_id);
    wl_state.xdg_toplevel_id = wl_state.allocId();
    _ = p.sendU32(fd, wl_state.xdg_surface_id, p.XDG_SURFACE_GET_TOPLEVEL, wl_state.xdg_toplevel_id);
    _ = p.sendString(fd, wl_state.xdg_toplevel_id, p.XDG_TOPLEVEL_SET_TITLE, title);
    _ = p.sendString(fd, wl_state.xdg_toplevel_id, p.XDG_TOPLEVEL_SET_APP_ID, "sundapy");

    if (wl_state.frac_scale_mgr_id != 0) {
        wl_state.frac_scale_id = wl_state.allocId();
        _ = p.sendU32x2(fd, wl_state.frac_scale_mgr_id, p.WP_FRAC_GET_FRACTIONAL_SCALE, wl_state.frac_scale_id, wl_state.surface_id);
    }
    if (wl_state.seat_id != 0) {
        wl_state.pointer_id = wl_state.allocId();
        _ = p.sendU32(fd, wl_state.seat_id, p.WL_SEAT_GET_POINTER, wl_state.pointer_id);
        wl_state.keyboard_id = wl_state.allocId();
        _ = p.sendU32(fd, wl_state.seat_id, p.WL_SEAT_GET_KEYBOARD, wl_state.keyboard_id);
    }

    // Empty initial commit + sync so xdg_surface.configure, wl_output.mode/scale, and fractional scale arrive first.
    _ = p.sendEmpty(fd, wl_state.surface_id, p.WL_SURFACE_COMMIT);
    wl_state.sync_done = false;
    wl_state.sync_cb_id = wl_state.allocId();
    _ = p.sendU32(fd, p.WL_DISPLAY_ID, p.WL_DISPLAY_SYNC, wl_state.sync_cb_id);
    tries = 0;
    while ((!wl_state.sync_done or !wl_state.configured) and tries < 15 and running) : (tries += 1) pumpWaylandEvents(&wl_state, &running, 15);
    if (!running) { closeWaylandWindow(); return false; }

    const eff_scale: f32 = if (wl_state.has_pref_scale and wl_state.dpi_scale > 0.25) wl_state.dpi_scale else @floatFromInt(@max(@as(u32, 1), wl_state.out_scale));
    const mon_w: usize = if (wl_state.out_phys_w > 0) @intFromFloat(@max(1.0, @as(f32, @floatFromInt(wl_state.out_phys_w)) / eff_scale)) else 0;
    const mon_h: usize = if (wl_state.out_phys_h > 0) @intFromFloat(@max(1.0, @as(f32, @floatFromInt(wl_state.out_phys_h)) / eff_scale)) else 0;
    const ds = scale_util.computeDisplaySize(width, height, mon_w, mon_h);
    const has_cfg = wl_state.pending_cfg_w >= 16 and wl_state.pending_cfg_h >= 16;
    const init_w: u32 = if (has_cfg) wl_state.pending_cfg_w else @intCast(std.math.clamp(ds.w, 16, 8192));
    const init_h: u32 = if (has_cfg) wl_state.pending_cfg_h else @intCast(std.math.clamp(ds.h, 16, 8192));
    wl_state.resize_pending = false;
    if (!setupShmBuffers(&wl_state, init_w, init_h)) { closeWaylandWindow(); return false; }
    wl_state.scale = if (init_w == ds.w and init_h == ds.h) ds.scale * @as(usize, wl_state.buf_scale) else 1;
    gui_input.global_input.onResize(init_w, init_h, wl_state.dpi_scale);
    return true;
}

pub fn renderWaylandBuffer(buf: *GpuBuffer, w: usize, h: usize, is_running: *bool) void {
    if (!wl_state.connected) return;
    if (wl_state.resize_pending and wl_state.pending_cfg_w >= 16 and wl_state.pending_cfg_h >= 16) {
        wl_state.resize_pending = false;
        if (setupShmBuffers(&wl_state, wl_state.pending_cfg_w, wl_state.pending_cfg_h)) wl_state.scale = 1;
    }
    if (wl_state.buf_busy[wl_state.active_buf] and !wl_state.buf_busy[wl_state.active_buf ^ 1]) wl_state.active_buf ^= 1;
    const bid = wl_state.buffer_ids[wl_state.active_buf];
    if (bid == 0) return;
    const map = wl_state.shm_map orelse return;
    const frame_bytes: usize = @as(usize, wl_state.stride) * @as(usize, wl_state.height);
    const dst_off = wl_state.active_buf * frame_bytes;
    if (dst_off + frame_bytes > map.len) return;

    const dst32: [*]u32 = @ptrCast(@alignCast(map[dst_off..].ptr));
    scale_util.blitToXrgb(dst32, wl_state.width, wl_state.height, buf.data, w, h, wl_state.scale);
    p.sendAttachAndCommit(wl_state.fd, wl_state.surface_id, bid, wl_state.width, wl_state.height, wl_state.compositor_ver, wl_state.buf_scale);
    wl_state.buf_busy[wl_state.active_buf] = true;
    wl_state.active_buf ^= 1;
    pumpWaylandEvents(&wl_state, is_running, 0);
}

pub fn closeWaylandWindow() void {
    destroyShmBuffers(&wl_state);
    if (comptime builtin.target.os.tag == .linux) {
        if (wl_state.fd >= 0) { _ = std.os.linux.close(wl_state.fd); wl_state.fd = -1; }
    }
    wl_state.connected = false;
}

test "Live Wayland compositor registry handshake (or graceful skip if headless)" {
    if (comptime builtin.target.os.tag != .linux) return;
    const fd = connectWaylandSocket() orelse return;
    var st = WaylandState{ .fd = fd, .connected = true, .next_id = 2 };
    defer _ = std.os.linux.close(fd);

    st.registry_id = st.allocId();
    try std.testing.expect(p.sendU32(fd, p.WL_DISPLAY_ID, p.WL_DISPLAY_GET_REGISTRY, st.registry_id));
    st.sync_cb_id = st.allocId();
    try std.testing.expect(p.sendU32(fd, p.WL_DISPLAY_ID, p.WL_DISPLAY_SYNC, st.sync_cb_id));

    var running = true;
    var i: usize = 0;
    while (!st.sync_done and i < 20 and running) : (i += 1) pumpWaylandEvents(&st, &running, 25);
    try std.testing.expect(running and st.sync_done and st.globals_seen > 0);
    try std.testing.expect(st.compositor_id != 0 and st.shm_id != 0);
}
