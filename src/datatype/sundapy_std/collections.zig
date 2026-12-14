const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
pub const abc = @import("collections_abc.zig");

inline fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

// ---------------------------------------------------------------------------
// deque
// ---------------------------------------------------------------------------
fn clampCap(v: i64) usize {
    return @intCast(@min(@as(u64, std.math.maxInt(usize)), @as(u64, @intCast(@max(0, v)))));
}

fn dq_append(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const items_dyn = s.get(Dynamic.initStr("_items")) orelse return error.TypeError;
    if (items_dyn.value != .list_type) return error.TypeError;
    var l = items_dyn.value.list_type;
    const maxlen_dyn = s.get(Dynamic.initStr("_maxlen")) orelse Dynamic.initNone();
    if (!maxlen_dyn.isNone()) {
        const ml = maxlen_dyn.toInt();
        if (ml <= 0) return Dynamic.initNone();
        if (l.items.items.len >= clampCap(ml)) _ = l.items.orderedRemove(0);
    }
    try l.items.append(alloc, a[1]);
    try s.put(Dynamic.initStr("_items"), Dynamic{ .value = .{ .list_type = l } });
    return Dynamic.initNone();
}

fn dq_appendleft(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const items_dyn = s.get(Dynamic.initStr("_items")) orelse return error.TypeError;
    if (items_dyn.value != .list_type) return error.TypeError;
    var l = items_dyn.value.list_type;
    const maxlen_dyn = s.get(Dynamic.initStr("_maxlen")) orelse Dynamic.initNone();
    if (!maxlen_dyn.isNone()) {
        const ml = maxlen_dyn.toInt();
        if (ml <= 0) return Dynamic.initNone();
        if (l.items.items.len >= clampCap(ml)) _ = l.items.pop();
    }
    try l.items.insert(alloc, 0, a[1]);
    try s.put(Dynamic.initStr("_items"), Dynamic{ .value = .{ .list_type = l } });
    return Dynamic.initNone();
}

fn dq_pop(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const items_dyn = s.get(Dynamic.initStr("_items")) orelse return error.TypeError;
    if (items_dyn.value != .list_type) return error.TypeError;
    var l = items_dyn.value.list_type;
    if (l.items.items.len == 0) return error.IndexError;
    const res = l.items.pop().?;
    try s.put(Dynamic.initStr("_items"), Dynamic{ .value = .{ .list_type = l } });
    return res;
}

fn dq_popleft(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const items_dyn = s.get(Dynamic.initStr("_items")) orelse return error.TypeError;
    if (items_dyn.value != .list_type) return error.TypeError;
    var l = items_dyn.value.list_type;
    if (l.items.items.len == 0) return error.IndexError;
    const res = l.items.orderedRemove(0);
    try s.put(Dynamic.initStr("_items"), Dynamic{ .value = .{ .list_type = l } });
    return res;
}

fn dq_len(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    const id = a[0].value.dict_type.get(Dynamic.initStr("_items")) orelse return error.TypeError;
    if (id.value != .list_type) return error.TypeError;
    return Dynamic.initInt(@intCast(id.value.list_type.items.items.len));
}

fn dq_getitem(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    const id = a[0].value.dict_type.get(Dynamic.initStr("_items")) orelse return error.TypeError;
    if (id.value != .list_type) return error.TypeError;
    const list = id.value.list_type.items;
    var idx = a[1].toInt();
    const n = @as(i64, @intCast(list.items.len));
    if (idx < 0) idx += n;
    if (idx < 0 or idx >= n) return error.IndexError;
    return list.items[@intCast(idx)];
}

fn dq_str(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    const id = a[0].value.dict_type.get(Dynamic.initStr("_items")) orelse return error.TypeError;
    if (id.value != .list_type) return error.TypeError;
    const list = id.value.list_type.items;
    var buf = std.ArrayList(u8).empty;
    try buf.appendSlice(alloc, "deque([");
    for (list.items, 0..) |it, i| {
        if (i > 0) try buf.appendSlice(alloc, ", ");
        try buf.appendSlice(alloc, toSlice(it.builtin_str(alloc)));
    }
    try buf.appendSlice(alloc, "])");
    return Dynamic.initStr(try buf.toOwnedSlice(alloc));
}

fn deque_impl(iter_arg: anytype, maxlen_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    const it_dyn = Dynamic.fromAny(iter_arg);
    const ml_dyn = Dynamic.fromAny(maxlen_arg);

    if (it_dyn.value == .list_type) {
        for (it_dyn.value.list_type.items.items) |item| list.append(alloc, item) catch {};
    } else if (it_dyn.value == .tuple_type) {
        for (it_dyn.value.tuple_type.items) |item| list.append(alloc, item) catch {};
    }
    if (!ml_dyn.isNone()) {
        const ml = ml_dyn.toInt();
        if (ml >= 0 and list.items.len > clampCap(ml)) {
            const start = list.items.len - clampCap(ml);
            var trimmed = std.ArrayList(Dynamic).empty;
            for (list.items[start..]) |it| trimmed.append(alloc, it) catch {};
            list = trimmed;
        }
    }

    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("_items"), Dynamic.initList(list));
    d.setSubscript(Dynamic.initStr("_maxlen"), ml_dyn);
    d.setSubscript(Dynamic.initStr("append"), Dynamic{ .value = .{ .func_type_slice = dq_append } });
    d.setSubscript(Dynamic.initStr("appendleft"), Dynamic{ .value = .{ .func_type_slice = dq_appendleft } });
    d.setSubscript(Dynamic.initStr("pop"), Dynamic{ .value = .{ .func_type_slice = dq_pop } });
    d.setSubscript(Dynamic.initStr("popleft"), Dynamic{ .value = .{ .func_type_slice = dq_popleft } });
    d.setSubscript(Dynamic.initStr("__len__"), Dynamic{ .value = .{ .func_type_slice = dq_len } });
    d.setSubscript(Dynamic.initStr("__getitem__"), Dynamic{ .value = .{ .func_type_slice = dq_getitem } });
    d.setSubscript(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = dq_str } });
    d.setSubscript(Dynamic.initStr("__repr__"), Dynamic{ .value = .{ .func_type_slice = dq_str } });
    return d;
}

// ---------------------------------------------------------------------------
// Counter
// ---------------------------------------------------------------------------
fn cnt_total(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = a[0].value.dict_type;
    var tot: i64 = 0;
    var it = s.map.iterator();
    while (it.next()) |e| {
        const k = toSlice(e.value_ptr.key);
        if (std.mem.startsWith(u8, k, "__") or std.mem.startsWith(u8, k, "_")) continue;
        tot += e.value_ptr.value.toInt();
    }
    return Dynamic.initInt(tot);
}

const EntryPair = struct { k: Dynamic, count: i64 };
fn cmpEntries(_: void, e1: EntryPair, e2: EntryPair) bool {
    return e1.count > e2.count;
}

fn cnt_most_common(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = a[0].value.dict_type;
    var pairs = std.ArrayList(EntryPair).empty;
    defer pairs.deinit(alloc);
    var it = s.map.iterator();
    while (it.next()) |e| {
        const k = toSlice(e.value_ptr.key);
        if (std.mem.startsWith(u8, k, "__") or std.mem.startsWith(u8, k, "_")) continue;
        if (e.value_ptr.value.isFunction()) continue;
        try pairs.append(alloc, .{ .k = e.value_ptr.key, .count = e.value_ptr.value.toInt() });
    }
    std.mem.sort(EntryPair, pairs.items, {}, cmpEntries);

    var limit = pairs.items.len;
    if (a.len > 1 and !a[1].isNone()) {
        const n = a[1].toInt();
        if (n >= 0 and @as(usize, @intCast(n)) < limit) limit = @intCast(n);
    }
    var res = std.ArrayList(Dynamic).empty;
    for (pairs.items[0..limit]) |p| {
        const tuple_items = try alloc.alloc(Dynamic, 2);
        tuple_items[0] = p.k;
        tuple_items[1] = Dynamic.initInt(p.count);
        try res.append(alloc, Dynamic.initTuple(alloc, tuple_items));
    }
    return Dynamic.initList(res);
}

fn cnt_getitem(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    const s = a[0].value.dict_type;
    return s.get(a[1]) orelse Dynamic.initInt(0);
}

fn Counter_impl(iterable_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    var dict = Dynamic.initDict(alloc);
    dict.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    dict.setSubscript(Dynamic.initStr("total"), Dynamic{ .value = .{ .func_type_slice = cnt_total } });
    dict.setSubscript(Dynamic.initStr("most_common"), Dynamic{ .value = .{ .func_type_slice = cnt_most_common } });
    dict.setSubscript(Dynamic.initStr("__getitem__"), Dynamic{ .value = .{ .func_type_slice = cnt_getitem } });

    const d = Dynamic.fromAny(iterable_arg);
    const count = d.len();
    var i: usize = 0;
    while (i < count) : (i += 1) {
        const item = d.getItem(i);
        const cur = dict.value.dict_type.get(item) orelse Dynamic.initInt(0);
        dict.setSubscript(item, Dynamic.initInt(cur.toInt() + 1));
    }
    return dict;
}

// ---------------------------------------------------------------------------
// defaultdict
// ---------------------------------------------------------------------------
fn dd_getitem(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    const s = a[0].value.dict_type;
    const key = a[1];
    if (s.get(key)) |val| return val;
    const factory = s.get(Dynamic.initStr("_default_factory")) orelse return error.KeyError;
    if (factory.isNone()) return error.KeyError;
    const new_val = try factory.builtin_call(alloc, &[_]Dynamic{}, null);
    try s.put(key, new_val);
    return new_val;
}

fn defaultdict_impl(factory_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("_default_factory"), Dynamic.fromAny(factory_arg));
    d.setSubscript(Dynamic.initStr("__getitem__"), Dynamic{ .value = .{ .func_type_slice = dd_getitem } });
    return d;
}

// ---------------------------------------------------------------------------
// namedtuple
// ---------------------------------------------------------------------------
fn nt_inst_getitem(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    const vals = a[0].value.dict_type.get(Dynamic.initStr("_values")) orelse return error.IndexError;
    var idx = a[1].toInt();
    const n = @as(i64, @intCast(vals.len()));
    if (idx < 0) idx += n;
    if (idx < 0 or idx >= n) return error.IndexError;
    return vals.getItem(@intCast(idx));
}

fn nt_inst_len(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const vals = a[0].value.dict_type.get(Dynamic.initStr("_values")) orelse return Dynamic.initInt(0);
    return Dynamic.initInt(@intCast(vals.len()));
}

fn nt_inst_str(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = a[0].value.dict_type;
    const name = toSlice(s.get(Dynamic.initStr("_name")) orelse Dynamic.initStr("namedtuple"));
    const fields = s.get(Dynamic.initStr("_fields")) orelse return Dynamic.initStr(name);
    const vals = s.get(Dynamic.initStr("_values")) orelse return Dynamic.initStr(name);
    var buf = std.ArrayList(u8).empty;
    try buf.appendSlice(alloc, name);
    try buf.append(alloc, '(');
    const n = fields.len();
    var i: usize = 0;
    while (i < n) : (i += 1) {
        if (i > 0) try buf.appendSlice(alloc, ", ");
        try buf.appendSlice(alloc, toSlice(fields.getItem(i)));
        try buf.append(alloc, '=');
        try buf.appendSlice(alloc, toSlice(vals.getItem(i).builtin_str(alloc)));
    }
    try buf.append(alloc, ')');
    return Dynamic.initStr(try buf.toOwnedSlice(alloc));
}

fn nt_factory_call(alloc: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    const self = a[0].value.dict_type;
    const name = self.get(Dynamic.initStr("_name")) orelse Dynamic.initStr("namedtuple");
    const fields = self.get(Dynamic.initStr("_fields")) orelse return error.TypeError;
    const n_fields = fields.len();
    const args = if (a.len > 1) a[1..] else &[_]Dynamic{};

    var inst = Dynamic.initDict(alloc);
    inst.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    inst.setSubscript(Dynamic.initStr("_name"), name);
    inst.setSubscript(Dynamic.initStr("_fields"), fields);

    var val_list = std.ArrayList(Dynamic).empty;
    var i: usize = 0;
    while (i < n_fields) : (i += 1) {
        const fld = fields.getItem(i);
        const fld_str = toSlice(fld);
        var val = if (i < args.len) args[i] else Dynamic.initNone();
        if (kw) |k| if (k.value == .dict_type) if (k.value.dict_type.get(Dynamic.initStr(fld_str))) |kv| { val = kv; };
        inst.setSubscript(Dynamic.initStr(fld_str), val);
        try val_list.append(alloc, val);
    }
    inst.setSubscript(Dynamic.initStr("_values"), Dynamic.initList(val_list));
    inst.setSubscript(Dynamic.initStr("__getitem__"), Dynamic{ .value = .{ .func_type_slice = nt_inst_getitem } });
    inst.setSubscript(Dynamic.initStr("__len__"), Dynamic{ .value = .{ .func_type_slice = nt_inst_len } });
    inst.setSubscript(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = nt_inst_str } });
    inst.setSubscript(Dynamic.initStr("__repr__"), Dynamic{ .value = .{ .func_type_slice = nt_inst_str } });
    return inst;
}

fn namedtuple_impl(name_arg: anytype, fields_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const name_d = Dynamic.fromAny(name_arg);
    const fields_d = Dynamic.fromAny(fields_arg);
    var fld_list = std.ArrayList(Dynamic).empty;

    if (fields_d.value == .list_type) {
        for (fields_d.value.list_type.items.items) |f| fld_list.append(alloc, f) catch {};
    } else if (fields_d.value == .tuple_type) {
        for (fields_d.value.tuple_type.items) |f| fld_list.append(alloc, f) catch {};
    } else if (fields_d.value == .str_type) {
        var it = std.mem.tokenizeAny(u8, fields_d.value.str_type, " ,");
        while (it.next()) |tok| fld_list.append(alloc, Dynamic.initStr(alloc.dupe(u8, tok) catch tok)) catch {};
    }

    var factory = Dynamic.initDict(alloc);
    factory.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    factory.setSubscript(Dynamic.initStr("_name"), name_d);
    factory.setSubscript(Dynamic.initStr("_fields"), Dynamic.initList(fld_list));
    factory.setSubscript(Dynamic.initStr("__call__"), Dynamic{ .value = .{ .func_type_slice = nt_factory_call } });
    return factory;
}

fn OrderedDict_impl() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    return d;
}

fn ChainMap_impl(maps_arg: anytype) Dynamic {
    return Dynamic.fromAny(maps_arg);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "deque")) return Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
            const it = if (a.len > 0) a[0] else Dynamic.initNone();
            const ml = if (a.len > 1) a[1] else if (kw) |k| (if (k.value == .dict_type) k.value.dict_type.get(Dynamic.initStr("maxlen")) orelse Dynamic.initNone() else Dynamic.initNone()) else Dynamic.initNone();
            return deque_impl(it, ml);
        }
    }.f } };
    if (std.mem.eql(u8, attr, "Counter")) return Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Counter_impl(if (a.len > 0) a[0] else Dynamic.initNone());
        }
    }.f } };
    if (std.mem.eql(u8, attr, "OrderedDict")) return Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return OrderedDict_impl(); }
    }.f } };
    if (std.mem.eql(u8, attr, "defaultdict")) return Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return defaultdict_impl(if (a.len > 0) a[0] else Dynamic.initNone());
        }
    }.f } };
    if (std.mem.eql(u8, attr, "namedtuple")) return Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (a.len < 2) return error.TypeError;
            return namedtuple_impl(a[0], a[1]);
        }
    }.f } };
    if (std.mem.eql(u8, attr, "ChainMap")) return Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return ChainMap_impl(if (a.len > 0) a[0] else Dynamic.initNone());
        }
    }.f } };
    if (std.mem.eql(u8, attr, "abc")) return abc.asDict();
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
