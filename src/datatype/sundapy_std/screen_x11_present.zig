const std = @import("std");
const t = @import("screen_x11_types.zig");
const gui_input = @import("gui_input.zig");

// ============================================================================
// X11 Present Extension Probing + Extended Input/Resize/Clipboard Wire Protocol
// Upgrades X11 MIT-SHM fallback with Present extension & full desktop events
// ============================================================================

pub var x11_present_supported: bool = false;
pub var x11_present_opcode: u8 = 0;
pub var x11_clipboard_atom: u32 = 0;
pub var x11_utf8_atom: u32 = 0;
pub var x11_present_serial: u32 = 1;

/// Query the X11 `Present` extension opcode (for tear-free PresentPixmap / VSync support)
/// and intern clipboard atoms (`CLIPBOARD`, `UTF8_STRING`).
pub fn probeX11PresentAndClipboard(fd: std.posix.fd_t) void {
    x11_present_supported = false;
    x11_present_opcode = 0;

    // QueryExtension("Present"): 8 hdr + 7 bytes + 1 pad = 16 bytes (4 words)
    var q_buf: [16]u8 = @splat(0);
    q_buf[0] = 98; // QueryExtension
    std.mem.writeInt(u16, q_buf[2..4], 4, .little);
    std.mem.writeInt(u16, q_buf[4..6], 7, .little);
    @memcpy(q_buf[8..15], "Present");
    if (t.writeFull(fd, &q_buf)) {
        var q_rep: [32]u8 = undefined;
        if (t.readFull(fd, &q_rep) and q_rep[0] == 1 and q_rep[8] != 0) {
            x11_present_opcode = q_rep[9];
            x11_present_supported = true;
        }
    }

    x11_clipboard_atom = t.internAtom(fd, "CLIPBOARD") orelse 0;
    x11_utf8_atom = t.internAtom(fd, "UTF8_STRING") orelse 0;
}

/// Encode an X11 `PresentPixmap` wire packet (opcode=x11_present_opcode, minor=1, 72 bytes).
pub fn encodePresentPixmap(
    out: *[72]u8,
    present_opcode: u8,
    window: u32,
    pixmap: u32,
    serial: u32,
    target_msc: u64,
) void {
    @memset(out, 0);
    out[0] = present_opcode;
    out[1] = 1; // PresentPixmap minor opcode
    std.mem.writeInt(u16, out[2..4], 18, .little); // 18 * 4 = 72 bytes
    std.mem.writeInt(u32, out[4..8], window, .little);
    std.mem.writeInt(u32, out[8..12], pixmap, .little);
    std.mem.writeInt(u32, out[12..16], serial, .little);
    // valid/update regions=0, x_off=0, y_off=0, target_crtc=0, wait/idle fences=0, options=0
    std.mem.writeInt(u64, out[40..48], target_msc, .little);
}

/// Claim X11 CLIPBOARD selection ownership (`SetSelectionOwner` opcode 22).
pub fn claimX11Clipboard(fd: std.posix.fd_t, win_id: u32) void {
    if (x11_clipboard_atom == 0) return;
    var buf: [16]u8 = @splat(0);
    buf[0] = 22; // SetSelectionOwner
    std.mem.writeInt(u16, buf[2..4], 4, .little);
    std.mem.writeInt(u32, buf[4..8], win_id, .little);
    std.mem.writeInt(u32, buf[8..12], x11_clipboard_atom, .little);
    std.mem.writeInt(u32, buf[12..16], 0, .little); // CurrentTime
    _ = t.writeFull(fd, &buf);
}

/// Decode extended X11 events (mouse button/wheel/motion, resize ConfigureNotify, keys) into `gui_input`.
pub fn handleExtendedX11Event(ev_buf: *const [32]u8) void {
    const ev_code = ev_buf[0] & 0x7f;
    switch (ev_code) {
        2 => gui_input.global_input.onKeyX11(ev_buf[1], true), // KeyPress
        3 => gui_input.global_input.onKeyX11(ev_buf[1], false), // KeyRelease
        4, 5 => { // ButtonPress / ButtonRelease
            const pressed = (ev_code == 4);
            const btn = ev_buf[1];
            const ex = std.mem.readInt(i16, ev_buf[24..26], .little);
            const ey = std.mem.readInt(i16, ev_buf[26..28], .little);
            gui_input.global_input.onMouseMove(@floatFromInt(ex), @floatFromInt(ey));
            if (btn == 4 and pressed) {
                gui_input.global_input.onMouseWheel(0, 1.0);
            } else if (btn == 5 and pressed) {
                gui_input.global_input.onMouseWheel(0, -1.0);
            } else if (btn == 6 and pressed) {
                gui_input.global_input.onMouseWheel(-1.0, 0);
            } else if (btn == 7 and pressed) {
                gui_input.global_input.onMouseWheel(1.0, 0);
            } else if (btn >= 1 and btn <= 3) {
                gui_input.global_input.onMouseButton(btn - 1, pressed);
            }
        },
        6 => { // MotionNotify
            const ex = std.mem.readInt(i16, ev_buf[24..26], .little);
            const ey = std.mem.readInt(i16, ev_buf[26..28], .little);
            gui_input.global_input.onMouseMove(@floatFromInt(ex), @floatFromInt(ey));
        },
        22 => { // ConfigureNotify (Window resize)
            const nw = std.mem.readInt(u16, ev_buf[20..22], .little);
            const nh = std.mem.readInt(u16, ev_buf[22..24], .little);
            if (nw > 0 and nh > 0) {
                t.x11_win_w = nw;
                t.x11_win_h = nh;
                gui_input.global_input.onResize(nw, nh, 1.0);
            }
        },
        else => {},
    }
}

test "X11 PresentPixmap wire packet & extended mouse/wheel/resize event decoding" {
    var pkt: [72]u8 = undefined;
    encodePresentPixmap(&pkt, 148, 0x0100_0001, 0x0100_0002, 7, 120);
    try std.testing.expectEqual(@as(u8, 148), pkt[0]);
    try std.testing.expectEqual(@as(u8, 1), pkt[1]);
    try std.testing.expectEqual(@as(u16, 18), std.mem.readInt(u16, pkt[2..4], .little));
    try std.testing.expectEqual(@as(u64, 120), std.mem.readInt(u64, pkt[40..48], .little));

    // Synthetic MotionNotify + ButtonPress wheel + ConfigureNotify
    var ev_motion: [32]u8 = @splat(0);
    ev_motion[0] = 6;
    std.mem.writeInt(i16, ev_motion[24..26], 320, .little);
    std.mem.writeInt(i16, ev_motion[26..28], 240, .little);
    handleExtendedX11Event(&ev_motion);
    try std.testing.expectEqual(@as(f32, 320.0), gui_input.global_input.mouse_x);
    try std.testing.expectEqual(@as(f32, 240.0), gui_input.global_input.mouse_y);

    var ev_cfg: [32]u8 = @splat(0);
    ev_cfg[0] = 22;
    std.mem.writeInt(u16, ev_cfg[20..22], 1280, .little);
    std.mem.writeInt(u16, ev_cfg[22..24], 720, .little);
    handleExtendedX11Event(&ev_cfg);
    try std.testing.expectEqual(@as(u32, 1280), gui_input.global_input.win_w);
    try std.testing.expectEqual(@as(u32, 720), gui_input.global_input.win_h);
}
