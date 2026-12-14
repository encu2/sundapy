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
        if (idx >= 4 or tok.len == 0 or tok.len > 3) return null;
        if (tok.len > 1 and tok[0] == '0') return null;
        for (tok) |c| {
            if (!std.ascii.isDigit(c)) return null;
        }
        const val = std.fmt.parseInt(u8, tok, 10) catch return null;
        parts[idx] = val;
        idx += 1;
    }
    if (idx != 4) return null;
    return (@as(u32, parts[0]) << 24) | (@as(u32, parts[1]) << 16) | (@as(u32, parts[2]) << 8) | @as(u32, parts[3]);
}

fn isValidIpv6(s: []const u8) bool {
    if (s.len < 2 or s.len > 45) return false;
    var has_double = false;
    var groups: usize = 0;
    var i: usize = 0;
    if (s[0] == ':') {
        if (s.len < 2 or s[1] != ':') return false;
        has_double = true;
        i = 2;
    }
    while (i < s.len) {
        const start = i;
        while (i < s.len and s[i] != ':') : (i += 1) {
            if (!std.ascii.isHex(s[i])) return false;
        }
        const g_len = i - start;
        if (g_len == 0 or g_len > 4) return false;
        groups += 1;
        if (groups > 8) return false;
        if (i == s.len) break;
        i += 1;
        if (i < s.len and s[i] == ':') {
            if (has_double) return false;
            has_double = true;
            i += 1;
            if (i == s.len) break;
        } else if (i == s.len) {
            return false;
        }
    }
    return if (has_double) groups < 8 else groups == 8;
}

fn ip_str(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return Dynamic.initStr("");
    return a[0].value.dict_type.get(Dynamic.initStr("_str")) orelse Dynamic.initStr("");
}

fn ip_eq(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return Dynamic.initBool(false);
    const s1 = a[0].value.dict_type.get(Dynamic.initStr("_str")) orelse return Dynamic.initBool(false);
    if (a[1].value == .dict_type) {
        if (a[1].value.dict_type.get(Dynamic.initStr("_str"))) |s2| return Dynamic.initBool(std.mem.eql(u8, toSlice(s1), toSlice(s2)));
    } else if (a[1].value == .str_type) {
        return Dynamic.initBool(std.mem.eql(u8, toSlice(s1), a[1].value.str_type));
    }
    return Dynamic.initBool(false);
}

fn ipAddressChecked(address_arg: Dynamic) !Dynamic {
    if (address_arg.value != .str_type and address_arg.value != .bytes_type) return error.ValueError;
    const s = toSlice(address_arg);
    const alloc = std.heap.c_allocator;
    const duped = try alloc.dupe(u8, s);

    if (parseIpv4(s)) |ip_u32| {
        var d = Dynamic.initDict(alloc);
        d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
        d.setSubscript(Dynamic.initStr("_str"), Dynamic.initStr(duped));
        d.setSubscript(Dynamic.initStr("exploded"), Dynamic.initStr(duped));
        d.setSubscript(Dynamic.initStr("compressed"), Dynamic.initStr(duped));
        d.setSubscript(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = ip_str } });
        d.setSubscript(Dynamic.initStr("__repr__"), Dynamic{ .value = .{ .func_type_slice = ip_str } });
        d.setSubscript(Dynamic.initStr("__eq__"), Dynamic{ .value = .{ .func_type_slice = ip_eq } });
        d.setSubscript(Dynamic.initStr("version"), Dynamic.initInt(4));
        d.setSubscript(Dynamic.initStr("_ip"), Dynamic.initInt(@intCast(ip_u32)));
        const o0: u8 = @intCast((ip_u32 >> 24) & 0xff);
        const o1: u8 = @intCast((ip_u32 >> 16) & 0xff);
        const is_priv = (o0 == 10) or (o0 == 172 and o1 >= 16 and o1 <= 31) or (o0 == 192 and o1 == 168) or (o0 == 127);
        d.setSubscript(Dynamic.initStr("is_private"), Dynamic.initBool(is_priv));
        d.setSubscript(Dynamic.initStr("is_loopback"), Dynamic.initBool(o0 == 127));
        return d;
    }
    if (!isValidIpv6(s)) {
        alloc.free(duped);
        return error.ValueError;
    }
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("_str"), Dynamic.initStr(duped));
    d.setSubscript(Dynamic.initStr("exploded"), Dynamic.initStr(duped));
    d.setSubscript(Dynamic.initStr("compressed"), Dynamic.initStr(duped));
    d.setSubscript(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = ip_str } });
    d.setSubscript(Dynamic.initStr("__repr__"), Dynamic{ .value = .{ .func_type_slice = ip_str } });
    d.setSubscript(Dynamic.initStr("__eq__"), Dynamic{ .value = .{ .func_type_slice = ip_eq } });
    d.setSubscript(Dynamic.initStr("version"), Dynamic.initInt(6));
    const is_loop = std.mem.eql(u8, s, "::1") or std.mem.eql(u8, s, "0:0:0:0:0:0:0:1");
    const is_priv = std.ascii.startsWithIgnoreCase(s, "fc") or std.ascii.startsWithIgnoreCase(s, "fd") or is_loop;
    d.setSubscript(Dynamic.initStr("is_loopback"), Dynamic.initBool(is_loop));
    d.setSubscript(Dynamic.initStr("is_private"), Dynamic.initBool(is_priv));
    return d;
}

pub fn ip_address(address_arg: anytype) Dynamic {
    return ipAddressChecked(Dynamic.fromAny(address_arg)) catch Dynamic.initNone();
}

fn net_contains(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return Dynamic.initBool(false);
    const self = a[0].value.dict_type;
    const item = a[1];
    var ip_val: ?u32 = null;
    if (item.value == .dict_type) {
        if (item.value.dict_type.get(Dynamic.initStr("_ip"))) |v| {
            const iv = v.toInt();
            if (iv >= 0 and iv <= std.math.maxInt(u32)) ip_val = @intCast(iv);
        }
    } else if (item.value == .str_type) {
        ip_val = parseIpv4(item.value.str_type);
    }
    if (ip_val) |ip| {
        const net_i = (self.get(Dynamic.initStr("_net_ip")) orelse return Dynamic.initBool(false)).toInt();
        const mask_i = (self.get(Dynamic.initStr("_mask")) orelse return Dynamic.initBool(false)).toInt();
        if (net_i < 0 or net_i > std.math.maxInt(u32) or mask_i < 0 or mask_i > std.math.maxInt(u32)) return Dynamic.initBool(false);
        return Dynamic.initBool((ip & @as(u32, @intCast(mask_i))) == (@as(u32, @intCast(net_i)) & @as(u32, @intCast(mask_i))));
    }
    return Dynamic.initBool(false);
}

fn ipNetworkChecked(address_arg: Dynamic) !Dynamic {
    if (address_arg.value != .str_type and address_arg.value != .bytes_type) return error.ValueError;
    const s = toSlice(address_arg);
    var base_str = s;
    var has_prefix = false;
    var prefix_raw: []const u8 = "";
    if (std.mem.indexOfScalar(u8, s, '/')) |slash| {
        base_str = s[0..slash];
        prefix_raw = s[slash + 1 ..];
        has_prefix = true;
    }

    const alloc = std.heap.c_allocator;
    if (parseIpv4(base_str)) |net_ip| {
        const prefix: u32 = if (has_prefix) (std.fmt.parseInt(u32, prefix_raw, 10) catch return error.ValueError) else 32;
        if (prefix > 32) return error.ValueError;
        var d = Dynamic.initDict(alloc);
        d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
        d.setSubscript(Dynamic.initStr("_str"), Dynamic.initStr(try alloc.dupe(u8, s)));
        d.setSubscript(Dynamic.initStr("__contains__"), Dynamic{ .value = .{ .func_type_slice = net_contains } });
        d.setSubscript(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = ip_str } });
        d.setSubscript(Dynamic.initStr("prefixlen"), Dynamic.initInt(prefix));
        d.setSubscript(Dynamic.initStr("version"), Dynamic.initInt(4));
        const shift: u6 = @intCast(32 - prefix);
        const mask: u32 = if (prefix == 0) 0 else if (prefix >= 32) 0xffffffff else ~(@as(u32, 0)) << @as(u5, @truncate(shift));
        const num: i64 = if (prefix >= 32) 1 else @as(i64, 1) << shift;
        d.setSubscript(Dynamic.initStr("num_addresses"), Dynamic.initInt(num));
        d.setSubscript(Dynamic.initStr("_net_ip"), Dynamic.initInt(@intCast(net_ip & mask)));
        d.setSubscript(Dynamic.initStr("_mask"), Dynamic.initInt(@intCast(mask)));
        var mask_buf: [32]u8 = undefined;
        const mask_str = std.fmt.bufPrint(&mask_buf, "{d}.{d}.{d}.{d}", .{
            (mask >> 24) & 0xff, (mask >> 16) & 0xff, (mask >> 8) & 0xff, mask & 0xff,
        }) catch "255.255.255.255";
        d.setSubscript(Dynamic.initStr("netmask"), Dynamic.initStr(try alloc.dupe(u8, mask_str)));
        return d;
    }
    if (!isValidIpv6(base_str)) return error.ValueError;
    const prefix: u32 = if (has_prefix) (std.fmt.parseInt(u32, prefix_raw, 10) catch return error.ValueError) else 128;
    if (prefix > 128) return error.ValueError;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("_str"), Dynamic.initStr(try alloc.dupe(u8, s)));
    d.setSubscript(Dynamic.initStr("__contains__"), Dynamic{ .value = .{ .func_type_slice = net_contains } });
    d.setSubscript(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = ip_str } });
    d.setSubscript(Dynamic.initStr("prefixlen"), Dynamic.initInt(prefix));
    d.setSubscript(Dynamic.initStr("version"), Dynamic.initInt(6));
    d.setSubscript(Dynamic.initStr("num_addresses"), Dynamic.initInt(1));
    return d;
}

pub fn ip_network(address_arg: anytype) Dynamic {
    return ipNetworkChecked(Dynamic.fromAny(address_arg)) catch Dynamic.initNone();
}

pub const ip_interface = ip_address;

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "ip_address") or std.mem.eql(u8, attr, "IPv4Address") or std.mem.eql(u8, attr, "IPv6Address")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return try ipAddressChecked(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "ip_network") or std.mem.eql(u8, attr, "IPv4Network") or std.mem.eql(u8, attr, "IPv6Network")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return try ipNetworkChecked(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "ip_interface") or std.mem.eql(u8, attr, "IPv4Interface") or std.mem.eql(u8, attr, "IPv6Interface")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return try ipAddressChecked(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
