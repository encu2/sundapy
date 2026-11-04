const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

const Params = struct {
    a: Dynamic,
    x: Dynamic,
    lo: usize,
    hi: usize,
    key: Dynamic,
};

fn parseParams(args: []const Dynamic, kw: ?Dynamic) !Params {
    if (args.len < 2) return error.TypeError;
    const a = args[0];
    const x = args[1];
    const a_len = a.len();
    var lo_dyn: ?Dynamic = if (args.len > 2 and !args[2].isNone()) args[2] else null;
    var hi_dyn: ?Dynamic = if (args.len > 3 and !args[3].isNone()) args[3] else null;
    var key_dyn: Dynamic = if (args.len > 4) args[4] else Dynamic.initNone();

    if (kw) |k| if (k.value == .dict_type) {
        const dt = k.value.dict_type;
        if (lo_dyn == null) if (dt.get(Dynamic.initStr("lo"))) |v| if (!v.isNone()) { lo_dyn = v; };
        if (hi_dyn == null) if (dt.get(Dynamic.initStr("hi"))) |v| if (!v.isNone()) { hi_dyn = v; };
        if (key_dyn.isNone()) if (dt.get(Dynamic.initStr("key"))) |v| { key_dyn = v; };
    };

    const lo_i = if (lo_dyn) |v| v.toInt() else 0;
    if (lo_i < 0) return error.ValueError;
    if (hi_dyn) |v| if (v.toInt() < 0) return error.ValueError;
    const lo: usize = @min(@as(usize, @intCast(lo_i)), a_len);
    const hi: usize = if (hi_dyn) |v| @min(@as(usize, @intCast(v.toInt())), a_len) else a_len;
    return .{ .a = a, .x = x, .lo = lo, .hi = hi, .key = key_dyn };
}

fn evalKey(alloc: std.mem.Allocator, key_fn: Dynamic, item: Dynamic) !Dynamic {
    if (key_fn.isNone()) return item;
    const call_args = [_]Dynamic{item};
    return key_fn.builtin_call(alloc, &call_args, null);
}

fn searchImpl(alloc: std.mem.Allocator, p: Params, x_cmp: Dynamic, right: bool) !usize {
    var lo = p.lo;
    var hi = p.hi;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const elem = try evalKey(alloc, p.key, p.a.getItem(mid));
        if (right) {
            if (x_cmp.lt(elem).toBool()) hi = mid else lo = mid + 1;
        } else {
            if (elem.lt(x_cmp).toBool()) lo = mid + 1 else hi = mid;
        }
    }
    return lo;
}

fn fn_bisect_left(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const p = try parseParams(args, kw);
    return Dynamic.initInt(@intCast(try searchImpl(alloc, p, p.x, false)));
}

fn fn_bisect_right(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const p = try parseParams(args, kw);
    return Dynamic.initInt(@intCast(try searchImpl(alloc, p, p.x, true)));
}

fn insortImpl(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic, right: bool) anyerror!Dynamic {
    const p = try parseParams(args, kw);
    if (p.a.value != .list_type) return error.TypeError;
    const x_cmp = try evalKey(alloc, p.key, p.x);
    const idx = try searchImpl(alloc, p, x_cmp, right);
    const mut_a: *Dynamic = @constCast(&args[0]);
    try mut_a.value.list_type.items.insert(alloc, idx, p.x);
    return Dynamic.initNone();
}

fn fn_insort_left(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    return insortImpl(alloc, args, kw, false);
}

fn fn_insort_right(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    return insortImpl(alloc, args, kw, true);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "bisect_left")) return .{ .value = .{ .func_type_slice = fn_bisect_left } };
    if (std.mem.eql(u8, attr, "bisect_right") or std.mem.eql(u8, attr, "bisect")) return .{ .value = .{ .func_type_slice = fn_bisect_right } };
    if (std.mem.eql(u8, attr, "insort_left")) return .{ .value = .{ .func_type_slice = fn_insort_left } };
    if (std.mem.eql(u8, attr, "insort_right") or std.mem.eql(u8, attr, "insort")) return .{ .value = .{ .func_type_slice = fn_insort_right } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
