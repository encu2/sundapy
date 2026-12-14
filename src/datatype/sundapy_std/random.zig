const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

const sync = @import("datatype/dynamic/sync.zig");
var rng_mtx: sync.Mutex = .{};
var rng_state: u64 = 0;
var rng_seeded: bool = false;

fn splitMix64(s_in: u64) u64 {
    var s = if (s_in == 0) @as(u64, 0x853c49e6748fea9b) else s_in;
    s = (s ^ (s >> 30)) *% 0xbf58476d1ce4e5b9;
    s = (s ^ (s >> 27)) *% 0x94d049bb133111eb;
    s = s ^ (s >> 31);
    return if (s == 0) @as(u64, 0x853c49e6748fea9b) else s;
}

fn ensureSeededLocked() void {
    if (rng_seeded) return;
    var raw: [8]u8 = undefined;
    @import("secrets.zig").getEntropy(&raw);
    const ent = std.mem.readInt(u64, &raw, .little);
    rng_state = if (ent == 0) 0x853c49e6748fea9b else ent;
    rng_seeded = true;
}

pub fn seed(val_arg: anytype) void {
    const d = Dynamic.fromAny(val_arg);
    rng_mtx.lock();
    defer rng_mtx.unlock();
    if (d.value == .none_type) {
        rng_seeded = false;
        ensureSeededLocked();
        return;
    }
    const raw_s: u64 = switch (d.value) {
        .i64_type => |v| @bitCast(v),
        .bool_type => |b| if (b) 1 else 0,
        .float_type => |f| @bitCast(f),
        .str_type => |st| std.hash.Wyhash.hash(0, st),
        .bytes_type => |by| std.hash.Wyhash.hash(0, by),
        else => 0x853c49e6748fea9b,
    };
    rng_state = splitMix64(raw_s);
    rng_seeded = true;
}

fn nextU64() u64 {
    rng_mtx.lock();
    defer rng_mtx.unlock();
    ensureSeededLocked();
    var x = rng_state;
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    rng_state = x;
    return x;
}

fn nextBoundedU64(bound: u64) u64 {
    if (bound <= 1) return 0;
    const threshold = (0 -% bound) % bound;
    while (true) {
        const r = nextU64();
        if (r >= threshold) return r % bound;
    }
}

pub fn random() f64 {
    const u = nextU64() >> 11;
    return @as(f64, @floatFromInt(u)) / 9007199254740992.0;
}

pub fn uniform(a_arg: anytype, b_arg: anytype) f64 {
    const a = Dynamic.fromAny(a_arg).toFloat();
    const b = Dynamic.fromAny(b_arg).toFloat();
    return a + (b - a) * random();
}

pub fn randint(a_arg: anytype, b_arg: anytype) i64 {
    const a = Dynamic.fromAny(a_arg).toInt();
    const b = Dynamic.fromAny(b_arg).toInt();
    if (b <= a) return a;
    if (a == std.math.minInt(i64) and b == std.math.maxInt(i64)) {
        return @bitCast(nextU64());
    }
    const span: u64 = @intCast(@as(i128, b) - @as(i128, a) + 1);
    return @intCast(@as(i128, a) + @as(i128, nextBoundedU64(span)));
}

pub fn randrange(start_arg: anytype, stop_arg: anytype) i64 {
    const start = Dynamic.fromAny(start_arg).toInt();
    const d_stop = Dynamic.fromAny(stop_arg);
    if (d_stop.isNone()) {
        if (start <= 0) return 0;
        const stop_m1: i64 = @intCast(@as(i128, start) - 1);
        return randint(Dynamic.initInt(0), Dynamic.initInt(stop_m1));
    }
    const stop = d_stop.toInt();
    if (stop <= start) return start;
    const stop_m1: i64 = @intCast(@as(i128, stop) - 1);
    return randint(Dynamic.initInt(start), Dynamic.initInt(stop_m1));
}

pub fn randbytes(n_arg: anytype) Dynamic {
    const dn = Dynamic.fromAny(n_arg);
    const n_val = dn.toInt();
    if (n_val <= 0) return Dynamic{ .value = .{ .bytes_type = "" } };
    const count = std.math.cast(usize, n_val) orelse return Dynamic{ .value = .{ .bytes_type = "" } };
    const alloc = std.heap.c_allocator;
    const buf = alloc.alloc(u8, count) catch return Dynamic{ .value = .{ .bytes_type = "" } };
    var i: usize = 0;
    while (i < count) {
        const u = nextU64();
        const rem = @min(8, count - i);
        const bytes: [8]u8 = @bitCast(u);
        @memcpy(buf[i .. i + rem], bytes[0..rem]);
        i += rem;
    }
    return Dynamic{ .value = .{ .bytes_type = buf } };
}

pub fn choice(seq_arg: anytype) Dynamic {
    const seq = Dynamic.fromAny(seq_arg);
    const l = seq.len();
    if (l == 0) return Dynamic.initNone();
    const idx = nextBoundedU64(@intCast(l));
    return seq.getItem(@intCast(idx));
}

pub fn shuffle(x_arg: anytype) void {
    const x = Dynamic.fromAny(x_arg);
    if (x.value != .list_type) return;
    const items = x.value.list_type.items.items;
    var i = items.len;
    while (i > 1) {
        i -= 1;
        const j: usize = @intCast(nextBoundedU64(@intCast(i + 1)));
        const tmp = items[i];
        items[i] = items[j];
        items[j] = tmp;
    }
}

pub fn sample(pop_arg: anytype, k_arg: anytype) Dynamic {
    const pop = Dynamic.fromAny(pop_arg);
    const k_val = Dynamic.fromAny(k_arg).toInt();
    const n = pop.len();
    if (k_val < 0) return Dynamic.initList(std.ArrayList(Dynamic).empty);
    const k = std.math.cast(usize, k_val) orelse return Dynamic.initList(std.ArrayList(Dynamic).empty);
    if (k > n) return Dynamic.initList(std.ArrayList(Dynamic).empty);
    const alloc = std.heap.c_allocator;
    const pool = alloc.alloc(Dynamic, n) catch return Dynamic.initNone();
    defer alloc.free(pool);
    for (0..n) |i| pool[i] = pop.getItem(i);
    var res = std.ArrayList(Dynamic).empty;
    for (0..k) |i| {
        const j: usize = i + @as(usize, @intCast(nextBoundedU64(@intCast(n - i))));
        const tmp = pool[i];
        pool[i] = pool[j];
        pool[j] = tmp;
        res.append(alloc, pool[i]) catch {
            res.deinit(alloc);
            return Dynamic.initNone();
        };
    }
    return Dynamic.initList(res);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "seed")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { seed(if (a.len > 0) a[0] else Dynamic.initNone()); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "random")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initFloat(random()); } }.f } };
    if (std.mem.eql(u8, attr, "uniform")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return Dynamic.initFloat(uniform(a[0], a[1])); } }.f } };
    if (std.mem.eql(u8, attr, "randint")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return Dynamic.initInt(randint(a[0], a[1])); } }.f } };
    if (std.mem.eql(u8, attr, "randrange")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return Dynamic.initInt(randrange(a[0], if (a.len > 1) a[1] else Dynamic.initNone())); } }.f } };
    if (std.mem.eql(u8, attr, "randbytes")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return randbytes(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "choice")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return choice(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "shuffle")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; shuffle(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "sample")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return sample(a[0], a[1]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
