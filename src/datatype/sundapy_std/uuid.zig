const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

const hex_digits = "0123456789abcdef";

fn hexVal(c: u8) ?u8 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    return null;
}

fn uuidStr(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return Dynamic.initStr("");
    const s = a[0].value.dict_type.get(Dynamic.initStr("_str")) orelse return Dynamic.initStr("");
    return if (s.value == .str_type) s else Dynamic.initStr("");
}
fn uuidRepr(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return Dynamic.initStr("UUID('')");
    const s = a[0].value.dict_type.get(Dynamic.initStr("_str")) orelse Dynamic.initStr("");
    const str_val = if (s.value == .str_type) s.value.str_type else "";
    return Dynamic.initStr(try std.fmt.allocPrint(alloc, "UUID('{s}')", .{str_val}));
}
fn uuidEq(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return Dynamic.initBool(false);
    const s1 = a[0].value.dict_type.get(Dynamic.initStr("_str")) orelse return Dynamic.initBool(false);
    if (s1.value != .str_type) return Dynamic.initBool(false);
    if (a[1].value == .dict_type) {
        if (a[1].value.dict_type.get(Dynamic.initStr("_str"))) |s2| {
            if (s2.value == .str_type) return Dynamic.initBool(std.mem.eql(u8, s1.value.str_type, s2.value.str_type));
        }
    } else if (a[1].value == .str_type) {
        const h1 = a[0].value.dict_type.get(Dynamic.initStr("hex")) orelse Dynamic.initStr("");
        const h1_str = if (h1.value == .str_type) h1.value.str_type else "";
        return Dynamic.initBool(std.mem.eql(u8, s1.value.str_type, a[1].value.str_type) or std.mem.eql(u8, h1_str, a[1].value.str_type));
    }
    return Dynamic.initBool(false);
}

fn makeUuid(bytes: [16]u8) Dynamic {
    const alloc = std.heap.c_allocator;
    const str_out = alloc.alloc(u8, 36) catch return Dynamic.initNone();
    const hex_out = alloc.alloc(u8, 32) catch {
        alloc.free(str_out);
        return Dynamic.initNone();
    };
    const urn_out = alloc.alloc(u8, 45) catch {
        alloc.free(hex_out);
        alloc.free(str_out);
        return Dynamic.initNone();
    };
    const bytes_out = alloc.alloc(u8, 16) catch {
        alloc.free(urn_out);
        alloc.free(hex_out);
        alloc.free(str_out);
        return Dynamic.initNone();
    };
    @memcpy(bytes_out, &bytes);

    var s_idx: usize = 0;
    var h_idx: usize = 0;
    for (bytes, 0..) |b, i| {
        if (i == 4 or i == 6 or i == 8 or i == 10) {
            str_out[s_idx] = '-';
            s_idx += 1;
        }
        str_out[s_idx] = hex_digits[b >> 4];
        str_out[s_idx + 1] = hex_digits[b & 0x0f];
        s_idx += 2;
        hex_out[h_idx] = hex_digits[b >> 4];
        hex_out[h_idx + 1] = hex_digits[b & 0x0f];
        h_idx += 2;
    }
    @memcpy(urn_out[0..9], "urn:uuid:");
    @memcpy(urn_out[9..45], str_out);

    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("_str"), Dynamic.initStr(str_out));
    d.setSubscript(Dynamic.initStr("hex"), Dynamic.initStr(hex_out));
    d.setSubscript(Dynamic.initStr("bytes"), Dynamic{ .value = .{ .bytes_type = bytes_out } });
    d.setSubscript(Dynamic.initStr("urn"), Dynamic.initStr(urn_out));
    d.setSubscript(Dynamic.initStr("version"), Dynamic.initInt(@intCast(bytes[6] >> 4)));
    d.setSubscript(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = uuidStr } });
    d.setSubscript(Dynamic.initStr("__repr__"), Dynamic{ .value = .{ .func_type_slice = uuidRepr } });
    d.setSubscript(Dynamic.initStr("__eq__"), Dynamic{ .value = .{ .func_type_slice = uuidEq } });
    return d;
}

fn extractBytes(d: Dynamic) [16]u8 {
    var out: [16]u8 = @splat(0);
    if (d.value == .dict_type) {
        if (d.value.dict_type.get(Dynamic.initStr("bytes"))) |b| {
            const sl = if (b.value == .bytes_type) b.value.bytes_type else if (b.value == .str_type) b.value.str_type else "";
            if (sl.len >= 16) { @memcpy(&out, sl[0..16]); return out; }
        }
        if (d.value.dict_type.get(Dynamic.initStr("hex"))) |h| {
            return parseHex(if (h.value == .str_type) h.value.str_type else "");
        }
        if (d.value.dict_type.get(Dynamic.initStr("_str"))) |s| {
            return parseHex(if (s.value == .str_type) s.value.str_type else "");
        }
    } else if (d.value == .bytes_type) {
        if (d.value.bytes_type.len >= 16) { @memcpy(&out, d.value.bytes_type[0..16]); return out; }
    } else if (d.value == .str_type) {
        return parseHex(d.value.str_type);
    }
    return out;
}

fn parseHex(s: []const u8) [16]u8 {
    var out: [16]u8 = @splat(0);
    var byte_idx: usize = 0;
    var hi: ?u8 = null;
    var input = s;
    if (std.mem.startsWith(u8, input, "urn:uuid:")) input = input[9..];
    for (input) |c| {
        if (c == '-' or c == '{' or c == '}') continue;
        if (hexVal(c)) |v| {
            if (hi) |h| {
                if (byte_idx < 16) { out[byte_idx] = (h << 4) | v; byte_idx += 1; }
                hi = null;
            } else {
                hi = v;
            }
        }
    }
    return out;
}

pub fn uuid4() Dynamic {
    var bytes: [16]u8 = undefined;
    @import("secrets.zig").getEntropy(&bytes);
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    return makeUuid(bytes);
}

pub fn uuid1() Dynamic {
    var bytes: [16]u8 = undefined;
    @import("secrets.zig").getEntropy(&bytes);
    bytes[6] = (bytes[6] & 0x0f) | 0x10;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    return makeUuid(bytes);
}

pub fn uuid5(namespace_arg: anytype, name_arg: anytype) Dynamic {
    const ns_bytes = extractBytes(Dynamic.fromAny(namespace_arg));
    const name_d = Dynamic.fromAny(name_arg);
    const name_slice: []const u8 = switch (name_d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
    var hasher = std.crypto.hash.Sha1.init(.{});
    hasher.update(&ns_bytes);
    hasher.update(name_slice);
    var digest: [20]u8 = undefined;
    hasher.final(&digest);
    digest[6] = (digest[6] & 0x0f) | 0x50;
    digest[8] = (digest[8] & 0x3f) | 0x80;
    var out: [16]u8 = undefined;
    @memcpy(&out, digest[0..16]);
    return makeUuid(out);
}

pub fn uuid3(namespace_arg: anytype, name_arg: anytype) Dynamic {
    const ns_bytes = extractBytes(Dynamic.fromAny(namespace_arg));
    const name_d = Dynamic.fromAny(name_arg);
    const name_slice: []const u8 = switch (name_d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
    var hasher = std.crypto.hash.Md5.init(.{});
    hasher.update(&ns_bytes);
    hasher.update(name_slice);
    var digest: [16]u8 = undefined;
    hasher.final(&digest);
    digest[6] = (digest[6] & 0x0f) | 0x30;
    digest[8] = (digest[8] & 0x3f) | 0x80;
    return makeUuid(digest);
}

pub fn UUID(hex_arg: anytype) Dynamic {
    return makeUuid(extractBytes(Dynamic.fromAny(hex_arg)));
}

pub fn get_NAMESPACE_DNS() Dynamic {
    return makeUuid([_]u8{ 0x6b, 0xa7, 0xb8, 0x10, 0x9d, 0xad, 0x11, 0xd1, 0x80, 0xb4, 0x00, 0xc0, 0x4f, 0xd4, 0x30, 0xc8 });
}
pub fn get_NAMESPACE_URL() Dynamic {
    return makeUuid([_]u8{ 0x6b, 0xa7, 0xb8, 0x11, 0x9d, 0xad, 0x11, 0xd1, 0x80, 0xb4, 0x00, 0xc0, 0x4f, 0xd4, 0x30, 0xc8 });
}
pub fn get_NAMESPACE_OID() Dynamic {
    return makeUuid([_]u8{ 0x6b, 0xa7, 0xb8, 0x12, 0x9d, 0xad, 0x11, 0xd1, 0x80, 0xb4, 0x00, 0xc0, 0x4f, 0xd4, 0x30, 0xc8 });
}
pub fn get_NAMESPACE_X500() Dynamic {
    return makeUuid([_]u8{ 0x6b, 0xa7, 0xb8, 0x14, 0x9d, 0xad, 0x11, 0xd1, 0x80, 0xb4, 0x00, 0xc0, 0x4f, 0xd4, 0x30, 0xc8 });
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "uuid4")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return uuid4(); } }.f } };
    if (std.mem.eql(u8, attr, "uuid1")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return uuid1(); } }.f } };
    if (std.mem.eql(u8, attr, "uuid5")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return uuid5(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "uuid3")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return uuid3(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "UUID")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return UUID(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "NAMESPACE_DNS")) return get_NAMESPACE_DNS();
    if (std.mem.eql(u8, attr, "NAMESPACE_URL")) return get_NAMESPACE_URL();
    if (std.mem.eql(u8, attr, "NAMESPACE_OID")) return get_NAMESPACE_OID();
    if (std.mem.eql(u8, attr, "NAMESPACE_X500")) return get_NAMESPACE_X500();
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
