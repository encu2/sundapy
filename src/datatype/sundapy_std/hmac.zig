const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const hashlib = @import("hashlib.zig");

fn extractSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

fn toHex(out: []const u8, alloc: std.mem.Allocator) ![]const u8 {
    const hex_chars = "0123456789abcdef";
    const hex_buf = try alloc.alloc(u8, out.len * 2);
    for (out, 0..) |byte, i| {
        hex_buf[i * 2] = hex_chars[byte >> 4];
        hex_buf[i * 2 + 1] = hex_chars[byte & 0x0f];
    }
    return hex_buf;
}

pub const HMAC = struct {
    inner: hashlib.Hash,
    outer: hashlib.Hash,
    digest_size: i64,
    block_size: i64,
    name: []const u8,

    pub fn initHmac(key_bytes: []const u8, digestmod: []const u8) HMAC {
        var kind: hashlib.AlgoKind = .sha256;
        if (std.ascii.eqlIgnoreCase(digestmod, "sha512")) {
            kind = .sha512;
        } else if (std.ascii.eqlIgnoreCase(digestmod, "md5")) {
            kind = .md5;
        } else if (std.ascii.eqlIgnoreCase(digestmod, "sha1")) {
            kind = .sha1;
        } else if (std.ascii.eqlIgnoreCase(digestmod, "blake2b")) {
            kind = .blake2b;
        }

        const proto = hashlib.Hash.initAlgo(kind);
        const b_size: usize = @intCast(proto.block_size);

        var k_buf: [128]u8 = [_]u8{0} ** 128;
        if (key_bytes.len > b_size) {
            var kh = hashlib.Hash.initAlgo(kind);
            kh.update(Dynamic{ .value = .{ .bytes_type = key_bytes } });
            const d = kh.digest().value.bytes_type;
            @memcpy(k_buf[0..d.len], d);
        } else {
            @memcpy(k_buf[0..key_bytes.len], key_bytes);
        }

        var ipad: [128]u8 = undefined;
        var opad: [128]u8 = undefined;
        for (0..b_size) |i| {
            ipad[i] = k_buf[i] ^ 0x36;
            opad[i] = k_buf[i] ^ 0x5c;
        }

        var inner_hasher = hashlib.Hash.initAlgo(kind);
        inner_hasher.update(Dynamic{ .value = .{ .bytes_type = ipad[0..b_size] } });

        var outer_hasher = hashlib.Hash.initAlgo(kind);
        outer_hasher.update(Dynamic{ .value = .{ .bytes_type = opad[0..b_size] } });

        return .{
            .inner = inner_hasher,
            .outer = outer_hasher,
            .digest_size = proto.digest_size,
            .block_size = proto.block_size,
            .name = proto.name,
        };
    }

    pub fn update(self: *HMAC, msg: anytype) void {
        self.inner.update(msg);
    }

    pub fn digest(self: *const HMAC) Dynamic {
        var in_copy = self.inner;
        const inner_digest = in_copy.digest();
        var out_copy = self.outer;
        out_copy.update(inner_digest);
        return out_copy.digest();
    }

    pub fn hexdigest(self: *const HMAC) Dynamic {
        const d = self.digest();
        const alloc = std.heap.c_allocator;
        const hex_str = toHex(d.value.bytes_type, alloc) catch unreachable;
        return Dynamic.initStr(hex_str);
    }

    pub fn copy(self: *const HMAC) HMAC {
        return self.*;
    }
};

pub fn new(key: anytype, msg: anytype, digestmod: anytype) anyerror!HMAC {
    const k_slice = extractSlice(Dynamic.fromAny(key));
    const dmod_dyn = Dynamic.fromAny(digestmod);
    const dmod_str = if (dmod_dyn.isNone()) "sha256" else extractSlice(dmod_dyn);
    var h = HMAC.initHmac(k_slice, if (dmod_str.len == 0) "sha256" else dmod_str);
    const msg_dyn = Dynamic.fromAny(msg);
    if (!msg_dyn.isNone()) {
        h.update(msg_dyn);
    }
    return h;
}

pub fn digest(key: anytype, msg: anytype, digestmod: anytype) anyerror!Dynamic {
    var h = try new(key, msg, digestmod);
    return h.digest();
}

pub fn compare_digest(a: anytype, b: anytype) bool {
    const a_slice = extractSlice(Dynamic.fromAny(a));
    const b_slice = extractSlice(Dynamic.fromAny(b));
    if (a_slice.len != b_slice.len) return false;
    var diff: u8 = 0;
    for (a_slice, 0..) |byte, i| {
        diff |= byte ^ b_slice[i];
    }
    return diff == 0;
}

fn dyn_new(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    const msg_arg = if (args.len > 1) args[1] else Dynamic.initNone();
    const mod_arg = if (args.len > 2) args[2] else Dynamic.initNone();
    return Dynamic.fromAny(try new(args[0], msg_arg, mod_arg));
}

fn dyn_digest(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len < 2) return error.TypeError;
    const mod_arg = if (args.len > 2) args[2] else Dynamic.initNone();
    return try digest(args[0], args[1], mod_arg);
}

fn dyn_compare_digest(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len < 2) return error.TypeError;
    return Dynamic.initBool(compare_digest(args[0], args[1]));
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "new") or std.mem.eql(u8, attr, "HMAC")) return Dynamic{ .value = .{ .func_type_slice = dyn_new } };
    if (std.mem.eql(u8, attr, "digest")) return Dynamic{ .value = .{ .func_type_slice = dyn_digest } };
    if (std.mem.eql(u8, attr, "compare_digest")) return Dynamic{ .value = .{ .func_type_slice = dyn_compare_digest } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
