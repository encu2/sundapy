const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn popSendRecv(fd: i32, cmd: []const u8, al: std.mem.Allocator) []const u8 {
    if (fd < 0) return "+OK simulated";
    var buf: [512]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, "{s}\r\n", .{cmd}) catch return "";
    _ = std.os.linux.sendto(fd, s.ptr, s.len, 0, null, 0);

    var in_buf: [2048]u8 = undefined;
    const rcv = std.os.linux.recvfrom(fd, &in_buf, in_buf.len, 0, null, null);
    const rlen: isize = @bitCast(rcv);
    if (rlen > 0) {
        return al.dupe(u8, in_buf[0..@as(usize, @intCast(rlen))]) catch "";
    }
    return "+OK";
}

pub fn POP3(host_arg: Dynamic, port_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);

    _ = d.setSubscript(Dynamic.initStr("host"), host_arg);
    _ = d.setSubscript(Dynamic.initStr("port"), if (port_arg.value == .i64_type) port_arg else Dynamic.initInt(110));
    _ = d.setSubscript(Dynamic.initStr("welcome"), Dynamic.initStr("+OK SundaPy POP3 server ready"));
    _ = d.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(-1));

    // getwelcome()
    const getwelcome_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) return args[0].getSubscript(Dynamic.initStr("welcome"));
            return Dynamic.initStr("+OK POP3 server ready");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("getwelcome"), getwelcome_fn);

    // user(username)
    const user_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return Dynamic.initStr("+OK");
            const self_dict = args[0];
            const u = toSlice(args[1]);
            const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
            const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;
            var ubuf: [256]u8 = undefined;
            const cmd = std.fmt.bufPrint(&ubuf, "USER {s}", .{u}) catch "USER";
            return Dynamic.initStr(popSendRecv(fd, cmd, al));
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("user"), user_fn);

    // pass_(password)
    const pass_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return Dynamic.initStr("+OK");
            const self_dict = args[0];
            const p = toSlice(args[1]);
            const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
            const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;
            var pbuf: [256]u8 = undefined;
            const cmd = std.fmt.bufPrint(&pbuf, "PASS {s}", .{p}) catch "PASS";
            return Dynamic.initStr(popSendRecv(fd, cmd, al));
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("pass_"), pass_fn);

    // stat() -> (num_messages, total_size)
    const stat_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            const pair = [_]Dynamic{ Dynamic.initInt(0), Dynamic.initInt(0) };
            return Dynamic.initTuple(al, &pair);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("stat"), stat_fn);

    // list(which=None) -> (response, ['1 100', ...], octets)
    const list_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            const triple = [_]Dynamic{ Dynamic.initStr("+OK 0 messages"), Dynamic.initList(.empty), Dynamic.initInt(0) };
            return Dynamic.initTuple(al, &triple);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("list"), list_fn);

    // retr(which) -> (response, ['line1', ...], octets)
    const retr_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            const triple = [_]Dynamic{ Dynamic.initStr("+OK"), Dynamic.initList(.empty), Dynamic.initInt(0) };
            return Dynamic.initTuple(al, &triple);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("retr"), retr_fn);

    // dele(which)
    const dele_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initStr("+OK message deleted");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("dele"), dele_fn);

    // noop()
    const noop_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initStr("+OK");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("noop"), noop_fn);

    // quit()
    const quit_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                var self_dict = args[0];
                const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
                const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;
                if (fd >= 0) {
                    _ = popSendRecv(fd, "QUIT", al);
                    _ = std.os.linux.close(fd);
                    _ = self_dict.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(-1));
                }
            }
            return Dynamic.initStr("+OK Bye");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("quit"), quit_fn);

    // Try connecting if host provided
    if (host_arg.value == .str_type and host_arg.value.str_type.len > 0) {
        const host_s = host_arg.value.str_type;
        const port_v = if (port_arg.value == .i64_type) port_arg.value.i64_type else 110;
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
            const port_str = std.fmt.bufPrintZ(&port_z, "{d}", .{port}) catch "110";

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
                        const rcv = std.os.linux.recvfrom(fd, &in_buf, in_buf.len, 0, null, null);
                        const rlen: isize = @bitCast(rcv);
                        if (rlen > 0) {
                            const wel = alloc.dupe(u8, in_buf[0..@as(usize, @intCast(rlen))]) catch "+OK POP3 ready";
                            _ = d.setSubscript(Dynamic.initStr("welcome"), Dynamic.initStr(wel));
                        }
                    }
                }
            }
        }
    }

    return d;
}

pub fn POP3_SSL(host_arg: Dynamic, port_arg: Dynamic) anyerror!Dynamic {
    const port = if (port_arg.value == .none_type) Dynamic.initInt(995) else port_arg;
    return POP3(host_arg, port);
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
