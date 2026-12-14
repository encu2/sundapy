const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub fn gettext(msg: anytype) Dynamic {
    return Dynamic.fromAny(msg);
}

pub fn dgettext(domain: anytype, msg: anytype) Dynamic {
    _ = domain;
    return Dynamic.fromAny(msg);
}

pub fn ngettext(singular: anytype, plural: anytype, n: anytype) Dynamic {
    const dn = Dynamic.fromAny(n);
    if (dn.value == .i64_type and dn.value.i64_type == 1) return Dynamic.fromAny(singular);
    return Dynamic.fromAny(plural);
}

pub fn bindtextdomain(domain: anytype, localedir: anytype) Dynamic {
    _ = domain;
    return Dynamic.fromAny(localedir);
}

pub fn textdomain(domain: anytype) Dynamic {
    return Dynamic.fromAny(domain);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "gettext")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (a.len < 1) return error.TypeError;
        return gettext(a[0]);
    } }.f } };
    if (std.mem.eql(u8, attr, "dgettext")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (a.len < 2) return error.TypeError;
        return dgettext(a[0], a[1]);
    } }.f } };
    if (std.mem.eql(u8, attr, "ngettext")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (a.len < 3) return error.TypeError;
        return ngettext(a[0], a[1], a[2]);
    } }.f } };
    if (std.mem.eql(u8, attr, "bindtextdomain")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (a.len < 1) return error.TypeError;
        return bindtextdomain(a[0], if (a.len > 1) a[1] else Dynamic.initNone());
    } }.f } };
    if (std.mem.eql(u8, attr, "textdomain")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return textdomain(if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
