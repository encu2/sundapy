const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const CERT_NONE: i64 = 0;
pub const CERT_OPTIONAL: i64 = 1;
pub const CERT_REQUIRED: i64 = 2;

pub const PROTOCOL_TLS: i64 = 2;
pub const PROTOCOL_TLS_CLIENT: i64 = 16;
pub const PROTOCOL_TLS_SERVER: i64 = 17;

pub fn SSLContext(protocol_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("protocol"), Dynamic.fromAny(protocol_arg));
    d.setSubscript(Dynamic.initStr("verify_mode"), Dynamic.initInt(CERT_REQUIRED));
    d.setSubscript(Dynamic.initStr("check_hostname"), Dynamic.initBool(true));
    return d;
}

pub fn create_default_context() Dynamic {
    return SSLContext(Dynamic.initInt(PROTOCOL_TLS_CLIENT));
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "CERT_NONE")) return Dynamic.initInt(CERT_NONE);
    if (std.mem.eql(u8, attr, "CERT_OPTIONAL")) return Dynamic.initInt(CERT_OPTIONAL);
    if (std.mem.eql(u8, attr, "CERT_REQUIRED")) return Dynamic.initInt(CERT_REQUIRED);
    if (std.mem.eql(u8, attr, "PROTOCOL_TLS")) return Dynamic.initInt(PROTOCOL_TLS);
    if (std.mem.eql(u8, attr, "PROTOCOL_TLS_CLIENT")) return Dynamic.initInt(PROTOCOL_TLS_CLIENT);
    if (std.mem.eql(u8, attr, "PROTOCOL_TLS_SERVER")) return Dynamic.initInt(PROTOCOL_TLS_SERVER);
    if (std.mem.eql(u8, attr, "SSLContext")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return SSLContext(if (a.len > 0) a[0] else Dynamic.initInt(PROTOCOL_TLS_CLIENT)); } }.f } };
    if (std.mem.eql(u8, attr, "create_default_context")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return create_default_context(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
