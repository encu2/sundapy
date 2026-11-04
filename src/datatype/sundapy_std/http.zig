const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const client = @import("http_client.zig");
pub const server = @import("http_server.zig");
pub const cookies = @import("http_cookies.zig");
pub const cookiejar = @import("http_cookiejar.zig");

var client_mod_dict: ?Dynamic = null;
var server_mod_dict: ?Dynamic = null;
var cookies_mod_dict: ?Dynamic = null;
var cookiejar_mod_dict: ?Dynamic = null;
var httpstatus_mod_dict: ?Dynamic = null;

pub fn get_client_module() Dynamic {
    if (client_mod_dict) |d| return d;
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("HTTPConnection"), client.builtin_getattr("HTTPConnection"));
    _ = d.setSubscript(Dynamic.initStr("HTTPSConnection"), client.builtin_getattr("HTTPSConnection"));
    _ = d.setSubscript(Dynamic.initStr("HTTPResponse"), client.builtin_getattr("HTTPResponse"));
    _ = d.setSubscript(Dynamic.initStr("OK"), Dynamic.initInt(client.OK));
    _ = d.setSubscript(Dynamic.initStr("NOT_FOUND"), Dynamic.initInt(client.NOT_FOUND));
    _ = d.setSubscript(Dynamic.initStr("BAD_REQUEST"), Dynamic.initInt(client.BAD_REQUEST));
    _ = d.setSubscript(Dynamic.initStr("INTERNAL_SERVER_ERROR"), Dynamic.initInt(client.INTERNAL_SERVER_ERROR));
    client_mod_dict = d;
    return d;
}

pub fn get_server_module() Dynamic {
    if (server_mod_dict) |d| return d;
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("HTTPServer"), server.builtin_getattr("HTTPServer"));
    _ = d.setSubscript(Dynamic.initStr("ThreadingHTTPServer"), server.builtin_getattr("ThreadingHTTPServer"));
    _ = d.setSubscript(Dynamic.initStr("BaseHTTPRequestHandler"), server.builtin_getattr("BaseHTTPRequestHandler"));
    _ = d.setSubscript(Dynamic.initStr("SimpleHTTPRequestHandler"), server.builtin_getattr("SimpleHTTPRequestHandler"));
    server_mod_dict = d;
    return d;
}

pub fn get_cookies_module() Dynamic {
    if (cookies_mod_dict) |d| return d;
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("SimpleCookie"), cookies.builtin_getattr("SimpleCookie"));
    _ = d.setSubscript(Dynamic.initStr("BaseCookie"), cookies.builtin_getattr("BaseCookie"));
    _ = d.setSubscript(Dynamic.initStr("Morsel"), cookies.builtin_getattr("Morsel"));
    cookies_mod_dict = d;
    return d;
}

pub fn get_cookiejar_module() Dynamic {
    if (cookiejar_mod_dict) |d| return d;
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("CookieJar"), cookiejar.builtin_getattr("CookieJar"));
    _ = d.setSubscript(Dynamic.initStr("Cookie"), cookiejar.builtin_getattr("Cookie"));
    cookiejar_mod_dict = d;
    return d;
}

pub fn get_http_status_module() Dynamic {
    if (httpstatus_mod_dict) |d| return d;
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("OK"), Dynamic.initInt(200));
    _ = d.setSubscript(Dynamic.initStr("CREATED"), Dynamic.initInt(201));
    _ = d.setSubscript(Dynamic.initStr("ACCEPTED"), Dynamic.initInt(202));
    _ = d.setSubscript(Dynamic.initStr("NO_CONTENT"), Dynamic.initInt(204));
    _ = d.setSubscript(Dynamic.initStr("MOVED_PERMANENTLY"), Dynamic.initInt(301));
    _ = d.setSubscript(Dynamic.initStr("FOUND"), Dynamic.initInt(302));
    _ = d.setSubscript(Dynamic.initStr("SEE_OTHER"), Dynamic.initInt(303));
    _ = d.setSubscript(Dynamic.initStr("NOT_MODIFIED"), Dynamic.initInt(304));
    _ = d.setSubscript(Dynamic.initStr("BAD_REQUEST"), Dynamic.initInt(400));
    _ = d.setSubscript(Dynamic.initStr("UNAUTHORIZED"), Dynamic.initInt(401));
    _ = d.setSubscript(Dynamic.initStr("FORBIDDEN"), Dynamic.initInt(403));
    _ = d.setSubscript(Dynamic.initStr("NOT_FOUND"), Dynamic.initInt(404));
    _ = d.setSubscript(Dynamic.initStr("METHOD_NOT_ALLOWED"), Dynamic.initInt(405));
    _ = d.setSubscript(Dynamic.initStr("INTERNAL_SERVER_ERROR"), Dynamic.initInt(500));
    _ = d.setSubscript(Dynamic.initStr("NOT_IMPLEMENTED"), Dynamic.initInt(501));
    _ = d.setSubscript(Dynamic.initStr("BAD_GATEWAY"), Dynamic.initInt(502));
    _ = d.setSubscript(Dynamic.initStr("SERVICE_UNAVAILABLE"), Dynamic.initInt(503));
    _ = d.setSubscript(Dynamic.initStr("GATEWAY_TIMEOUT"), Dynamic.initInt(504));
    httpstatus_mod_dict = d;
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "client")) return get_client_module();
    if (std.mem.eql(u8, attr, "server")) return get_server_module();
    if (std.mem.eql(u8, attr, "cookies")) return get_cookies_module();
    if (std.mem.eql(u8, attr, "cookiejar")) return get_cookiejar_module();
    if (std.mem.eql(u8, attr, "HTTPStatus")) return get_http_status_module();
    return client.builtin_getattr(attr);
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
