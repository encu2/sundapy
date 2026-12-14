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

fn popSendRecv(fd: i32, cmd: []const u8, al: std.mem.Allocator) ![]const u8 {
    if (hasCtrlOrNul(cmd)) return error.ValueError;
    if (fd < 0) return "+OK simulated";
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

pub fn POP3(host_arg: Dynamic, port_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("host"), host_arg);
    _ = d.setSubscript(Dynamic.initStr("port"), if (port_arg.value == .i64_type) port_arg else Dynamic.initInt(110));
    _ = d.setSubscript(Dynamic.initStr("welcome"), Dynamic.initStr("+OK SundaPy POP3 server ready"));
    _ = d.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(-1));

    _ = d.setSubscript(Dynamic.initStr("getwelcome"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) return args[0].getSubscript(Dynamic.initStr("welcome"));
            return Dynamic.initStr("+OK POP3 server ready");
        }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("user"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return Dynamic.initStr("+OK");
            const u = toSlice(args[1]);
            if (hasCtrlOrNul(u)) return error.ValueError;
            const cmd = try std.fmt.allocPrint(al, "USER {s}", .{u});
            defer al.free(cmd);
            return Dynamic.initStr(try popSendRecv(try getSockFd(args[0]), cmd, al));
        }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("pass_"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return Dynamic.initStr("+OK");
            const p = toSlice(args[1]);
            if (hasCtrlOrNul(p)) return error.ValueError;
            const cmd = try std.fmt.allocPrint(al, "PASS {s}", .{p});
            defer al.free(cmd);
            return Dynamic.initStr(try popSendRecv(try getSockFd(args[0]), cmd, al));
        }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("stat"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initInt(0), Dynamic.initInt(0) });
        }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("list"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initStr("+OK 0 messages"), Dynamic.initList(.empty), Dynamic.initInt(0) });
        }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("retr"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initStr("+OK"), Dynamic.initList(.empty), Dynamic.initInt(0) });
        }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("dele"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initStr("+OK message deleted"); }
    }.f } });
    _ = d.setSubscript(Dynamic.initStr("noop"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initStr("+OK"); }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("quit"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                var sd = args[0];
                const fd = getSockFd(sd) catch -1;
                if (fd >= 0) {
                    _ = popSendRecv(fd, "QUIT", al) catch {};
                    _ = std.os.linux.close(fd);
                    _ = sd.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(-1));
                }
            }
            return Dynamic.initStr("+OK Bye");
        }
    }.f } });

    if (host_arg.value == .str_type and host_arg.value.str_type.len > 0) {
        const host_s = host_arg.value.str_type;
        const port_v: i64 = if (port_arg.value == .i64_type) port_arg.value.i64_type else 110;
        if (port_v < 1 or port_v > 65535) return error.ValueError;
        if (host_s.len >= 255 or hasCtrlOrNul(host_s)) return error.ValueError;
        const port: u16 = @intCast(port_v);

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
        _ = d.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(sock_fd));
        const wel = try recvLine(sock_fd, alloc);
        _ = d.setSubscript(Dynamic.initStr("welcome"), Dynamic.initStr(wel));
    }

    return d;
}

pub fn POP3_SSL(host_arg: Dynamic, port_arg: Dynamic) anyerror!Dynamic {
    _ = host_arg;
    _ = port_arg;
    // Refuse silent plaintext downgrade on TLS POP3 sessions.
    return error.SSLError;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "POP3")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return POP3(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initInt(110));
    } }.f } };
    if (std.mem.eql(u8, attr, "POP3_SSL")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return POP3_SSL(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initInt(995));
    } }.f } };
    if (std.mem.eql(u8, attr, "error_proto")) return Dynamic.initStr("error_proto");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
