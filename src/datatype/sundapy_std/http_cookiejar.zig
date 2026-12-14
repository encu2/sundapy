const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

const MAX_COOKIES: usize = 4096;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn validCookiePart(s: []const u8) bool {
    for (s) |c| {
        if (c < 0x20 or c == 0x7f or c == ';') return false;
    }
    return true;
}

pub fn Cookie(version: Dynamic, name_arg: Dynamic, value_arg: Dynamic, port: Dynamic, domain: Dynamic, path: Dynamic, secure: Dynamic, expires: Dynamic) anyerror!Dynamic {
    _ = port;
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("version"), version);
    _ = d.setSubscript(Dynamic.initStr("name"), name_arg);
    _ = d.setSubscript(Dynamic.initStr("value"), value_arg);
    _ = d.setSubscript(Dynamic.initStr("domain"), domain);
    _ = d.setSubscript(Dynamic.initStr("path"), path);
    _ = d.setSubscript(Dynamic.initStr("secure"), secure);
    _ = d.setSubscript(Dynamic.initStr("expires"), expires);
    return d;
}

pub fn CookieJar() anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("_cookies"), Dynamic.initList(.empty));

    _ = d.setSubscript(Dynamic.initStr("set_cookie"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2 or args[0].value != .dict_type) return Dynamic.initNone();
            const self_dict = args[0];
            const cookie = args[1];
            const c_name = toSlice(cookie.getSubscript(Dynamic.initStr("name")));
            const c_val = toSlice(cookie.getSubscript(Dynamic.initStr("value")));
            const c_domain = toSlice(cookie.getSubscript(Dynamic.initStr("domain")));
            if (c_name.len == 0 or !validCookiePart(c_name) or !validCookiePart(c_val) or !validCookiePart(c_domain)) {
                return error.ValueError;
            }
            var cl = self_dict.getSubscript(Dynamic.initStr("_cookies"));
            if (cl.value == .list_type) {
                var i: usize = 0;
                while (i < cl.value.list_type.items.items.len) {
                    const item = cl.value.list_type.items.items[i];
                    const item_name = toSlice(item.getSubscript(Dynamic.initStr("name")));
                    const item_domain = toSlice(item.getSubscript(Dynamic.initStr("domain")));
                    if (std.mem.eql(u8, c_name, item_name) and std.mem.eql(u8, c_domain, item_domain)) {
                        _ = cl.value.list_type.items.orderedRemove(i);
                    } else {
                        i += 1;
                    }
                }
                if (cl.value.list_type.items.items.len >= MAX_COOKIES) return error.TooManyCookies;
                try cl.value.list_type.items.append(al, cookie);
            }
            return Dynamic.initNone();
        }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("extract_cookies"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return Dynamic.initNone();
            const self_dict = args[0];
            const resp = args[1];
            var set_cookie_headers = std.ArrayList([]const u8).empty;
            defer set_cookie_headers.deinit(al);

            const gh = resp.getSubscript(Dynamic.initStr("getheaders"));
            if (gh.value == .func_type_slice) {
                const hl = gh.value.func_type_slice(al, &[_]Dynamic{resp}, null) catch Dynamic.initList(.empty);
                if (hl.value == .list_type) {
                    for (hl.value.list_type.items.items) |item| {
                        if (item.value == .tuple_type and item.value.tuple_type.items.len >= 2) {
                            const k = toSlice(item.value.tuple_type.items[0]);
                            if (std.ascii.eqlIgnoreCase(k, "Set-Cookie") or std.ascii.eqlIgnoreCase(k, "Set-Cookie2")) {
                                try set_cookie_headers.append(al, toSlice(item.value.tuple_type.items[1]));
                            }
                        }
                    }
                }
            } else {
                const hdrs = resp.getSubscript(Dynamic.initStr("headers"));
                if (hdrs.value == .dict_type) {
                    const val = hdrs.getSubscript(Dynamic.initStr("Set-Cookie"));
                    if (val.value == .str_type) try set_cookie_headers.append(al, val.value.str_type);
                }
            }

            var cl = self_dict.getSubscript(Dynamic.initStr("_cookies"));
            for (set_cookie_headers.items) |hdr| {
                var it = std.mem.splitScalar(u8, hdr, ';');
                var c_name: []const u8 = "";
                var c_val: []const u8 = "";
                var c_path: []const u8 = "/";
                var c_domain: []const u8 = "";
                var c_secure = false;
                var is_first = true;
                while (it.next()) |part| {
                    const trimmed = std.mem.trim(u8, part, " \t\r\n");
                    if (trimmed.len == 0) continue;
                    if (std.mem.indexOfScalar(u8, trimmed, '=')) |eq| {
                        const k = std.mem.trim(u8, trimmed[0..eq], " \t");
                        const v = std.mem.trim(u8, trimmed[eq + 1 ..], " \t");
                        if (is_first) {
                            c_name = k;
                            c_val = v;
                            is_first = false;
                        } else if (std.ascii.eqlIgnoreCase(k, "Path")) {
                            c_path = v;
                        } else if (std.ascii.eqlIgnoreCase(k, "Domain")) {
                            c_domain = v;
                        }
                    } else if (std.ascii.eqlIgnoreCase(trimmed, "Secure")) {
                        c_secure = true;
                    }
                }
                if (c_name.len > 0 and validCookiePart(c_name) and validCookiePart(c_val) and validCookiePart(c_domain) and validCookiePart(c_path)) {
                    if (cl.value == .list_type and cl.value.list_type.items.items.len < MAX_COOKIES) {
                        const new_c = try Cookie(
                            Dynamic.initInt(0),
                            Dynamic.initStr(try al.dupe(u8, c_name)),
                            Dynamic.initStr(try al.dupe(u8, c_val)),
                            Dynamic.initNone(),
                            Dynamic.initStr(try al.dupe(u8, c_domain)),
                            Dynamic.initStr(try al.dupe(u8, c_path)),
                            Dynamic.initBool(c_secure),
                            Dynamic.initNone(),
                        );
                        try cl.value.list_type.items.append(al, new_c);
                    }
                }
            }
            return Dynamic.initNone();
        }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("add_cookie_header"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return Dynamic.initNone();
            const self_dict = args[0];
            var req = args[1];
            const cl = self_dict.getSubscript(Dynamic.initStr("_cookies"));
            if (cl.value != .list_type or cl.value.list_type.items.items.len == 0) return Dynamic.initNone();

            var res = std.ArrayList(u8).empty;
            errdefer res.deinit(al);
            var first = true;
            for (cl.value.list_type.items.items) |c| {
                const k = toSlice(c.getSubscript(Dynamic.initStr("name")));
                const v = toSlice(c.getSubscript(Dynamic.initStr("value")));
                if (k.len > 0 and validCookiePart(k) and validCookiePart(v)) {
                    if (!first) try res.appendSlice(al, "; ");
                    first = false;
                    try res.appendSlice(al, k);
                    try res.append(al, '=');
                    try res.appendSlice(al, v);
                }
            }
            const cookie_str = Dynamic.initStr(try res.toOwnedSlice(al));
            const add_hdr_fn = req.getSubscript(Dynamic.initStr("add_unredirected_header"));
            if (add_hdr_fn.value == .func_type_slice) {
                _ = add_hdr_fn.value.func_type_slice(al, &[_]Dynamic{ req, Dynamic.initStr("Cookie"), cookie_str }, null) catch {};
            } else {
                var hdrs = req.getSubscript(Dynamic.initStr("headers"));
                if (hdrs.value == .dict_type) _ = hdrs.setSubscript(Dynamic.initStr("Cookie"), cookie_str);
            }
            return Dynamic.initNone();
        }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("clear"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                var self_dict = args[0];
                _ = self_dict.setSubscript(Dynamic.initStr("_cookies"), Dynamic.initList(.empty));
            }
            return Dynamic.initNone();
        }
    }.f } });

    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "CookieJar")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try CookieJar(); } }.f } };
    if (std.mem.eql(u8, attr, "Cookie")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return try Cookie(
            if (a.len > 0) a[0] else Dynamic.initInt(0),
            if (a.len > 1) a[1] else Dynamic.initStr(""),
            if (a.len > 2) a[2] else Dynamic.initStr(""),
            if (a.len > 3) a[3] else Dynamic.initNone(),
            if (a.len > 4) a[4] else Dynamic.initStr(""),
            if (a.len > 5) a[5] else Dynamic.initStr("/"),
            if (a.len > 6) a[6] else Dynamic.initBool(false),
            if (a.len > 7) a[7] else Dynamic.initNone(),
        );
    } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
