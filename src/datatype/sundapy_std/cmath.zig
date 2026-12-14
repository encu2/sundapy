const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const pi = std.math.pi;
pub const e = std.math.e;
pub const tau = std.math.tau;
pub const inf = std.math.inf(f64);
pub const nan = std.math.nan(f64);

fn toComplex(d: Dynamic) std.math.Complex(f64) {
    return switch (d.value) {
        .complex_type => |c| c,
        .float_type => |f| std.math.Complex(f64).init(f, 0.0),
        .i64_type => |i| std.math.Complex(f64).init(@floatFromInt(i), 0.0),
        else => std.math.Complex(f64).init(0.0, 0.0),
    };
}

pub fn phase(z_arg: anytype) f64 {
    const z = toComplex(Dynamic.fromAny(z_arg));
    return std.math.atan2(z.im, z.re);
}

pub fn polar(z_arg: anytype) anyerror!Dynamic {
    const z = toComplex(Dynamic.fromAny(z_arg));
    const r = std.math.hypot(z.re, z.im);
    const phi = phase(z_arg);
    const alloc = @import("datatype/arena.zig").alloc;
    const items = try alloc.alloc(Dynamic, 2);
    items[0] = Dynamic.initFloat(r);
    items[1] = Dynamic.initFloat(phi);
    return Dynamic{ .value = .{ .tuple_type = .{ .items = items, .allocator = alloc } } };
}

pub fn rect(r_arg: anytype, phi_arg: anytype) Dynamic {
    const da = Dynamic.fromAny(r_arg);
    const db = Dynamic.fromAny(phi_arg);
    const r: f64 = if (da.value == .float_type) da.value.float_type else @floatFromInt(da.value.i64_type);
    const phi: f64 = if (db.value == .float_type) db.value.float_type else @floatFromInt(db.value.i64_type);
    const c = std.math.Complex(f64).init(r * @cos(phi), r * @sin(phi));
    return Dynamic.initComplex(c);
}

pub fn sqrt(z_arg: anytype) Dynamic {
    const z = toComplex(Dynamic.fromAny(z_arg));
    const r = std.math.hypot(z.re, z.im);
    const phi = phase(z_arg) / 2.0;
    const sr = @sqrt(r);
    return Dynamic.initComplex(std.math.Complex(f64).init(sr * @cos(phi), sr * @sin(phi)));
}

pub fn exp(z_arg: anytype) Dynamic {
    const z = toComplex(Dynamic.fromAny(z_arg));
    const er = @exp(z.re);
    return Dynamic.initComplex(std.math.Complex(f64).init(er * @cos(z.im), er * @sin(z.im)));
}

pub fn log(z_arg: anytype) Dynamic {
    const z = toComplex(Dynamic.fromAny(z_arg));
    const r = std.math.hypot(z.re, z.im);
    return Dynamic.initComplex(std.math.Complex(f64).init(@log(r), phase(z_arg)));
}

pub fn sin(z_arg: anytype) Dynamic {
    const z = toComplex(Dynamic.fromAny(z_arg));
    return Dynamic.initComplex(std.math.Complex(f64).init(@sin(z.re) * std.math.cosh(z.im), @cos(z.re) * std.math.sinh(z.im)));
}

pub fn cos(z_arg: anytype) Dynamic {
    const z = toComplex(Dynamic.fromAny(z_arg));
    return Dynamic.initComplex(std.math.Complex(f64).init(@cos(z.re) * std.math.cosh(z.im), -@sin(z.re) * std.math.sinh(z.im)));
}

pub fn tan(z_arg: anytype) Dynamic {
    const z = toComplex(Dynamic.fromAny(z_arg));
    const s = std.math.Complex(f64).init(@sin(z.re) * std.math.cosh(z.im), @cos(z.re) * std.math.sinh(z.im));
    const c = std.math.Complex(f64).init(@cos(z.re) * std.math.cosh(z.im), -@sin(z.re) * std.math.sinh(z.im));
    return Dynamic.initComplex(s.div(c));
}

pub fn sinh(z_arg: anytype) Dynamic {
    const z = toComplex(Dynamic.fromAny(z_arg));
    return Dynamic.initComplex(std.math.Complex(f64).init(std.math.sinh(z.re) * @cos(z.im), std.math.cosh(z.re) * @sin(z.im)));
}

pub fn cosh(z_arg: anytype) Dynamic {
    const z = toComplex(Dynamic.fromAny(z_arg));
    return Dynamic.initComplex(std.math.Complex(f64).init(std.math.cosh(z.re) * @cos(z.im), std.math.sinh(z.re) * @sin(z.im)));
}

pub fn tanh(z_arg: anytype) Dynamic {
    const z = toComplex(Dynamic.fromAny(z_arg));
    const sh = std.math.Complex(f64).init(std.math.sinh(z.re) * @cos(z.im), std.math.cosh(z.re) * @sin(z.im));
    const ch = std.math.Complex(f64).init(std.math.cosh(z.re) * @cos(z.im), std.math.sinh(z.re) * @sin(z.im));
    return Dynamic.initComplex(sh.div(ch));
}

pub fn isfinite(z_arg: anytype) bool {
    const z = toComplex(Dynamic.fromAny(z_arg));
    return !std.math.isNan(z.re) and !std.math.isNan(z.im) and !std.math.isInf(z.re) and !std.math.isInf(z.im);
}

pub fn isnan(z_arg: anytype) bool {
    const z = toComplex(Dynamic.fromAny(z_arg));
    return std.math.isNan(z.re) or std.math.isNan(z.im);
}

pub fn isinf(z_arg: anytype) bool {
    const z = toComplex(Dynamic.fromAny(z_arg));
    return std.math.isInf(z.re) or std.math.isInf(z.im);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "pi")) return Dynamic.initFloat(pi);
    if (std.mem.eql(u8, attr, "e")) return Dynamic.initFloat(e);
    if (std.mem.eql(u8, attr, "tau")) return Dynamic.initFloat(tau);
    if (std.mem.eql(u8, attr, "phase")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return Dynamic.initFloat(phase(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "polar")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return polar(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "rect")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return rect(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "sqrt")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return sqrt(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "exp")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return exp(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "log")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return log(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "sin")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return sin(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "cos")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return cos(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "tan")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return tan(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "sinh")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return sinh(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "cosh")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return cosh(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "tanh")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return tanh(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "isfinite")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return Dynamic.initBool(isfinite(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "isnan")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return Dynamic.initBool(isnan(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "isinf")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return Dynamic.initBool(isinf(a[0])); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
