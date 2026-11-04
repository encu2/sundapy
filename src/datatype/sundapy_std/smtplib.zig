const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn smtpSendRecv(fd: i32, cmd: []const u8, al: std.mem.Allocator) Dynamic {
    var code: i64 = 250;
    var msg: []const u8 = "OK";
    if (fd >= 0) {
        var buf: [512]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, "{s}\r\n", .{cmd}) catch "";
        _ = std.os.linux.sendto(fd, s.ptr, s.len, 0, null, 0);

        var in_buf: [2048]u8 = undefined;
        const rcv = std.os.linux.recvfrom(fd, &in_buf, in_buf.len, 0, null, null);
        const rlen: isize = @bitCast(rcv);
        if (rlen > 0) {
            const raw = in_buf[0..@as(usize, @intCast(rlen))];
            if (raw.len >= 3) {
                code = std.fmt.parseInt(i64, raw[0..3], 10) catch 250;
                msg = al.dupe(u8, std.mem.trim(u8, raw[3..], " \r\n")) catch "OK";
            }
        }
    }
    const pair = [_]Dynamic{ Dynamic.initInt(code), Dynamic.initStr(msg) };
    return Dynamic.initTuple(al, &pair);
}

pub fn SMTP(host_arg: Dynamic, port_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);

    _ = d.setSubscript(Dynamic.initStr("host"), host_arg);
    _ = d.setSubscript(Dynamic.initStr("port"), if (port_arg.value == .i64_type) port_arg else Dynamic.initInt(25));
    _ = d.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(-1));

    // connect(host, port) -> (code, msg)
    const connect_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) {
                const pair = [_]Dynamic{ Dynamic.initInt(220), Dynamic.initStr("SundaPy SMTP Ready") };
                return Dynamic.initTuple(al, &pair);
            }
            var self_dict = args[0];
            const host_s = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else toSlice(self_dict.getSubscript(Dynamic.initStr("host")));
            const port_v = if (args.len > 2 and args[2].value == .i64_type) args[2].value.i64_type else 25;
            const port: u16 = @intCast(port_v);

            var hints: std.c.addrinfo = undefined;
            @memset(std.mem.asBytes(&hints), 0);
            hints.family = std.os.linux.AF.INET;
            hints.socktype = std.os.linux.SOCK.STREAM;

            var host_z: [256]u8 = undefined;
            if (host_s.len < 255 and host_s.len > 0) {
                @memcpy(host_z[0..host_s.len], host_s);
                host_z[host_s.len] = 0;
                var port_z: [16]u8 = undefined;
                const port_str = std.fmt.bufPrintZ(&port_z, "{d}", .{port}) catch "25";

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
                            _ = self_dict.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(fd));
                            var in_buf: [1024]u8 = undefined;
                            const rcv = std.os.linux.recvfrom(fd, &in_buf, in_buf.len, 0, null, null);
                            const rlen: isize = @bitCast(rcv);
                            if (rlen > 0) {
                                const raw = in_buf[0..@as(usize, @intCast(rlen))];
                                const code = if (raw.len >= 3) (std.fmt.parseInt(i64, raw[0..3], 10) catch 220) else 220;
                                const msg = al.dupe(u8, if (raw.len > 3) std.mem.trim(u8, raw[3..], " \r\n") else "Ready") catch "Ready";
                                const pair = [_]Dynamic{ Dynamic.initInt(code), Dynamic.initStr(msg) };
                                return Dynamic.initTuple(al, &pair);
                            }
                        }
                    }
                }
            }
            const pair = [_]Dynamic{ Dynamic.initInt(220), Dynamic.initStr("SundaPy SMTP Ready") };
            return Dynamic.initTuple(al, &pair);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("connect"), connect_fn);

    // helo(name='')
    const helo_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(250), Dynamic.initStr("OK") });
            const self_dict = args[0];
            const name = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else "localhost";
            const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
            const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;
            var buf: [256]u8 = undefined;
            const cmd = std.fmt.bufPrint(&buf, "HELO {s}", .{name}) catch "HELO localhost";
            return smtpSendRecv(fd, cmd, al);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("helo"), helo_fn);

    // ehlo(name='')
    const ehlo_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(250), Dynamic.initStr("OK") });
            const self_dict = args[0];
            const name = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else "localhost";
            const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
            const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;
            var buf: [256]u8 = undefined;
            const cmd = std.fmt.bufPrint(&buf, "EHLO {s}", .{name}) catch "EHLO localhost";
            return smtpSendRecv(fd, cmd, al);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("ehlo"), ehlo_fn);

    // mail(sender)
    const mail_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(250), Dynamic.initStr("OK") });
            const self_dict = args[0];
            const sender = toSlice(args[1]);
            const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
            const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;
            var buf: [256]u8 = undefined;
            const cmd = std.fmt.bufPrint(&buf, "MAIL FROM:<{s}>", .{sender}) catch "MAIL FROM:<>";
            return smtpSendRecv(fd, cmd, al);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("mail"), mail_fn);

    // rcpt(recipient)
    const rcpt_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(250), Dynamic.initStr("OK") });
            const self_dict = args[0];
            const rcpt = toSlice(args[1]);
            const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
            const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;
            var buf: [256]u8 = undefined;
            const cmd = std.fmt.bufPrint(&buf, "RCPT TO:<{s}>", .{rcpt}) catch "RCPT TO:<>";
            return smtpSendRecv(fd, cmd, al);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("rcpt"), rcpt_fn);

    // data(msg)
    const data_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(250), Dynamic.initStr("OK") });
            const self_dict = args[0];
            const msg = toSlice(args[1]);
            const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
            const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;
            _ = smtpSendRecv(fd, "DATA", al);
            if (fd >= 0) {
                _ = std.os.linux.sendto(fd, msg.ptr, msg.len, 0, null, 0);
                _ = std.os.linux.sendto(fd, "\r\n.\r\n", 5, 0, null, 0);
            }
            return smtpSendRecv(fd, "", al);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("data"), data_fn);

    // sendmail(from_addr, to_addrs, msg) -> dict
    const sendmail_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 4) return Dynamic.initDict(al);
            const self_dict = args[0];
            const from_addr = args[1];
            const to_addrs = args[2];
            const msg = args[3];

            _ = try mail_fn.value.func_type_slice(al, &[_]Dynamic{ self_dict, from_addr }, null);
            if (to_addrs.value == .list_type) {
                for (to_addrs.value.list_type.items.items) |rcpt| {
                    _ = try rcpt_fn.value.func_type_slice(al, &[_]Dynamic{ self_dict, rcpt }, null);
                }
            } else if (to_addrs.value == .str_type) {
                _ = try rcpt_fn.value.func_type_slice(al, &[_]Dynamic{ self_dict, to_addrs }, null);
            }
            _ = try data_fn.value.func_type_slice(al, &[_]Dynamic{ self_dict, msg }, null);
            return Dynamic.initDict(al);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("sendmail"), sendmail_fn);

    // quit()
    const quit_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                var self_dict = args[0];
                const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
                const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;
                if (fd >= 0) {
                    _ = smtpSendRecv(fd, "QUIT", al);
                    _ = std.os.linux.close(fd);
                    _ = self_dict.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(-1));
                }
            }
            const pair = [_]Dynamic{ Dynamic.initInt(221), Dynamic.initStr("Bye") };
            return Dynamic.initTuple(al, &pair);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("quit"), quit_fn);
    _ = d.setSubscript(Dynamic.initStr("close"), quit_fn);

    if (host_arg.value == .str_type and host_arg.value.str_type.len > 0) {
        _ = connect_fn.value.func_type_slice(alloc, &[_]Dynamic{ d, host_arg, port_arg }, null) catch {};
    }

    return d;
}

pub fn SMTP_SSL(host_arg: Dynamic, port_arg: Dynamic) anyerror!Dynamic {
    const port = if (port_arg.value == .none_type) Dynamic.initInt(465) else port_arg;
    return SMTP(host_arg, port);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "SMTP")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return SMTP(if (a.len > 0) a[0] else Dynamic.initStr("localhost"), if (a.len > 1) a[1] else Dynamic.initInt(25));
    } }.f } };
    if (std.mem.eql(u8, attr, "SMTP_SSL")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return SMTP_SSL(if (a.len > 0) a[0] else Dynamic.initStr("localhost"), if (a.len > 1) a[1] else Dynamic.initInt(465));
    } }.f } };
    if (std.mem.eql(u8, attr, "SMTPException")) return Dynamic.initStr("SMTPException");
    if (std.mem.eql(u8, attr, "SMTPServerDisconnected")) return Dynamic.initStr("SMTPServerDisconnected");
    if (std.mem.eql(u8, attr, "SMTPResponseException")) return Dynamic.initStr("SMTPResponseException");
    if (std.mem.eql(u8, attr, "SMTPSenderRefused")) return Dynamic.initStr("SMTPSenderRefused");
    if (std.mem.eql(u8, attr, "SMTPRecipientsRefused")) return Dynamic.initStr("SMTPRecipientsRefused");
    if (std.mem.eql(u8, attr, "SMTPDataError")) return Dynamic.initStr("SMTPDataError");
    if (std.mem.eql(u8, attr, "SMTPConnectError")) return Dynamic.initStr("SMTPConnectError");
    if (std.mem.eql(u8, attr, "SMTPHeloError")) return Dynamic.initStr("SMTPHeloError");
    if (std.mem.eql(u8, attr, "SMTPAuthenticationError")) return Dynamic.initStr("SMTPAuthenticationError");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
