const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toFloat(d: Dynamic) f64 {
    return switch (d.value) {
        .float_type => |f| f,
        .i64_type => |i| @floatFromInt(i),
        else => 0.0,
    };
}

fn makeTuple3(alloc: std.mem.Allocator, a: f64, b: f64, c: f64) Dynamic {
    const items = alloc.alloc(Dynamic, 3) catch return Dynamic.initNone();
    items[0] = Dynamic.initFloat(a);
    items[1] = Dynamic.initFloat(b);
    items[2] = Dynamic.initFloat(c);
    return Dynamic{ .value = .{ .tuple_type = .{ .items = items, .allocator = alloc } } };
}

pub fn rgb_to_yiq(r_arg: anytype, g_arg: anytype, b_arg: anytype) Dynamic {
    const r = toFloat(Dynamic.fromAny(r_arg));
    const g = toFloat(Dynamic.fromAny(g_arg));
    const b = toFloat(Dynamic.fromAny(b_arg));
    const y = 0.30 * r + 0.59 * g + 0.11 * b;
    const i = 0.60 * r - 0.28 * g - 0.32 * b;
    const q = 0.21 * r - 0.52 * g + 0.31 * b;
    return makeTuple3(std.heap.c_allocator, y, i, q);
}

pub fn yiq_to_rgb(y_arg: anytype, i_arg: anytype, q_arg: anytype) Dynamic {
    const y = toFloat(Dynamic.fromAny(y_arg));
    const i = toFloat(Dynamic.fromAny(i_arg));
    const q = toFloat(Dynamic.fromAny(q_arg));
    var r = y + 0.9468822170900693 * i + 0.6235565819861433 * q;
    var g = y - 0.27478764629897834 * i - 0.6356910791873801 * q;
    var b = y - 1.1085450346420322 * i + 1.7090069284064666 * q;
    r = @max(0.0, @min(1.0, r));
    g = @max(0.0, @min(1.0, g));
    b = @max(0.0, @min(1.0, b));
    return makeTuple3(std.heap.c_allocator, r, g, b);
}

pub fn rgb_to_hls(r_arg: anytype, g_arg: anytype, b_arg: anytype) Dynamic {
    const r = toFloat(Dynamic.fromAny(r_arg));
    const g = toFloat(Dynamic.fromAny(g_arg));
    const b = toFloat(Dynamic.fromAny(b_arg));
    const maxc = @max(r, @max(g, b));
    const minc = @min(r, @min(g, b));
    const l = (minc + maxc) / 2.0;

    if (minc == maxc) {
        return makeTuple3(std.heap.c_allocator, 0.0, l, 0.0);
    }

    const s = if (l <= 0.5)
        (maxc - minc) / (maxc + minc)
    else
        (maxc - minc) / (2.0 - maxc - minc);

    const rc = (maxc - r) / (maxc - minc);
    const gc = (maxc - g) / (maxc - minc);
    const bc = (maxc - b) / (maxc - minc);

    var h: f64 = undefined;
    if (r == maxc) {
        h = bc - gc;
    } else if (g == maxc) {
        h = 2.0 + rc - bc;
    } else {
        h = 4.0 + gc - rc;
    }
    h = @mod(h / 6.0, 1.0);
    if (h < 0.0) h += 1.0;
    return makeTuple3(std.heap.c_allocator, h, l, s);
}

fn v_helper(m1: f64, m2: f64, hue_in: f64) f64 {
    var hue = @mod(hue_in, 1.0);
    if (hue < 0.0) hue += 1.0;
    if (hue < 1.0 / 6.0) return m1 + (m2 - m1) * hue * 6.0;
    if (hue < 0.5) return m2;
    if (hue < 2.0 / 3.0) return m1 + (m2 - m1) * (2.0 / 3.0 - hue) * 6.0;
    return m1;
}

pub fn hls_to_rgb(h_arg: anytype, l_arg: anytype, s_arg: anytype) Dynamic {
    const h = toFloat(Dynamic.fromAny(h_arg));
    const l = toFloat(Dynamic.fromAny(l_arg));
    const s = toFloat(Dynamic.fromAny(s_arg));

    if (s == 0.0) {
        return makeTuple3(std.heap.c_allocator, l, l, l);
    }
    const m2 = if (l <= 0.5) l * (1.0 + s) else l + s - (l * s);
    const m1 = 2.0 * l - m2;
    const r = v_helper(m1, m2, h + 1.0 / 3.0);
    const g = v_helper(m1, m2, h);
    const b = v_helper(m1, m2, h - 1.0 / 3.0);
    return makeTuple3(std.heap.c_allocator, r, g, b);
}

pub fn rgb_to_hsv(r_arg: anytype, g_arg: anytype, b_arg: anytype) Dynamic {
    const r = toFloat(Dynamic.fromAny(r_arg));
    const g = toFloat(Dynamic.fromAny(g_arg));
    const b = toFloat(Dynamic.fromAny(b_arg));
    const maxc = @max(r, @max(g, b));
    const minc = @min(r, @min(g, b));
    const v = maxc;

    if (minc == maxc) {
        return makeTuple3(std.heap.c_allocator, 0.0, 0.0, v);
    }
    const s = (maxc - minc) / maxc;
    const rc = (maxc - r) / (maxc - minc);
    const gc = (maxc - g) / (maxc - minc);
    const bc = (maxc - b) / (maxc - minc);

    var h: f64 = undefined;
    if (r == maxc) {
        h = bc - gc;
    } else if (g == maxc) {
        h = 2.0 + rc - bc;
    } else {
        h = 4.0 + gc - rc;
    }
    h = @mod(h / 6.0, 1.0);
    if (h < 0.0) h += 1.0;
    return makeTuple3(std.heap.c_allocator, h, s, v);
}

pub fn hsv_to_rgb(h_arg: anytype, s_arg: anytype, v_arg: anytype) Dynamic {
    const h = toFloat(Dynamic.fromAny(h_arg));
    const s = toFloat(Dynamic.fromAny(s_arg));
    const v = toFloat(Dynamic.fromAny(v_arg));

    if (s == 0.0) {
        return makeTuple3(std.heap.c_allocator, v, v, v);
    }

    var h_scaled = @mod(h * 6.0, 6.0);
    if (h_scaled < 0.0) h_scaled += 6.0;
    if (!std.math.isFinite(h_scaled)) return makeTuple3(std.heap.c_allocator, v, v, v);
    const i = @as(i64, @intFromFloat(h_scaled));
    const f = h_scaled - @as(f64, @floatFromInt(i));
    const p = v * (1.0 - s);
    const q = v * (1.0 - s * f);
    const t = v * (1.0 - s * (1.0 - f));

    var r: f64 = 0.0;
    var g: f64 = 0.0;
    var b: f64 = 0.0;

    switch (i) {
        0 => { r = v; g = t; b = p; },
        1 => { r = q; g = v; b = p; },
        2 => { r = p; g = v; b = t; },
        3 => { r = p; g = q; b = v; },
        4 => { r = t; g = p; b = v; },
        else => { r = v; g = p; b = q; },
    }
    return makeTuple3(std.heap.c_allocator, r, g, b);
}

fn dyn_rgb_to_yiq(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 3) return error.TypeError;
    return rgb_to_yiq(a[0], a[1], a[2]);
}

fn dyn_yiq_to_rgb(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 3) return error.TypeError;
    return yiq_to_rgb(a[0], a[1], a[2]);
}

fn dyn_rgb_to_hls(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 3) return error.TypeError;
    return rgb_to_hls(a[0], a[1], a[2]);
}

fn dyn_hls_to_rgb(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 3) return error.TypeError;
    return hls_to_rgb(a[0], a[1], a[2]);
}

fn dyn_rgb_to_hsv(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 3) return error.TypeError;
    return rgb_to_hsv(a[0], a[1], a[2]);
}

fn dyn_hsv_to_rgb(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 3) return error.TypeError;
    return hsv_to_rgb(a[0], a[1], a[2]);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "rgb_to_yiq")) return Dynamic{ .value = .{ .func_type_slice = dyn_rgb_to_yiq } };
    if (std.mem.eql(u8, attr, "yiq_to_rgb")) return Dynamic{ .value = .{ .func_type_slice = dyn_yiq_to_rgb } };
    if (std.mem.eql(u8, attr, "rgb_to_hls")) return Dynamic{ .value = .{ .func_type_slice = dyn_rgb_to_hls } };
    if (std.mem.eql(u8, attr, "hls_to_rgb")) return Dynamic{ .value = .{ .func_type_slice = dyn_hls_to_rgb } };
    if (std.mem.eql(u8, attr, "rgb_to_hsv")) return Dynamic{ .value = .{ .func_type_slice = dyn_rgb_to_hsv } };
    if (std.mem.eql(u8, attr, "hsv_to_rgb")) return Dynamic{ .value = .{ .func_type_slice = dyn_hsv_to_rgb } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
