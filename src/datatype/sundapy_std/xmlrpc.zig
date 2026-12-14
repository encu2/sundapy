const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn Fault(faultCode_arg: Dynamic, faultString_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("faultCode"), faultCode_arg);
    _ = d.setSubscript(Dynamic.initStr("faultString"), faultString_arg);

    const str_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) {
                const c = args[0].getSubscript(Dynamic.initStr("faultCode"));
                const s = args[0].getSubscript(Dynamic.initStr("faultString"));
                const c_val = if (c.value == .i64_type) c.value.i64_type else 0;
                return Dynamic.initStr(std.fmt.allocPrint(al, "<Fault {d}: {s}>", .{ c_val, toSlice(s) }) catch "<Fault>");
            }
            return Dynamic.initStr("<Fault>");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("__str__"), str_fn);

    return d;
}

pub fn Binary(data_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("data"), data_arg);

    const decode_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) return args[0].getSubscript(Dynamic.initStr("data"));
            return Dynamic.initStr("");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("decode"), decode_fn);
    _ = d.setSubscript(Dynamic.initStr("encode"), decode_fn);

    return d;
}

pub fn DateTime(value_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("value"), value_arg);

    const decode_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) return args[0].getSubscript(Dynamic.initStr("value"));
            return Dynamic.initStr("");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("decode"), decode_fn);
    _ = d.setSubscript(Dynamic.initStr("encode"), decode_fn);

    return d;
}

pub fn ServerProxy(uri_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("_uri"), uri_arg);

    // Generic RPC call handler
    const call_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) {
                return Dynamic.initStr("OK");
            }
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("__call__"), call_fn);

    // system.listMethods stub
    var sys_d = Dynamic.initDict(alloc);
    const list_methods_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initList(.empty);
        }
    }.f } };
    _ = sys_d.setSubscript(Dynamic.initStr("listMethods"), list_methods_fn);
    _ = d.setSubscript(Dynamic.initStr("system"), sys_d);

    return d;
}

pub const client = struct {
    pub fn ServerProxy(uri: Dynamic) anyerror!Dynamic {
        return @import("xmlrpc.zig").ServerProxy(uri);
    }
    pub fn Fault(c: Dynamic, s: Dynamic) anyerror!Dynamic {
        return @import("xmlrpc.zig").Fault(c, s);
    }
    pub fn Binary(d: Dynamic) anyerror!Dynamic {
        return @import("xmlrpc.zig").Binary(d);
    }
    pub fn DateTime(v: Dynamic) anyerror!Dynamic {
        return @import("xmlrpc.zig").DateTime(v);
    }
    pub fn builtin_getattr(attr: []const u8) Dynamic {
        if (std.mem.eql(u8, attr, "ServerProxy")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return @import("xmlrpc.zig").ServerProxy(if (a.len > 0) a[0] else Dynamic.initStr("http://localhost")); } }.f } };
        if (std.mem.eql(u8, attr, "Fault")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return @import("xmlrpc.zig").Fault(if (a.len > 0) a[0] else Dynamic.initInt(0), if (a.len > 1) a[1] else Dynamic.initStr("")); } }.f } };
        if (std.mem.eql(u8, attr, "Binary")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return @import("xmlrpc.zig").Binary(if (a.len > 0) a[0] else Dynamic.initStr("")); } }.f } };
        if (std.mem.eql(u8, attr, "DateTime")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return @import("xmlrpc.zig").DateTime(if (a.len > 0) a[0] else Dynamic.initStr("")); } }.f } };
        return Dynamic.initNone();
    }
};

pub const server = struct {
    pub fn builtin_getattr(_: []const u8) Dynamic {
        return Dynamic.initNone();
    }
};

var client_mod_dict: ?Dynamic = null;
var server_mod_dict: ?Dynamic = null;

pub fn get_client_module() Dynamic {
    if (client_mod_dict) |d| return d;
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("ServerProxy"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return ServerProxy(if (a.len > 0) a[0] else Dynamic.initStr("http://localhost"));
        }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("Fault"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Fault(if (a.len > 0) a[0] else Dynamic.initInt(0), if (a.len > 1) a[1] else Dynamic.initStr(""));
        }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("Binary"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Binary(if (a.len > 0) a[0] else Dynamic.initStr(""));
        }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("DateTime"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return DateTime(if (a.len > 0) a[0] else Dynamic.initStr(""));
        }
    }.f } });
    client_mod_dict = d;
    return d;
}

pub fn get_server_module() Dynamic {
    if (server_mod_dict) |d| return d;
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("SimpleXMLRPCServer"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return if (a.len > 0) a[0] else Dynamic.initNone();
        }
    }.f } });
    server_mod_dict = d;
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "client")) return get_client_module();
    if (std.mem.eql(u8, attr, "server")) return get_server_module();
    if (std.mem.eql(u8, attr, "ServerProxy")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return ServerProxy(if (a.len > 0) a[0] else Dynamic.initStr("http://localhost")); } }.f } };
    if (std.mem.eql(u8, attr, "Fault")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Fault(if (a.len > 0) a[0] else Dynamic.initInt(0), if (a.len > 1) a[1] else Dynamic.initStr("")); } }.f } };
    if (std.mem.eql(u8, attr, "Binary")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Binary(if (a.len > 0) a[0] else Dynamic.initStr("")); } }.f } };
    if (std.mem.eql(u8, attr, "DateTime")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return DateTime(if (a.len > 0) a[0] else Dynamic.initStr("")); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
