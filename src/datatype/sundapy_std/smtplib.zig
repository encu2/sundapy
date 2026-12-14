const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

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

fn recvReply(fd: i32, al: std.mem.Allocator) !struct { i64, []const u8 } {
    var in_buf: [2048]u8 = undefined;
    while (true) {
        const rcv = std.os.linux.recvfrom(fd, &in_buf, in_buf.len, 0, null, null);
        const rlen: isize = @bitCast(rcv);
        if (rlen < 0) {
            if (-rlen == EINTR) continue;
            return error.ConnectionError;
        }
        const raw = in_buf[0..@intCast(rlen)];
        const code: i64 = if (raw.len >= 3) (std.fmt.parseInt(i64, raw[0..3], 10) catch 250) else 250;
        const msg = try al.dupe(u8, if (raw.len > 3) std.mem.trim(u8, raw[3..], " \r\n") else "OK");
        return .{ code, msg };
    }
}

fn smtpSendRecv(fd: i32, cmd: []const u8, al: std.mem.Allocator) !Dynamic {
    if (hasCtrlOrNul(cmd)) return error.ValueError;
    if (fd < 0) return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(250), Dynamic.initStr("OK") });
    const s = try std.fmt.allocPrint(al, "{s}\r\n", .{cmd});
    defer al.free(s);
    try sendAll(fd, s);
    const reply = try recvReply(fd, al);
    return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(reply[0]), Dynamic.initStr(reply[1]) });
}

fn getSockFd(d: Dynamic) !i32 {
    const fd_v = d.getSubscript(Dynamic.initStr("sock_fd"));
    if (fd_v.value != .i64_type) return -1;
    const v = fd_v.value.i64_type;
    if (v < -1 or v > std.math.maxInt(i32)) return error.EBADF;
    return @intCast(v);
}

fn dotStuffAndSend(fd: i32, al: std.mem.Allocator, msg: []const u8) !void {
    if (std.mem.indexOfScalar(u8, msg, 0) != null) return error.ValueError;
    var out = std.ArrayList(u8).empty;
    defer out.deinit(al);
    var at_line_start = true;
    var i: usize = 0;
    while (i < msg.len) : (i += 1) {
        const c = msg[i];
        if (at_line_start and c == '.') try out.append(al, '.');
        if (c == '\r' and i + 1 < msg.len and msg[i + 1] == '\n') {
            try out.appendSlice(al, "\r\n");
            i += 1;
            at_line_start = true;
        } else if (c == '\n' or c == '\r') {
            try out.appendSlice(al, "\r\n");
            at_line_start = true;
        } else {
            try out.append(al, c);
            at_line_start = false;
        }
    }
    try out.appendSlice(al, if (at_line_start) ".\r\n" else "\r\n.\r\n");
    try sendAll(fd, out.items);
}

pub fn SMTP(host_arg: Dynamic, port_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("host"), host_arg);
    _ = d.setSubscript(Dynamic.initStr("port"), if (port_arg.value == .i64_type) port_arg else Dynamic.initInt(25));
    _ = d.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(-1));

    const connect_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(220), Dynamic.initStr("SundaPy SMTP Ready") });
            var self_dict = args[0];
            const host_s = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else toSlice(self_dict.getSubscript(Dynamic.initStr("host")));
            const port_v: i64 = if (args.len > 2 and args[2].value == .i64_type) args[2].value.i64_type else 25;
            if (port_v < 1 or port_v > 65535) return error.ValueError;
            if (host_s.len == 0 or host_s.len >= 255 or hasCtrlOrNul(host_s)) return error.ValueError;
            const port: u16 = @intCast(port_v);

            const old_fd = try getSockFd(self_dict);
            if (old_fd >= 0) {
                _ = std.os.linux.close(old_fd);
                _ = self_dict.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(-1));
            }

            var hints: std.c.addrinfo = undefined;
            @memset(std.mem.asBytes(&hints), 0);
            hints.family = std.os.linux.AF.UNSPEC;
            hints.socktype = std.os.linux.SOCK.STREAM;
            var host_z: [256]u8 = undefined;
            @memcpy(host_z[0..host_s.len], host_s);
            host_z[host_s.len] = 0;
            var port_z: [16]u8 = undefined;
            const port_str = std.mem.printSentinel(&port_z, "{d}", .{port}, 0) catch return error.ValueError;

            var res_addr: ?*std.c.addrinfo = null;
            if (@intFromEnum(std.c.getaddrinfo(@ptrCast(&host_z), @ptrCast(port_str), &hints, &res_addr)) != 0 or res_addr == null) return error.GaiError;
            defer std.c.freeaddrinfo(res_addr.?);

            var cur = res_addr;
            var sock_fd: i32 = -1;
            while (cur) |ai| : (cur = ai.next) {
                const sa = ai.addr orelse continue;
                if (ai.family < 0) continue;
                const sfd = std.os.linux.socket(@intCast(ai.family), std.os.linux.SOCK.STREAM | std.os.linux.SOCK.CLOEXEC, 0);
                const sfd_i: isize = @bitCast(sfd);
                if (sfd_i < 0 or sfd_i > std.math.maxInt(i32)) continue;
                const fd: i32 = @intCast(sfd_i);
                var tv = std.os.linux.timeval{ .sec = 5, .usec = 0 };
                _ = std.os.linux.setsockopt(fd, std.os.linux.SOL.SOCKET, std.os.linux.SO.SNDTIMEO, @ptrCast(&tv), @sizeOf(std.os.linux.timeval));
                _ = std.os.linux.setsockopt(fd, std.os.linux.SOL.SOCKET, std.os.linux.SO.RCVTIMEO, @ptrCast(&tv), @sizeOf(std.os.linux.timeval));
                if (@as(isize, @bitCast(std.os.linux.connect(fd, @ptrCast(sa), ai.addrlen))) >= 0) {
                    sock_fd = fd;
                    break;
                }
                _ = std.os.linux.close(fd);
            }
            if (sock_fd < 0) return error.ConnectionError;
            _ = self_dict.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(sock_fd));
            const reply = try recvReply(sock_fd, al);
            return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(reply[0]), Dynamic.initStr(reply[1]) });
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("connect"), connect_fn);

    _ = d.setSubscript(Dynamic.initStr("helo"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(250), Dynamic.initStr("OK") });
            const name = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else "localhost";
            if (hasCtrlOrNul(name)) return error.ValueError;
            const cmd = try std.fmt.allocPrint(al, "HELO {s}", .{name});
            defer al.free(cmd);
            return smtpSendRecv(try getSockFd(args[0]), cmd, al);
        }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("ehlo"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(250), Dynamic.initStr("OK") });
            const name = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else "localhost";
            if (hasCtrlOrNul(name)) return error.ValueError;
            const cmd = try std.fmt.allocPrint(al, "EHLO {s}", .{name});
            defer al.free(cmd);
            return smtpSendRecv(try getSockFd(args[0]), cmd, al);
        }
    }.f } });

    const mail_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(250), Dynamic.initStr("OK") });
            const sender = toSlice(args[1]);
            if (hasCtrlOrNul(sender) or std.mem.indexOfAny(u8, sender, "<>") != null) return error.ValueError;
            const cmd = try std.fmt.allocPrint(al, "MAIL FROM:<{s}>", .{sender});
            defer al.free(cmd);
            return smtpSendRecv(try getSockFd(args[0]), cmd, al);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("mail"), mail_fn);

    const rcpt_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(250), Dynamic.initStr("OK") });
            const rcpt = toSlice(args[1]);
            if (hasCtrlOrNul(rcpt) or std.mem.indexOfAny(u8, rcpt, "<>") != null) return error.ValueError;
            const cmd = try std.fmt.allocPrint(al, "RCPT TO:<{s}>", .{rcpt});
            defer al.free(cmd);
            return smtpSendRecv(try getSockFd(args[0]), cmd, al);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("rcpt"), rcpt_fn);

    const data_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(250), Dynamic.initStr("OK") });
            const fd = try getSockFd(args[0]);
            const msg = toSlice(args[1]);
            _ = try smtpSendRecv(fd, "DATA", al);
            if (fd >= 0) {
                try dotStuffAndSend(fd, al, msg);
                const r = try recvReply(fd, al);
                return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(r[0]), Dynamic.initStr(r[1]) });
            }
            return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(250), Dynamic.initStr("OK") });
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("data"), data_fn);

    _ = d.setSubscript(Dynamic.initStr("sendmail"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 4) return Dynamic.initDict(al);
            _ = try mail_fn.value.func_type_slice(al, &[_]Dynamic{ args[0], args[1] }, null);
            if (args[2].value == .list_type) {
                for (args[2].value.list_type.items.items) |rcpt| _ = try rcpt_fn.value.func_type_slice(al, &[_]Dynamic{ args[0], rcpt }, null);
            } else if (args[2].value == .str_type) {
                _ = try rcpt_fn.value.func_type_slice(al, &[_]Dynamic{ args[0], args[2] }, null);
            }
            _ = try data_fn.value.func_type_slice(al, &[_]Dynamic{ args[0], args[3] }, null);
            return Dynamic.initDict(al);
        }
    }.f } });

    const quit_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                var sd = args[0];
                const fd = getSockFd(sd) catch -1;
                if (fd >= 0) {
                    _ = smtpSendRecv(fd, "QUIT", al) catch Dynamic.initNone();
                    _ = std.os.linux.close(fd);
                    _ = sd.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(-1));
                }
            }
            return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(221), Dynamic.initStr("Bye") });
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("quit"), quit_fn);
    _ = d.setSubscript(Dynamic.initStr("close"), quit_fn);

    if (host_arg.value == .str_type and host_arg.value.str_type.len > 0) {
        _ = try connect_fn.value.func_type_slice(alloc, &[_]Dynamic{ d, host_arg, port_arg }, null);
    }
    return d;
}

pub fn SMTP_SSL(host_arg: Dynamic, port_arg: Dynamic) anyerror!Dynamic {
    _ = host_arg;
    _ = port_arg;
    // Refuse silent plaintext downgrade on TLS SMTP sessions.
    return error.SSLError;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "SMTP")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return SMTP(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initInt(25));
    } }.f } };
    if (std.mem.eql(u8, attr, "SMTP_SSL")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return SMTP_SSL(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initInt(465));
    } }.f } };
    inline for (.{
        "SMTPException", "SMTPServerDisconnected", "SMTPResponseException", "SMTPSenderRefused",
        "SMTPRecipientsRefused", "SMTPDataError", "SMTPConnectError", "SMTPHeloError", "SMTPAuthenticationError",
    }) |name| {
        if (std.mem.eql(u8, attr, name)) return Dynamic.initStr(name);
    }
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
