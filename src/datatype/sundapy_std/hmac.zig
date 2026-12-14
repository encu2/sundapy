const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const hashlib = @import("hashlib.zig");

const DigestSlice = struct {
    slice: []const u8,
    is_bytes: bool,
};

fn extractDigestSlice(d: Dynamic) ?DigestSlice {
    return switch (d.value) {
        .str_type => |s| .{ .slice = s, .is_bytes = false },
        .bytes_type => |b| .{ .slice = b, .is_bytes = true },
        .bytearray_type => |ba| .{ .slice = ba.list.items, .is_bytes = true },
        else => null,
    };
}

fn extractSlice(d: Dynamic) []const u8 {
    return if (extractDigestSlice(d)) |ds| ds.slice else "";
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
        const b_size: usize = @min(@as(usize, @intCast(proto.block_size)), 128);
        var k_buf: [128]u8 = @splat(0);
        defer std.crypto.secureZero(u8, &k_buf);

        if (key_bytes.len > b_size) {
            var kh = hashlib.Hash.initAlgo(kind);
            kh.update(Dynamic{ .value = .{ .bytes_type = key_bytes } });
            const d_dyn = kh.digest() catch Dynamic{ .value = .{ .bytes_type = "" } };
            const d = d_dyn.value.bytes_type;
            if (d.len > 0) {
                defer {
                    std.crypto.secureZero(u8, @constCast(d));
                    @import("datatype/arena.zig").alloc.free(d);
                }
                @memcpy(k_buf[0..@min(d.len, k_buf.len)], d[0..@min(d.len, k_buf.len)]);
            }
        } else {
            @memcpy(k_buf[0..key_bytes.len], key_bytes);
        }

        var ipad: [128]u8 = @splat(0);
        var opad: [128]u8 = @splat(0);
        defer std.crypto.secureZero(u8, &ipad);
        defer std.crypto.secureZero(u8, &opad);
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

    pub fn digest(self: *const HMAC) anyerror!Dynamic {
        var in_copy = self.inner;
        const inner_digest = try in_copy.digest();
        defer {
            const b = @constCast(inner_digest.value.bytes_type);
            std.crypto.secureZero(u8, b);
            @import("datatype/arena.zig").alloc.free(b);
        }
        var out_copy = self.outer;
        out_copy.update(inner_digest);
        return out_copy.digest();
    }

    pub fn hexdigest(self: *const HMAC) anyerror!Dynamic {
        const d = try self.digest();
        const alloc = @import("datatype/arena.zig").alloc;
        defer alloc.free(d.value.bytes_type);
        return Dynamic.initStr(try toHex(d.value.bytes_type, alloc));
    }

    pub fn copy(self: *const HMAC) HMAC {
        return self.*;
    }
};

pub fn new(key: anytype, msg: anytype, digestmod: anytype) anyerror!HMAC {
    const k_info = extractDigestSlice(Dynamic.fromAny(key)) orelse return error.TypeError;
    const dmod_dyn = Dynamic.fromAny(digestmod);
    const dmod_str = if (dmod_dyn.isNone()) "sha256" else extractSlice(dmod_dyn);
    var h = HMAC.initHmac(k_info.slice, if (dmod_str.len == 0) "sha256" else dmod_str);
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
    const a_info = extractDigestSlice(Dynamic.fromAny(a)) orelse return false;
    const b_info = extractDigestSlice(Dynamic.fromAny(b)) orelse return false;
    if (a_info.is_bytes != b_info.is_bytes) return false;
    const a_slice = a_info.slice;
    const b_slice = b_info.slice;
    if (a_slice.len != b_slice.len) return false;
    const pa: [*]const volatile u8 = a_slice.ptr;
    const pb: [*]const volatile u8 = b_slice.ptr;
    var diff: u8 = 0;
    for (0..a_slice.len) |i| {
        diff |= pa[i] ^ pb[i];
    }
    std.mem.doNotOptimizeAway(&diff);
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
