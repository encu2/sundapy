const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn imapSendRecv(fd: i32, tag: []const u8, cmd: []const u8, al: std.mem.Allocator) Dynamic {
    if (fd < 0) {
        var l = Dynamic.initList(.empty);
        _ = l.value.list_type.items.append(al, Dynamic.initStr("SIMULATED")) catch {};
        const pair = [_]Dynamic{ Dynamic.initStr("OK"), l };
        return Dynamic.initTuple(al, &pair);
    }
    var buf: [512]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, "{s} {s}\r\n", .{ tag, cmd }) catch return Dynamic.initNone();
    _ = std.os.linux.sendto(fd, s.ptr, s.len, 0, null, 0);

    var in_buf: [4096]u8 = undefined;
    const rcv = std.os.linux.recvfrom(fd, &in_buf, in_buf.len, 0, null, null);
    const rlen: isize = @bitCast(rcv);
    var l = Dynamic.initList(.empty);
    if (rlen > 0) {
        const raw = al.dupe(u8, in_buf[0..@as(usize, @intCast(rlen))]) catch "";
        _ = l.value.list_type.items.append(al, Dynamic.initStr(raw)) catch {};
    }
    const pair = [_]Dynamic{ Dynamic.initStr("OK"), l };
    return Dynamic.initTuple(al, &pair);
}

pub fn IMAP4(host_arg: Dynamic, port_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);

    _ = d.setSubscript(Dynamic.initStr("host"), host_arg);
    _ = d.setSubscript(Dynamic.initStr("port"), if (port_arg.value == .i64_type) port_arg else Dynamic.initInt(143));
    _ = d.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(-1));
    _ = d.setSubscript(Dynamic.initStr("tag_seq"), Dynamic.initInt(1));

    // login(user, password)
    const login_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 3) {
                const l = Dynamic.initList(.empty);
                const p = [_]Dynamic{ Dynamic.initStr("OK"), l };
                return Dynamic.initTuple(al, &p);
            }
            var self_dict = args[0];
            const u = toSlice(args[1]);
            const p = toSlice(args[2]);
            const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
            const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;

            var cbuf: [256]u8 = undefined;
            const cmd = std.fmt.bufPrint(&cbuf, "LOGIN {s} {s}", .{ u, p }) catch "LOGIN";
            return imapSendRecv(fd, "A001", cmd, al);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("login"), login_fn);

    // select(mailbox='INBOX', readonly=False)
    const select_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) {
                const l = Dynamic.initList(.empty);
                const p = [_]Dynamic{ Dynamic.initStr("OK"), l };
                return Dynamic.initTuple(al, &p);
            }
            const self_dict = args[0];
            const mb = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else "INBOX";
            const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
            const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;

            var cbuf: [256]u8 = undefined;
            const cmd = std.fmt.bufPrint(&cbuf, "SELECT \"{s}\"", .{mb}) catch "SELECT INBOX";
            return imapSendRecv(fd, "A002", cmd, al);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("select"), select_fn);

    // search(charset, *criteria)
    const search_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) {
                const l = Dynamic.initList(.empty);
                const p = [_]Dynamic{ Dynamic.initStr("OK"), l };
                return Dynamic.initTuple(al, &p);
            }
            const self_dict = args[0];
            const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
            const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;
            return imapSendRecv(fd, "A003", "SEARCH ALL", al);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("search"), search_fn);

    // fetch(message_set, message_parts)
    const fetch_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) {
                const l = Dynamic.initList(.empty);
                const p = [_]Dynamic{ Dynamic.initStr("OK"), l };
                return Dynamic.initTuple(al, &p);
            }
            const self_dict = args[0];
            const ms = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else "1";
            const mp = if (args.len > 2 and args[2].value == .str_type) args[2].value.str_type else "(RFC822)";
            const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
            const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;

            var cbuf: [256]u8 = undefined;
            const cmd = std.fmt.bufPrint(&cbuf, "FETCH {s} {s}", .{ ms, mp }) catch "FETCH 1 (RFC822)";
            return imapSendRecv(fd, "A004", cmd, al);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("fetch"), fetch_fn);

    // close()
    const close_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) {
                const l = Dynamic.initList(.empty);
                const p = [_]Dynamic{ Dynamic.initStr("OK"), l };
                return Dynamic.initTuple(al, &p);
            }
            const self_dict = args[0];
            const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
            const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;
            return imapSendRecv(fd, "A005", "CLOSE", al);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("close"), close_fn);

    // logout()
    const logout_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                var self_dict = args[0];
                const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
                const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;
                if (fd >= 0) {
                    _ = imapSendRecv(fd, "A006", "LOGOUT", al);
                    _ = std.os.linux.close(fd);
                    _ = self_dict.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(-1));
                }
            }
            var l = Dynamic.initList(.empty);
            _ = l.value.list_type.items.append(al, Dynamic.initStr("BYE SundaPy IMAP4 terminating")) catch {};
            const p = [_]Dynamic{ Dynamic.initStr("BYE"), l };
            return Dynamic.initTuple(al, &p);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("logout"), logout_fn);

    // Try connecting if host provided
    if (host_arg.value == .str_type and host_arg.value.str_type.len > 0) {
        const host_s = host_arg.value.str_type;
        const port_v = if (port_arg.value == .i64_type) port_arg.value.i64_type else 143;
        const port: u16 = @intCast(port_v);

        var hints: std.c.addrinfo = undefined;
        @memset(std.mem.asBytes(&hints), 0);
        hints.family = std.os.linux.AF.INET;
        hints.socktype = std.os.linux.SOCK.STREAM;

        var host_z: [256]u8 = undefined;
        if (host_s.len < 255) {
            @memcpy(host_z[0..host_s.len], host_s);
            host_z[host_s.len] = 0;
            var port_z: [16]u8 = undefined;
            const port_str = std.fmt.bufPrintZ(&port_z, "{d}", .{port}) catch "143";

            var res_addr: ?*std.c.addrinfo = null;
            if (@intFromEnum(std.c.getaddrinfo(@ptrCast(&host_z), @ptrCast(port_str), &hints, &res_addr)) == 0 and res_addr != null) {
                defer std.c.freeaddrinfo(res_addr.?);
                const sockfd = std.os.linux.socket(std.os.linux.AF.INET, std.os.linux.SOCK.STREAM | std.os.linux.SOCK.CLOEXEC, 0);
                if (@as(isize, @bitCast(sockfd)) >= 0) {
                    const fd: i32 = @intCast(sockfd);
                    var tv = std.os.linux.timeval{ .sec = 4, .usec = 0 };
                    _ = std.os.linux.setsockopt(fd, std.os.linux.SOL.SOCKET, std.os.linux.SO.SNDTIMEO, @ptrCast(&tv), @sizeOf(std.os.linux.timeval));
                    _ = std.os.linux.setsockopt(fd, std.os.linux.SOL.SOCKET, std.os.linux.SO.RCVTIMEO, @ptrCast(&tv), @sizeOf(std.os.linux.timeval));

                    const sa_ptr: *const std.os.linux.sockaddr = @ptrCast(res_addr.?.addr.?);
                    if (@as(isize, @bitCast(std.os.linux.connect(fd, sa_ptr, res_addr.?.addrlen))) >= 0) {
                        _ = d.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(fd));
                        var in_buf: [1024]u8 = undefined;
                        _ = std.os.linux.recvfrom(fd, &in_buf, in_buf.len, 0, null, null);
                    }
                }
            }
        }
    }

    return d;
}

pub fn IMAP4_SSL(host_arg: Dynamic, port_arg: Dynamic) anyerror!Dynamic {
    const port = if (port_arg.value == .none_type) Dynamic.initInt(993) else port_arg;
    return IMAP4(host_arg, port);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "IMAP4")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return IMAP4(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initInt(143));
    } }.f } };
    if (std.mem.eql(u8, attr, "IMAP4_SSL")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return IMAP4_SSL(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initInt(993));
    } }.f } };
    if (std.mem.eql(u8, attr, "error")) return Dynamic.initStr("IMAP4.error");
    if (std.mem.eql(u8, attr, "abort")) return Dynamic.initStr("IMAP4.abort");
    if (std.mem.eql(u8, attr, "readonly")) return Dynamic.initStr("IMAP4.readonly");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
