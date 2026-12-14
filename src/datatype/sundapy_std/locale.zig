const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const LC_CTYPE: i64 = 0;
pub const LC_NUMERIC: i64 = 1;
pub const LC_TIME: i64 = 2;
pub const LC_COLLATE: i64 = 3;
pub const LC_MONETARY: i64 = 4;
pub const LC_MESSAGES: i64 = 5;
pub const LC_ALL: i64 = 6;

pub fn setlocale(category: anytype, locale: anytype) Dynamic {
    _ = category; _ = locale;
    return Dynamic.initStr("C.UTF-8");
}

pub fn getlocale(category: anytype) Dynamic {
    _ = category;
    const alloc = std.heap.c_allocator;
    return Dynamic.initTuple(alloc, &[_]Dynamic{ Dynamic.initStr("en_US"), Dynamic.initStr("UTF-8") });
}

pub fn getdefaultlocale() Dynamic {
    return getlocale(Dynamic.initInt(LC_ALL));
}

pub fn getpreferredencoding(do_setlocale: anytype) Dynamic {
    _ = do_setlocale;
    return Dynamic.initStr("UTF-8");
}

pub fn localeconv() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("decimal_point"), Dynamic.initStr("."));
    d.setSubscript(Dynamic.initStr("thousands_sep"), Dynamic.initStr(""));
    d.setSubscript(Dynamic.initStr("grouping"), Dynamic.initList(std.ArrayList(Dynamic).empty));
    d.setSubscript(Dynamic.initStr("int_curr_symbol"), Dynamic.initStr(""));
    d.setSubscript(Dynamic.initStr("currency_symbol"), Dynamic.initStr(""));
    d.setSubscript(Dynamic.initStr("mon_decimal_point"), Dynamic.initStr("."));
    d.setSubscript(Dynamic.initStr("mon_thousands_sep"), Dynamic.initStr(""));
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "LC_ALL")) return Dynamic.initInt(LC_ALL);
    if (std.mem.eql(u8, attr, "LC_CTYPE")) return Dynamic.initInt(LC_CTYPE);
    if (std.mem.eql(u8, attr, "LC_NUMERIC")) return Dynamic.initInt(LC_NUMERIC);
    if (std.mem.eql(u8, attr, "LC_TIME")) return Dynamic.initInt(LC_TIME);
    if (std.mem.eql(u8, attr, "LC_COLLATE")) return Dynamic.initInt(LC_COLLATE);
    if (std.mem.eql(u8, attr, "LC_MONETARY")) return Dynamic.initInt(LC_MONETARY);
    if (std.mem.eql(u8, attr, "LC_MESSAGES")) return Dynamic.initInt(LC_MESSAGES);
    if (std.mem.eql(u8, attr, "localeconv")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return localeconv(); } }.f } };
    if (std.mem.eql(u8, attr, "setlocale")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (a.len < 1) return error.TypeError;
        return setlocale(a[0], if (a.len > 1) a[1] else Dynamic.initNone());
    } }.f } };
    if (std.mem.eql(u8, attr, "getlocale")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return getlocale(if (a.len > 0) a[0] else Dynamic.initInt(LC_ALL)); } }.f } };
    if (std.mem.eql(u8, attr, "getdefaultlocale")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return getdefaultlocale(); } }.f } };
    if (std.mem.eql(u8, attr, "getpreferredencoding")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return getpreferredencoding(if (a.len > 0) a[0] else Dynamic.initBool(true)); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
