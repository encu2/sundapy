const std = @import("std");
const builtin = @import("builtin");

// ============================================================================
// Cleanroom Pure-Zig Wayland Binary Wire Protocol Encoder / Decoder
// Zero libwayland-client: direct Linux AF_UNIX + SCM_RIGHTS + memfd_create
// ============================================================================

pub const WL_DISPLAY_ID: u32 = 1;

// wl_display opcodes & events
pub const WL_DISPLAY_SYNC: u16 = 0;
pub const WL_DISPLAY_GET_REGISTRY: u16 = 1;
pub const WL_DISPLAY_EV_ERROR: u16 = 0;
pub const WL_DISPLAY_EV_DELETE_ID: u16 = 1;

// wl_registry opcodes & events
pub const WL_REGISTRY_BIND: u16 = 0;
pub const WL_REGISTRY_EV_GLOBAL: u16 = 0;

// wl_callback events
pub const WL_CALLBACK_EV_DONE: u16 = 0;

// wl_compositor / wl_surface opcodes
pub const WL_COMPOSITOR_CREATE_SURFACE: u16 = 0;
pub const WL_SURFACE_DESTROY: u16 = 0;
pub const WL_SURFACE_ATTACH: u16 = 1;
pub const WL_SURFACE_DAMAGE: u16 = 2;
pub const WL_SURFACE_COMMIT: u16 = 6;
pub const WL_SURFACE_SET_BUFFER_SCALE: u16 = 8;
pub const WL_SURFACE_DAMAGE_BUFFER: u16 = 9;

// wl_output events & mode flags
pub const WL_OUTPUT_EV_MODE: u16 = 1;
pub const WL_OUTPUT_EV_DONE: u16 = 2;
pub const WL_OUTPUT_EV_SCALE: u16 = 3;
pub const WL_OUTPUT_MODE_CURRENT: u32 = 1;

// wl_shm / wl_shm_pool / wl_buffer
pub const WL_SHM_CREATE_POOL: u16 = 0;
pub const WL_SHM_POOL_CREATE_BUFFER: u16 = 0;
pub const WL_SHM_POOL_DESTROY: u16 = 1;
pub const WL_BUFFER_DESTROY: u16 = 0;
pub const WL_SHM_FORMAT_ARGB8888: u32 = 0;
pub const WL_SHM_FORMAT_XRGB8888: u32 = 1;
pub const WL_BUFFER_EV_RELEASE: u16 = 0;

// xdg_wm_base / xdg_surface / xdg_toplevel
pub const XDG_WM_BASE_GET_XDG_SURFACE: u16 = 2;
pub const XDG_WM_BASE_PONG: u16 = 3;
pub const XDG_WM_BASE_EV_PING: u16 = 0;
pub const XDG_SURFACE_GET_TOPLEVEL: u16 = 1;
pub const XDG_SURFACE_ACK_CONFIGURE: u16 = 4;
pub const XDG_SURFACE_EV_CONFIGURE: u16 = 0;
pub const XDG_TOPLEVEL_SET_TITLE: u16 = 2;
pub const XDG_TOPLEVEL_SET_APP_ID: u16 = 3;
pub const XDG_TOPLEVEL_EV_CONFIGURE: u16 = 0;
pub const XDG_TOPLEVEL_EV_CLOSE: u16 = 1;

// wl_seat / wl_pointer / wl_keyboard
pub const WL_SEAT_GET_POINTER: u16 = 0;
pub const WL_SEAT_GET_KEYBOARD: u16 = 1;
pub const WL_POINTER_EV_ENTER: u16 = 0;
pub const WL_POINTER_EV_MOTION: u16 = 2;
pub const WL_POINTER_EV_BUTTON: u16 = 3;
pub const WL_POINTER_EV_AXIS: u16 = 4;
pub const WL_KEYBOARD_EV_KEY: u16 = 3;
pub const WL_KEYBOARD_EV_MODIFIERS: u16 = 4;

// wp_fractional_scale_manager_v1 / wp_fractional_scale_v1
pub const WP_FRAC_GET_FRACTIONAL_SCALE: u16 = 1;
pub const WP_FRAC_EV_PREFERRED_SCALE: u16 = 0;

// zwp_linux_dmabuf_v1 (Vulkan/DMA-BUF zero-copy swapchain hook)
pub const ZWP_DMABUF_CREATE_PARAMS: u16 = 1;
pub const ZWP_DMABUF_PARAMS_ADD: u16 = 1;
pub const ZWP_DMABUF_PARAMS_CREATE_IMMED: u16 = 3;

pub const MsgHeader = struct { obj_id: u32, opcode: u16, size: u16 };

pub const MsgBuilder = struct {
    buf: [512]u8 = undefined,
    len: usize = 0,

    pub fn init(obj_id: u32, opcode: u16) MsgBuilder {
        var b = MsgBuilder{ .len = 8 };
        std.mem.writeInt(u32, b.buf[0..4], obj_id, .little);
        std.mem.writeInt(u16, b.buf[4..6], opcode, .little);
        std.mem.writeInt(u16, b.buf[6..8], 8, .little);
        return b;
    }

    pub fn putU32(self: *MsgBuilder, v: u32) void {
        if (self.len + 4 > self.buf.len) return;
        std.mem.writeInt(u32, self.buf[self.len..][0..4], v, .little);
        self.len += 4;
    }

    pub fn putI32(self: *MsgBuilder, v: i32) void {
        self.putU32(@bitCast(v));
    }

    pub fn putString(self: *MsgBuilder, s: []const u8) void {
        const str_len: u32 = @intCast(s.len + 1); // includes NUL
        const padded: usize = (str_len + 3) & ~@as(usize, 3);
        if (self.len + 4 + padded > self.buf.len) return;
        self.putU32(str_len);
        @memset(self.buf[self.len .. self.len + padded], 0);
        @memcpy(self.buf[self.len .. self.len + s.len], s);
        self.len += padded;
    }

    pub fn finish(self: *MsgBuilder) []const u8 {
        std.mem.writeInt(u16, self.buf[6..8], @intCast(self.len), .little);
        return self.buf[0..self.len];
    }
};

pub fn decodeHeader(bytes: []const u8) ?MsgHeader {
    if (bytes.len < 8) return null;
    const obj_id = std.mem.readInt(u32, bytes[0..4], .little);
    const word1 = std.mem.readInt(u32, bytes[4..8], .little);
    const opcode: u16 = @truncate(word1 & 0xFFFF);
    const size: u16 = @truncate(word1 >> 16);
    if (size < 8 or size > bytes.len) return null;
    return .{ .obj_id = obj_id, .opcode = opcode, .size = size };
}

pub fn wlFixedToF32(fixed: i32) f32 {
    return @as(f32, @floatFromInt(fixed)) / 256.0;
}

pub fn decodeString(payload: []const u8, offset: *usize) ?[]const u8 {
    if (offset.* + 4 > payload.len) return null;
    const raw_len = std.mem.readInt(u32, payload[offset.*..][0..4], .little);
    offset.* += 4;
    if (raw_len == 0) return "";
    const padded = (raw_len + 3) & ~@as(usize, 3);
    if (offset.* + padded > payload.len) return null;
    const slice = payload[offset.* .. offset.* + raw_len - 1];
    offset.* += padded;
    return slice;
}

pub fn sendBytes(fd: i32, data: []const u8) bool {
    if (comptime builtin.target.os.tag != .linux) return false;
    var sent: usize = 0;
    while (sent < data.len) {
        const rc: isize = @bitCast(std.os.linux.sendto(fd, data[sent..].ptr, data.len - sent, std.os.linux.MSG.NOSIGNAL, null, 0));
        if (rc > 0) {
            sent += @intCast(rc);
        } else if (rc == -4) {
            continue;
        } else return false;
    }
    return true;
}

/// Send a Wayland wire message with an attached file descriptor via Linux `sendmsg` (`SCM_RIGHTS`).
pub fn sendMsgWithFd(fd: i32, data: []const u8, pass_fd: i32) bool {
    if (comptime builtin.target.os.tag != .linux) return false;
    const cmsg_align: usize = @sizeOf(usize);
    const hdr_len: usize = ((@sizeOf(usize) + 8) + cmsg_align - 1) & ~(cmsg_align - 1);
    const cmsg_len: usize = hdr_len + @sizeOf(i32);
    const cmsg_space: usize = (cmsg_len + cmsg_align - 1) & ~(cmsg_align - 1);

    var ctrl_buf: [64]u8 align(@alignOf(usize)) = @splat(0);
    // struct cmsghdr { size_t cmsg_len; int cmsg_level; int cmsg_type; }
    std.mem.writeInt(usize, ctrl_buf[0..@sizeOf(usize)], cmsg_len, .little);
    std.mem.writeInt(i32, ctrl_buf[@sizeOf(usize)..][0..4], std.os.linux.SOL.SOCKET, .little);
    std.mem.writeInt(i32, ctrl_buf[@sizeOf(usize) + 4 ..][0..4], 1, .little); // SCM_RIGHTS = 1
    std.mem.writeInt(i32, ctrl_buf[hdr_len..][0..4], pass_fd, .little);

    var iov = [_]std.posix.iovec_const{.{ .base = data.ptr, .len = data.len }};
    const msg = std.os.linux.msghdr_const{
        .name = null,
        .namelen = 0,
        .iov = &iov,
        .iovlen = 1,
        .control = &ctrl_buf,
        .controllen = @intCast(cmsg_space),
        .flags = 0,
    };
    while (true) {
        const rc: isize = @bitCast(std.os.linux.sendmsg(fd, &msg, std.os.linux.MSG.NOSIGNAL));
        if (rc == -4) continue;
        return rc >= 0;
    }
}

/// Create an anonymous Linux shared-memory fd backed by RAM via `memfd_create` + `ftruncate`.
pub fn createShmMemfd(size_bytes: usize) ?i32 {
    if (comptime builtin.target.os.tag != .linux) return null;
    const MFD_CLOEXEC: u32 = 1;
    const rc: isize = @bitCast(std.os.linux.memfd_create("sundapy-wl-shm", MFD_CLOEXEC));
    if (rc < 0) return null;
    const fd: i32 = @intCast(rc);
    const trc: isize = @bitCast(std.os.linux.ftruncate(fd, @intCast(size_bytes)));
    if (trc < 0) {
        _ = std.os.linux.close(fd);
        return null;
    }
    return fd;
}

/// Build `zwp_linux_dmabuf_v1` zero-copy GPU buffer parameter messages for Vulkan/DRM swapchain handoff.
pub fn encodeDmabufCreateImmed(
    params_id: u32,
    new_buf_id: u32,
    width: i32,
    height: i32,
    drm_format: u32,
    flags: u32,
) MsgBuilder {
    var b = MsgBuilder.init(params_id, ZWP_DMABUF_PARAMS_CREATE_IMMED);
    b.putU32(new_buf_id);
    b.putI32(width);
    b.putI32(height);
    b.putU32(drm_format);
    b.putU32(flags);
    _ = b.finish();
    return b;
}

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;

pub fn getEnvSlice(name: [*:0]const u8) ?[]const u8 {
    const raw = getenv(name) orelse return null;
    return std.mem.span(raw);
}

pub fn resolveWaylandSocketPath(buf: *[108]u8) ?[]const u8 {
    if (comptime builtin.target.os.tag != .linux) return null;
    const disp: []const u8 = getEnvSlice("WAYLAND_DISPLAY") orelse "wayland-0";
    if (disp.len == 0) return null;
    if (disp[0] == '/') {
        if (disp.len >= buf.len) return null;
        @memcpy(buf[0..disp.len], disp);
        return buf[0..disp.len];
    }
    if (getEnvSlice("XDG_RUNTIME_DIR")) |rt_s| {
        if (rt_s.len > 0) return std.fmt.bufPrint(buf, "{s}/{s}", .{ rt_s, disp }) catch null;
    }
    const uid = std.os.linux.getuid();
    return std.fmt.bufPrint(buf, "/run/user/{d}/{s}", .{ uid, disp }) catch null;
}

pub fn connectWaylandSocket() ?i32 {
    if (comptime builtin.target.os.tag != .linux) return null;
    var path_buf: [108]u8 = undefined;
    const sock_path = resolveWaylandSocketPath(&path_buf) orelse return null;

    const sock_rc: isize = @bitCast(std.os.linux.socket(std.os.linux.AF.UNIX, std.os.linux.SOCK.STREAM | std.os.linux.SOCK.CLOEXEC, 0));
    if (sock_rc < 0) return null;
    const fd: i32 = @intCast(sock_rc);

    var addr: std.os.linux.sockaddr.un = undefined;
    addr.family = std.os.linux.AF.UNIX;
    @memset(&addr.path, 0);
    if (sock_path.len >= addr.path.len) {
        _ = std.os.linux.close(fd);
        return null;
    }
    @memcpy(addr.path[0..sock_path.len], sock_path);
    const addr_len: std.posix.socklen_t = @intCast(@sizeOf(std.os.linux.sa_family_t) + sock_path.len + 1);
    const conn_rc: isize = @bitCast(std.os.linux.connect(fd, @ptrCast(&addr), addr_len));
    if (conn_rc < 0) {
        _ = std.os.linux.close(fd);
        return null;
    }
    return fd;
}

pub fn mapShmMemfd(size_bytes: usize) ?struct { fd: i32, map: []align(std.heap.page_size_min) u8 } {
    if (comptime builtin.target.os.tag != .linux) return null;
    const mfd = createShmMemfd(size_bytes) orelse return null;
    const map_rc = std.os.linux.mmap(null, size_bytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, mfd, 0);
    const map_signed: isize = @bitCast(map_rc);
    if (map_signed < 0 and map_signed > -4096) {
        _ = std.os.linux.close(mfd);
        return null;
    }
    const base_ptr: [*]align(std.heap.page_size_min) u8 = @ptrFromInt(map_rc);
    @memset(base_ptr[0..size_bytes], 0);
    return .{ .fd = mfd, .map = base_ptr[0..size_bytes] };
}

pub fn sendEmpty(fd: i32, obj: u32, op: u16) bool { var mb = MsgBuilder.init(obj, op); return sendBytes(fd, mb.finish()); }
pub fn sendU32(fd: i32, obj: u32, op: u16, a: u32) bool { var mb = MsgBuilder.init(obj, op); mb.putU32(a); return sendBytes(fd, mb.finish()); }
pub fn sendU32x2(fd: i32, obj: u32, op: u16, a: u32, b: u32) bool { var mb = MsgBuilder.init(obj, op); mb.putU32(a); mb.putU32(b); return sendBytes(fd, mb.finish()); }
pub fn sendString(fd: i32, obj: u32, op: u16, s: []const u8) bool { var mb = MsgBuilder.init(obj, op); mb.putString(s); return sendBytes(fd, mb.finish()); }
pub fn sendSetBufferScale(fd: i32, surface_id: u32, scale: u32) bool { var mb = encodeSetBufferScale(surface_id, scale); return sendBytes(fd, mb.finish()); }

pub fn computeBufferScale(compositor_ver: u32, out_scale: u32, log_w: u32, log_h: u32) u32 {
    if (compositor_ver < 3 or out_scale <= 1) return 1;
    var s: u32 = @min(out_scale, 4);
    while (s > 1) : (s -= 1) {
        const bw = std.math.mul(u32, log_w, s) catch continue;
        const bh = std.math.mul(u32, log_h, s) catch continue;
        if (bw <= 8192 and bh <= 8192) return s;
    }
    return 1;
}

pub fn encodeSetBufferScale(surface_id: u32, scale: u32) MsgBuilder {
    var mb = MsgBuilder.init(surface_id, WL_SURFACE_SET_BUFFER_SCALE);
    mb.putI32(@intCast(@max(@as(u32, 1), scale)));
    _ = mb.finish();
    return mb;
}

pub fn sendAttachAndCommit(fd: i32, surface_id: u32, buf_id: u32, w: u32, h: u32, compositor_ver: u32, buf_scale: u32) void {
    var att = MsgBuilder.init(surface_id, WL_SURFACE_ATTACH);
    att.putU32(buf_id);
    att.putI32(0);
    att.putI32(0);
    _ = sendBytes(fd, att.finish());
    const use_buf_dmg = compositor_ver >= 4;
    const sc: u32 = @max(@as(u32, 1), buf_scale);
    var dmg = MsgBuilder.init(surface_id, if (use_buf_dmg) WL_SURFACE_DAMAGE_BUFFER else WL_SURFACE_DAMAGE);
    dmg.putI32(0);
    dmg.putI32(0);
    dmg.putI32(@intCast(if (use_buf_dmg) w else w / sc));
    dmg.putI32(@intCast(if (use_buf_dmg) h else h / sc));
    _ = sendBytes(fd, dmg.finish());
    _ = sendEmpty(fd, surface_id, WL_SURFACE_COMMIT);
}

pub fn sendCreateShmBuffer(fd: i32, pool_id: u32, buf_id: u32, offset: usize, w: u32, h: u32, stride: u32) bool {
    var cb = MsgBuilder.init(pool_id, WL_SHM_POOL_CREATE_BUFFER);
    cb.putU32(buf_id);
    cb.putI32(@intCast(offset));
    cb.putI32(@intCast(w));
    cb.putI32(@intCast(h));
    cb.putI32(@intCast(stride));
    cb.putU32(WL_SHM_FORMAT_XRGB8888);
    return sendBytes(fd, cb.finish());
}

test "Wayland binary wire encoder/decoder, wl_fixed_t, and memfd_create" {
    var mb = MsgBuilder.init(WL_DISPLAY_ID, WL_DISPLAY_GET_REGISTRY);
    mb.putU32(2);
    const wire = mb.finish();
    try std.testing.expectEqual(@as(usize, 12), wire.len);
    const hdr = decodeHeader(wire).?;
    try std.testing.expectEqual(WL_DISPLAY_ID, hdr.obj_id);
    try std.testing.expectEqual(WL_DISPLAY_GET_REGISTRY, hdr.opcode);
    try std.testing.expectEqual(@as(u16, 12), hdr.size);

    var sb = MsgBuilder.init(5, XDG_TOPLEVEL_SET_TITLE);
    sb.putString("SundaPy");
    const sw = sb.finish();
    try std.testing.expectEqual(@as(usize, 20), sw.len); // 8 hdr + 4 len + 8 padded("SundaPy\0")
    var off: usize = 8;
    try std.testing.expectEqualStrings("SundaPy", decodeString(sw, &off).?);

    try std.testing.expectApproxEqAbs(@as(f32, 12.5), wlFixedToF32(12 * 256 + 128), 1e-5);

    try std.testing.expectEqual(@as(u32, 1), computeBufferScale(2, 2, 1280, 720));
    try std.testing.expectEqual(@as(u32, 1), computeBufferScale(4, 1, 1280, 720));
    try std.testing.expectEqual(@as(u32, 2), computeBufferScale(3, 2, 1280, 720));
    try std.testing.expectEqual(@as(u32, 1), computeBufferScale(4, 2, 5000, 3000));
    var bs = encodeSetBufferScale(7, 2);
    const bsw = bs.finish();
    try std.testing.expectEqual(@as(usize, 12), bsw.len);
    const bsh = decodeHeader(bsw).?;
    try std.testing.expectEqual(@as(u32, 7), bsh.obj_id);
    try std.testing.expectEqual(WL_SURFACE_SET_BUFFER_SCALE, bsh.opcode);
    try std.testing.expectEqual(@as(i32, 2), std.mem.readInt(i32, bsw[8..12], .little));

    if (comptime builtin.target.os.tag == .linux) {
        const fd = createShmMemfd(4096).?;
        defer _ = std.os.linux.close(fd);
        try std.testing.expect(fd >= 0);

        var sv: [2]i32 = .{ -1, -1 };
        try std.testing.expectEqual(@as(usize, 0), std.os.linux.socketpair(std.os.linux.AF.UNIX, std.os.linux.SOCK.STREAM, 0, &sv));
        defer { _ = std.os.linux.close(sv[0]); _ = std.os.linux.close(sv[1]); }
        try std.testing.expect(sendSetBufferScale(sv[0], 10, 2));
        sendAttachAndCommit(sv[0], 10, 11, 2560, 1440, 4, 2);
        sendAttachAndCommit(sv[0], 10, 12, 2560, 1440, 3, 2);
        var wire_rx: [256]u8 = undefined;
        const rn: usize = @intCast(std.os.linux.recvfrom(sv[1], &wire_rx, wire_rx.len, 0, null, null));
        // Packet 0: set_buffer_scale(10, scale=2) -> opcode 8, size 12
        const h0 = decodeHeader(wire_rx[0..rn]).?;
        try std.testing.expectEqual(WL_SURFACE_SET_BUFFER_SCALE, h0.opcode);
        try std.testing.expectEqual(@as(i32, 2), std.mem.readInt(i32, wire_rx[8..12], .little));
        // Packet 1+2+3 (ver=4): attach(20B) + damage_buffer(24B, 2560x1440) + commit(8B)
        const d4_off: usize = 12 + 20;
        const hd4 = decodeHeader(wire_rx[d4_off..rn]).?;
        try std.testing.expectEqual(WL_SURFACE_DAMAGE_BUFFER, hd4.opcode);
        try std.testing.expectEqual(@as(i32, 2560), std.mem.readInt(i32, wire_rx[d4_off + 16 ..][0..4], .little));
        // Packet 4+5+6 (ver=3): attach(20B) + logical damage(24B, 1280x720) + commit(8B)
        const d3_off: usize = d4_off + 24 + 8 + 20;
        const hd3 = decodeHeader(wire_rx[d3_off..rn]).?;
        try std.testing.expectEqual(WL_SURFACE_DAMAGE, hd3.opcode);
        try std.testing.expectEqual(@as(i32, 1280), std.mem.readInt(i32, wire_rx[d3_off + 16 ..][0..4], .little));
    }
}
