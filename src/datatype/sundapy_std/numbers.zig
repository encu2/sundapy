const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn makeClass(alloc: std.mem.Allocator, name: []const u8, bases: []const Dynamic) Dynamic {
    var d = Dynamic.initDict(alloc);
    _ = d.setDynamicItem(Dynamic.initStr("__name__"), Dynamic.initStr(name)) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("__qualname__"), Dynamic.initStr(name)) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("__bases__"), Dynamic{ .value = .{ .tuple_type = .{ .items = bases, .allocator = alloc } } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("__call__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn call(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (a.len > 0) return a[0];
            return Dynamic.initNone();
        }
    }.call } }) catch {};
    return d;
}

var number_cls: ?Dynamic = null;
var complex_cls: ?Dynamic = null;
var real_cls: ?Dynamic = null;
var rational_cls: ?Dynamic = null;
var integral_cls: ?Dynamic = null;

fn initClasses() void {
    if (number_cls != null) return;
    const alloc = std.heap.c_allocator;

    const no_bases = alloc.alloc(Dynamic, 0) catch return;
    const num = makeClass(alloc, "Number", no_bases);
    number_cls = num;

    const num_bases = alloc.alloc(Dynamic, 1) catch return;
    num_bases[0] = num;
    const comp = makeClass(alloc, "Complex", num_bases);
    complex_cls = comp;

    const comp_bases = alloc.alloc(Dynamic, 1) catch return;
    comp_bases[0] = comp;
    const real = makeClass(alloc, "Real", comp_bases);
    real_cls = real;

    const real_bases = alloc.alloc(Dynamic, 1) catch return;
    real_bases[0] = real;
    const rat = makeClass(alloc, "Rational", real_bases);
    rational_cls = rat;

    const rat_bases = alloc.alloc(Dynamic, 1) catch return;
    rat_bases[0] = rat;
    const integ = makeClass(alloc, "Integral", rat_bases);
    integral_cls = integ;
}

pub fn getNumber() Dynamic {
    initClasses();
    return number_cls orelse Dynamic.initStr("Number");
}

pub fn getComplex() Dynamic {
    initClasses();
    return complex_cls orelse Dynamic.initStr("Complex");
}

pub fn getReal() Dynamic {
    initClasses();
    return real_cls orelse Dynamic.initStr("Real");
}

pub fn getRational() Dynamic {
    initClasses();
    return rational_cls orelse Dynamic.initStr("Rational");
}

pub fn getIntegral() Dynamic {
    initClasses();
    return integral_cls orelse Dynamic.initStr("Integral");
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    initClasses();
    if (std.mem.eql(u8, attr, "Number")) return getNumber();
    if (std.mem.eql(u8, attr, "Complex")) return getComplex();
    if (std.mem.eql(u8, attr, "Real")) return getReal();
    if (std.mem.eql(u8, attr, "Rational")) return getRational();
    if (std.mem.eql(u8, attr, "Integral")) return getIntegral();
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {
    initClasses();
}
