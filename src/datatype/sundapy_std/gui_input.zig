const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const screen_input = @import("screen_input.zig");

// ============================================================================
// Complete Desktop Input State: Mouse, Wheel, XKB Keyboard, Clipboard, Resize, IME
// Zero-allocation ring buffer + PEP 686 UTF-8 text/clipboard/IME composition
// ============================================================================

pub const Modifiers = packed struct(u8) {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    super: bool = false,
    caps_lock: bool = false,
    num_lock: bool = false,
    _pad: u2 = 0,
};

pub const EventKind = enum(u8) {
    none = 0,
    mouse_move = 1,
    mouse_button = 2,
    mouse_wheel = 3,
    key = 4,
    text_utf8 = 5,
    resize = 6,
    ime_preedit = 7,
    ime_commit = 8,
    clipboard = 9,
    close = 10,
};

pub const GuiEvent = struct {
    kind: EventKind = .none,
    x: f32 = 0,
    y: f32 = 0,
    dx: f32 = 0,
    dy: f32 = 0,
    code: u32 = 0,
    pressed: bool = false,
    mods: Modifiers = .{},
    utf8_len: u8 = 0,
    utf8: [16]u8 = @splat(0),
};

pub const EVENT_RING_CAP: usize = 256;
pub const CLIPBOARD_MAX: usize = 4096;
pub const IME_MAX: usize = 256;

pub const DesktopInput = struct {
    mouse_x: f32 = 0,
    mouse_y: f32 = 0,
    mouse_buttons: u8 = 0, // bit 0=left, 1=middle, 2=right, 3=x1, 4=x2
    wheel_dx: f32 = 0,
    wheel_dy: f32 = 0,
    mods: Modifiers = .{},
    win_w: u32 = 0,
    win_h: u32 = 0,
    dpi_scale: f32 = 1.0,
    resized: bool = false,

    clipboard: [CLIPBOARD_MAX]u8 = @splat(0),
    clipboard_len: usize = 0,

    ime_active: bool = false,
    ime_preedit: [IME_MAX]u8 = @splat(0),
    ime_preedit_len: usize = 0,
    ime_cursor: u32 = 0,

    events: [EVENT_RING_CAP]GuiEvent = @splat(.{}),
    ev_head: usize = 0,
    ev_tail: usize = 0,

    pub fn pushEvent(self: *DesktopInput, ev: GuiEvent) void {
        const next_h = (self.ev_head + 1) % EVENT_RING_CAP;
        if (next_h == self.ev_tail) {
            self.ev_tail = (self.ev_tail + 1) % EVENT_RING_CAP;
        }
        self.events[self.ev_head] = ev;
        self.ev_head = next_h;
    }

    pub fn popEvent(self: *DesktopInput) ?GuiEvent {
        if (self.ev_tail == self.ev_head) return null;
        const ev = self.events[self.ev_tail];
        self.ev_tail = (self.ev_tail + 1) % EVENT_RING_CAP;
        return ev;
    }

    pub fn onMouseMove(self: *DesktopInput, x: f32, y: f32) void {
        const dx = x - self.mouse_x;
        const dy = y - self.mouse_y;
        self.mouse_x = x;
        self.mouse_y = y;
        self.pushEvent(.{ .kind = .mouse_move, .x = x, .y = y, .dx = dx, .dy = dy, .mods = self.mods });
    }

    pub fn onMouseButton(self: *DesktopInput, btn: u8, pressed: bool) void {
        if (btn < 8) {
            const bit = @as(u8, 1) << @intCast(btn);
            if (pressed) self.mouse_buttons |= bit else self.mouse_buttons &= ~bit;
        }
        self.pushEvent(.{ .kind = .mouse_button, .x = self.mouse_x, .y = self.mouse_y, .code = btn, .pressed = pressed, .mods = self.mods });
    }

    pub fn onMouseWheel(self: *DesktopInput, dx: f32, dy: f32) void {
        self.wheel_dx += dx;
        self.wheel_dy += dy;
        self.pushEvent(.{ .kind = .mouse_wheel, .x = self.mouse_x, .y = self.mouse_y, .dx = dx, .dy = dy, .mods = self.mods });
    }

    /// Handle Linux evdev keycode (Wayland raw = evdev; X11 keycode = evdev + 8).
    pub fn onKeyEvdev(self: *DesktopInput, evdev_code: u32, pressed: bool) void {
        const x11_code: u32 = evdev_code + 8;
        if (x11_code < 256) screen_input.key_states[x11_code] = pressed;
        switch (evdev_code) {
            42, 54 => self.mods.shift = pressed,
            29, 97 => self.mods.ctrl = pressed,
            56, 100 => self.mods.alt = pressed,
            125, 126 => self.mods.super = pressed,
            58 => if (pressed) {
                self.mods.caps_lock = !self.mods.caps_lock;
            },
            else => {},
        }
        self.pushEvent(.{ .kind = .key, .code = evdev_code, .pressed = pressed, .mods = self.mods });
        if (pressed and !self.mods.ctrl and !self.mods.alt) {
            if (evdevToAscii(evdev_code, self.mods.shift != self.mods.caps_lock, self.mods.shift)) |ch| {
                var ev = GuiEvent{ .kind = .text_utf8, .code = ch, .pressed = true, .mods = self.mods, .utf8_len = 1 };
                ev.utf8[0] = ch;
                self.pushEvent(ev);
            }
        }
    }

    pub fn onKeyX11(self: *DesktopInput, x11_code: u8, pressed: bool) void {
        const evdev: u32 = if (x11_code >= 8) @as(u32, x11_code) - 8 else x11_code;
        self.onKeyEvdev(evdev, pressed);
    }

    pub fn onResize(self: *DesktopInput, w: u32, h: u32, scale: f32) void {
        self.win_w = w;
        self.win_h = h;
        if (scale > 0.1) self.dpi_scale = scale;
        self.resized = true;
        self.pushEvent(.{ .kind = .resize, .x = @floatFromInt(w), .y = @floatFromInt(h), .dx = self.dpi_scale });
    }

    pub fn setClipboard(self: *DesktopInput, utf8_text: []const u8) void {
        const n = @min(utf8_text.len, CLIPBOARD_MAX);
        @memcpy(self.clipboard[0..n], utf8_text[0..n]);
        self.clipboard_len = n;
        self.pushEvent(.{ .kind = .clipboard, .code = @intCast(n) });
    }

    pub fn getClipboard(self: *const DesktopInput) []const u8 {
        return self.clipboard[0..self.clipboard_len];
    }

    pub fn imeSetPreedit(self: *DesktopInput, utf8_preedit: []const u8, cursor: u32) void {
        const n = @min(utf8_preedit.len, IME_MAX);
        @memcpy(self.ime_preedit[0..n], utf8_preedit[0..n]);
        self.ime_preedit_len = n;
        self.ime_cursor = cursor;
        self.ime_active = n > 0;
        self.pushEvent(.{ .kind = .ime_preedit, .code = cursor });
    }

    pub fn imeCommit(self: *DesktopInput, utf8_text: []const u8) void {
        self.ime_preedit_len = 0;
        self.ime_active = false;
        var ev = GuiEvent{ .kind = .ime_commit };
        const n = @min(utf8_text.len, ev.utf8.len);
        @memcpy(ev.utf8[0..n], utf8_text[0..n]);
        ev.utf8_len = @intCast(n);
        self.pushEvent(ev);
    }
};

/// Cleanroom XKB-compatible US QWERTY evdev scancode -> UTF-8/ASCII map.
pub fn evdevToAscii(code: u32, upper_alpha: bool, shift: bool) ?u8 {
    return switch (code) {
        2...11 => {
            const un = "1234567890";
            const sh = "!@#$%^&*()";
            return if (shift) sh[code - 2] else un[code - 2];
        },
        12 => if (shift) '_' else '-',
        13 => if (shift) '+' else '=',
        16...25 => {
            const row = "qwertyuiop";
            const c = row[code - 16];
            return if (upper_alpha) c - 32 else c;
        },
        26 => if (shift) '{' else '[',
        27 => if (shift) '}' else ']',
        30...38 => {
            const row = "asdfghjkl";
            const c = row[code - 30];
            return if (upper_alpha) c - 32 else c;
        },
        39 => if (shift) ':' else ';',
        40 => if (shift) '"' else '\'',
        41 => if (shift) '~' else '`',
        43 => if (shift) '|' else '\\',
        44...50 => {
            const row = "zxcvbnm";
            const c = row[code - 44];
            return if (upper_alpha) c - 32 else c;
        },
        51 => if (shift) '<' else ',',
        52 => if (shift) '>' else '.',
        53 => if (shift) '?' else '/',
        57 => ' ',
        else => null,
    };
}

pub var global_input: DesktopInput = .{};

pub fn get_mouse_state() anyerror!Dynamic {
    var d = try Dynamic.tryInitDict(@import("datatype/arena.zig").alloc);
    try d.value.dict_type.put(Dynamic.initStr("x"), Dynamic.initFloat(global_input.mouse_x));
    try d.value.dict_type.put(Dynamic.initStr("y"), Dynamic.initFloat(global_input.mouse_y));
    try d.value.dict_type.put(Dynamic.initStr("buttons"), Dynamic.initInt(global_input.mouse_buttons));
    try d.value.dict_type.put(Dynamic.initStr("wheel_x"), Dynamic.initFloat(global_input.wheel_dx));
    try d.value.dict_type.put(Dynamic.initStr("wheel_y"), Dynamic.initFloat(global_input.wheel_dy));
    global_input.wheel_dx = 0;
    global_input.wheel_dy = 0;
    return d;
}

pub fn set_clipboard(text_dyn: Dynamic) anyerror!Dynamic {
    if (text_dyn.value != .str_type) return error.TypeError;
    global_input.setClipboard(text_dyn.value.str_type);
    return Dynamic.initBool(true);
}

pub fn get_clipboard() anyerror!Dynamic {
    return Dynamic.initStr(global_input.getClipboard());
}

pub fn get_window_size() anyerror!Dynamic {
    var d = try Dynamic.tryInitDict(@import("datatype/arena.zig").alloc);
    try d.value.dict_type.put(Dynamic.initStr("width"), Dynamic.initInt(@intCast(global_input.win_w)));
    try d.value.dict_type.put(Dynamic.initStr("height"), Dynamic.initInt(@intCast(global_input.win_h)));
    try d.value.dict_type.put(Dynamic.initStr("dpi_scale"), Dynamic.initFloat(global_input.dpi_scale));
    return d;
}

pub fn ime_set_preedit(text_dyn: Dynamic, cursor_dyn: Dynamic) anyerror!Dynamic {
    if (text_dyn.value != .str_type) return error.TypeError;
    const cur: u32 = if (cursor_dyn.value == .i64_type) @intCast(@max(0, cursor_dyn.value.i64_type)) else 0;
    global_input.imeSetPreedit(text_dyn.value.str_type, cur);
    return Dynamic.initBool(true);
}

pub fn ime_commit(text_dyn: Dynamic) anyerror!Dynamic {
    if (text_dyn.value != .str_type) return error.TypeError;
    global_input.imeCommit(text_dyn.value.str_type);
    return Dynamic.initBool(true);
}

test "DesktopInput mouse, wheel, XKB shift/caps, clipboard, resize, and IME" {
    var inp: DesktopInput = .{};
    inp.onMouseMove(120.5, 45.25);
    inp.onMouseButton(0, true);
    inp.onMouseWheel(0.0, -3.0);
    inp.onKeyEvdev(42, true); // LShift
    inp.onKeyEvdev(30, true); // 'A'
    inp.onResize(1920, 1080, 1.5);
    inp.setClipboard("Halo SundaPy 🚀");
    inp.imeSetPreedit("nihon", 5);
    inp.imeCommit("日本");

    try std.testing.expectEqual(@as(f32, 120.5), inp.mouse_x);
    try std.testing.expectEqual(@as(u8, 1), inp.mouse_buttons);
    try std.testing.expectEqual(@as(f32, -3.0), inp.wheel_dy);
    try std.testing.expectEqual(@as(u32, 1920), inp.win_w);
    try std.testing.expectApproxEqAbs(@as(f32, 1.5), inp.dpi_scale, 1e-5);
    try std.testing.expectEqualStrings("Halo SundaPy 🚀", inp.getClipboard());

    var saw_upper_a = false;
    var saw_ime_commit = false;
    while (inp.popEvent()) |ev| {
        if (ev.kind == .text_utf8 and ev.utf8[0] == 'A') saw_upper_a = true;
        if (ev.kind == .ime_commit and std.mem.eql(u8, ev.utf8[0..ev.utf8_len], "日本")) saw_ime_commit = true;
    }
    try std.testing.expect(saw_upper_a);
    try std.testing.expect(saw_ime_commit);
}
