const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const StatisticsError = "StatisticsError";

fn extractItems(alloc: std.mem.Allocator, d: Dynamic) ![]Dynamic {
    if (d.value == .set_type) return alloc.dupe(Dynamic, d.value.set_type.items.items);
    if (d.value == .frozenset_type) return alloc.dupe(Dynamic, d.value.frozenset_type.items);
    if (d.value == .dict_type) {
        var list = std.ArrayList(Dynamic).empty;
        var it = d.value.dict_type.map.iterator();
        while (it.next()) |e| try list.append(alloc, e.value_ptr.key);
        return list.toOwnedSlice(alloc);
    }
    const n = d.len();
    const out = try alloc.alloc(Dynamic, n);
    var i: usize = 0;
    while (i < n) : (i += 1) out[i] = d.getItem(i);
    return out;
}

fn extractFloats(alloc: std.mem.Allocator, d: Dynamic) ![]f64 {
    const items = try extractItems(alloc, d);
    defer alloc.free(items);
    const out = try alloc.alloc(f64, items.len);
    errdefer alloc.free(out);
    for (items, 0..) |it, i| out[i] = try toNum(it);
    return out;
}

fn toNum(v: Dynamic) !f64 {
    return switch (v.value) {
        .float_type => |f| f,
        .i64_type, .i32_type, .i16_type, .i8_type, .u64_type, .u32_type, .u16_type, .u8_type => @floatFromInt(v.toInt()),
        .bool_type => |b| if (b) 1.0 else 0.0,
        .dict_type => v.builtin_float().toFloat(),
        else => error.TypeError,
    };
}

fn welford(xs: []const f64, center: ?f64) struct { mean: f64, m2: f64 } {
    if (center) |c| {
        var s: f64 = 0.0;
        for (xs) |x| {
            const diff = x - c;
            s += diff * diff;
        }
        return .{ .mean = c, .m2 = s };
    }
    var m: f64 = 0.0;
    var m2: f64 = 0.0;
    for (xs, 1..) |x, i| {
        const delta = x - m;
        m += delta / @as(f64, @floatFromInt(i));
        m2 += delta * (x - m);
    }
    return .{ .mean = m, .m2 = m2 };
}

fn fn_fmean(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const xs = try extractFloats(alloc, args[0]);
    defer alloc.free(xs);
    if (xs.len == 0) return error.StatisticsError;
    var w_dyn: ?Dynamic = if (args.len > 1 and !args[1].isNone()) args[1] else null;
    if (w_dyn == null and kw != null and kw.?.value == .dict_type) {
        if (kw.?.value.dict_type.get(Dynamic.initStr("weights"))) |w| if (!w.isNone()) { w_dyn = w; };
    }
    if (w_dyn) |wd| {
        const ws = try extractFloats(alloc, wd);
        defer alloc.free(ws);
        if (ws.len != xs.len) return error.StatisticsError;
        var num: f64 = 0.0;
        var den: f64 = 0.0;
        for (xs, ws) |x, w| {
            num += x * w;
            den += w;
        }
        if (den <= 0.0) return error.StatisticsError;
        return Dynamic.initFloat(num / den);
    }
    return Dynamic.initFloat(welford(xs, null).mean);
}

fn fn_geometric_mean(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const xs = try extractFloats(alloc, args[0]);
    defer alloc.free(xs);
    if (xs.len == 0) return error.StatisticsError;
    var log_sum: f64 = 0.0;
    for (xs) |x| {
        if (x <= 0.0 or std.math.isNan(x)) return error.StatisticsError;
        log_sum += @log(x);
    }
    return Dynamic.initFloat(@exp(log_sum / @as(f64, @floatFromInt(xs.len))));
}

fn fn_harmonic_mean(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const xs = try extractFloats(alloc, args[0]);
    defer alloc.free(xs);
    if (xs.len == 0) return error.StatisticsError;
    var w_dyn: ?Dynamic = if (args.len > 1 and !args[1].isNone()) args[1] else null;
    if (w_dyn == null and kw != null and kw.?.value == .dict_type) {
        if (kw.?.value.dict_type.get(Dynamic.initStr("weights"))) |w| if (!w.isNone()) { w_dyn = w; };
    }
    if (w_dyn) |wd| {
        const ws = try extractFloats(alloc, wd);
        defer alloc.free(ws);
        if (ws.len != xs.len) return error.StatisticsError;
        var w_sum: f64 = 0.0; var rec_sum: f64 = 0.0; var has_zero = false;
        for (xs, ws) |x, w| {
            if (x < 0.0 or w < 0.0) return error.StatisticsError;
            if (w == 0.0) continue;
            w_sum += w;
            if (x == 0.0) has_zero = true else rec_sum += w / x;
        }
        if (w_sum <= 0.0) return error.StatisticsError;
        return Dynamic.initFloat(if (has_zero) 0.0 else w_sum / rec_sum);
    }
    var rec_sum: f64 = 0.0;
    var has_zero = false;
    for (xs) |x| {
        if (x < 0.0) return error.StatisticsError;
        if (x == 0.0) has_zero = true else rec_sum += 1.0 / x;
    }
    return Dynamic.initFloat(if (has_zero) 0.0 else @as(f64, @floatFromInt(xs.len)) / rec_sum);
}

fn dynLess(_: void, a: Dynamic, b: Dynamic) bool { return a.lt(b).toBool(); }

fn medianImpl(alloc: std.mem.Allocator, args: []const Dynamic, mode: u8) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const items = try extractItems(alloc, args[0]);
    defer alloc.free(items);
    if (items.len == 0) return error.StatisticsError;
    std.mem.sort(Dynamic, items, {}, dynLess);
    const mid = items.len / 2;
    if (mode == 1) return if (items.len % 2 == 1) items[mid] else items[mid - 1];
    if (mode == 2) return items[mid];
    if (items.len % 2 == 1) return items[mid];
    return Dynamic.initFloat((try toNum(items[mid - 1]) + try toNum(items[mid])) / 2.0);
}

fn fn_median(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return medianImpl(a, ag, 0); }
fn fn_median_low(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return medianImpl(a, ag, 1); }
fn fn_median_high(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return medianImpl(a, ag, 2); }

fn fn_median_grouped(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const xs = try extractFloats(alloc, args[0]);
    defer alloc.free(xs);
    if (xs.len == 0) return error.StatisticsError;
    var interval: f64 = if (args.len > 1 and !args[1].isNone()) try toNum(args[1]) else 1.0;
    if (kw) |k| if (k.value == .dict_type) if (k.value.dict_type.get(Dynamic.initStr("interval"))) |iv| { interval = try toNum(iv); };
    std.mem.sort(f64, xs, {}, std.sort.asc(f64));
    const x = xs[xs.len / 2];
    var cf: usize = 0;
    var f: usize = 0;
    for (xs) |v| {
        if (v < x) cf += 1 else if (v == x) f += 1;
    }
    const l = x - interval / 2.0;
    return Dynamic.initFloat(l + interval * (@as(f64, @floatFromInt(xs.len)) / 2.0 - @as(f64, @floatFromInt(cf))) / @as(f64, @floatFromInt(f)));
}

fn computeModes(alloc: std.mem.Allocator, d: Dynamic) !std.ArrayList(Dynamic) {
    const items = try extractItems(alloc, d);
    defer alloc.free(items);
    var uniq = std.ArrayList(Dynamic).empty;
    defer uniq.deinit(alloc);
    var counts = std.ArrayList(usize).empty;
    defer counts.deinit(alloc);
    var max_c: usize = 0;
    for (items) |it| {
        var found = false;
        for (uniq.items, 0..) |u, idx| {
            if (u.eq(it).toBool()) {
                counts.items[idx] += 1;
                if (counts.items[idx] > max_c) max_c = counts.items[idx];
                found = true;
                break;
            }
        }
        if (!found) {
            try uniq.append(alloc, it);
            try counts.append(alloc, 1);
            if (max_c == 0) max_c = 1;
        }
    }
    var res = std.ArrayList(Dynamic).empty;
    for (uniq.items, counts.items) |u, c| {
        if (c == max_c) try res.append(alloc, u);
    }
    return res;
}

fn fn_mode(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    var modes = try computeModes(alloc, args[0]);
    defer modes.deinit(alloc);
    if (modes.items.len == 0) return error.StatisticsError;
    return modes.items[0];
}

fn fn_multimode(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return Dynamic.initList(try computeModes(alloc, args[0]));
}

fn calcVar(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic, sample: bool, root: bool) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const xs = try extractFloats(alloc, args[0]);
    defer alloc.free(xs);
    const min_n: usize = if (sample) 2 else 1;
    if (xs.len < min_n) return error.StatisticsError;
    var ctr: ?f64 = if (args.len > 1 and !args[1].isNone()) try toNum(args[1]) else null;
    if (ctr == null and kw != null and kw.?.value == .dict_type) {
        const kname = if (sample) "xbar" else "mu";
        if (kw.?.value.dict_type.get(Dynamic.initStr(kname))) |cv| if (!cv.isNone()) { ctr = try toNum(cv); };
    }
    const wf = welford(xs, ctr);
    const denom: f64 = @floatFromInt(if (sample) xs.len - 1 else xs.len);
    const v = wf.m2 / denom;
    return Dynamic.initFloat(if (root) @sqrt(v) else v);
}

fn fn_pvariance(a: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return calcVar(a, ag, kw, false, false); }
fn fn_pstdev(a: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return calcVar(a, ag, kw, false, true); }
fn fn_variance(a: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return calcVar(a, ag, kw, true, false); }
fn fn_stdev(a: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return calcVar(a, ag, kw, true, true); }

fn fn_quantiles(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const xs = try extractFloats(alloc, args[0]);
    defer alloc.free(xs);
    var n_q: i64 = if (args.len > 1 and !args[1].isNone()) args[1].toInt() else 4;
    var method: []const u8 = if (args.len > 2 and args[2].value == .str_type) args[2].value.str_type else "exclusive";
    if (kw) |k| if (k.value == .dict_type) {
        if (k.value.dict_type.get(Dynamic.initStr("n"))) |nv| n_q = nv.toInt();
        if (k.value.dict_type.get(Dynamic.initStr("method"))) |mv| if (mv.value == .str_type) { method = mv.value.str_type; };
    };
    if (n_q < 1 or xs.len < 2) return error.StatisticsError;
    std.mem.sort(f64, xs, {}, std.sort.asc(f64));
    const n: usize = @intCast(n_q);
    const ld = xs.len;
    var out = std.ArrayList(Dynamic).empty;
    if (std.mem.eql(u8, method, "inclusive")) {
        const m = ld - 1;
        var i: usize = 1;
        while (i < n) : (i += 1) {
            const j = (i * m) / n;
            const delta = (i * m) % n;
            const q = (xs[j] * @as(f64, @floatFromInt(n - delta)) + xs[j + 1] * @as(f64, @floatFromInt(delta))) / @as(f64, @floatFromInt(n));
            try out.append(alloc, Dynamic.initFloat(q));
        }
    } else if (std.mem.eql(u8, method, "exclusive")) {
        const m = ld + 1;
        var i: usize = 1;
        while (i < n) : (i += 1) {
            var j = (i * m) / n;
            if (j < 1) j = 1 else if (j > ld - 1) j = ld - 1;
            const delta: isize = @as(isize, @intCast(i * m)) - @as(isize, @intCast(j * n));
            const q = (xs[j - 1] * @as(f64, @floatFromInt(@as(isize, @intCast(n)) - delta)) + xs[j] * @as(f64, @floatFromInt(delta))) / @as(f64, @floatFromInt(n));
            try out.append(alloc, Dynamic.initFloat(q));
        }
    } else return error.ValueError;
    return Dynamic.initList(out);
}

fn fn_covariance(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const xs = try extractFloats(alloc, args[0]); defer alloc.free(xs);
    const ys = try extractFloats(alloc, args[1]); defer alloc.free(ys);
    if (xs.len != ys.len or xs.len < 2) return error.StatisticsError;
    const mx = welford(xs, null).mean;
    const my = welford(ys, null).mean;
    var sxy: f64 = 0.0;
    for (xs, ys) |x, y| sxy += (x - mx) * (y - my);
    return Dynamic.initFloat(sxy / @as(f64, @floatFromInt(xs.len - 1)));
}

fn rankSlice(alloc: std.mem.Allocator, xs: []const f64) ![]f64 {
    const idx = try alloc.alloc(usize, xs.len);
    defer alloc.free(idx);
    for (idx, 0..) |*p, i| p.* = i;
    const Ctx = struct {
        vals: []const f64,
        fn less(c: @This(), a: usize, b: usize) bool { return c.vals[a] < c.vals[b]; }
    };
    std.mem.sort(usize, idx, Ctx{ .vals = xs }, Ctx.less);
    const ranks = try alloc.alloc(f64, xs.len);
    var i: usize = 0;
    while (i < xs.len) {
        var j = i + 1;
        while (j < xs.len and xs[idx[j]] == xs[idx[i]]) : (j += 1) {}
        const avg_rank = @as(f64, @floatFromInt(i + j - 1)) / 2.0 + 1.0;
        var k = i;
        while (k < j) : (k += 1) ranks[idx[k]] = avg_rank;
        i = j;
    }
    return ranks;
}

fn pearsonSlices(xs: []const f64, ys: []const f64) !f64 {
    const wx = welford(xs, null);
    const wy = welford(ys, null);
    if (wx.m2 == 0.0 or wy.m2 == 0.0) return error.StatisticsError;
    var sxy: f64 = 0.0;
    for (xs, ys) |x, y| sxy += (x - wx.mean) * (y - wy.mean);
    return std.math.clamp(sxy / @sqrt(wx.m2 * wy.m2), -1.0, 1.0);
}

fn fn_correlation(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const xs = try extractFloats(alloc, args[0]); defer alloc.free(xs);
    const ys = try extractFloats(alloc, args[1]); defer alloc.free(ys);
    if (xs.len != ys.len or xs.len < 2) return error.StatisticsError;
    var method: []const u8 = if (args.len > 2 and args[2].value == .str_type) args[2].value.str_type else "linear";
    if (kw) |k| if (k.value == .dict_type) if (k.value.dict_type.get(Dynamic.initStr("method"))) |mv| if (mv.value == .str_type) { method = mv.value.str_type; };
    if (std.mem.eql(u8, method, "ranked")) {
        const rx = try rankSlice(alloc, xs); defer alloc.free(rx);
        const ry = try rankSlice(alloc, ys); defer alloc.free(ry);
        return Dynamic.initFloat(try pearsonSlices(rx, ry));
    }
    if (!std.mem.eql(u8, method, "linear")) return error.ValueError;
    return Dynamic.initFloat(try pearsonSlices(xs, ys));
}

fn fn_linear_regression(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const xs = try extractFloats(alloc, args[0]); defer alloc.free(xs);
    const ys = try extractFloats(alloc, args[1]); defer alloc.free(ys);
    if (xs.len != ys.len or xs.len < 2) return error.StatisticsError;
    var prop = if (args.len > 2) args[2].toBool() else false;
    if (kw) |k| if (k.value == .dict_type) if (k.value.dict_type.get(Dynamic.initStr("proportional"))) |pv| { prop = pv.toBool(); };
    var slope: f64 = 0.0;
    var intercept: f64 = 0.0;
    if (prop) {
        var sxx: f64 = 0.0; var sxy: f64 = 0.0;
        for (xs, ys) |x, y| { sxx += x * x; sxy += x * y; }
        if (sxx == 0.0) return error.StatisticsError;
        slope = sxy / sxx;
    } else {
        const wx = welford(xs, null);
        const wy = welford(ys, null);
        if (wx.m2 == 0.0) return error.StatisticsError;
        var sxy: f64 = 0.0;
        for (xs, ys) |x, y| sxy += (x - wx.mean) * (y - wy.mean);
        slope = sxy / wx.m2;
        intercept = wy.mean - slope * wx.mean;
    }
    const d = Dynamic.initDict(alloc); const dt = d.value.dict_type;
    dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    dt.put(Dynamic.initStr("slope"), Dynamic.initFloat(slope)) catch {};
    dt.put(Dynamic.initStr("intercept"), Dynamic.initFloat(intercept)) catch {};
    dt.put(Dynamic.initStr("__getitem__"), .{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (ag.len < 2 or ag[0].value != .dict_type) return error.IndexError;
            const idx = ag[1].toInt();
            if (idx == 0 or idx == -2) return ag[0].value.dict_type.get(Dynamic.initStr("slope")) orelse Dynamic.initFloat(0.0);
            if (idx == 1 or idx == -1) return ag[0].value.dict_type.get(Dynamic.initStr("intercept")) orelse Dynamic.initFloat(0.0);
            return error.IndexError;
        }
    }.f } }) catch {};
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "StatisticsError")) return Dynamic.initStr(StatisticsError);
    if (std.mem.eql(u8, attr, "mean") or std.mem.eql(u8, attr, "fmean")) return .{ .value = .{ .func_type_slice = fn_fmean } };
    if (std.mem.eql(u8, attr, "geometric_mean")) return .{ .value = .{ .func_type_slice = fn_geometric_mean } };
    if (std.mem.eql(u8, attr, "harmonic_mean")) return .{ .value = .{ .func_type_slice = fn_harmonic_mean } };
    if (std.mem.eql(u8, attr, "median")) return .{ .value = .{ .func_type_slice = fn_median } };
    if (std.mem.eql(u8, attr, "median_low")) return .{ .value = .{ .func_type_slice = fn_median_low } };
    if (std.mem.eql(u8, attr, "median_high")) return .{ .value = .{ .func_type_slice = fn_median_high } };
    if (std.mem.eql(u8, attr, "median_grouped")) return .{ .value = .{ .func_type_slice = fn_median_grouped } };
    if (std.mem.eql(u8, attr, "mode")) return .{ .value = .{ .func_type_slice = fn_mode } };
    if (std.mem.eql(u8, attr, "multimode")) return .{ .value = .{ .func_type_slice = fn_multimode } };
    if (std.mem.eql(u8, attr, "pstdev")) return .{ .value = .{ .func_type_slice = fn_pstdev } };
    if (std.mem.eql(u8, attr, "pvariance")) return .{ .value = .{ .func_type_slice = fn_pvariance } };
    if (std.mem.eql(u8, attr, "stdev")) return .{ .value = .{ .func_type_slice = fn_stdev } };
    if (std.mem.eql(u8, attr, "variance")) return .{ .value = .{ .func_type_slice = fn_variance } };
    if (std.mem.eql(u8, attr, "quantiles")) return .{ .value = .{ .func_type_slice = fn_quantiles } };
    if (std.mem.eql(u8, attr, "covariance")) return .{ .value = .{ .func_type_slice = fn_covariance } };
    if (std.mem.eql(u8, attr, "correlation")) return .{ .value = .{ .func_type_slice = fn_correlation } };
    if (std.mem.eql(u8, attr, "linear_regression")) return .{ .value = .{ .func_type_slice = fn_linear_regression } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
