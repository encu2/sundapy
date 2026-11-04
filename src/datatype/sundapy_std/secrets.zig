const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;

pub fn getEntropy(buf: []u8) void {
    if (buf.len == 0) return;
    var written: usize = 0;
    while (written < buf.len) {
        const rc = std.os.linux.getrandom(buf.ptr + written, buf.len - written, 0);
        const signed_rc = @as(isize, @bitCast(rc));
        if (signed_rc > 0) {
            written += @intCast(signed_rc);
        } else {
            // Fallback to /dev/urandom
            const fd = std.os.linux.open("/dev/urandom", .{}, 0);
            if (@as(isize, @bitCast(fd)) >= 0) {
                const ifd: i32 = @intCast(fd);
                defer _ = std.os.linux.close(ifd);
                const r = std.os.linux.read(ifd, buf.ptr + written, buf.len - written);
                const signed_r = @as(isize, @bitCast(r));
                if (signed_r > 0) {
                    written += @intCast(signed_r);
                    continue;
                }
            }
            // In worst-case fallback, mix clock nanoseconds
            var ts: std.os.linux.timespec = undefined;
            _ = std.os.linux.clock_gettime(.REALTIME, &ts);
            var seed = @as(u64, @bitCast(@as(i64, ts.sec) * 1000000000 + @as(i64, ts.nsec)));
            for (buf[written..]) |*b| {
                seed ^= (seed << 13);
                seed ^= (seed >> 7);
                seed ^= (seed << 17);
                b.* = @truncate(seed);
            }
            break;
        }
    }
}

fn internal_token_bytes(nbytes_arg: anytype) Dynamic {
    const dyn = Dynamic.fromAny(nbytes_arg);
    const count: usize = if (dyn.value == .i64_type) @intCast(@max(0, dyn.value.i64_type)) else 32;
    const alloc = std.heap.c_allocator;
    const buf = alloc.alloc(u8, count) catch unreachable;
    getEntropy(buf);
    return Dynamic{ .value = .{ .bytes_type = buf } };
}

fn internal_token_hex(nbytes_arg: anytype) Dynamic {
    const dyn = Dynamic.fromAny(nbytes_arg);
    const count: usize = if (dyn.value == .i64_type) @intCast(@max(0, dyn.value.i64_type)) else 32;
    const alloc = std.heap.c_allocator;
    const raw = alloc.alloc(u8, count) catch unreachable;
    defer alloc.free(raw);
    getEntropy(raw);

    const hex_chars = "0123456789abcdef";
    const hex_str = alloc.alloc(u8, count * 2) catch unreachable;
    for (raw, 0..) |byte, i| {
        hex_str[i * 2] = hex_chars[byte >> 4];
        hex_str[i * 2 + 1] = hex_chars[byte & 0x0f];
    }
    return Dynamic.initStr(hex_str);
}

fn internal_token_urlsafe(nbytes_arg: anytype) Dynamic {
    const dyn = Dynamic.fromAny(nbytes_arg);
    const count: usize = if (dyn.value == .i64_type) @intCast(@max(0, dyn.value.i64_type)) else 32;
    const alloc = std.heap.c_allocator;
    const raw = alloc.alloc(u8, count) catch unreachable;
    defer alloc.free(raw);
    getEntropy(raw);

    const b64_table = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    const out_len = (count * 4 + 2) / 3;
    const out = alloc.alloc(u8, out_len) catch unreachable;

    var in_idx: usize = 0;
    var out_idx: usize = 0;
    while (in_idx + 3 <= count) : (in_idx += 3) {
        const v = (@as(u32, raw[in_idx]) << 16) | (@as(u32, raw[in_idx + 1]) << 8) | @as(u32, raw[in_idx + 2]);
        out[out_idx] = b64_table[(v >> 18) & 0x3f];
        out[out_idx + 1] = b64_table[(v >> 12) & 0x3f];
        out[out_idx + 2] = b64_table[(v >> 6) & 0x3f];
        out[out_idx + 3] = b64_table[v & 0x3f];
        out_idx += 4;
    }
    const rem = count - in_idx;
    if (rem == 1) {
        const v = @as(u32, raw[in_idx]) << 16;
        out[out_idx] = b64_table[(v >> 18) & 0x3f];
        out[out_idx + 1] = b64_table[(v >> 12) & 0x3f];
        out_idx += 2;
    } else if (rem == 2) {
        const v = (@as(u32, raw[in_idx]) << 16) | (@as(u32, raw[in_idx + 1]) << 8);
        out[out_idx] = b64_table[(v >> 18) & 0x3f];
        out[out_idx + 1] = b64_table[(v >> 12) & 0x3f];
        out[out_idx + 2] = b64_table[(v >> 6) & 0x3f];
        out_idx += 3;
    }

    return Dynamic.initStr(out[0..out_idx]);
}

pub fn randbelow(n_arg: anytype) anyerror!Dynamic {
    const dyn = Dynamic.fromAny(n_arg);
    if (dyn.value != .i64_type) return error.TypeError;
    const n = dyn.value.i64_type;
    if (n <= 0) return error.ValueError;

    const un = @as(u64, @intCast(n));
    // Rejection sampling for uniform distribution without modulo bias
    const threshold = (0 -% un) % un;
    while (true) {
        var raw_bytes: [8]u8 = undefined;
        getEntropy(&raw_bytes);
        const r = std.mem.readInt(u64, &raw_bytes, .little);
        if (r >= threshold) {
            return Dynamic.initInt(@intCast(r % un));
        }
    }
}

pub fn choice(seq_arg: anytype) anyerror!Dynamic {
    const seq = Dynamic.fromAny(seq_arg);
    const l = seq.len();
    if (l == 0) return error.IndexError;
    const idx_dyn = try randbelow(Dynamic.initInt(@intCast(l)));
    const idx: usize = @intCast(idx_dyn.value.i64_type);
    return seq.getItem(idx);
}

pub fn randbits(k_arg: anytype) anyerror!Dynamic {
    const dyn = Dynamic.fromAny(k_arg);
    if (dyn.value != .i64_type) return error.TypeError;
    const k = dyn.value.i64_type;
    if (k < 0) return error.ValueError;
    if (k == 0) return Dynamic.initInt(0);
    if (k > 64) return error.ValueError; // Standard 64-bit clamp in native mode

    var raw_bytes: [8]u8 = undefined;
    getEntropy(&raw_bytes);
    var v = std.mem.readInt(u64, &raw_bytes, .little);
    if (k < 64) {
        const mask = (@as(u64, 1) << @intCast(k)) - 1;
        v &= mask;
    }
    return Dynamic.initInt(@bitCast(v));
}

pub fn compare_digest(a: anytype, b: anytype) bool {
    const hmac = @import("hmac.zig");
    return hmac.compare_digest(a, b);
}

fn dyn_token_bytes(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    const a = if (args.len > 0) args[0] else Dynamic.initNone();
    return internal_token_bytes(a);
}

fn dyn_token_hex(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    const a = if (args.len > 0) args[0] else Dynamic.initNone();
    return internal_token_hex(a);
}

fn dyn_token_urlsafe(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    const a = if (args.len > 0) args[0] else Dynamic.initNone();
    return internal_token_urlsafe(a);
}

fn dyn_randbelow(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    return randbelow(args[0]);
}

fn dyn_choice(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    return choice(args[0]);
}

fn dyn_randbits(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    return randbits(args[0]);
}

fn dyn_compare_digest(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len < 2) return error.TypeError;
    return Dynamic.initBool(compare_digest(args[0], args[1]));
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "token_bytes")) return Dynamic{ .value = .{ .func_type_slice = dyn_token_bytes } };
    if (std.mem.eql(u8, attr, "token_hex")) return Dynamic{ .value = .{ .func_type_slice = dyn_token_hex } };
    if (std.mem.eql(u8, attr, "token_urlsafe")) return Dynamic{ .value = .{ .func_type_slice = dyn_token_urlsafe } };
    if (std.mem.eql(u8, attr, "randbelow")) return Dynamic{ .value = .{ .func_type_slice = dyn_randbelow } };
    if (std.mem.eql(u8, attr, "choice")) return Dynamic{ .value = .{ .func_type_slice = dyn_choice } };
    if (std.mem.eql(u8, attr, "randbits")) return Dynamic{ .value = .{ .func_type_slice = dyn_randbits } };
    if (std.mem.eql(u8, attr, "compare_digest")) return Dynamic{ .value = .{ .func_type_slice = dyn_compare_digest } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
