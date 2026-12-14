const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const arena = @import("datatype/arena.zig");
const zig_obj = @import("datatype/dynamic/zig_obj.zig");
const buffer_mod = @import("datatype/dynamic/buffer.zig");
const ops = @import("socket_ops.zig");
const linux = std.os.linux;

pub const name = Dynamic.initStr("socket");
pub const AF_UNIX: i64 = linux.AF.UNIX;
pub const AF_INET: i64 = linux.AF.INET;
pub const AF_INET6: i64 = linux.AF.INET6;
pub const AF_CAN: i64 = 29;
pub const SOCK_STREAM: i64 = linux.SOCK.STREAM;
pub const SOCK_DGRAM: i64 = linux.SOCK.DGRAM;
pub const SOCK_RAW: i64 = linux.SOCK.RAW;
pub const CAN_RAW: i64 = 1;
pub const SOL_SOCKET: i64 = linux.SOL.SOCKET;
pub const SO_REUSEADDR: i64 = linux.SO.REUSEADDR;
pub const SO_KEEPALIVE: i64 = linux.SO.KEEPALIVE;
pub const SO_RCVTIMEO: i64 = linux.SO.RCVTIMEO;
pub const SO_SNDTIMEO: i64 = linux.SO.SNDTIMEO;
pub const SHUT_RD: i64 = linux.SHUT.RD;
pub const SHUT_WR: i64 = linux.SHUT.WR;
pub const SHUT_RDWR: i64 = linux.SHUT.RDWR;
pub const IPPROTO_TCP: i64 = linux.IPPROTO.TCP;
pub const IPPROTO_UDP: i64 = linux.IPPROTO.UDP;
pub const TCP_NODELAY: i64 = 1;

const MAX_RECV_SIZE: usize = 64 * 1024 * 1024;
const EINTR: isize = 4;
const EAGAIN: isize = 11;

pub fn gethostname() anyerror!Dynamic {
    return Dynamic.initStr(try ops.getHostNameStr(arena.alloc));
}

pub const SocketObj = struct {
    pub const __sundapy_class_name__: []const u8 = "socket";

    fd: i32 = -1,
    family: i64 = AF_INET,
    sock_type: i64 = SOCK_STREAM,
    proto: i64 = 0,
    timeout_sec: ?f64 = null,

    pub fn initNew(fam_in: i64, typ_in: i64, proto: i64) anyerror!SocketObj {
        const fam: i64 = if (fam_in == 0) AF_INET else fam_in;
        const typ: i64 = if (typ_in == 0) SOCK_STREAM else typ_in;
        if (fam < 0 or typ < 0 or proto < 0) return error.ValueError;
        const rc = linux.socket(@intCast(fam), @as(u32, @intCast(typ)) | linux.SOCK.CLOEXEC, @intCast(proto));
        const sfd_i: isize = @bitCast(rc);
        if (sfd_i < 0 or sfd_i > std.math.maxInt(i32)) return error.OSError;
        return .{ .fd = @intCast(sfd_i), .family = fam, .sock_type = typ, .proto = proto, .timeout_sec = null };
    }

    fn validFd(self: *const SocketObj) !i32 {
        if (self.fd < 0) return error.EBADF;
        return self.fd;
    }

    pub fn fileno(self: *const SocketObj) i64 { return self.fd; }

    pub fn bind(self: *SocketObj, address: Dynamic) anyerror!Dynamic {
        const fd = try self.validFd();
        if (self.family == AF_UNIX) {
            const u = try ops.makeUnixAddr(address);
            const rc = linux.bind(fd, @ptrCast(&u.sa), u.len);
            if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
            return Dynamic.initNone();
        }
        if (self.family == AF_CAN) {
            const c = try ops.makeCanAddr(fd, address);
            const rc = linux.bind(fd, @ptrCast(&c), @sizeOf(ops.SockAddrCan));
            if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
            return Dynamic.initNone();
        }
        const hp = try ops.extractHostPort(address);
        const sin = try ops.resolveIpv4(hp.host, hp.port);
        const rc = linux.bind(fd, @ptrCast(&sin), @sizeOf(linux.sockaddr.in));
        if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
        return Dynamic.initNone();
    }

    pub fn listen(self: *SocketObj, backlog_arg: Dynamic) anyerror!Dynamic {
        const fd = try self.validFd();
        const bl: u31 = if (backlog_arg.isNone()) 128 else @intCast(@max(1, @min(backlog_arg.toInt(), 65535)));
        const rc = linux.listen(fd, bl);
        if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
        return Dynamic.initNone();
    }

    pub fn accept(self: *SocketObj) anyerror!Dynamic {
        const fd = try self.validFd();
        var storage: [128]u8 align(8) = @splat(0);
        var slen: linux.socklen_t = @sizeOf(@TypeOf(storage));
        while (true) {
            const rc = linux.accept4(fd, @ptrCast(&storage), &slen, linux.SOCK.CLOEXEC);
            const s_rc: isize = @bitCast(rc);
            if (s_rc < 0) {
                if (-s_rc == EINTR) continue;
                if (-s_rc == EAGAIN) return error.TimeoutError;
                return error.OSError;
            }
            const alloc = arena.alloc;
            const cli = try alloc.create(SocketObj);
            cli.* = .{ .fd = @intCast(s_rc), .family = self.family, .sock_type = self.sock_type, .proto = self.proto, .timeout_sec = null };
            const peer = try ops.formatSockAddr(alloc, &storage, self.family);
            return Dynamic.tryInitTuple(alloc, &[_]Dynamic{ zig_obj.initZigObjPtr(SocketObj, cli), peer });
        }
    }

    pub fn connect(self: *SocketObj, address: Dynamic) anyerror!Dynamic {
        const fd = try self.validFd();
        if (self.family == AF_UNIX) {
            const u = try ops.makeUnixAddr(address);
            while (true) {
                const rc = linux.connect(fd, @ptrCast(&u.sa), u.len);
                const s_rc: isize = @bitCast(rc);
                if (s_rc >= 0) return Dynamic.initNone();
                if (-s_rc == EINTR) continue;
                return error.ConnectionError;
            }
        }
        const hp = try ops.extractHostPort(address);
        const sin = try ops.resolveIpv4(hp.host, hp.port);
        while (true) {
            const rc = linux.connect(fd, @ptrCast(&sin), @sizeOf(linux.sockaddr.in));
            const s_rc: isize = @bitCast(rc);
            if (s_rc >= 0) return Dynamic.initNone();
            if (-s_rc == EINTR) continue;
            return error.ConnectionError;
        }
    }

    pub fn send(self: *SocketObj, data: Dynamic) anyerror!Dynamic {
        const raw = buffer_mod.extractRawBytes(data) orelse return error.TypeError;
        if (raw.len == 0) return Dynamic.initInt(0);
        const fd = try self.validFd();
        while (true) {
            const rc = linux.sendto(fd, raw.ptr, raw.len, linux.MSG.NOSIGNAL, null, 0);
            const s_rc: isize = @bitCast(rc);
            if (s_rc < 0) {
                if (-s_rc == EINTR) continue;
                if (-s_rc == EAGAIN) return error.TimeoutError;
                return error.BrokenPipeError;
            }
            return Dynamic.initInt(@intCast(s_rc));
        }
    }

    pub fn sendall(self: *SocketObj, data: Dynamic) anyerror!Dynamic {
        const raw = buffer_mod.extractRawBytes(data) orelse return error.TypeError;
        const fd = try self.validFd();
        var off: usize = 0;
        while (off < raw.len) {
            const rc = linux.sendto(fd, raw[off..].ptr, raw.len - off, linux.MSG.NOSIGNAL, null, 0);
            const s_rc: isize = @bitCast(rc);
            if (s_rc < 0) {
                if (-s_rc == EINTR) continue;
                if (-s_rc == EAGAIN) return error.TimeoutError;
                return error.BrokenPipeError;
            }
            if (s_rc == 0) return error.BrokenPipeError;
            off += @intCast(s_rc);
        }
        return Dynamic.initNone();
    }

    pub fn recv(self: *SocketObj, bufsize: Dynamic) anyerror!Dynamic {
        const req = bufsize.toInt();
        if (req < 0) return error.ValueError;
        if (req == 0) return .{ .value = .{ .bytes_type = "" } };
        const sz: usize = @min(@as(usize, @intCast(req)), MAX_RECV_SIZE);
        const fd = try self.validFd();
        const alloc = arena.alloc;
        const buf = try alloc.alloc(u8, sz);
        errdefer alloc.free(buf);
        while (true) {
            const rc = linux.recvfrom(fd, buf.ptr, buf.len, 0, null, null);
            const s_rc: isize = @bitCast(rc);
            if (s_rc < 0) {
                if (-s_rc == EINTR) continue;
                if (-s_rc == EAGAIN) return error.TimeoutError;
                return error.ConnectionResetError;
            }
            const rlen: usize = @intCast(s_rc);
            if (rlen == 0) {
                alloc.free(buf);
                return .{ .value = .{ .bytes_type = "" } };
            }
            const exact = alloc.realloc(buf, rlen) catch buf[0..rlen];
            return .{ .value = .{ .bytes_type = exact } };
        }
    }

    pub fn sendto(self: *SocketObj, data: Dynamic, address: Dynamic) anyerror!Dynamic {
        const raw = buffer_mod.extractRawBytes(data) orelse return error.TypeError;
        const fd = try self.validFd();
        if (self.family == AF_UNIX) {
            const u = try ops.makeUnixAddr(address);
            const rc = linux.sendto(fd, raw.ptr, raw.len, linux.MSG.NOSIGNAL, @ptrCast(&u.sa), u.len);
            const s_rc: isize = @bitCast(rc);
            if (s_rc < 0) return error.OSError;
            return Dynamic.initInt(@intCast(s_rc));
        }
        const hp = try ops.extractHostPort(address);
        const sin = try ops.resolveIpv4(hp.host, hp.port);
        while (true) {
            const rc = linux.sendto(fd, raw.ptr, raw.len, linux.MSG.NOSIGNAL, @ptrCast(&sin), @sizeOf(linux.sockaddr.in));
            const s_rc: isize = @bitCast(rc);
            if (s_rc < 0) {
                if (-s_rc == EINTR) continue;
                return error.OSError;
            }
            return Dynamic.initInt(@intCast(s_rc));
        }
    }

    pub fn recvfrom(self: *SocketObj, bufsize: Dynamic) anyerror!Dynamic {
        const req = bufsize.toInt();
        if (req < 0) return error.ValueError;
        const sz: usize = @max(1, @min(@as(usize, @intCast(req)), MAX_RECV_SIZE));
        const fd = try self.validFd();
        const alloc = arena.alloc;
        const buf = try alloc.alloc(u8, sz);
        errdefer alloc.free(buf);
        var storage: [128]u8 align(8) = @splat(0);
        var slen: linux.socklen_t = @sizeOf(@TypeOf(storage));
        while (true) {
            const rc = linux.recvfrom(fd, buf.ptr, buf.len, 0, @ptrCast(&storage), &slen);
            const s_rc: isize = @bitCast(rc);
            if (s_rc < 0) {
                if (-s_rc == EINTR) continue;
                if (-s_rc == EAGAIN) return error.TimeoutError;
                return error.OSError;
            }
            const rlen: usize = @intCast(s_rc);
            const exact = alloc.realloc(buf, rlen) catch buf[0..rlen];
            const peer = try ops.formatSockAddr(alloc, &storage, self.family);
            return Dynamic.tryInitTuple(alloc, &[_]Dynamic{ .{ .value = .{ .bytes_type = exact } }, peer });
        }
    }

    pub fn setsockopt(self: *SocketObj, level: Dynamic, optname: Dynamic, value: Dynamic) anyerror!Dynamic {
        const fd = try self.validFd();
        const lv: i32 = @intCast(level.toInt());
        const on: u32 = @intCast(optname.toInt());
        var v: i32 = @intCast(value.toInt());
        const rc = linux.setsockopt(fd, lv, on, @ptrCast(&v), @sizeOf(i32));
        if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
        return Dynamic.initNone();
    }

    pub fn getsockopt(self: *SocketObj, level: Dynamic, optname: Dynamic) anyerror!Dynamic {
        const fd = try self.validFd();
        const lv: i32 = @intCast(level.toInt());
        const on: u32 = @intCast(optname.toInt());
        var v: i32 = 0;
        var vlen: linux.socklen_t = @sizeOf(i32);
        const rc = linux.getsockopt(fd, lv, on, @ptrCast(&v), &vlen);
        if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
        return Dynamic.initInt(v);
    }

    pub fn settimeout(self: *SocketObj, val: Dynamic) anyerror!Dynamic {
        const fd = try self.validFd();
        if (val.isNone()) {
            self.timeout_sec = null;
            ops.applyTimeout(fd, null);
        } else {
            const s = val.toFloat();
            if (s < 0.0) return error.ValueError;
            self.timeout_sec = s;
            ops.applyTimeout(fd, s);
        }
        return Dynamic.initNone();
    }

    pub fn gettimeout(self: *const SocketObj) Dynamic {
        if (self.timeout_sec) |s| return Dynamic.initFloat(s);
        return Dynamic.initNone();
    }

    pub fn setblocking(self: *SocketObj, flag: Dynamic) anyerror!Dynamic {
        const fd = try self.validFd();
        const cur_rc = linux.fcntl(fd, linux.F.GETFL, 0);
        const cur_i: isize = @bitCast(cur_rc);
        if (cur_i < 0) return error.OSError;
        var flags: usize = @intCast(cur_i);
        const nb_bit: usize = 1 << @bitOffsetOf(linux.O, "NONBLOCK");
        if (flag.toBool()) flags &= ~nb_bit else flags |= nb_bit;
        _ = linux.fcntl(fd, linux.F.SETFL, flags);
        return Dynamic.initNone();
    }

    pub fn getsockname(self: *const SocketObj) anyerror!Dynamic {
        const fd = try self.validFd();
        var storage: [128]u8 align(8) = @splat(0);
        var slen: linux.socklen_t = @sizeOf(@TypeOf(storage));
        const rc = linux.getsockname(fd, @ptrCast(&storage), &slen);
        if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
        return ops.formatSockAddr(arena.alloc, &storage, self.family);
    }

    pub fn getpeername(self: *const SocketObj) anyerror!Dynamic {
        const fd = try self.validFd();
        var storage: [128]u8 align(8) = @splat(0);
        var slen: linux.socklen_t = @sizeOf(@TypeOf(storage));
        const rc = linux.getpeername(fd, @ptrCast(&storage), &slen);
        if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
        return ops.formatSockAddr(arena.alloc, &storage, self.family);
    }

    pub fn shutdown(self: *SocketObj, how: Dynamic) anyerror!Dynamic {
        const fd = try self.validFd();
        const rc = linux.shutdown(fd, @intCast(how.toInt()));
        if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
        return Dynamic.initNone();
    }

    pub fn close(self: *SocketObj) anyerror!Dynamic {
        if (self.fd >= 0) {
            _ = linux.close(self.fd);
            self.fd = -1;
        }
        return Dynamic.initNone();
    }

    pub fn deinit(self: *SocketObj) void { _ = self.close() catch {}; }
    pub fn __enter__(self: *SocketObj) Dynamic { return zig_obj.initZigObjPtr(SocketObj, self); }
    pub fn __exit__(self: *SocketObj, _: []const Dynamic) anyerror!Dynamic { _ = try self.close(); return Dynamic.initBool(false); }
};

pub const socket_class = SocketObj;

fn fn_socket(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var fam: i64 = if (args.len > 0 and !args[0].isNone()) args[0].toInt() else AF_INET;
    if (fam == 0) fam = AF_INET;
    var typ: i64 = if (args.len > 1 and !args[1].isNone()) args[1].toInt() else SOCK_STREAM;
    if (typ == 0) typ = SOCK_STREAM;
    const pro: i64 = if (args.len > 2 and !args[2].isNone()) args[2].toInt() else 0;
    const obj = try alloc.create(SocketObj);
    errdefer alloc.destroy(obj);
    obj.* = try SocketObj.initNew(fam, typ, pro);
    return zig_obj.initZigObjPtr(SocketObj, obj);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    inline for (.{
        .{ "AF_UNIX", AF_UNIX }, .{ "AF_INET", AF_INET }, .{ "AF_INET6", AF_INET6 }, .{ "AF_CAN", AF_CAN },
        .{ "SOCK_STREAM", SOCK_STREAM }, .{ "SOCK_DGRAM", SOCK_DGRAM }, .{ "SOCK_RAW", SOCK_RAW }, .{ "CAN_RAW", CAN_RAW },
        .{ "SOL_SOCKET", SOL_SOCKET }, .{ "SO_REUSEADDR", SO_REUSEADDR }, .{ "SO_KEEPALIVE", SO_KEEPALIVE },
        .{ "SO_RCVTIMEO", SO_RCVTIMEO }, .{ "SO_SNDTIMEO", SO_SNDTIMEO },
        .{ "SHUT_RD", SHUT_RD }, .{ "SHUT_WR", SHUT_WR }, .{ "SHUT_RDWR", SHUT_RDWR },
        .{ "IPPROTO_TCP", IPPROTO_TCP }, .{ "IPPROTO_UDP", IPPROTO_UDP }, .{ "TCP_NODELAY", TCP_NODELAY },
    }) |kv| {
        if (std.mem.eql(u8, attr, kv[0])) return Dynamic.initInt(kv[1]);
    }
    if (std.mem.eql(u8, attr, "socket")) return .{ .value = .{ .func_type_slice = fn_socket } };
    if (std.mem.eql(u8, attr, "gethostname")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return gethostname(); } }.f } };
    if (std.mem.eql(u8, attr, "timeout")) return Dynamic.initStr("TimeoutError");
    if (std.mem.eql(u8, attr, "error")) return Dynamic.initStr("OSError");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
