const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

const MAX_HEADER_BUF: usize = 1024 * 1024;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn hasCtrlOrNul(s: []const u8) bool {
    for (s) |c| {
        if (c == '\r' or c == '\n' or c == 0) return true;
    }
    return false;
}

fn validHeaderName(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        if (c <= 0x20 or c >= 0x7f or c == ':') return false;
    }
    return true;
}

fn appendWfile(al: std.mem.Allocator, self_dict: Dynamic, line: []const u8) !void {
    var wfile = self_dict.getSubscript(Dynamic.initStr("wfile"));
    const cur = toSlice(wfile.getSubscript(Dynamic.initStr("buf")));
    if (line.len > MAX_HEADER_BUF or cur.len > MAX_HEADER_BUF - line.len) return error.HeaderTooLarge;
    const updated = try std.fmt.allocPrint(al, "{s}{s}", .{ cur, line });
    _ = wfile.setSubscript(Dynamic.initStr("buf"), Dynamic.initStr(updated));
}

pub fn BaseHTTPRequestHandler(request: Dynamic, client_address: Dynamic, server_instance: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("request"), request);
    _ = d.setSubscript(Dynamic.initStr("client_address"), client_address);
    _ = d.setSubscript(Dynamic.initStr("server"), server_instance);
    _ = d.setSubscript(Dynamic.initStr("command"), Dynamic.initStr("GET"));
    _ = d.setSubscript(Dynamic.initStr("path"), Dynamic.initStr("/"));
    _ = d.setSubscript(Dynamic.initStr("request_version"), Dynamic.initStr("HTTP/1.0"));
    _ = d.setSubscript(Dynamic.initStr("headers"), Dynamic.initDict(alloc));

    var w_dict = Dynamic.initDict(alloc);
    _ = w_dict.setSubscript(Dynamic.initStr("buf"), Dynamic.initStr(""));
    _ = w_dict.setSubscript(Dynamic.initStr("pos"), Dynamic.initInt(0));
    _ = d.setSubscript(Dynamic.initStr("wfile"), w_dict);

    var r_dict = Dynamic.initDict(alloc);
    _ = r_dict.setSubscript(Dynamic.initStr("buf"), Dynamic.initStr(""));
    _ = r_dict.setSubscript(Dynamic.initStr("pos"), Dynamic.initInt(0));
    _ = d.setSubscript(Dynamic.initStr("rfile"), r_dict);

    const send_resp_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return error.TypeError;
            const code: i64 = if (args[1].value == .i64_type) args[1].value.i64_type else 200;
            if (code < 100 or code > 599) return error.ValueError;
            const msg: []const u8 = if (args.len > 2 and (args[2].value == .str_type or args[2].value == .bytes_type)) toSlice(args[2]) else (if (code == 200) "OK" else "Response");
            if (hasCtrlOrNul(msg)) return error.ValueError;
            const line = try std.fmt.allocPrint(al, "HTTP/1.0 {d} {s}\r\nServer: SundaPyHTTP/1.0\r\n", .{ code, msg });
            defer al.free(line);
            try appendWfile(al, args[0], line);
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("send_response"), send_resp_fn);

    const send_hdr_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 3) return error.TypeError;
            const kw = toSlice(args[1]);
            const val = toSlice(args[2]);
            if (!validHeaderName(kw) or hasCtrlOrNul(val)) return error.ValueError;
            const line = try std.fmt.allocPrint(al, "{s}: {s}\r\n", .{ kw, val });
            defer al.free(line);
            try appendWfile(al, args[0], line);
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("send_header"), send_hdr_fn);

    const end_hdrs_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 1) return Dynamic.initNone();
            try appendWfile(al, args[0], "\r\n");
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("end_headers"), end_hdrs_fn);

    const do_get_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 1) return Dynamic.initNone();
            const self_dict = args[0];
            _ = try send_resp_fn.value.func_type_slice(al, &[_]Dynamic{ self_dict, Dynamic.initInt(200) }, null);
            _ = try send_hdr_fn.value.func_type_slice(al, &[_]Dynamic{ self_dict, Dynamic.initStr("Content-Type"), Dynamic.initStr("text/plain") }, null);
            _ = try end_hdrs_fn.value.func_type_slice(al, &[_]Dynamic{self_dict}, null);
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("do_GET"), do_get_fn);
    _ = d.setSubscript(Dynamic.initStr("do_HEAD"), do_get_fn);
    _ = d.setSubscript(Dynamic.initStr("do_POST"), do_get_fn);

    return d;
}

pub fn SimpleHTTPRequestHandler(request: Dynamic, client_address: Dynamic, server_instance: Dynamic) anyerror!Dynamic {
    return BaseHTTPRequestHandler(request, client_address, server_instance);
}

pub fn HTTPServer(server_address: Dynamic, RequestHandlerClass: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("server_address"), server_address);
    _ = d.setSubscript(Dynamic.initStr("RequestHandlerClass"), RequestHandlerClass);
    _ = d.setSubscript(Dynamic.initStr("socket"), Dynamic.initNone());
    _ = d.setSubscript(Dynamic.initStr("_running"), Dynamic.initBool(true));

    _ = d.setSubscript(Dynamic.initStr("serve_forever"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initNone();
        }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("handle_request"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                const self_dict = args[0];
                const handler_cls = self_dict.getSubscript(Dynamic.initStr("RequestHandlerClass"));
                if (handler_cls.value == .func_type_slice) {
                    _ = handler_cls.value.func_type_slice(al, &[_]Dynamic{ Dynamic.initNone(), Dynamic.initNone(), self_dict }, null) catch {};
                }
            }
            return Dynamic.initNone();
        }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("server_close"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                var self_dict = args[0];
                _ = self_dict.setSubscript(Dynamic.initStr("_running"), Dynamic.initBool(false));
            }
            return Dynamic.initNone();
        }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("fileno"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initInt(-1);
        }
    }.f } });

    return d;
}

pub fn ThreadingHTTPServer(server_address: Dynamic, RequestHandlerClass: Dynamic) anyerror!Dynamic {
    return HTTPServer(server_address, RequestHandlerClass);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "HTTPServer")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try HTTPServer(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "ThreadingHTTPServer")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try ThreadingHTTPServer(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "BaseHTTPRequestHandler")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try BaseHTTPRequestHandler(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone(), if (a.len > 2) a[2] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "SimpleHTTPRequestHandler")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try SimpleHTTPRequestHandler(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone(), if (a.len > 2) a[2] else Dynamic.initNone()); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
