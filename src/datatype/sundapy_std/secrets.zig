const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;

pub fn tryGetEntropy(buf: []u8) anyerror!void {
    if (buf.len == 0) return;
    var written: usize = 0;
    while (written < buf.len) {
        const rc = std.os.linux.getrandom(buf.ptr + written, buf.len - written, 0);
        const err = std.os.linux.errno(rc);
        if (err == .SUCCESS) {
            if (rc == 0) break;
            written += rc;
            continue;
        }
        if (err == .INTR or err == .AGAIN) continue;
        break;
    }
    if (written == buf.len) return;

    const fd: i32 = blk: {
        while (true) {
            const rc = std.os.linux.open("/dev/urandom", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
            const err = std.os.linux.errno(rc);
            if (err == .INTR) continue;
            if (err == .SUCCESS) break :blk @intCast(rc);
            return error.OSError;
        }
    };
    defer _ = std.os.linux.close(fd);

    while (written < buf.len) {
        const rc = std.os.linux.read(fd, buf.ptr + written, buf.len - written);
        const err = std.os.linux.errno(rc);
        if (err == .SUCCESS) {
            if (rc == 0) return error.OSError;
            written += rc;
            continue;
        }
        if (err == .INTR or err == .AGAIN) continue;
        return error.OSError;
    }
}

pub fn getEntropy(buf: []u8) void {
    tryGetEntropy(buf) catch {
        var ts: std.os.linux.timespec = .{ .sec = 0, .nsec = 0 };
        _ = std.os.linux.clock_gettime(.MONOTONIC, &ts);
        var state: u64 = @as(u64, @bitCast(@as(i64, @intCast(ts.sec)))) ^
            (@as(u64, @bitCast(@as(i64, @intCast(ts.nsec)))) << 17) ^
            @intFromPtr(buf.ptr);
        for (buf) |*b| {
            state = state *% 6364136223846793005 +% 1442695040888963407;
            b.* = @truncate(state >> 33);
        }
    };
}

fn parseTokenCount(nbytes_arg: anytype) !usize {
    const dyn = Dynamic.fromAny(nbytes_arg);
    if (dyn.value == .none_type) return 32;
    if (dyn.value != .i64_type) return error.TypeError;
    const n = dyn.value.i64_type;
    if (n < 0) return error.ValueError;
    return std.math.cast(usize, n) orelse error.OverflowError;
}

fn internal_token_bytes(nbytes_arg: anytype) !Dynamic {
    const count = try parseTokenCount(nbytes_arg);
    const alloc = std.heap.c_allocator;
    const buf = try alloc.alloc(u8, count);
    errdefer alloc.free(buf);
    getEntropy(buf);
    return Dynamic{ .value = .{ .bytes_type = buf } };
}

fn internal_token_hex(nbytes_arg: anytype) !Dynamic {
    const count = try parseTokenCount(nbytes_arg);
    const hex_len = std.math.mul(usize, count, 2) catch return error.OverflowError;
    const alloc = std.heap.c_allocator;
    const raw = try alloc.alloc(u8, count);
    defer {
        std.crypto.secureZero(u8, raw);
        alloc.free(raw);
    }
    getEntropy(raw);

    const hex_chars = "0123456789abcdef";
    const hex_str = try alloc.alloc(u8, hex_len);
    for (raw, 0..) |byte, i| {
        hex_str[i * 2] = hex_chars[byte >> 4];
        hex_str[i * 2 + 1] = hex_chars[byte & 0x0f];
    }
    return Dynamic.initStr(hex_str);
}

fn internal_token_urlsafe(nbytes_arg: anytype) !Dynamic {
    const count = try parseTokenCount(nbytes_arg);
    const rem_mod = count % 3;
    const rem_out: usize = if (rem_mod == 0) 0 else rem_mod + 1;
    const groups_out = std.math.mul(usize, count / 3, 4) catch return error.OverflowError;
    const out_len = std.math.add(usize, groups_out, rem_out) catch return error.OverflowError;

    const alloc = std.heap.c_allocator;
    const raw = try alloc.alloc(u8, count);
    defer {
        std.crypto.secureZero(u8, raw);
        alloc.free(raw);
    }
    getEntropy(raw);

    const b64_table = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    const out = try alloc.alloc(u8, out_len);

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
    var raw_bytes: [8]u8 = undefined;
    defer std.crypto.secureZero(u8, &raw_bytes);
    while (true) {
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
    defer std.crypto.secureZero(u8, &raw_bytes);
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
    return try internal_token_bytes(a);
}

fn dyn_token_hex(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    const a = if (args.len > 0) args[0] else Dynamic.initNone();
    return try internal_token_hex(a);
}

fn dyn_token_urlsafe(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    const a = if (args.len > 0) args[0] else Dynamic.initNone();
    return try internal_token_urlsafe(a);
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
