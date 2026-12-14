const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn isCallable(d: Dynamic) bool {
    if (d.isFunction() or d.value == .py_obj_type) return true;
    if (d.value == .str_type) {
        const s = d.value.str_type;
        return std.mem.eql(u8, s, "int") or std.mem.eql(u8, s, "str") or std.mem.eql(u8, s, "float") or
            std.mem.eql(u8, s, "list") or std.mem.eql(u8, s, "dict") or std.mem.eql(u8, s, "bool");
    }
    if (d.value == .dict_type) return d.value.dict_type.get(Dynamic.initStr("__call__")) != null;
    return false;
}

fn partialCall(alloc: std.mem.Allocator, ag: []const Dynamic, call_kw: ?Dynamic) anyerror!Dynamic {
    const self = ag[0].value.dict_type;
    const func = self.get(Dynamic.initStr("func")) orelse return error.TypeError;
    const bound_args = self.get(Dynamic.initStr("args")) orelse Dynamic.initTuple(alloc, &.{});
    const bound_kw = self.get(Dynamic.initStr("keywords")) orelse Dynamic.initDict(alloc);

    const b_len = bound_args.len();
    const extra = if (ag.len > 1) ag[1..] else &[_]Dynamic{};
    const merged_args = try alloc.alloc(Dynamic, b_len + extra.len);
    defer alloc.free(merged_args);
    var i: usize = 0;
    while (i < b_len) : (i += 1) merged_args[i] = bound_args.getItem(i);
    if (extra.len > 0) @memcpy(merged_args[b_len..], extra);

    const has_bkw = (bound_kw.value == .dict_type and bound_kw.value.dict_type.count() > 0);
    const has_ckw = (call_kw != null and call_kw.?.value == .dict_type and call_kw.?.value.dict_type.count() > 0);
    if (!has_bkw and !has_ckw) return func.builtin_call(alloc, merged_args, null);

    const mkw = Dynamic.initDict(alloc);
    if (has_bkw) {
        var it = bound_kw.value.dict_type.map.iterator();
        while (it.next()) |e| try mkw.value.dict_type.put(e.value_ptr.key, e.value_ptr.value);
    }
    if (has_ckw) {
        var it = call_kw.?.value.dict_type.map.iterator();
        while (it.next()) |e| try mkw.value.dict_type.put(e.value_ptr.key, e.value_ptr.value);
    }
    return func.builtin_call(alloc, merged_args, mkw);
}

fn fn_partial(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    var func = args[0];
    var pos = std.ArrayList(Dynamic).empty;
    defer pos.deinit(alloc);
    const kw_dict = Dynamic.initDict(alloc);

    if (func.value == .dict_type and func.value.dict_type.get(Dynamic.initStr("_is_partial")) != null) {
        const inner = func.value.dict_type;
        if (inner.get(Dynamic.initStr("args"))) |ia| {
            var idx: usize = 0;
            while (idx < ia.len()) : (idx += 1) try pos.append(alloc, ia.getItem(idx));
        }
        if (inner.get(Dynamic.initStr("keywords"))) |ik| if (ik.value == .dict_type) {
            var it = ik.value.dict_type.map.iterator();
            while (it.next()) |e| try kw_dict.value.dict_type.put(e.value_ptr.key, e.value_ptr.value);
        };
        func = inner.get(Dynamic.initStr("func")) orelse func;
    }
    for (args[1..]) |a| try pos.append(alloc, a);
    if (kw) |k| if (k.value == .dict_type) {
        var it = k.value.dict_type.map.iterator();
        while (it.next()) |e| try kw_dict.value.dict_type.put(e.value_ptr.key, e.value_ptr.value);
    };

    const d = Dynamic.initDict(alloc); const dt = d.value.dict_type;
    dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    dt.put(Dynamic.initStr("_is_partial"), Dynamic.initBool(true)) catch {};
    dt.put(Dynamic.initStr("func"), func) catch {};
    dt.put(Dynamic.initStr("args"), Dynamic.initTuple(alloc, pos.items)) catch {};
    dt.put(Dynamic.initStr("keywords"), kw_dict) catch {};
    dt.put(Dynamic.initStr("__call__"), .{ .value = .{ .func_type_slice = partialCall } }) catch {};
    return d;
}

fn fn_reduce(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const func = args[0];
    const it = args[1];
    const has_init = args.len >= 3;
    var items = std.ArrayList(Dynamic).empty;
    defer items.deinit(alloc);
    if (it.value == .set_type) {
        try items.appendSlice(alloc, it.value.set_type.items.items);
    } else if (it.value == .frozenset_type) {
        try items.appendSlice(alloc, it.value.frozenset_type.items);
    } else if (it.value == .dict_type) {
        var dit = it.value.dict_type.map.iterator();
        while (dit.next()) |e| try items.append(alloc, e.value_ptr.key);
    } else {
        const n = it.len();
        var i: usize = 0;
        while (i < n) : (i += 1) try items.append(alloc, it.getItem(i));
    }
    if (items.items.len == 0) {
        if (has_init) return args[2];
        return error.TypeError;
    }
    var acc = if (has_init) args[2] else items.items[0];
    var i: usize = if (has_init) 0 else 1;
    while (i < items.items.len) : (i += 1) {
        const cargs = [_]Dynamic{ acc, items.items[i] };
        acc = try func.builtin_call(alloc, &cargs, null);
    }
    return acc;
}

fn makeCacheKey(alloc: std.mem.Allocator, call_args: []const Dynamic, kw: ?Dynamic, typed: bool) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    for (call_args, 0..) |a, i| {
        if (i > 0) try out.append(alloc, '|');
        if (typed) {
            try out.appendSlice(alloc, @tagName(a.value));
            try out.append(alloc, ':');
        } else if (a.value == .bool_type) {
            try out.appendSlice(alloc, if (a.value.bool_type) "1" else "0");
            continue;
        }
        try out.appendSlice(alloc, a.builtin_repr(alloc).value.str_type);
    }
    if (kw) |k| if (k.value == .dict_type and k.value.dict_type.count() > 0) {
        try out.appendSlice(alloc, "##");
        var keys = std.ArrayList([]const u8).empty; defer keys.deinit(alloc);
        var it = k.value.dict_type.map.iterator();
        while (it.next()) |e| if (e.value_ptr.key.value == .str_type) try keys.append(alloc, e.value_ptr.key.value.str_type);
        std.mem.sort([]const u8, keys.items, {}, struct {
            fn lt(_: void, a: []const u8, b: []const u8) bool { return std.mem.lessThan(u8, a, b); }
        }.lt);
        for (keys.items, 0..) |ks, idx| {
            if (idx > 0) try out.append(alloc, ',');
            try out.appendSlice(alloc, ks);
            try out.append(alloc, '=');
            const val = k.value.dict_type.get(Dynamic.initStr(ks)) orelse Dynamic.initNone();
            if (typed) { try out.appendSlice(alloc, @tagName(val.value)); try out.append(alloc, ':'); }
            try out.appendSlice(alloc, val.builtin_repr(alloc).value.str_type);
        }
    };
    return out.toOwnedSlice(alloc);
}

fn makeLruWrapper(alloc: std.mem.Allocator, user_fn: Dynamic, maxsize: Dynamic, typed: bool) Dynamic {
    const w = Dynamic.initDict(alloc); const dt = w.value.dict_type;
    dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    dt.put(Dynamic.initStr("__wrapped__"), user_fn) catch {};
    dt.put(Dynamic.initStr("_maxsize"), maxsize) catch {};
    dt.put(Dynamic.initStr("_typed"), Dynamic.initBool(typed)) catch {};
    dt.put(Dynamic.initStr("_hits"), Dynamic.initInt(0)) catch {};
    dt.put(Dynamic.initStr("_misses"), Dynamic.initInt(0)) catch {};
    dt.put(Dynamic.initStr("_store"), Dynamic.initDict(std.heap.c_allocator)) catch {};
    dt.put(Dynamic.initStr("_order"), Dynamic.initList(std.ArrayList(Dynamic).empty)) catch {};

    dt.put(Dynamic.initStr("__call__"), .{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
            if (ag.len < 1 or ag[0].value != .dict_type) return error.TypeError;
            const s = ag[0].value.dict_type;
            const ufn = s.get(Dynamic.initStr("__wrapped__")) orelse return error.TypeError;
            const ms_dyn = s.get(Dynamic.initStr("_maxsize")) orelse Dynamic.initNone();
            const is_typed = (s.get(Dynamic.initStr("_typed")) orelse Dynamic.initBool(false)).toBool();
            const cargs = if (ag.len > 1) ag[1..] else &[_]Dynamic{};

            if (!ms_dyn.isNone() and ms_dyn.toInt() <= 0) {
                const misses = (s.get(Dynamic.initStr("_misses")) orelse Dynamic.initInt(0)).toInt() + 1;
                s.put(Dynamic.initStr("_misses"), Dynamic.initInt(misses)) catch {};
                return ufn.builtin_call(al, cargs, kw);
            }
            const k_str = try makeCacheKey(std.heap.c_allocator, cargs, kw, is_typed);
            const k_dyn = Dynamic.initStr(k_str);
            const store = s.get(Dynamic.initStr("_store")) orelse {
                std.heap.c_allocator.free(k_str);
                return error.TypeError;
            };
            const order_dyn = s.get(Dynamic.initStr("_order")) orelse {
                std.heap.c_allocator.free(k_str);
                return error.TypeError;
            };
            if (store.value != .dict_type or order_dyn.value != .list_type) {
                std.heap.c_allocator.free(k_str);
                return error.TypeError;
            }
            var order = order_dyn.value.list_type.items;

            if (store.value.dict_type.get(k_dyn)) |cached| {
                const hits = (s.get(Dynamic.initStr("_hits")) orelse Dynamic.initInt(0)).toInt() + 1;
                s.put(Dynamic.initStr("_hits"), Dynamic.initInt(hits)) catch {};
                for (order.items, 0..) |ok, idx| {
                    if (ok.value == .str_type and std.mem.eql(u8, ok.value.str_type, k_str)) {
                        const mv = order.orderedRemove(idx);
                        order.append(std.heap.c_allocator, mv) catch {};
                        s.put(Dynamic.initStr("_order"), Dynamic.initList(order)) catch {};
                        break;
                    }
                }
                std.heap.c_allocator.free(k_str);
                return cached;
            }
            const misses = (s.get(Dynamic.initStr("_misses")) orelse Dynamic.initInt(0)).toInt() + 1;
            s.put(Dynamic.initStr("_misses"), Dynamic.initInt(misses)) catch {};
            const val = ufn.builtin_call(al, cargs, kw) catch |err| {
                std.heap.c_allocator.free(k_str);
                return err;
            };
            if (!ms_dyn.isNone()) {
                const cap: usize = @intCast(@min(@as(u64, std.math.maxInt(usize)), @as(u64, @intCast(ms_dyn.toInt()))));
                if (order.items.len >= cap and order.items.len > 0) {
                    const oldest = order.orderedRemove(0);
                    _ = store.value.dict_type.remove(oldest);
                    if (oldest.value == .str_type) std.heap.c_allocator.free(oldest.value.str_type);
                }
            }
            store.value.dict_type.put(k_dyn, val) catch |err| {
                std.heap.c_allocator.free(k_str);
                return err;
            };
            try order.append(std.heap.c_allocator, k_dyn);
            s.put(Dynamic.initStr("_order"), Dynamic.initList(order)) catch {};
            return val;
        }
    }.f } }) catch {};

    dt.put(Dynamic.initStr("cache_info"), .{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (ag.len < 1 or ag[0].value != .dict_type) return error.TypeError;
            const s = ag[0].value.dict_type;
            const hits = s.get(Dynamic.initStr("_hits")) orelse Dynamic.initInt(0);
            const misses = s.get(Dynamic.initStr("_misses")) orelse Dynamic.initInt(0);
            const ms = s.get(Dynamic.initStr("_maxsize")) orelse Dynamic.initNone();
            const cs = Dynamic.initInt(@intCast((s.get(Dynamic.initStr("_store")) orelse Dynamic.initDict(al)).value.dict_type.count()));
            const info = Dynamic.initDict(al); const idt = info.value.dict_type;
            idt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
            idt.put(Dynamic.initStr("hits"), hits) catch {};
            idt.put(Dynamic.initStr("misses"), misses) catch {};
            idt.put(Dynamic.initStr("maxsize"), ms) catch {};
            idt.put(Dynamic.initStr("currsize"), cs) catch {};
            idt.put(Dynamic.initStr("__getitem__"), .{ .value = .{ .func_type_slice = struct {
                fn gi(_: std.mem.Allocator, ga: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
                    if (ga.len < 2 or ga[0].value != .dict_type) return error.TypeError;
                    var idx = ga[1].toInt(); if (idx < 0) idx += 4;
                    const d = ga[0].value.dict_type;
                    const key = if (idx == 0) "hits" else if (idx == 1) "misses" else if (idx == 2) "maxsize" else if (idx == 3) "currsize" else return error.IndexError;
                    return d.get(Dynamic.initStr(key)) orelse error.KeyError;
                }
            }.gi } }) catch {};
            const str_fn = struct {
                fn st(sa: std.mem.Allocator, sga: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
                    if (sga.len < 1 or sga[0].value != .dict_type) return error.TypeError;
                    const d = sga[0].value.dict_type;
                    const ms_d = d.get(Dynamic.initStr("maxsize")) orelse Dynamic.initNone();
                    return Dynamic.initStr(try std.fmt.allocPrint(sa, "CacheInfo(hits={d}, misses={d}, maxsize={s}, currsize={d})", .{
                        (d.get(Dynamic.initStr("hits")) orelse Dynamic.initInt(0)).toInt(), (d.get(Dynamic.initStr("misses")) orelse Dynamic.initInt(0)).toInt(),
                        ms_d.builtin_str(sa).value.str_type, (d.get(Dynamic.initStr("currsize")) orelse Dynamic.initInt(0)).toInt(),
                    }));
                }
            }.st;
            idt.put(Dynamic.initStr("__str__"), .{ .value = .{ .func_type_slice = str_fn } }) catch {};
            idt.put(Dynamic.initStr("__repr__"), .{ .value = .{ .func_type_slice = str_fn } }) catch {};
            return info;
        }
    }.f } }) catch {};

    dt.put(Dynamic.initStr("cache_clear"), .{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (ag.len < 1 or ag[0].value != .dict_type) return error.TypeError;
            const s = ag[0].value.dict_type;
            if (s.get(Dynamic.initStr("_store"))) |st| if (st.value == .dict_type) st.value.dict_type.map.clearRetainingCapacity();
            if (s.get(Dynamic.initStr("_order"))) |ord| if (ord.value == .list_type) {
                for (ord.value.list_type.items.items) |k| if (k.value == .str_type) std.heap.c_allocator.free(k.value.str_type);
            };
            s.put(Dynamic.initStr("_order"), Dynamic.initList(std.ArrayList(Dynamic).empty)) catch {};
            s.put(Dynamic.initStr("_hits"), Dynamic.initInt(0)) catch {};
            s.put(Dynamic.initStr("_misses"), Dynamic.initInt(0)) catch {};
            return Dynamic.initNone();
        }
    }.f } }) catch {};
    return w;
}

fn fn_lru_cache(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len == 1 and (kw == null or kw.?.value != .dict_type or kw.?.value.dict_type.count() == 0) and isCallable(args[0])) {
        return makeLruWrapper(alloc, args[0], Dynamic.initInt(128), false);
    }
    var ms: Dynamic = if (args.len > 0) args[0] else Dynamic.initInt(128);
    var typed: bool = if (args.len > 1) args[1].toBool() else false;
    if (kw) |k| if (k.value == .dict_type) {
        if (k.value.dict_type.get(Dynamic.initStr("maxsize"))) |v| ms = v;
        if (k.value.dict_type.get(Dynamic.initStr("typed"))) |v| typed = v.toBool();
    };
    const dec = Dynamic.initDict(alloc); const dt = dec.value.dict_type;
    dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    dt.put(Dynamic.initStr("_ms"), ms) catch {};
    dt.put(Dynamic.initStr("_tp"), Dynamic.initBool(typed)) catch {};
    dt.put(Dynamic.initStr("__call__"), .{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (ag.len < 2) return error.TypeError;
            const s = ag[0].value.dict_type;
            return makeLruWrapper(al, ag[1], s.get(Dynamic.initStr("_ms")) orelse Dynamic.initInt(128), (s.get(Dynamic.initStr("_tp")) orelse Dynamic.initBool(false)).toBool());
        }
    }.f } }) catch {};
    return dec;
}

fn fn_cache(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return makeLruWrapper(alloc, args[0], Dynamic.initNone(), false);
}

fn fn_wraps(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const wrapped = if (args.len > 0) args[0] else Dynamic.initNone();
    const dec = Dynamic.initDict(alloc); const dt = dec.value.dict_type;
    dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    dt.put(Dynamic.initStr("_wrapped"), wrapped) catch {};
    dt.put(Dynamic.initStr("__call__"), .{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (ag.len < 2) return error.TypeError;
            const w = ag[0].value.dict_type.get(Dynamic.initStr("_wrapped")) orelse Dynamic.initNone();
            if (ag[1].value == .dict_type) ag[1].value.dict_type.put(Dynamic.initStr("__wrapped__"), w) catch {};
            return ag[1];
        }
    }.f } }) catch {};
    return dec;
}

fn fn_total_ordering(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const cls = args[0];
    if (cls.value == .dict_type) {
        const dt = cls.value.dict_type;
        if (dt.get(Dynamic.initStr("__lt__")) != null) {
            if (dt.get(Dynamic.initStr("__gt__")) == null) dt.put(Dynamic.initStr("__gt__"), .{ .value = .{ .func_type_slice = struct {
                fn f(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (ag.len < 2) return error.TypeError; return Dynamic.initBool(!ag[0].lt(ag[1]).toBool() and !ag[0].eq(ag[1]).toBool()); }
            }.f } }) catch {};
            if (dt.get(Dynamic.initStr("__le__")) == null) dt.put(Dynamic.initStr("__le__"), .{ .value = .{ .func_type_slice = struct {
                fn f(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (ag.len < 2) return error.TypeError; return Dynamic.initBool(ag[0].lt(ag[1]).toBool() or ag[0].eq(ag[1]).toBool()); }
            }.f } }) catch {};
            if (dt.get(Dynamic.initStr("__ge__")) == null) dt.put(Dynamic.initStr("__ge__"), .{ .value = .{ .func_type_slice = struct {
                fn f(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (ag.len < 2) return error.TypeError; return Dynamic.initBool(!ag[0].lt(ag[1]).toBool()); }
            }.f } }) catch {};
        }
    }
    return cls;
}

fn fn_cmp_to_key(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const factory = Dynamic.initDict(alloc);
    factory.value.dict_type.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    factory.value.dict_type.put(Dynamic.initStr("_cmp"), args[0]) catch {};
    factory.value.dict_type.put(Dynamic.initStr("__call__"), .{ .value = .{ .func_type_slice = struct {
        fn makeKey(al: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (ag.len < 2 or ag[0].value != .dict_type) return error.TypeError;
            const cmp_fn = ag[0].value.dict_type.get(Dynamic.initStr("_cmp")) orelse return error.TypeError;
            const k = Dynamic.initDict(al); const kdt = k.value.dict_type;
            kdt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
            kdt.put(Dynamic.initStr("obj"), ag[1]) catch {};
            kdt.put(Dynamic.initStr("_cmp"), cmp_fn) catch {};
            const C = struct {
                fn eval(ca: std.mem.Allocator, cag: []const Dynamic) !i64 {
                    if (cag.len < 2 or cag[0].value != .dict_type or cag[1].value != .dict_type) return error.TypeError;
                    const s = cag[0].value.dict_type; const o = cag[1].value.dict_type;
                    const pair = [_]Dynamic{ s.get(Dynamic.initStr("obj")) orelse return error.TypeError, o.get(Dynamic.initStr("obj")) orelse return error.TypeError };
                    const cf = s.get(Dynamic.initStr("_cmp")) orelse return error.TypeError;
                    return (try cf.builtin_call(ca, &pair, null)).toInt();
                }
                fn lt(ca: std.mem.Allocator, cag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool((try eval(ca, cag)) < 0); }
                fn gt(ca: std.mem.Allocator, cag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool((try eval(ca, cag)) > 0); }
                fn le(ca: std.mem.Allocator, cag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool((try eval(ca, cag)) <= 0); }
                fn ge(ca: std.mem.Allocator, cag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool((try eval(ca, cag)) >= 0); }
                fn eq(ca: std.mem.Allocator, cag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool((try eval(ca, cag)) == 0); }
            };
            kdt.put(Dynamic.initStr("__lt__"), .{ .value = .{ .func_type_slice = C.lt } }) catch {};
            kdt.put(Dynamic.initStr("__gt__"), .{ .value = .{ .func_type_slice = C.gt } }) catch {};
            kdt.put(Dynamic.initStr("__le__"), .{ .value = .{ .func_type_slice = C.le } }) catch {};
            kdt.put(Dynamic.initStr("__ge__"), .{ .value = .{ .func_type_slice = C.ge } }) catch {};
            kdt.put(Dynamic.initStr("__eq__"), .{ .value = .{ .func_type_slice = C.eq } }) catch {};
            return k;
        }
    }.makeKey } }) catch {};
    return factory;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "partial")) return .{ .value = .{ .func_type_slice = fn_partial } };
    if (std.mem.eql(u8, attr, "reduce")) return .{ .value = .{ .func_type_slice = fn_reduce } };
    if (std.mem.eql(u8, attr, "lru_cache")) return .{ .value = .{ .func_type_slice = fn_lru_cache } };
    if (std.mem.eql(u8, attr, "cache")) return .{ .value = .{ .func_type_slice = fn_cache } };
    if (std.mem.eql(u8, attr, "wraps")) return .{ .value = .{ .func_type_slice = fn_wraps } };
    if (std.mem.eql(u8, attr, "total_ordering")) return .{ .value = .{ .func_type_slice = fn_total_ordering } };
    if (std.mem.eql(u8, attr, "cmp_to_key")) return .{ .value = .{ .func_type_slice = fn_cmp_to_key } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
