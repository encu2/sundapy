const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;

pub const AlgoKind = enum {
    sha256,
    sha512,
    md5,
    sha1,
    blake2b,
};

const HasherState = union(AlgoKind) {
    sha256: std.crypto.hash.sha2.Sha256,
    sha512: std.crypto.hash.sha2.Sha512,
    md5: std.crypto.hash.Md5,
    sha1: std.crypto.hash.Sha1,
    blake2b: std.crypto.hash.blake2.Blake2b512,
};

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

pub const Hash = struct {
    kind: AlgoKind,
    state: HasherState,
    name: []const u8,
    digest_size: i64,
    block_size: i64,

    pub fn initAlgo(kind: AlgoKind) Hash {
        return switch (kind) {
            .sha256 => .{
                .kind = .sha256,
                .state = .{ .sha256 = std.crypto.hash.sha2.Sha256.init(.{}) },
                .name = "sha256",
                .digest_size = 32,
                .block_size = 64,
            },
            .sha512 => .{
                .kind = .sha512,
                .state = .{ .sha512 = std.crypto.hash.sha2.Sha512.init(.{}) },
                .name = "sha512",
                .digest_size = 64,
                .block_size = 128,
            },
            .md5 => .{
                .kind = .md5,
                .state = .{ .md5 = std.crypto.hash.Md5.init(.{}) },
                .name = "md5",
                .digest_size = 16,
                .block_size = 64,
            },
            .sha1 => .{
                .kind = .sha1,
                .state = .{ .sha1 = std.crypto.hash.Sha1.init(.{}) },
                .name = "sha1",
                .digest_size = 20,
                .block_size = 64,
            },
            .blake2b => .{
                .kind = .blake2b,
                .state = .{ .blake2b = std.crypto.hash.blake2.Blake2b512.init(.{}) },
                .name = "blake2b",
                .digest_size = 64,
                .block_size = 128,
            },
        };
    }

    pub fn update(self: *Hash, data: anytype) void {
        const slice = extractSlice(Dynamic.fromAny(data));
        switch (self.state) {
            .sha256 => |*h| h.update(slice),
            .sha512 => |*h| h.update(slice),
            .md5 => |*h| h.update(slice),
            .sha1 => |*h| h.update(slice),
            .blake2b => |*h| h.update(slice),
        }
    }

    pub fn digest(self: *const Hash) Dynamic {
        const alloc = std.heap.c_allocator;
        var state_copy = self.state;
        switch (state_copy) {
            .sha256 => |*h| {
                var out: [32]u8 = undefined;
                h.final(&out);
                return Dynamic{ .value = .{ .bytes_type = alloc.dupe(u8, &out) catch unreachable } };
            },
            .sha512 => |*h| {
                var out: [64]u8 = undefined;
                h.final(&out);
                return Dynamic{ .value = .{ .bytes_type = alloc.dupe(u8, &out) catch unreachable } };
            },
            .md5 => |*h| {
                var out: [16]u8 = undefined;
                h.final(&out);
                return Dynamic{ .value = .{ .bytes_type = alloc.dupe(u8, &out) catch unreachable } };
            },
            .sha1 => |*h| {
                var out: [20]u8 = undefined;
                h.final(&out);
                return Dynamic{ .value = .{ .bytes_type = alloc.dupe(u8, &out) catch unreachable } };
            },
            .blake2b => |*h| {
                var out: [64]u8 = undefined;
                h.final(&out);
                return Dynamic{ .value = .{ .bytes_type = alloc.dupe(u8, &out) catch unreachable } };
            },
        }
    }

    pub fn hexdigest(self: *const Hash) Dynamic {
        const alloc = std.heap.c_allocator;
        var state_copy = self.state;
        switch (state_copy) {
            .sha256 => |*h| {
                var out: [32]u8 = undefined;
                h.final(&out);
                const hex_str = toHex(&out, alloc) catch unreachable;
                return Dynamic.initStr(hex_str);
            },
            .sha512 => |*h| {
                var out: [64]u8 = undefined;
                h.final(&out);
                const hex_str = toHex(&out, alloc) catch unreachable;
                return Dynamic.initStr(hex_str);
            },
            .md5 => |*h| {
                var out: [16]u8 = undefined;
                h.final(&out);
                const hex_str = toHex(&out, alloc) catch unreachable;
                return Dynamic.initStr(hex_str);
            },
            .sha1 => |*h| {
                var out: [20]u8 = undefined;
                h.final(&out);
                const hex_str = toHex(&out, alloc) catch unreachable;
                return Dynamic.initStr(hex_str);
            },
            .blake2b => |*h| {
                var out: [64]u8 = undefined;
                h.final(&out);
                const hex_str = toHex(&out, alloc) catch unreachable;
                return Dynamic.initStr(hex_str);
            },
        }
    }

    pub fn copy(self: *Hash) Hash {
        return self.*;
    }
};

fn makeHasher(kind: AlgoKind, data_dyn: Dynamic) Hash {
    var h = Hash.initAlgo(kind);
    if (!data_dyn.isNone()) {
        h.update(data_dyn);
    }
    return h;
}

pub fn sha256(data: anytype) anyerror!Hash {
    return makeHasher(.sha256, Dynamic.fromAny(data));
}

pub fn sha512(data: anytype) anyerror!Hash {
    return makeHasher(.sha512, Dynamic.fromAny(data));
}

pub fn md5(data: anytype) anyerror!Hash {
    return makeHasher(.md5, Dynamic.fromAny(data));
}

pub fn sha1(data: anytype) anyerror!Hash {
    return makeHasher(.sha1, Dynamic.fromAny(data));
}

pub fn blake2b(data: anytype) anyerror!Hash {
    return makeHasher(.blake2b, Dynamic.fromAny(data));
}

pub fn new(name_arg: anytype, data_arg: anytype) anyerror!Hash {
    const name_dyn = Dynamic.fromAny(name_arg);
    const data_dyn = Dynamic.fromAny(data_arg);
    const n = extractSlice(name_dyn);

    if (std.ascii.eqlIgnoreCase(n, "sha256")) {
        return makeHasher(.sha256, data_dyn);
    } else if (std.ascii.eqlIgnoreCase(n, "sha512")) {
        return makeHasher(.sha512, data_dyn);
    } else if (std.ascii.eqlIgnoreCase(n, "md5")) {
        return makeHasher(.md5, data_dyn);
    } else if (std.ascii.eqlIgnoreCase(n, "sha1")) {
        return makeHasher(.sha1, data_dyn);
    } else if (std.ascii.eqlIgnoreCase(n, "blake2b")) {
        return makeHasher(.blake2b, data_dyn);
    }
    return error.ValueError;
}

fn dyn_sha256(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    const d = if (args.len > 0) args[0] else Dynamic.initNone();
    return Dynamic.fromAny(try sha256(d));
}

fn dyn_sha512(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    const d = if (args.len > 0) args[0] else Dynamic.initNone();
    return Dynamic.fromAny(try sha512(d));
}

fn dyn_md5(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    const d = if (args.len > 0) args[0] else Dynamic.initNone();
    return Dynamic.fromAny(try md5(d));
}

fn dyn_sha1(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    const d = if (args.len > 0) args[0] else Dynamic.initNone();
    return Dynamic.fromAny(try sha1(d));
}

fn dyn_blake2b(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    const d = if (args.len > 0) args[0] else Dynamic.initNone();
    return Dynamic.fromAny(try blake2b(d));
}

fn dyn_new(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    const data_arg = if (args.len > 1) args[1] else Dynamic.initNone();
    return Dynamic.fromAny(try new(args[0], data_arg));
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "sha256")) return Dynamic{ .value = .{ .func_type_slice = dyn_sha256 } };
    if (std.mem.eql(u8, attr, "sha512")) return Dynamic{ .value = .{ .func_type_slice = dyn_sha512 } };
    if (std.mem.eql(u8, attr, "md5")) return Dynamic{ .value = .{ .func_type_slice = dyn_md5 } };
    if (std.mem.eql(u8, attr, "sha1")) return Dynamic{ .value = .{ .func_type_slice = dyn_sha1 } };
    if (std.mem.eql(u8, attr, "blake2b")) return Dynamic{ .value = .{ .func_type_slice = dyn_blake2b } };
    if (std.mem.eql(u8, attr, "new")) return Dynamic{ .value = .{ .func_type_slice = dyn_new } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
