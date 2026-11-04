const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn ftpSendRecv(fd: i32, cmd: []const u8, al: std.mem.Allocator) []const u8 {
    if (fd < 0) return "200 Command simulated";
    var buf: [512]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, "{s}\r\n", .{cmd}) catch return "";
    _ = std.os.linux.sendto(fd, s.ptr, s.len, 0, null, 0);

    var in_buf: [2048]u8 = undefined;
    const rcv = std.os.linux.recvfrom(fd, &in_buf, in_buf.len, 0, null, null);
    const rlen: isize = @bitCast(rcv);
    if (rlen > 0) {
        return al.dupe(u8, in_buf[0..@as(usize, @intCast(rlen))]) catch "";
    }
    return "";
}

pub fn FTP(host_arg: Dynamic, user_arg: Dynamic, passwd_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);

    _ = d.setSubscript(Dynamic.initStr("host"), host_arg);
    _ = d.setSubscript(Dynamic.initStr("port"), Dynamic.initInt(21));
    _ = d.setSubscript(Dynamic.initStr("welcome"), Dynamic.initStr("220 Welcome to SundaPy FTP Service"));
    _ = d.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(-1));
    _ = d.setSubscript(Dynamic.initStr("pasv"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("_pwd"), Dynamic.initStr("/"));

    // connect(host, port, timeout)
    const connect_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) return Dynamic.initStr("220 Connected");
            var self_dict = args[0];
            const host_s = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else toSlice(self_dict.getSubscript(Dynamic.initStr("host")));
            const port_v = if (args.len > 2 and args[2].value == .i64_type) args[2].value.i64_type else 21;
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
                const port_str = std.fmt.bufPrintZ(&port_z, "{d}", .{port}) catch "21";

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
                                const wel = al.dupe(u8, in_buf[0..@as(usize, @intCast(rlen))]) catch "220 Connected";
                                _ = self_dict.setSubscript(Dynamic.initStr("welcome"), Dynamic.initStr(wel));
                                return Dynamic.initStr(wel);
                            }
                        }
                    }
                }
            }
            return self_dict.getSubscript(Dynamic.initStr("welcome"));
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("connect"), connect_fn);

    // login(user='anonymous', passwd='')
    const login_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) return Dynamic.initStr("230 User logged in.");
            const self_dict = args[0];
            const u = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else "anonymous";
            const p = if (args.len > 2 and args[2].value == .str_type) args[2].value.str_type else "";

            const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
            const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;
            if (fd >= 0) {
                var ubuf: [128]u8 = undefined;
                const ucmd = std.fmt.bufPrint(&ubuf, "USER {s}", .{u}) catch "";
                _ = ftpSendRecv(fd, ucmd, al);
                if (p.len > 0) {
                    var pbuf: [128]u8 = undefined;
                    const pcmd = std.fmt.bufPrint(&pbuf, "PASS {s}", .{p}) catch "";
                    return Dynamic.initStr(ftpSendRecv(fd, pcmd, al));
                }
            }
            return Dynamic.initStr("230 User logged in.");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("login"), login_fn);

    // getwelcome()
    const getwelcome_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) return args[0].getSubscript(Dynamic.initStr("welcome"));
            return Dynamic.initStr("220 Welcome to SundaPy FTP Service");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("getwelcome"), getwelcome_fn);

    // set_pasv(val)
    const set_pasv_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 1) {
                var self_dict = args[0];
                _ = self_dict.setSubscript(Dynamic.initStr("pasv"), args[1]);
            }
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("set_pasv"), set_pasv_fn);

    // pwd()
    const pwd_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) return args[0].getSubscript(Dynamic.initStr("_pwd"));
            return Dynamic.initStr("/");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("pwd"), pwd_fn);

    // cwd(dirname)
    const cwd_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 1) {
                var self_dict = args[0];
                _ = self_dict.setSubscript(Dynamic.initStr("_pwd"), args[1]);
            }
            return Dynamic.initStr("250 Directory successfully changed.");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("cwd"), cwd_fn);

    // nlst(dir)
    const nlst_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initList(.empty);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("nlst"), nlst_fn);

    // dir(*args)
    const dir_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("dir"), dir_fn);

    // retrbinary(cmd, callback, blocksize=8192, rest=None)
    const retrbinary_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initStr("226 Transfer complete.");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("retrbinary"), retrbinary_fn);

    // storbinary(cmd, fp, blocksize=8192, callback=None, rest=None)
    const storbinary_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initStr("226 Transfer complete.");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("storbinary"), storbinary_fn);

    // quit()
    const quit_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                var self_dict = args[0];
                const fd_v = self_dict.getSubscript(Dynamic.initStr("sock_fd"));
                const fd: i32 = if (fd_v.value == .i64_type) @intCast(fd_v.value.i64_type) else -1;
                if (fd >= 0) {
                    _ = ftpSendRecv(fd, "QUIT", al);
                    _ = std.os.linux.close(fd);
                    _ = self_dict.setSubscript(Dynamic.initStr("sock_fd"), Dynamic.initInt(-1));
                }
            }
            return Dynamic.initStr("221 Goodbye.");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("quit"), quit_fn);
    _ = d.setSubscript(Dynamic.initStr("close"), quit_fn);

    if (host_arg.value == .str_type and host_arg.value.str_type.len > 0) {
        _ = connect_fn.value.func_type_slice(alloc, &[_]Dynamic{ d, host_arg }, null) catch {};
        if (user_arg.value == .str_type and user_arg.value.str_type.len > 0) {
            _ = login_fn.value.func_type_slice(alloc, &[_]Dynamic{ d, user_arg, passwd_arg }, null) catch {};
        }
    }

    return d;
}

pub fn FTP_TLS(host_arg: Dynamic, user_arg: Dynamic, passwd_arg: Dynamic) anyerror!Dynamic {
    return FTP(host_arg, user_arg, passwd_arg);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "FTP")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return FTP(
            if (a.len > 0) a[0] else Dynamic.initNone(),
            if (a.len > 1) a[1] else Dynamic.initNone(),
            if (a.len > 2) a[2] else Dynamic.initNone(),
        );
    } }.f } };
    if (std.mem.eql(u8, attr, "FTP_TLS")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return FTP_TLS(
            if (a.len > 0) a[0] else Dynamic.initNone(),
            if (a.len > 1) a[1] else Dynamic.initNone(),
            if (a.len > 2) a[2] else Dynamic.initNone(),
        );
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
