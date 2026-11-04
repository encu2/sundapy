const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

var rng_state: u64 = 0x853c49e6748fea9b;

pub fn seed(val_arg: anytype) void {
    const d = Dynamic.fromAny(val_arg);
    var s: u64 = if (d.value == .i64_type) @bitCast(d.value.i64_type) else 0x853c49e6748fea9b;
    if (s == 0) s = 0x853c49e6748fea9b;
    // SplitMix64 initialization to guarantee strong non-zero state
    s = (s ^ (s >> 30)) *% 0xbf58476d1ce4e5b9;
    s = (s ^ (s >> 27)) *% 0x94d049bb133111eb;
    s = s ^ (s >> 31);
    rng_state = if (s == 0) 0x853c49e6748fea9b else s;
}

fn nextU64() u64 {
    var x = rng_state;
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    rng_state = x;
    return x;
}

pub fn random() f64 {
    const u = nextU64() >> 11;
    return @as(f64, @floatFromInt(u)) / 9007199254740992.0;
}

pub fn uniform(a_arg: anytype, b_arg: anytype) f64 {
    const da = Dynamic.fromAny(a_arg);
    const db = Dynamic.fromAny(b_arg);
    const a: f64 = if (da.value == .float_type) da.value.float_type else @floatFromInt(da.value.i64_type);
    const b: f64 = if (db.value == .float_type) db.value.float_type else @floatFromInt(db.value.i64_type);
    return a + (b - a) * random();
}

pub fn randint(a_arg: anytype, b_arg: anytype) i64 {
    const da = Dynamic.fromAny(a_arg);
    const db = Dynamic.fromAny(b_arg);
    const a = da.value.i64_type;
    const b = db.value.i64_type;
    if (b <= a) return a;
    const diff: u64 = @intCast(b - a + 1);
    return a + @as(i64, @intCast(nextU64() % diff));
}

pub fn randrange(start_arg: anytype, stop_arg: anytype) i64 {
    const d_start = Dynamic.fromAny(start_arg);
    const d_stop = Dynamic.fromAny(stop_arg);
    if (d_stop.isNone()) {
        return randint(Dynamic.initInt(0), Dynamic.initInt(d_start.value.i64_type - 1));
    }
    return randint(d_start, Dynamic.initInt(d_stop.value.i64_type - 1));
}

pub fn randbytes(n_arg: anytype) Dynamic {
    const dn = Dynamic.fromAny(n_arg);
    const count: usize = @intCast(@max(0, dn.toInt()));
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
    const idx = nextU64() % l;
    return seq.getItem(idx);
}

pub fn shuffle(x_arg: anytype) void {
    const x = Dynamic.fromAny(x_arg);
    if (x.value != .list_type) return;
    const items = x.value.list_type.items.items;
    var i = items.len;
    while (i > 1) {
        i -= 1;
        const j = nextU64() % (i + 1);
        const tmp = items[i];
        items[i] = items[j];
        items[j] = tmp;
    }
}

pub fn sample(pop_arg: anytype, k_arg: anytype) Dynamic {
    const pop = Dynamic.fromAny(pop_arg);
    const k_dyn = Dynamic.fromAny(k_arg);
    const n = pop.len();
    const k_val = k_dyn.value.i64_type;
    if (k_val < 0 or @as(usize, @intCast(k_val)) > n) return Dynamic{ .value = .{ .list_type = .{ .items = std.ArrayList(Dynamic).empty } } };
    const k: usize = @intCast(k_val);
    const alloc = std.heap.c_allocator;
    const pool = alloc.alloc(Dynamic, n) catch return Dynamic.initNone();
    defer alloc.free(pool);
    for (0..n) |i| pool[i] = pop.getItem(i);
    var res = std.ArrayList(Dynamic).empty;
    for (0..k) |i| {
        const j = i + (nextU64() % (n - i));
        const tmp = pool[i];
        pool[i] = pool[j];
        pool[j] = tmp;
        res.append(alloc, pool[i]) catch unreachable;
    }
    return Dynamic{ .value = .{ .list_type = .{ .items = res } } };
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "seed")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { seed(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "random")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initFloat(random()); } }.f } };
    if (std.mem.eql(u8, attr, "uniform")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initFloat(uniform(a[0], a[1])); } }.f } };
    if (std.mem.eql(u8, attr, "randint")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(randint(a[0], a[1])); } }.f } };
    if (std.mem.eql(u8, attr, "randrange")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(randrange(a[0], if (a.len > 1) a[1] else Dynamic.initNone())); } }.f } };
    if (std.mem.eql(u8, attr, "randbytes")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return randbytes(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "choice")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return choice(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "shuffle")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { shuffle(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "sample")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return sample(a[0], a[1]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
