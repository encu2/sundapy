const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub fn BaseRequestHandler(request: Dynamic, client_address: Dynamic, server_instance: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("request"), request);
    _ = d.setSubscript(Dynamic.initStr("client_address"), client_address);
    _ = d.setSubscript(Dynamic.initStr("server"), server_instance);

    const noop_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("setup"), noop_fn);
    _ = d.setSubscript(Dynamic.initStr("handle"), noop_fn);
    _ = d.setSubscript(Dynamic.initStr("finish"), noop_fn);

    return d;
}

pub fn StreamRequestHandler(request: Dynamic, client_address: Dynamic, server_instance: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = try BaseRequestHandler(request, client_address, server_instance);

    var r_dict = Dynamic.initDict(alloc);
    _ = r_dict.setSubscript(Dynamic.initStr("buf"), Dynamic.initStr(""));
    _ = r_dict.setSubscript(Dynamic.initStr("pos"), Dynamic.initInt(0));
    _ = d.setSubscript(Dynamic.initStr("rfile"), r_dict);

    var w_dict = Dynamic.initDict(alloc);
    _ = w_dict.setSubscript(Dynamic.initStr("buf"), Dynamic.initStr(""));
    _ = w_dict.setSubscript(Dynamic.initStr("pos"), Dynamic.initInt(0));
    _ = d.setSubscript(Dynamic.initStr("wfile"), w_dict);

    return d;
}

pub fn DatagramRequestHandler(request: Dynamic, client_address: Dynamic, server_instance: Dynamic) anyerror!Dynamic {
    var d = try BaseRequestHandler(request, client_address, server_instance);
    _ = d.setSubscript(Dynamic.initStr("packet"), Dynamic.initStr(""));
    _ = d.setSubscript(Dynamic.initStr("socket"), Dynamic.initNone());
    return d;
}

pub fn BaseServer(server_address: Dynamic, RequestHandlerClass: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("server_address"), server_address);
    _ = d.setSubscript(Dynamic.initStr("RequestHandlerClass"), RequestHandlerClass);
    _ = d.setSubscript(Dynamic.initStr("socket"), Dynamic.initNone());
    _ = d.setSubscript(Dynamic.initStr("_running"), Dynamic.initBool(true));

    // serve_forever(poll_interval=0.5)
    const serve_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("serve_forever"), serve_fn);

    // shutdown()
    const shutdown_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                var self_dict = args[0];
                _ = self_dict.setSubscript(Dynamic.initStr("_running"), Dynamic.initBool(false));
            }
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("shutdown"), shutdown_fn);

    // handle_request()
    const handle_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) {
                const self_dict = args[0];
                const handler_cls = self_dict.getSubscript(Dynamic.initStr("RequestHandlerClass"));
                if (handler_cls.value == .func_type_slice) {
                    _ = handler_cls.value.func_type_slice(al, &[_]Dynamic{ Dynamic.initNone(), Dynamic.initNone(), self_dict }, null) catch {};
                }
            }
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("handle_request"), handle_fn);

    // server_close()
    const close_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                var self_dict = args[0];
                _ = self_dict.setSubscript(Dynamic.initStr("_running"), Dynamic.initBool(false));
            }
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("server_close"), close_fn);

    // fileno()
    const fileno_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initInt(-1);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("fileno"), fileno_fn);

    return d;
}

pub fn TCPServer(server_address: Dynamic, RequestHandlerClass: Dynamic) anyerror!Dynamic {
    return BaseServer(server_address, RequestHandlerClass);
}

pub fn UDPServer(server_address: Dynamic, RequestHandlerClass: Dynamic) anyerror!Dynamic {
    return BaseServer(server_address, RequestHandlerClass);
}

pub fn ThreadingTCPServer(server_address: Dynamic, RequestHandlerClass: Dynamic) anyerror!Dynamic {
    return BaseServer(server_address, RequestHandlerClass);
}

pub fn ThreadingUDPServer(server_address: Dynamic, RequestHandlerClass: Dynamic) anyerror!Dynamic {
    return BaseServer(server_address, RequestHandlerClass);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "BaseServer")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try BaseServer(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "TCPServer")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try TCPServer(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "UDPServer")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try UDPServer(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "ThreadingTCPServer")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try ThreadingTCPServer(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "ThreadingUDPServer")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try ThreadingUDPServer(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "BaseRequestHandler")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try BaseRequestHandler(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone(), if (a.len > 2) a[2] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "StreamRequestHandler")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try StreamRequestHandler(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone(), if (a.len > 2) a[2] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "DatagramRequestHandler")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try DatagramRequestHandler(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone(), if (a.len > 2) a[2] else Dynamic.initNone()); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
