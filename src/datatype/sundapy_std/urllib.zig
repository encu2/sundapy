const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
pub const parse = @import("urllib_parse.zig");
pub const request = @import("urllib_request.zig");
pub const error_mod = @import("urllib_error.zig");
pub const @"error" = @import("urllib_error.zig");
pub const response = @import("urllib_response.zig");

var parse_mod_dict: ?Dynamic = null;
var error_mod_dict: ?Dynamic = null;
var response_mod_dict: ?Dynamic = null;
var request_mod_dict: ?Dynamic = null;

pub fn get_parse_module() Dynamic {
    if (parse_mod_dict) |d| return d;
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    const p = @import("urllib_parse.zig");
    _ = d.setSubscript(Dynamic.initStr("urlparse"), p.builtin_getattr("urlparse"));
    _ = d.setSubscript(Dynamic.initStr("urlsplit"), p.builtin_getattr("urlsplit"));
    _ = d.setSubscript(Dynamic.initStr("urlunparse"), p.builtin_getattr("urlunparse"));
    _ = d.setSubscript(Dynamic.initStr("urljoin"), p.builtin_getattr("urljoin"));
    _ = d.setSubscript(Dynamic.initStr("quote"), p.builtin_getattr("quote"));
    _ = d.setSubscript(Dynamic.initStr("quote_plus"), p.builtin_getattr("quote_plus"));
    _ = d.setSubscript(Dynamic.initStr("unquote"), p.builtin_getattr("unquote"));
    _ = d.setSubscript(Dynamic.initStr("unquote_plus"), p.builtin_getattr("unquote_plus"));
    _ = d.setSubscript(Dynamic.initStr("urlencode"), p.builtin_getattr("urlencode"));
    _ = d.setSubscript(Dynamic.initStr("parse_qs"), p.builtin_getattr("parse_qs"));
    _ = d.setSubscript(Dynamic.initStr("parse_qsl"), p.builtin_getattr("parse_qsl"));
    parse_mod_dict = d;
    return d;
}

pub fn get_error_module() Dynamic {
    if (error_mod_dict) |d| return d;
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    const em = @import("urllib_error.zig");
    _ = d.setSubscript(Dynamic.initStr("URLError"), em.builtin_getattr("URLError"));
    _ = d.setSubscript(Dynamic.initStr("HTTPError"), em.builtin_getattr("HTTPError"));
    _ = d.setSubscript(Dynamic.initStr("ContentTooShortError"), em.builtin_getattr("ContentTooShortError"));
    error_mod_dict = d;
    return d;
}

pub fn get_response_module() Dynamic {
    if (response_mod_dict) |d| return d;
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    const rm = @import("urllib_response.zig");
    _ = d.setSubscript(Dynamic.initStr("addbase"), rm.builtin_getattr("addbase"));
    _ = d.setSubscript(Dynamic.initStr("addclosehook"), rm.builtin_getattr("addclosehook"));
    _ = d.setSubscript(Dynamic.initStr("addinfo"), rm.builtin_getattr("addinfo"));
    _ = d.setSubscript(Dynamic.initStr("addinfourl"), rm.builtin_getattr("addinfourl"));
    response_mod_dict = d;
    return d;
}

pub fn get_request_module() Dynamic {
    if (request_mod_dict) |d| return d;
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    const req = @import("urllib_request.zig");
    _ = d.setSubscript(Dynamic.initStr("urlopen"), req.builtin_getattr("urlopen"));
    _ = d.setSubscript(Dynamic.initStr("Request"), req.builtin_getattr("Request"));
    _ = d.setSubscript(Dynamic.initStr("urlretrieve"), req.builtin_getattr("urlretrieve"));
    request_mod_dict = d;
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "parse")) return get_parse_module();
    if (std.mem.eql(u8, attr, "request")) return get_request_module();
    if (std.mem.eql(u8, attr, "error")) return get_error_module();
    if (std.mem.eql(u8, attr, "response")) return get_response_module();
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
