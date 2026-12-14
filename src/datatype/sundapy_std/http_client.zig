const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const OK: i64 = 200;
pub const CREATED: i64 = 201;
pub const ACCEPTED: i64 = 202;
pub const NO_CONTENT: i64 = 204;
pub const MOVED_PERMANENTLY: i64 = 301;
pub const FOUND: i64 = 302;
pub const SEE_OTHER: i64 = 303;
pub const NOT_MODIFIED: i64 = 304;
pub const BAD_REQUEST: i64 = 400;
pub const UNAUTHORIZED: i64 = 401;
pub const FORBIDDEN: i64 = 403;
pub const NOT_FOUND: i64 = 404;
pub const METHOD_NOT_ALLOWED: i64 = 405;
pub const INTERNAL_SERVER_ERROR: i64 = 500;
pub const NOT_IMPLEMENTED: i64 = 501;
pub const BAD_GATEWAY: i64 = 502;
pub const SERVICE_UNAVAILABLE: i64 = 503;
pub const GATEWAY_TIMEOUT: i64 = 504;

const MAX_BODY_BYTES: usize = 16 * 1024 * 1024;
const EINTR: isize = 4;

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

fn validToken(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        if (c <= 0x20 or c >= 0x7f or c == ':' or c == '(' or c == ')' or c == '<' or c == '>' or c == '@' or c == ',' or c == ';') return false;
    }
    return true;
}

fn validHost(s: []const u8) bool {
    if (s.len == 0 or s.len >= 255) return false;
    for (s) |c| {
        if (c <= 0x20 or c == 0x7f or c == '/' or c == '?' or c == '#' or c == '@' or c == '\\') return false;
    }
    return true;
}

fn parseMethod(s: []const u8) !std.http.Method {
    if (!validToken(s)) return error.ValueError;
    if (std.mem.eql(u8, s, "GET")) return .GET;
    if (std.mem.eql(u8, s, "POST")) return .POST;
    if (std.mem.eql(u8, s, "PUT")) return .PUT;
    if (std.mem.eql(u8, s, "DELETE")) return .DELETE;
    if (std.mem.eql(u8, s, "HEAD")) return .HEAD;
    if (std.mem.eql(u8, s, "PATCH")) return .PATCH;
    if (std.mem.eql(u8, s, "OPTIONS")) return .OPTIONS;
    return error.InvalidMethod;
}

const CappedWriter = struct {
    alloc: std.mem.Allocator,
    list: std.ArrayList(u8) = .empty,
    max_bytes: usize,
    writer: std.Io.Writer = .{ .buffer = &.{}, .vtable = &.{ .drain = drain } },

    fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const self: *@This() = @alignCast(@fieldParentPtr("writer", w));
        if (data.len == 0) return 0;
        var total: usize = 0;
        for (data[0 .. data.len - 1]) |chunk| {
            if (chunk.len > self.max_bytes - self.list.items.len) return error.WriteFailed;
            self.list.appendSlice(self.alloc, chunk) catch return error.WriteFailed;
            total += chunk.len;
        }
        const pat = data[data.len - 1];
        for (0..splat) |_| {
            if (pat.len > self.max_bytes - self.list.items.len) return error.WriteFailed;
            self.list.appendSlice(self.alloc, pat) catch return error.WriteFailed;
            total += pat.len;
        }
        return total;
    }
};

pub fn HTTPResponse(status: i64, reason: []const u8, headers_list: Dynamic, body: []const u8) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("status"), Dynamic.initInt(status));
    _ = d.setSubscript(Dynamic.initStr("code"), Dynamic.initInt(status));
    _ = d.setSubscript(Dynamic.initStr("reason"), Dynamic.initStr(reason));
    _ = d.setSubscript(Dynamic.initStr("version"), Dynamic.initInt(11));
    _ = d.setSubscript(Dynamic.initStr("closed"), Dynamic.initBool(false));
    _ = d.setSubscript(Dynamic.initStr("buf"), Dynamic.initStr(body));
    _ = d.setSubscript(Dynamic.initStr("pos"), Dynamic.initInt(0));
    _ = d.setSubscript(Dynamic.initStr("_headers"), headers_list);

    const read_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0 or args[0].value != .dict_type) return Dynamic.initStr("");
            var self_dict = args[0];
            const slice = toSlice(self_dict.getSubscript(Dynamic.initStr("buf")));
            const pos_dyn = self_dict.getSubscript(Dynamic.initStr("pos"));
            var pos: usize = if (pos_dyn.value == .i64_type and pos_dyn.value.i64_type > 0) @min(slice.len, @as(usize, @intCast(pos_dyn.value.i64_type))) else 0;
            var amt: usize = slice.len - pos;
            if (args.len > 1 and args[1].value == .i64_type and args[1].value.i64_type >= 0) {
                amt = @min(amt, @as(usize, @intCast(@min(args[1].value.i64_type, @as(i64, @intCast(slice.len))))));
            }
            const res = slice[pos .. pos + amt];
            pos += amt;
            _ = self_dict.setSubscript(Dynamic.initStr("pos"), Dynamic.initInt(@intCast(pos)));
            return Dynamic.initStr(res);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("read"), read_fn);

    const getheader_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return Dynamic.initNone();
            const name = toSlice(args[1]);
            const def_val = if (args.len > 2) args[2] else Dynamic.initNone();
            const hl = args[0].getSubscript(Dynamic.initStr("_headers"));
            if (hl.value == .list_type) {
                for (hl.value.list_type.items.items) |item| {
                    if (item.value == .tuple_type and item.value.tuple_type.items.len >= 2) {
                        if (std.ascii.eqlIgnoreCase(toSlice(item.value.tuple_type.items[0]), name)) return item.value.tuple_type.items[1];
                    }
                }
            }
            return def_val;
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("getheader"), getheader_fn);

    const getheaders_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) return args[0].getSubscript(Dynamic.initStr("_headers"));
            return Dynamic.initList(.empty);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("getheaders"), getheaders_fn);

    const close_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                var sd = args[0];
                _ = sd.setSubscript(Dynamic.initStr("closed"), Dynamic.initBool(true));
            }
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("close"), close_fn);
    return d;
}

fn sendAll(fd: i32, data: []const u8) !void {
    var off: usize = 0;
    while (off < data.len) {
        const rc = std.os.linux.sendto(fd, data[off..].ptr, data.len - off, std.os.linux.MSG.NOSIGNAL, null, 0);
        const n: isize = @bitCast(rc);
        if (n < 0) {
            if (-n == EINTR) continue;
            return error.ConnectionError;
        }
        if (n == 0) return error.ConnectionError;
        off += @intCast(n);
    }
}

fn recvCapped(al: std.mem.Allocator, fd: i32) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(al);
    var chunk: [8192]u8 = undefined;
    while (true) {
        const rc = std.os.linux.recvfrom(fd, &chunk, chunk.len, 0, null, null);
        const n: isize = @bitCast(rc);
        if (n < 0) {
            if (-n == EINTR) continue;
            return error.ConnectionError;
        }
        if (n == 0) break;
        const un: usize = @intCast(n);
        if (un > MAX_BODY_BYTES - out.items.len) return error.ResponseTooLarge;
        try out.appendSlice(al, chunk[0..un]);
    }
    return try out.toOwnedSlice(al);
}

fn extractExtraHeaders(al: std.mem.Allocator, headers_dyn: ?Dynamic) ![]std.http.Header {
    const hd = headers_dyn orelse return &.{};
    if (hd.value != .dict_type) return error.TypeError;
    var list = std.ArrayList(std.http.Header).empty;
    errdefer list.deinit(al);
    hd.value.dict_type.lock();
    defer hd.value.dict_type.unlock();
    var it = hd.value.dict_type.map.iterator();
    while (it.next()) |e| {
        const k = toSlice(e.value_ptr.key);
        const v = toSlice(e.value_ptr.value);
        if (!validToken(k) or hasCtrlOrNul(v)) return error.ValueError;
        try list.append(al, .{ .name = k, .value = v });
    }
    return try list.toOwnedSlice(al);
}

fn doTlsRequest(al: std.mem.Allocator, host: []const u8, port: u16, method_s: []const u8, url_raw: []const u8, body: []const u8, extra_hdrs: []const std.http.Header) !Dynamic {
    const method = try parseMethod(method_s);
    const path = if (url_raw.len == 0) "/" else url_raw;
    const prefix = if (path[0] == '/') "" else "/";
    const full_url = try std.fmt.allocPrint(al, "https://{s}:{d}{s}{s}", .{ host, port, prefix, path });
    defer al.free(full_url);
    const uri = std.Uri.parse(full_url) catch return error.ValueError;

    var threaded_io = std.Io.Threaded.init(al, .{});
    defer threaded_io.deinit();
    var client = std.http.Client{ .allocator = al, .io = threaded_io.io() };
    defer client.deinit();

    var cw = CappedWriter{ .alloc = al, .max_bytes = MAX_BODY_BYTES };
    errdefer cw.list.deinit(al);
    const res = try client.fetch(.{
        .location = .{ .uri = uri },
        .method = method,
        .payload = if (body.len > 0) body else null,
        .extra_headers = extra_hdrs,
        .response_writer = &cw.writer,
    });
    const owned = try cw.list.toOwnedSlice(al);
    return try HTTPResponse(@intCast(@intFromEnum(res.status)), res.status.phrase() orelse "OK", Dynamic.initList(.empty), owned);
}

fn makeConn(host_arg: Dynamic, port_arg: Dynamic, use_tls: bool) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("host"), host_arg);
    _ = d.setSubscript(Dynamic.initStr("port"), if (port_arg.value == .i64_type) port_arg else Dynamic.initInt(if (use_tls) 443 else 80));
    _ = d.setSubscript(Dynamic.initStr("_tls"), Dynamic.initBool(use_tls));
    _ = d.setSubscript(Dynamic.initStr("_response"), Dynamic.initNone());

    const req_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 3) return error.TypeError;
            var self_dict = args[0];
            const method = toSlice(args[1]);
            const url = toSlice(args[2]);
            const body = if (args.len > 3) toSlice(args[3]) else "";
            const hdrs_arg: ?Dynamic = if (args.len > 4 and args[4].value != .none_type) args[4] else null;
            const host_s = toSlice(self_dict.getSubscript(Dynamic.initStr("host")));
            const port_v = self_dict.getSubscript(Dynamic.initStr("port"));
            const port_i = if (port_v.value == .i64_type) port_v.value.i64_type else 80;
            if (port_i < 1 or port_i > 65535) return error.ValueError;
            const port: u16 = @intCast(port_i);
            if (!validHost(host_s) or !validToken(method) or hasCtrlOrNul(url)) return error.ValueError;

            const extra_hdrs = try extractExtraHeaders(al, hdrs_arg);
            defer if (extra_hdrs.len > 0) al.free(extra_hdrs);

            const timeout_d: ?Dynamic = if (args.len > 5 and !args[5].isNone()) args[5] else null;
            if (self_dict.getSubscript(Dynamic.initStr("_tls")).toBool()) {
                const resp = try doTlsRequest(al, host_s, port, method, url, body, extra_hdrs);
                _ = self_dict.setSubscript(Dynamic.initStr("_response"), resp);
                return Dynamic.initNone();
            }

            const sock_ops = @import("socket_ops.zig");
            const sin = try sock_ops.resolveIpv4(host_s, port);
            const sfd = std.os.linux.socket(std.os.linux.AF.INET, std.os.linux.SOCK.STREAM | std.os.linux.SOCK.CLOEXEC, 0);
            const sfd_i: isize = @bitCast(sfd);
            if (sfd_i < 0 or sfd_i > std.math.maxInt(i32)) return error.ConnectionError;
            const sock_fd: i32 = @intCast(sfd_i);
            defer _ = std.os.linux.close(sock_fd);
            const t_sec: f64 = if (timeout_d) |td| td.toFloat() else 5.0;
            sock_ops.applyTimeout(sock_fd, t_sec);
            while (true) {
                const crc = std.os.linux.connect(sock_fd, @ptrCast(&sin), @sizeOf(std.os.linux.sockaddr.in));
                const ci: isize = @bitCast(crc);
                if (ci >= 0) break;
                if (-ci == EINTR) continue;
                return error.ConnectionError;
            }

            var req_buf = std.ArrayList(u8).empty;
            defer req_buf.deinit(al);
            const path = if (url.len == 0) "/" else url;
            const head = try std.fmt.allocPrint(al, "{s} {s} HTTP/1.1\r\nHost: {s}\r\nConnection: close\r\nContent-Length: {d}\r\n", .{ method, path, host_s, body.len });
            defer al.free(head);
            try req_buf.appendSlice(al, head);
            for (extra_hdrs) |h| {
                const hline = try std.fmt.allocPrint(al, "{s}: {s}\r\n", .{ h.name, h.value });
                defer al.free(hline);
                try req_buf.appendSlice(al, hline);
            }
            try req_buf.appendSlice(al, "\r\n");
            try req_buf.appendSlice(al, body);
            try sendAll(sock_fd, req_buf.items);

            const raw_resp = try recvCapped(al, sock_fd);
            defer al.free(raw_resp);
            var resp_status: i64 = 200;
            var resp_reason: []const u8 = "OK";
            var resp_body: []const u8 = "";
            var headers_list = Dynamic.initList(.empty);
            if (std.mem.indexOf(u8, raw_resp, "\r\n\r\n")) |hdr_end| {
                resp_body = try al.dupe(u8, raw_resp[hdr_end + 4 ..]);
                var lines = std.mem.splitSequence(u8, raw_resp[0..hdr_end], "\r\n");
                if (lines.next()) |sl| {
                    var parts = std.mem.splitScalar(u8, sl, ' ');
                    _ = parts.next();
                    if (parts.next()) |sc| resp_status = std.fmt.parseInt(i64, sc, 10) catch 200;
                    if (parts.next()) |r| resp_reason = try al.dupe(u8, r);
                }
                while (lines.next()) |line| {
                    if (std.mem.indexOfScalar(u8, line, ':')) |col| {
                        const hk = try al.dupe(u8, std.mem.trim(u8, line[0..col], " "));
                        const hv = try al.dupe(u8, std.mem.trim(u8, line[col + 1 ..], " "));
                        const pair = [_]Dynamic{ Dynamic.initStr(hk), Dynamic.initStr(hv) };
                        try headers_list.value.list_type.items.append(al, Dynamic.initTuple(al, &pair));
                    }
                }
            } else {
                resp_body = try al.dupe(u8, raw_resp);
            }
            const resp = try HTTPResponse(resp_status, resp_reason, headers_list, resp_body);
            _ = self_dict.setSubscript(Dynamic.initStr("_response"), resp);
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("request"), req_fn);
    _ = d.setSubscript(Dynamic.initStr("getresponse"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) {
                const resp = args[0].getSubscript(Dynamic.initStr("_response"));
                if (resp.value == .dict_type) return resp;
            }
            return try HTTPResponse(200, "OK", Dynamic.initList(.empty), "");
        }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("close"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initNone(); }
    }.f } });
    return d;
}

pub fn HTTPConnection(host_arg: Dynamic, port_arg: Dynamic) anyerror!Dynamic {
    return makeConn(host_arg, port_arg, false);
}

pub fn HTTPSConnection(host_arg: Dynamic, port_arg: Dynamic) anyerror!Dynamic {
    return makeConn(host_arg, port_arg, true);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    inline for (.{
        .{ "OK", OK }, .{ "CREATED", CREATED }, .{ "ACCEPTED", ACCEPTED }, .{ "NO_CONTENT", NO_CONTENT },
        .{ "MOVED_PERMANENTLY", MOVED_PERMANENTLY }, .{ "FOUND", FOUND }, .{ "SEE_OTHER", SEE_OTHER }, .{ "NOT_MODIFIED", NOT_MODIFIED },
        .{ "BAD_REQUEST", BAD_REQUEST }, .{ "UNAUTHORIZED", UNAUTHORIZED }, .{ "FORBIDDEN", FORBIDDEN }, .{ "NOT_FOUND", NOT_FOUND },
        .{ "METHOD_NOT_ALLOWED", METHOD_NOT_ALLOWED }, .{ "INTERNAL_SERVER_ERROR", INTERNAL_SERVER_ERROR },
        .{ "NOT_IMPLEMENTED", NOT_IMPLEMENTED }, .{ "BAD_GATEWAY", BAD_GATEWAY }, .{ "SERVICE_UNAVAILABLE", SERVICE_UNAVAILABLE },
        .{ "GATEWAY_TIMEOUT", GATEWAY_TIMEOUT },
    }) |kv| {
        if (std.mem.eql(u8, attr, kv[0])) return Dynamic.initInt(kv[1]);
    }
    if (std.mem.eql(u8, attr, "HTTPConnection")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try HTTPConnection(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initInt(80)); } }.f } };
    if (std.mem.eql(u8, attr, "HTTPSConnection")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try HTTPSConnection(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initInt(443)); } }.f } };
    if (std.mem.eql(u8, attr, "HTTPResponse")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const st: i64 = if (a.len > 0 and a[0].value == .i64_type) a[0].value.i64_type else 200;
        const re: []const u8 = if (a.len > 1) toSlice(a[1]) else "OK";
        return try HTTPResponse(st, re, Dynamic.initList(.empty), "");
    } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
