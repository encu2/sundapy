const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const arena = @import("datatype/arena.zig");
const zig_obj = @import("datatype/dynamic/zig_obj.zig");
const buffer_mod = @import("datatype/dynamic/buffer.zig");
const http_client = @import("http_client.zig");
const json_mod = @import("json.zig");

fn kwGet(kwargs: ?Dynamic, key: []const u8) ?Dynamic {
    if (kwargs) |kw| if (kw.value == .dict_type) return kw.value.dict_type.get(Dynamic.initStr(key));
    return null;
}

fn toStrSlice(alloc: std.mem.Allocator, d: Dynamic) ![]const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => (try d.tryBuiltinStr(alloc)).value.str_type,
    };
}

fn urlEncodeAppend(alloc: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    const hex = "0123456789ABCDEF";
    for (s) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~') {
            try out.append(alloc, c);
        } else {
            try out.append(alloc, '%');
            try out.append(alloc, hex[c >> 4]);
            try out.append(alloc, hex[c & 0x0f]);
        }
    }
}

fn encodeDictQuery(alloc: std.mem.Allocator, dict_dyn: Dynamic) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(alloc);
    if (dict_dyn.value != .dict_type) return out.toOwnedSlice(alloc);
    dict_dyn.value.dict_type.lock();
    defer dict_dyn.value.dict_type.unlock();
    var it = dict_dyn.value.dict_type.map.iterator();
    var first = true;
    while (it.next()) |e| {
        if (!first) try out.append(alloc, '&');
        first = false;
        const ks = try toStrSlice(alloc, e.value_ptr.key);
        const vs = try toStrSlice(alloc, e.value_ptr.value);
        try urlEncodeAppend(alloc, &out, ks);
        try out.append(alloc, '=');
        try urlEncodeAppend(alloc, &out, vs);
    }
    return out.toOwnedSlice(alloc);
}

pub const Response = struct {
    pub const __sundapy_class_name__: []const u8 = "Response";

    status_code: i64 = 200,
    ok: bool = true,
    reason: []const u8 = "OK",
    content: Dynamic = Dynamic{ .value = .{ .bytes_type = "" } },
    text: Dynamic = Dynamic.initStr(""),
    headers: Dynamic = Dynamic.initNone(),

    pub fn json(self: *const Response) anyerror!Dynamic {
        return json_mod.loads(self.text);
    }

    pub fn raise_for_status(self: *const Response) anyerror!Dynamic {
        if (self.status_code >= 400) return error.HTTPError;
        return Dynamic.initNone();
    }
};

fn buildHeadersDict(alloc: std.mem.Allocator, raw_list: Dynamic) !Dynamic {
    var d = try Dynamic.tryInitDict(alloc);
    if (raw_list.value == .list_type) {
        for (raw_list.value.list_type.items.items) |item| {
            if (item.value == .tuple_type and item.value.tuple_type.items.len >= 2) {
                const k = item.value.tuple_type.items[0];
                const v = item.value.tuple_type.items[1];
                try d.dictSet(k, v);
                if (k.value == .str_type) {
                    const low = try alloc.alloc(u8, k.value.str_type.len);
                    for (k.value.str_type, 0..) |c, i| low[i] = std.ascii.toLower(c);
                    try d.dictSet(Dynamic.initStr(low), v);
                }
            }
        }
    }
    return d;
}

fn hasHeaderCaseInsensitive(hdrs: Dynamic, target: []const u8) bool {
    if (hdrs.value != .dict_type) return false;
    hdrs.value.dict_type.lock();
    defer hdrs.value.dict_type.unlock();
    var it = hdrs.value.dict_type.map.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.key.value == .str_type and std.ascii.eqlIgnoreCase(e.value_ptr.key.value.str_type, target)) return true;
    }
    return false;
}

pub fn doRequest(alloc: std.mem.Allocator, method_str: []const u8, url_dyn: Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (url_dyn.value != .str_type) return error.TypeError;
    const base_url = url_dyn.value.str_type;
    if (base_url.len == 0) return error.ValueError;

    var full_url_buf = std.ArrayList(u8).empty;
    defer full_url_buf.deinit(alloc);
    try full_url_buf.appendSlice(alloc, base_url);

    if (kwGet(kwargs, "params")) |p| {
        if (!p.isNone()) {
            const qs = try encodeDictQuery(alloc, p);
            defer alloc.free(qs);
            if (qs.len > 0) {
                const sep: u8 = if (std.mem.indexOfScalar(u8, full_url_buf.items, '?') != null) '&' else '?';
                try full_url_buf.append(alloc, sep);
                try full_url_buf.appendSlice(alloc, qs);
            }
        }
    }

    const uri = std.Uri.parse(full_url_buf.items) catch return error.ValueError;
    const is_https = std.ascii.eqlIgnoreCase(uri.scheme, "https");
    if (!is_https and !std.ascii.eqlIgnoreCase(uri.scheme, "http")) return error.UnsupportedScheme;

    const host_s = if (uri.host) |h| switch (h) {
        .raw => |s| s,
        .percent_encoded => |s| s,
    } else return error.ValueError;
    const port: i64 = if (uri.port) |p| @intCast(p) else (if (is_https) 443 else 80);

    var target_buf = std.ArrayList(u8).empty;
    defer target_buf.deinit(alloc);
    const path_s = switch (uri.path) {
        .raw => |s| s,
        .percent_encoded => |s| s,
    };
    if (path_s.len == 0) try target_buf.append(alloc, '/') else try target_buf.appendSlice(alloc, path_s);
    if (uri.query) |q| {
        const qs = switch (q) {
            .raw => |s| s,
            .percent_encoded => |s| s,
        };
        if (qs.len > 0) {
            try target_buf.append(alloc, '?');
            try target_buf.appendSlice(alloc, qs);
        }
    }

    var hdrs_dict = try Dynamic.tryInitDict(alloc);
    if (kwGet(kwargs, "headers")) |h| {
        if (h.value == .dict_type) try hdrs_dict.value.dict_type.update(h);
    }

    var body_slice: []const u8 = "";
    var body_owned: ?[]u8 = null;
    defer if (body_owned) |b| alloc.free(b);

    if (kwGet(kwargs, "json")) |j| {
        if (!j.isNone()) {
            const dumped = try json_mod.dumps(j);
            if (dumped.value == .str_type) body_slice = dumped.value.str_type;
            if (!hasHeaderCaseInsensitive(hdrs_dict, "content-type")) {
                try hdrs_dict.dictSet(Dynamic.initStr("Content-Type"), Dynamic.initStr("application/json"));
            }
        }
    } else if (kwGet(kwargs, "data")) |d| {
        if (!d.isNone()) {
            if (d.value == .dict_type) {
                body_owned = try encodeDictQuery(alloc, d);
                body_slice = body_owned.?;
                if (!hasHeaderCaseInsensitive(hdrs_dict, "content-type")) {
                    try hdrs_dict.dictSet(Dynamic.initStr("Content-Type"), Dynamic.initStr("application/x-www-form-urlencoded"));
                }
            } else if (buffer_mod.extractRawBytes(d)) |raw| {
                body_slice = raw;
            }
        }
    }

    const conn = if (is_https)
        try http_client.HTTPSConnection(Dynamic.initStr(host_s), Dynamic.initInt(port))
    else
        try http_client.HTTPConnection(Dynamic.initStr(host_s), Dynamic.initInt(port));

    const timeout_val = kwGet(kwargs, "timeout") orelse Dynamic.initNone();
    const req_fn = conn.value.dict_type.get(Dynamic.initStr("request")) orelse return error.ConnectionError;
    const req_args = [_]Dynamic{
        conn,
        Dynamic.initStr(method_str),
        Dynamic.initStr(target_buf.items),
        Dynamic.initStr(body_slice),
        hdrs_dict,
        timeout_val,
    };
    _ = try req_fn.builtin_call(alloc, &req_args, null);

    const getresp_fn = conn.value.dict_type.get(Dynamic.initStr("getresponse")) orelse return error.ConnectionError;
    const http_resp = try getresp_fn.builtin_call(alloc, &[_]Dynamic{conn}, null);

    const status = if (http_resp.value == .dict_type) (http_resp.value.dict_type.get(Dynamic.initStr("status")) orelse Dynamic.initInt(200)).toInt() else 200;
    const reason_d = if (http_resp.value == .dict_type) (http_resp.value.dict_type.get(Dynamic.initStr("reason")) orelse Dynamic.initStr("OK")) else Dynamic.initStr("OK");
    const body_d = if (http_resp.value == .dict_type) (http_resp.value.dict_type.get(Dynamic.initStr("buf")) orelse Dynamic.initStr("")) else Dynamic.initStr("");
    const raw_hdrs = if (http_resp.value == .dict_type) (http_resp.value.dict_type.get(Dynamic.initStr("_headers")) orelse Dynamic.initList(alloc)) else Dynamic.initList(alloc);
    const body_bytes = if (body_d.value == .str_type) body_d.value.str_type else "";
    const resp_body = if (std.mem.eql(u8, method_str, "HEAD")) "" else body_bytes;

    const resp = try alloc.create(Response);
    resp.* = .{
        .status_code = status,
        .ok = status >= 200 and status < 400,
        .reason = if (reason_d.value == .str_type) reason_d.value.str_type else "OK",
        .content = .{ .value = .{ .bytes_type = resp_body } },
        .text = Dynamic.initStr(resp_body),
        .headers = try buildHeadersDict(alloc, raw_hdrs),
    };
    return zig_obj.initZigObjPtr(Response, resp);
}

fn makeMethodFn(comptime method: []const u8) *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic {
    return struct {
        fn f(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
            if (args.len < 1) return error.TypeError;
            return doRequest(alloc, method, args[0], kwargs);
        }
    }.f;
}

fn fn_request(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .str_type) return error.TypeError;
    return doRequest(alloc, args[0].value.str_type, args[1], kwargs);
}

pub fn request(method_str: []const u8, url: Dynamic) anyerror!Dynamic {
    return doRequest(arena.alloc, method_str, url, null);
}
pub fn get(url: Dynamic) anyerror!Dynamic { return doRequest(arena.alloc, "GET", url, null); }
pub fn post(url: Dynamic) anyerror!Dynamic { return doRequest(arena.alloc, "POST", url, null); }
pub fn put(url: Dynamic) anyerror!Dynamic { return doRequest(arena.alloc, "PUT", url, null); }
pub fn patch(url: Dynamic) anyerror!Dynamic { return doRequest(arena.alloc, "PATCH", url, null); }
pub fn delete(url: Dynamic) anyerror!Dynamic { return doRequest(arena.alloc, "DELETE", url, null); }
pub fn head(url: Dynamic) anyerror!Dynamic { return doRequest(arena.alloc, "HEAD", url, null); }

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "request")) return .{ .value = .{ .func_type_slice = fn_request } };
    if (std.mem.eql(u8, attr, "get")) return .{ .value = .{ .func_type_slice = makeMethodFn("GET") } };
    if (std.mem.eql(u8, attr, "post")) return .{ .value = .{ .func_type_slice = makeMethodFn("POST") } };
    if (std.mem.eql(u8, attr, "put")) return .{ .value = .{ .func_type_slice = makeMethodFn("PUT") } };
    if (std.mem.eql(u8, attr, "patch")) return .{ .value = .{ .func_type_slice = makeMethodFn("PATCH") } };
    if (std.mem.eql(u8, attr, "delete")) return .{ .value = .{ .func_type_slice = makeMethodFn("DELETE") } };
    if (std.mem.eql(u8, attr, "head")) return .{ .value = .{ .func_type_slice = makeMethodFn("HEAD") } };
    if (std.mem.eql(u8, attr, "options")) return .{ .value = .{ .func_type_slice = makeMethodFn("OPTIONS") } };
    if (std.mem.eql(u8, attr, "HTTPError")) return Dynamic.initStr("HTTPError");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
