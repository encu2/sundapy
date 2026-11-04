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

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn HTTPResponse(status: i64, reason: []const u8, headers_list: Dynamic, body: []const u8) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("status"), Dynamic.initInt(status));
    _ = d.setSubscript(Dynamic.initStr("code"), Dynamic.initInt(status));
    _ = d.setSubscript(Dynamic.initStr("reason"), Dynamic.initStr(reason));
    _ = d.setSubscript(Dynamic.initStr("version"), Dynamic.initInt(11));
    _ = d.setSubscript(Dynamic.initStr("closed"), Dynamic.initBool(false));
    _ = d.setSubscript(Dynamic.initStr("buf"), Dynamic.initStr(body));
    _ = d.setSubscript(Dynamic.initStr("pos"), Dynamic.initInt(0));
    _ = d.setSubscript(Dynamic.initStr("_headers"), headers_list);

    // read(amt)
    const read_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                var self_dict = args[0];
                const buf_dyn = self_dict.getSubscript(Dynamic.initStr("buf"));
                const pos_dyn = self_dict.getSubscript(Dynamic.initStr("pos"));
                const slice = toSlice(buf_dyn);
                var pos: usize = if (pos_dyn.value == .i64_type) @intCast(@max(0, pos_dyn.value.i64_type)) else 0;
                var amt: usize = slice.len - pos;
                if (args.len > 1 and args[1].value == .i64_type and args[1].value.i64_type >= 0) {
                    amt = @min(amt, @as(usize, @intCast(args[1].value.i64_type)));
                }
                const res = slice[pos .. pos + amt];
                pos += amt;
                _ = self_dict.setSubscript(Dynamic.initStr("pos"), Dynamic.initInt(@intCast(pos)));
                return Dynamic.initStr(res);
            }
            return Dynamic.initStr("");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("read"), read_fn);

    // getheader(name, default)
    const getheader_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return Dynamic.initNone();
            const self_dict = args[0];
            const name = toSlice(args[1]);
            const def_val = if (args.len > 2) args[2] else Dynamic.initNone();
            const hl = self_dict.getSubscript(Dynamic.initStr("_headers"));
            if (hl.value == .list_type) {
                for (hl.value.list_type.items.items) |item| {
                    if (item.value == .tuple_type and item.value.tuple_type.items.len >= 2) {
                        const k = toSlice(item.value.tuple_type.items[0]);
                        if (std.ascii.eqlIgnoreCase(k, name)) {
                            return item.value.tuple_type.items[1];
                        }
                    }
                }
            }
            return def_val;
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("getheader"), getheader_fn);

    // getheaders()
    const getheaders_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) {
                return args[0].getSubscript(Dynamic.initStr("_headers"));
            }
            return Dynamic.initList(.empty);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("getheaders"), getheaders_fn);

    // close()
    const close_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                var self_dict = args[0];
                _ = self_dict.setSubscript(Dynamic.initStr("closed"), Dynamic.initBool(true));
            }
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("close"), close_fn);

    return d;
}

pub fn HTTPConnection(host_arg: Dynamic, port_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("host"), host_arg);
    _ = d.setSubscript(Dynamic.initStr("port"), if (port_arg.value == .i64_type) port_arg else Dynamic.initInt(80));
    _ = d.setSubscript(Dynamic.initStr("timeout"), Dynamic.initNone());
    _ = d.setSubscript(Dynamic.initStr("sock"), Dynamic.initNone());
    _ = d.setSubscript(Dynamic.initStr("_response"), Dynamic.initNone());

    // request(method, url, body=None, headers={})
    const req_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
            _ = kwargs;
            if (args.len < 3) return Dynamic.initNone();
            var self_dict = args[0];
            const method = toSlice(args[1]);
            const url = toSlice(args[2]);
            const body = if (args.len > 3) toSlice(args[3]) else "";

            const host_s = toSlice(self_dict.getSubscript(Dynamic.initStr("host")));
            const port_val = self_dict.getSubscript(Dynamic.initStr("port"));
            const port: u16 = if (port_val.value == .i64_type) @intCast(port_val.value.i64_type) else 80;

            var resp_status: i64 = 200;
            var resp_reason: []const u8 = "OK";
            var resp_body: []const u8 = "";
            var headers_list = Dynamic.initList(.empty);

            // Connect socket and perform HTTP request
            var hints: std.c.addrinfo = undefined;
            @memset(std.mem.asBytes(&hints), 0);
            hints.family = std.os.linux.AF.INET;
            hints.socktype = std.os.linux.SOCK.STREAM;

            var host_z: [256]u8 = undefined;
            if (host_s.len < 255 and host_s.len > 0) {
                @memcpy(host_z[0..host_s.len], host_s);
                host_z[host_s.len] = 0;
                var port_z: [16]u8 = undefined;
                const port_str = std.fmt.bufPrintZ(&port_z, "{d}", .{port}) catch "80";

                var res_addr: ?*std.c.addrinfo = null;
                if (@intFromEnum(std.c.getaddrinfo(@ptrCast(&host_z), @ptrCast(port_str), &hints, &res_addr)) == 0 and res_addr != null) {
                    defer std.c.freeaddrinfo(res_addr.?);
                    const sockfd = std.os.linux.socket(std.os.linux.AF.INET, std.os.linux.SOCK.STREAM | std.os.linux.SOCK.CLOEXEC, 0);
                    if (@as(isize, @bitCast(sockfd)) >= 0) {
                        const fd: i32 = @intCast(sockfd);
                        defer _ = std.os.linux.close(fd);

                        var tv = std.os.linux.timeval{ .sec = 4, .usec = 0 };
                        _ = std.os.linux.setsockopt(fd, std.os.linux.SOL.SOCKET, std.os.linux.SO.SNDTIMEO, @ptrCast(&tv), @sizeOf(std.os.linux.timeval));
                        _ = std.os.linux.setsockopt(fd, std.os.linux.SOL.SOCKET, std.os.linux.SO.RCVTIMEO, @ptrCast(&tv), @sizeOf(std.os.linux.timeval));

                        const sa_ptr: *const std.os.linux.sockaddr = @ptrCast(res_addr.?.addr.?);
                        if (@as(isize, @bitCast(std.os.linux.connect(fd, sa_ptr, res_addr.?.addrlen))) >= 0) {
                            var req_buf: [2048]u8 = undefined;
                            const req_str = std.fmt.bufPrint(&req_buf, "{s} {s} HTTP/1.1\r\nHost: {s}\r\nConnection: close\r\nContent-Length: {d}\r\n\r\n{s}", .{
                                method, url, host_s, body.len, body,
                            }) catch "";
                            _ = std.os.linux.sendto(fd, req_str.ptr, req_str.len, 0, null, 0);

                            var in_buf: [16384]u8 = undefined;
                            const rcv = std.os.linux.recvfrom(fd, &in_buf, in_buf.len, 0, null, null);
                            const rcv_len: isize = @bitCast(rcv);
                            if (rcv_len > 0) {
                                const raw_resp = in_buf[0..@as(usize, @intCast(rcv_len))];
                                if (std.mem.indexOf(u8, raw_resp, "\r\n\r\n")) |hdr_end| {
                                    const head = raw_resp[0..hdr_end];
                                    resp_body = al.dupe(u8, raw_resp[hdr_end + 4 ..]) catch "";
                                    var lines = std.mem.splitSequence(u8, head, "\r\n");
                                    if (lines.next()) |status_line| {
                                        var parts = std.mem.splitScalar(u8, status_line, ' ');
                                        _ = parts.next(); // HTTP/1.1
                                        if (parts.next()) |sc| {
                                            resp_status = std.fmt.parseInt(i64, sc, 10) catch 200;
                                        }
                                        if (parts.next()) |r| {
                                            resp_reason = al.dupe(u8, r) catch "OK";
                                        }
                                    }
                                    while (lines.next()) |line| {
                                        if (std.mem.indexOfScalar(u8, line, ':')) |colon| {
                                            const hk = std.mem.trim(u8, line[0..colon], " ");
                                            const hv = std.mem.trim(u8, line[colon + 1 ..], " ");
                                            const pair = [_]Dynamic{ Dynamic.initStr(al.dupe(u8, hk) catch hk), Dynamic.initStr(al.dupe(u8, hv) catch hv) };
                                            _ = headers_list.value.list_type.items.append(al, Dynamic.initTuple(al, &pair)) catch {};
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            const resp = try HTTPResponse(resp_status, resp_reason, headers_list, resp_body);
            _ = self_dict.setSubscript(Dynamic.initStr("_response"), resp);
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("request"), req_fn);

    // getresponse()
    const getresp_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) {
                const resp = args[0].getSubscript(Dynamic.initStr("_response"));
                if (resp.value == .dict_type) return resp;
            }
            return try HTTPResponse(200, "OK", Dynamic.initList(.empty), "");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("getresponse"), getresp_fn);

    // close()
    const close_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("close"), close_fn);

    return d;
}

pub fn HTTPSConnection(host_arg: Dynamic, port_arg: Dynamic) anyerror!Dynamic {
    const port = if (port_arg.value == .none_type) Dynamic.initInt(443) else port_arg;
    return HTTPConnection(host_arg, port);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "OK")) return Dynamic.initInt(OK);
    if (std.mem.eql(u8, attr, "CREATED")) return Dynamic.initInt(CREATED);
    if (std.mem.eql(u8, attr, "ACCEPTED")) return Dynamic.initInt(ACCEPTED);
    if (std.mem.eql(u8, attr, "NO_CONTENT")) return Dynamic.initInt(NO_CONTENT);
    if (std.mem.eql(u8, attr, "MOVED_PERMANENTLY")) return Dynamic.initInt(MOVED_PERMANENTLY);
    if (std.mem.eql(u8, attr, "FOUND")) return Dynamic.initInt(FOUND);
    if (std.mem.eql(u8, attr, "SEE_OTHER")) return Dynamic.initInt(SEE_OTHER);
    if (std.mem.eql(u8, attr, "NOT_MODIFIED")) return Dynamic.initInt(NOT_MODIFIED);
    if (std.mem.eql(u8, attr, "BAD_REQUEST")) return Dynamic.initInt(BAD_REQUEST);
    if (std.mem.eql(u8, attr, "UNAUTHORIZED")) return Dynamic.initInt(UNAUTHORIZED);
    if (std.mem.eql(u8, attr, "FORBIDDEN")) return Dynamic.initInt(FORBIDDEN);
    if (std.mem.eql(u8, attr, "NOT_FOUND")) return Dynamic.initInt(NOT_FOUND);
    if (std.mem.eql(u8, attr, "METHOD_NOT_ALLOWED")) return Dynamic.initInt(METHOD_NOT_ALLOWED);
    if (std.mem.eql(u8, attr, "INTERNAL_SERVER_ERROR")) return Dynamic.initInt(INTERNAL_SERVER_ERROR);
    if (std.mem.eql(u8, attr, "NOT_IMPLEMENTED")) return Dynamic.initInt(NOT_IMPLEMENTED);
    if (std.mem.eql(u8, attr, "BAD_GATEWAY")) return Dynamic.initInt(BAD_GATEWAY);
    if (std.mem.eql(u8, attr, "SERVICE_UNAVAILABLE")) return Dynamic.initInt(SERVICE_UNAVAILABLE);
    if (std.mem.eql(u8, attr, "GATEWAY_TIMEOUT")) return Dynamic.initInt(GATEWAY_TIMEOUT);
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
