const std = @import("std");
const builtin = @import("builtin");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");
const linux = std.os.linux;

pub const SockAddrUn = extern struct {
    family: u16 = linux.AF.UNIX,
    path: [108]u8 = @splat(0),
};

pub const SockAddrCan = extern struct {
    family: u16 = 29,
    ifindex: i32 = 0,
    rx_id: u32 = 0,
    tx_id: u32 = 0,
};

pub const IfReq = extern struct {
    name: [16]u8 = @splat(0),
    ifindex: i32 = 0,
    pad: [20]u8 = @splat(0),
};

pub fn parseIpv4(host: []const u8) ?[4]u8 {
    if (host.len == 0 or std.mem.eql(u8, host, "0.0.0.0")) return .{ 0, 0, 0, 0 };
    if (std.mem.eql(u8, host, "localhost")) return .{ 127, 0, 0, 1 };
    var parts: [4]u8 = undefined;
    var it = std.mem.splitScalar(u8, host, '.');
    var idx: usize = 0;
    while (it.next()) |seg| {
        if (idx >= 4 or seg.len == 0) return null;
        parts[idx] = std.fmt.parseInt(u8, seg, 10) catch return null;
        idx += 1;
    }
    return if (idx == 4) parts else null;
}

pub fn resolveIpv4(host: []const u8, port: u16) !linux.sockaddr.in {
    if (parseIpv4(host)) |octets| {
        return .{
            .family = linux.AF.INET,
            .port = std.mem.nativeToBig(u16, port),
            .addr = @bitCast(octets),
        };
    }
    if (comptime builtin.link_libc) {
        if (host.len >= 256 or std.mem.indexOfScalar(u8, host, 0) != null) return error.ValueError;
        var host_z: [256]u8 = undefined;
        @memcpy(host_z[0..host.len], host);
        host_z[host.len] = 0;
        var port_z: [16]u8 = undefined;
        const port_str = std.mem.printSentinel(&port_z, "{d}", .{port}, 0) catch return error.ValueError;
        var hints: std.c.addrinfo = std.mem.zeroes(std.c.addrinfo);
        hints.family = linux.AF.INET;
        var res: ?*std.c.addrinfo = null;
        if (@intFromEnum(std.c.getaddrinfo(@ptrCast(&host_z), @ptrCast(port_str), &hints, &res)) != 0 or res == null) {
            return error.GaiError;
        }
        defer std.c.freeaddrinfo(res.?);
        const sa_ptr: *const linux.sockaddr.in = @ptrCast(@alignCast(res.?.addr orelse return error.GaiError));
        return sa_ptr.*;
    }
    return error.GaiError;
}

pub fn extractHostPort(address: Dynamic) !struct { host: []const u8, port: u16 } {
    if (address.value != .tuple_type and address.value != .list_type) return error.TypeError;
    if (address.len() < 2) return error.ValueError;
    const h = address.getItem(0);
    const p = address.getItem(1);
    const host = switch (h.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => return error.TypeError,
    };
    const pi = p.toInt();
    if (pi < 0 or pi > 65535) return error.OverflowError;
    return .{ .host = host, .port = @intCast(pi) };
}

pub fn makeUnixAddr(address: Dynamic) !struct { sa: SockAddrUn, len: linux.socklen_t } {
    const path = switch (address.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => return error.TypeError,
    };
    if (path.len >= 108) return error.ValueError;
    var sa = SockAddrUn{};
    @memcpy(sa.path[0..path.len], path);
    sa.path[path.len] = 0;
    return .{ .sa = sa, .len = @intCast(2 + path.len + 1) };
}

pub fn makeCanAddr(fd: i32, address: Dynamic) !SockAddrCan {
    const ifname = switch (address.value) {
        .str_type => |s| s,
        .tuple_type => |t| if (t.items.len > 0 and t.items[0].value == .str_type) t.items[0].value.str_type else "",
        .list_type => |l| if (l.items.items.len > 0 and l.items.items[0].value == .str_type) l.items.items[0].value.str_type else "",
        else => return error.TypeError,
    };
    var sa = SockAddrCan{};
    if (ifname.len > 0) {
        if (ifname.len >= 16) return error.ValueError;
        var ifr = IfReq{};
        @memcpy(ifr.name[0..ifname.len], ifname);
        const SIOCGIFINDEX: u32 = 0x8933;
        const rc = linux.ioctl(fd, SIOCGIFINDEX, @intFromPtr(&ifr));
        if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
        sa.ifindex = ifr.ifindex;
    }
    return sa;
}

pub fn formatSockAddr(alloc: std.mem.Allocator, storage: *const [128]u8, family: i64) !Dynamic {
    if (family == linux.AF.UNIX) {
        const un: *const SockAddrUn = @ptrCast(@alignCast(storage));
        const end = std.mem.indexOfScalar(u8, &un.path, 0) orelse un.path.len;
        return Dynamic.initStr(try alloc.dupe(u8, un.path[0..end]));
    }
    const sin: *const linux.sockaddr.in = @ptrCast(@alignCast(storage));
    const octets: [4]u8 = @bitCast(sin.addr);
    const ip = try std.fmt.allocPrint(alloc, "{d}.{d}.{d}.{d}", .{ octets[0], octets[1], octets[2], octets[3] });
    const port: i64 = @intCast(std.mem.bigToNative(u16, sin.port));
    return Dynamic.tryInitTuple(alloc, &[_]Dynamic{ Dynamic.initStr(ip), Dynamic.initInt(port) });
}

pub fn applyTimeout(fd: i32, timeout_sec: ?f64) void {
    var tv = linux.timeval{ .sec = 0, .usec = 0 };
    if (timeout_sec) |sec| {
        if (sec > 0.0 and std.math.isFinite(sec)) {
            const whole: i64 = @intFromFloat(@floor(sec));
            const frac_us: i64 = @intFromFloat(@floor((sec - @floor(sec)) * 1_000_000.0));
            tv.sec = @intCast(whole);
            tv.usec = @intCast(@max(0, @min(999_999, frac_us)));
            if (tv.sec == 0 and tv.usec == 0) tv.usec = 1000;
        }
    }
    _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.RCVTIMEO, @ptrCast(&tv), @sizeOf(linux.timeval));
    _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.SNDTIMEO, @ptrCast(&tv), @sizeOf(linux.timeval));
}

pub fn getHostNameStr(alloc: std.mem.Allocator) ![]u8 {
    var uts: linux.utsname = undefined;
    _ = linux.uname(&uts);
    const len = std.mem.indexOfScalar(u8, &uts.nodename, 0) orelse uts.nodename.len;
    return alloc.dupe(u8, uts.nodename[0..len]);
}
