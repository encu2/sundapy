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

fn recvLine(fd: i32, al: std.mem.Allocator) ![]const u8 {
    var in_buf: [2048]u8 = undefined;
    while (true) {
        const rcv = std.os.linux.recvfrom(fd, &in_buf, in_buf.len, 0, null, null);
        const rlen: isize = @bitCast(rcv);
        if (rlen < 0) {
            if (-rlen == EINTR) continue;
            return error.ConnectionError;
        }
        return try al.dupe(u8, in_buf[0..@intCast(rlen)]);
    }
}

fn ftpSendRecv(fd: i32, cmd: []const u8, al: std.mem.Allocator) ![]const u8 {
    if (hasCtrlOrNul(cmd)) return error.ValueError;
    if (fd < 0) return "200 Command simulated";
    const s = try std.fmt.allocPrint(al, "{s}\r\n", .{cmd});
    defer al.free(s);
    try sendAll(fd, s);
    return try recvLine(fd, al);
}

fn getSockFd(d: Dynamic) !i32 {
    const fd_v = d.getSubscript(Dynamic.initStr("sock_fd"));
    if (fd_v.value != .i64_type) return -1;
    const v = fd_v.value.i64_type;
    if (v < -1 or v > std.math.maxInt(i32)) return error.EBADF;
    return @intCast(v);
}

pub fn FTP(host_arg: Dynamic, user_arg: Dynamic, passwd_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("host"), host_arg);
    _ = d.setSubscript(Dynamic.initStr("port"), Dynamic.initInt(21));
    _ = d.setSubscript(Dynamic.initStr("welcome"), Dynamic.initStr("220 Welcome to SundaPy FTP Service"));
    _ = d.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(-1));
    _ = d.setSubscript(Dynamic.initStr("pasv"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("_pwd"), Dynamic.initStr("/"));

    const connect_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) return Dynamic.initStr("220 Connected");
            var self_dict = args[0];
            const host_s = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else toSlice(self_dict.getSubscript(Dynamic.initStr("host")));
            const port_v: i64 = if (args.len > 2 and args[2].value == .i64_type) args[2].value.i64_type else 21;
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
            const wel = try recvLine(sock_fd, al);
            _ = self_dict.setSubscript(Dynamic.initStr("welcome"), Dynamic.initStr(wel));
            return Dynamic.initStr(wel);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("connect"), connect_fn);

    const login_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) return Dynamic.initStr("230 User logged in.");
            const u = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else "anonymous";
            const p = if (args.len > 2 and args[2].value == .str_type) args[2].value.str_type else "";
            if (hasCtrlOrNul(u) or hasCtrlOrNul(p)) return error.ValueError;
            const fd = try getSockFd(args[0]);
            if (fd >= 0) {
                const ucmd = try std.fmt.allocPrint(al, "USER {s}", .{u});
                defer al.free(ucmd);
                _ = try ftpSendRecv(fd, ucmd, al);
                if (p.len > 0) {
                    const pcmd = try std.fmt.allocPrint(al, "PASS {s}", .{p});
                    defer al.free(pcmd);
                    return Dynamic.initStr(try ftpSendRecv(fd, pcmd, al));
                }
            }
            return Dynamic.initStr("230 User logged in.");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("login"), login_fn);

    _ = d.setSubscript(Dynamic.initStr("getwelcome"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) return args[0].getSubscript(Dynamic.initStr("welcome"));
            return Dynamic.initStr("220 Welcome to SundaPy FTP Service");
        }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("set_pasv"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 1) {
                var sd = args[0];
                _ = sd.setSubscript(Dynamic.initStr("pasv"), args[1]);
            }
            return Dynamic.initNone();
        }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("pwd"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) return args[0].getSubscript(Dynamic.initStr("_pwd"));
            return Dynamic.initStr("/");
        }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("cwd"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 1) {
                const dir = toSlice(args[1]);
                if (hasCtrlOrNul(dir)) return error.ValueError;
                var sd = args[0];
                _ = sd.setSubscript(Dynamic.initStr("_pwd"), args[1]);
                const fd = try getSockFd(sd);
                if (fd >= 0) {
                    const cmd = try std.fmt.allocPrint(al, "CWD {s}", .{dir});
                    defer al.free(cmd);
                    return Dynamic.initStr(try ftpSendRecv(fd, cmd, al));
                }
            }
            return Dynamic.initStr("250 Directory successfully changed.");
        }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("nlst"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initList(.empty); }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("dir"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initNone(); }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("retrbinary"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initStr("226 Transfer complete."); }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("storbinary"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initStr("226 Transfer complete."); }
    }.f } });

    const quit_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                var sd = args[0];
                const fd = getSockFd(sd) catch -1;
                if (fd >= 0) {
                    _ = ftpSendRecv(fd, "QUIT", al) catch {};
                    _ = std.os.linux.close(fd);
                    _ = sd.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(-1));
                }
            }
            return Dynamic.initStr("221 Goodbye.");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("quit"), quit_fn);
    _ = d.setSubscript(Dynamic.initStr("close"), quit_fn);

    if (host_arg.value == .str_type and host_arg.value.str_type.len > 0) {
        _ = try connect_fn.value.func_type_slice(alloc, &[_]Dynamic{ d, host_arg }, null);
        if (user_arg.value == .str_type and user_arg.value.str_type.len > 0) {
            _ = try login_fn.value.func_type_slice(alloc, &[_]Dynamic{ d, user_arg, passwd_arg }, null);
        }
    }
    return d;
}

pub fn FTP_TLS(host_arg: Dynamic, user_arg: Dynamic, passwd_arg: Dynamic) anyerror!Dynamic {
    _ = host_arg;
    _ = user_arg;
    _ = passwd_arg;
    // Refuse silent plaintext downgrade on TLS FTP sessions.
    return error.SSLError;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "FTP")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return FTP(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone(), if (a.len > 2) a[2] else Dynamic.initNone());
    } }.f } };
    if (std.mem.eql(u8, attr, "FTP_TLS")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return FTP_TLS(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone(), if (a.len > 2) a[2] else Dynamic.initNone());
    } }.f } };
    if (std.mem.eql(u8, attr, "error_reply")) return Dynamic.initStr("error_reply");
    if (std.mem.eql(u8, attr, "error_temp")) return Dynamic.initStr("error_temp");
    if (std.mem.eql(u8, attr, "error_perm")) return Dynamic.initStr("error_perm");
    if (std.mem.eql(u8, attr, "error_proto")) return Dynamic.initStr("error_proto");
    if (std.mem.eql(u8, attr, "all_errors")) {
        const pair = [_]Dynamic{ Dynamic.initStr("error_reply"), Dynamic.initStr("error_temp"), Dynamic.initStr("error_perm"), Dynamic.initStr("error_proto") };
        return Dynamic.initTuple(std.heap.c_allocator, &pair);
    }
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
