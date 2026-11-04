const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

inline fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn parseIpv4(s: []const u8) ?u32 {
    var parts: [4]u8 = undefined;
    var idx: usize = 0;
    var it = std.mem.splitScalar(u8, s, '.');
    while (it.next()) |tok| {
        if (idx >= 4) return null;
        const val = std.fmt.parseInt(u8, tok, 10) catch return null;
        parts[idx] = val;
        idx += 1;
    }
    if (idx != 4) return null;
    return (@as(u32, parts[0]) << 24) | (@as(u32, parts[1]) << 16) | (@as(u32, parts[2]) << 8) | @as(u32, parts[3]);
}

fn ip_str(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return a[0].value.dict_type.get(Dynamic.initStr("_str")) orelse Dynamic.initStr("");
}

fn ip_eq(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return Dynamic.initBool(false);
    const s1 = a[0].value.dict_type.get(Dynamic.initStr("_str")) orelse return Dynamic.initBool(false);
    if (a[1].value == .dict_type) {
        if (a[1].value.dict_type.get(Dynamic.initStr("_str"))) |s2| return Dynamic.initBool(std.mem.eql(u8, s1.value.str_type, s2.value.str_type));
    } else if (a[1].value == .str_type) {
        return Dynamic.initBool(std.mem.eql(u8, s1.value.str_type, a[1].value.str_type));
    }
    return Dynamic.initBool(false);
}

pub fn ip_address(address_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(address_arg));
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("_str"), Dynamic.initStr(alloc.dupe(u8, s) catch s));
    d.setSubscript(Dynamic.initStr("exploded"), Dynamic.initStr(s));
    d.setSubscript(Dynamic.initStr("compressed"), Dynamic.initStr(s));
    d.setSubscript(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = ip_str } });
    d.setSubscript(Dynamic.initStr("__repr__"), Dynamic{ .value = .{ .func_type_slice = ip_str } });
    d.setSubscript(Dynamic.initStr("__eq__"), Dynamic{ .value = .{ .func_type_slice = ip_eq } });

    if (parseIpv4(s)) |ip_u32| {
        d.setSubscript(Dynamic.initStr("version"), Dynamic.initInt(4));
        d.setSubscript(Dynamic.initStr("_ip"), Dynamic.initInt(@intCast(ip_u32)));
        const o0: u8 = @intCast((ip_u32 >> 24) & 0xff);
        const o1: u8 = @intCast((ip_u32 >> 16) & 0xff);
        const is_priv = (o0 == 10) or (o0 == 172 and o1 >= 16 and o1 <= 31) or (o0 == 192 and o1 == 168) or (o0 == 127);
        const is_loop = (o0 == 127);
        d.setSubscript(Dynamic.initStr("is_private"), Dynamic.initBool(is_priv));
        d.setSubscript(Dynamic.initStr("is_loopback"), Dynamic.initBool(is_loop));
    } else {
        d.setSubscript(Dynamic.initStr("version"), Dynamic.initInt(6));
        const is_loop = std.mem.eql(u8, s, "::1") or std.mem.eql(u8, s, "0:0:0:0:0:0:0:1");
        const is_priv = std.mem.startsWith(u8, s, "fc") or std.mem.startsWith(u8, s, "fd") or is_loop;
        d.setSubscript(Dynamic.initStr("is_loopback"), Dynamic.initBool(is_loop));
        d.setSubscript(Dynamic.initStr("is_private"), Dynamic.initBool(is_priv));
    }
    return d;
}

fn net_contains(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return Dynamic.initBool(false);
    const self = a[0].value.dict_type;
    const item = a[1];
    var ip_val: ?u32 = null;
    if (item.value == .dict_type) {
        if (item.value.dict_type.get(Dynamic.initStr("_ip"))) |v| ip_val = @intCast(v.toInt());
    } else if (item.value == .str_type) {
        ip_val = parseIpv4(item.value.str_type);
    }
    if (ip_val) |ip| {
        const net_ip: u32 = @intCast((self.get(Dynamic.initStr("_net_ip")) orelse return Dynamic.initBool(false)).toInt());
        const mask: u32 = @intCast((self.get(Dynamic.initStr("_mask")) orelse return Dynamic.initBool(false)).toInt());
        return Dynamic.initBool((ip & mask) == (net_ip & mask));
    }
    return Dynamic.initBool(false);
}

pub fn ip_network(address_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(address_arg));
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("_str"), Dynamic.initStr(alloc.dupe(u8, s) catch s));
    d.setSubscript(Dynamic.initStr("__contains__"), Dynamic{ .value = .{ .func_type_slice = net_contains } });
    d.setSubscript(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = ip_str } });

    var base_str = s;
    var prefix: u32 = 32;
    if (std.mem.indexOfScalar(u8, s, '/')) |slash| {
        base_str = s[0..slash];
        prefix = std.fmt.parseInt(u32, s[slash + 1 ..], 10) catch 32;
    }

    d.setSubscript(Dynamic.initStr("prefixlen"), Dynamic.initInt(prefix));
    if (parseIpv4(base_str)) |net_ip| {
        d.setSubscript(Dynamic.initStr("version"), Dynamic.initInt(4));
        const shift: u6 = @intCast(32 - @min(prefix, 32));
        const mask: u32 = if (prefix == 0) 0 else if (prefix >= 32) 0xffffffff else ~(@as(u32, 0)) << @as(u5, @truncate(shift));
        const num: i64 = if (prefix >= 32) 1 else @as(i64, 1) << shift;
        d.setSubscript(Dynamic.initStr("num_addresses"), Dynamic.initInt(num));
        d.setSubscript(Dynamic.initStr("_net_ip"), Dynamic.initInt(@intCast(net_ip & mask)));
        d.setSubscript(Dynamic.initStr("_mask"), Dynamic.initInt(@intCast(mask)));
        var mask_buf: [32]u8 = undefined;
        const mask_str = std.fmt.bufPrint(&mask_buf, "{d}.{d}.{d}.{d}", .{
            (mask >> 24) & 0xff,
            (mask >> 16) & 0xff,
            (mask >> 8) & 0xff,
            mask & 0xff,
        }) catch "255.255.255.255";
        d.setSubscript(Dynamic.initStr("netmask"), Dynamic.initStr(alloc.dupe(u8, mask_str) catch mask_str));
    } else {
        d.setSubscript(Dynamic.initStr("version"), Dynamic.initInt(6));
        d.setSubscript(Dynamic.initStr("num_addresses"), Dynamic.initInt(1));
    }
    return d;
}

pub const ip_interface = ip_address;

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "ip_address") or std.mem.eql(u8, attr, "IPv4Address") or std.mem.eql(u8, attr, "IPv6Address")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return ip_address(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "ip_network") or std.mem.eql(u8, attr, "IPv4Network") or std.mem.eql(u8, attr, "IPv6Network")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return ip_network(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "ip_interface") or std.mem.eql(u8, attr, "IPv4Interface") or std.mem.eql(u8, attr, "IPv6Interface")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return ip_interface(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
