const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;
const appendIterable = @import("builtins_iter.zig").appendIterable;
const zig_obj = @import("zig_obj.zig");
const arena = @import("../arena.zig");

pub const SentinelObj = struct {
    pub const __sundapy_class_name__: []const u8 = "Sentinel";
    name: []const u8,
    repr_str: []const u8,

    pub fn __bool__(_: *const SentinelObj) bool {
        return true;
    }

    pub fn __repr__(self: *const SentinelObj) Dynamic {
        return Dynamic.initStr(self.repr_str);
    }

    pub fn __str__(self: *const SentinelObj) Dynamic {
        return Dynamic.initStr(self.repr_str);
    }

    pub fn __eq__(self: *const SentinelObj, other: Dynamic) Dynamic {
        if (other.value != .zig_obj_type) return Dynamic.initBool(false);
        return Dynamic.initBool(@intFromPtr(self) == @intFromPtr(other.value.zig_obj_type.ptr));
    }

    pub fn __ne__(self: *const SentinelObj, other: Dynamic) Dynamic {
        return Dynamic.initBool(!self.__eq__(other).toBool());
    }

    pub fn __copy__(self: *SentinelObj) Dynamic {
        return zig_obj.initZigObjPtr(SentinelObj, self);
    }

    pub fn __deepcopy__(self: *SentinelObj, _: Dynamic) Dynamic {
        return zig_obj.initZigObjPtr(SentinelObj, self);
    }
};

pub fn tryMakeSentinel(alloc: std.mem.Allocator, name: []const u8, repr_opt: ?[]const u8) anyerror!Dynamic {
    const s = try alloc.create(SentinelObj);
    errdefer alloc.destroy(s);
    const owned_name = try alloc.dupe(u8, name);
    errdefer alloc.free(owned_name);
    const owned_repr = if (repr_opt) |r|
        try alloc.dupe(u8, r)
    else
        try std.fmt.allocPrint(alloc, "<{s}>", .{name});
    s.* = .{ .name = owned_name, .repr_str = owned_repr };
    return zig_obj.initZigObjPtr(SentinelObj, s);
}

pub fn makeSentinel(name: []const u8, repr_opt: ?[]const u8) Dynamic {
    return tryMakeSentinel(arena.alloc, name, repr_opt) catch Dynamic.initNone();
}

pub fn isSentinel(d: Dynamic) bool {
    if (d.value != .zig_obj_type) return false;
    return std.mem.eql(u8, d.value.zig_obj_type.vtable.class_name, "Sentinel");
}

pub const IterState = struct {
    items: std.ArrayList(Dynamic),
    pos: usize = 0,
    closed: bool = false,
    is_gen: bool = false,
};

fn getIterState(d: Dynamic) ?*IterState {
    if (d.value != .dict_type) return null;
    const p = d.value.dict_type.get(Dynamic.initStr("_iter_state_ptr")) orelse return null;
    if (p.value != .i64_type) return null;
    const raw: u64 = @bitCast(p.value.i64_type);
    const addr = std.math.cast(usize, raw) orelse return null;
    if (addr == 0) return null;
    return @ptrFromInt(addr);
}

fn iterSelf(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return args[0];
}

fn iterNext(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const st = getIterState(args[0]) orelse return error.StopIteration;
    if (st.closed or st.pos >= st.items.items.len) return error.StopIteration;
    const val = st.items.items[st.pos];
    st.pos += 1;
    return val;
}

fn genSend(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    _ = kw;
    if (args.len == 0) return error.TypeError;
    const st = getIterState(args[0]) orelse return error.StopIteration;
    if (st.closed or st.pos >= st.items.items.len) return error.StopIteration;
    return iterNext(alloc, args[0..1], null);
}

fn genClose(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    if (getIterState(args[0])) |st| {
        st.closed = true;
        st.pos = st.items.items.len;
    }
    return Dynamic.initNone();
}

pub fn tryMakeIterDict(alloc: std.mem.Allocator, items: []const Dynamic, is_gen: bool) anyerror!Dynamic {
    const st = try alloc.create(IterState);
    errdefer alloc.destroy(st);
    st.* = .{ .items = .empty, .pos = 0, .closed = false, .is_gen = is_gen };
    errdefer st.items.deinit(alloc);
    try st.items.appendSlice(alloc, items);
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("__type_name__"), Dynamic.initStr(if (is_gen) "generator" else "iterator"));
    try d.dictSet(Dynamic.initStr("_iter_state_ptr"), Dynamic.initInt(@as(i64, @bitCast(@as(u64, @intFromPtr(st))))));
    try d.dictSet(Dynamic.initStr("__iter__"), Dynamic{ .value = .{ .func_type_slice = iterSelf } });
    try d.dictSet(Dynamic.initStr("__next__"), Dynamic{ .value = .{ .func_type_slice = iterNext } });
    if (is_gen) {
        try d.dictSet(Dynamic.initStr("send"), Dynamic{ .value = .{ .func_type_slice = genSend } });
        try d.dictSet(Dynamic.initStr("close"), Dynamic{ .value = .{ .func_type_slice = genClose } });
    }
    return d;
}

fn makeIterDict(alloc: std.mem.Allocator, items: []const Dynamic, is_gen: bool) Dynamic {
    return tryMakeIterDict(alloc, items, is_gen) catch Dynamic.initNone();
}

pub fn initGenerator(alloc: std.mem.Allocator, items: []const Dynamic) Dynamic {
    return makeIterDict(alloc, items, true);
}

pub fn builtin_iter(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
    if (args.len == 0) return Dynamic.initNone();
    const target = args[0];
    if (getIterState(target) != null) return target;
    switch (target.value) {
        .zig_obj_type => {
            if (zig_obj.tryUnaryOp(target, .iter)) |it| return it;
            if (zig_obj.tryUnaryOp(target, .next) != null) return target;
            return target;
        },
        .dict_type => |d| {
            if (d.get(Dynamic.initStr("__iter__"))) |it_fn| {
                if (it_fn.value == .func_type_slice) {
                    if (it_fn.value.func_type_slice(alloc, &[_]Dynamic{target}, null) catch null) |res| return res;
                }
            }
            if (d.get(Dynamic.initStr("__next__")) != null) return target;
        },
        .py_obj_type => {
            const it_meth = target.getAbiAttribute("__iter__");
            if (!it_meth.isNone()) {
                return it_meth.builtin_call(alloc, &.{}, null) catch target;
            }
            return target;
        },
        else => {},
    }
    var collected = std.ArrayList(Dynamic).empty;
    defer collected.deinit(alloc);
    appendIterable(alloc, &collected, target) catch return target;
    return makeIterDict(alloc, collected.items, false);
}

pub fn builtin_next_try(alloc: std.mem.Allocator, args: []const Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const it = args[0];
    if (getIterState(it)) |st| {
        if (st.closed or st.pos >= st.items.items.len) {
            if (args.len > 1) return args[1];
            return error.StopIteration;
        }
        const val = st.items.items[st.pos];
        st.pos += 1;
        return val;
    }
    switch (it.value) {
        .zig_obj_type => |zo| {
            const res = zo.vtable.unary_op(zo.ptr, .next) catch |err| switch (err) {
                error.StopIteration => {
                    if (args.len > 1) return args[1];
                    return error.StopIteration;
                },
                else => return err,
            };
            if (res) |v| return v;
        },
        .dict_type => |d| {
            if (d.get(Dynamic.initStr("__next__"))) |nx| {
                return nx.builtin_call(alloc, &[_]Dynamic{it}, null) catch |err| switch (err) {
                    error.StopIteration => {
                        if (args.len > 1) return args[1];
                        return error.StopIteration;
                    },
                    else => return err,
                };
            }
        },
        .list_type => {
            var mut_it = it;
            if (mut_it.value.list_type.items.items.len > 0) {
                return mut_it.value.list_type.items.orderedRemove(0);
            }
            if (args.len > 1) return args[1];
            return error.StopIteration;
        },
        .py_obj_type => {
            const nxt = it.getAbiAttribute("__next__");
            if (!nxt.isNone()) {
                return nxt.builtin_call(alloc, &.{}, null) catch {
                    if (args.len > 1) return args[1];
                    return error.StopIteration;
                };
            }
        },
        else => {},
    }
    if (args.len > 1) return args[1];
    return error.StopIteration;
}

pub fn tryMakeInterpolation(alloc: std.mem.Allocator, value: Dynamic, expression: []const u8, conversion: ?[]const u8, format_spec: []const u8) anyerror!Dynamic {
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("__type_name__"), Dynamic.initStr("Interpolation"));
    try d.dictSet(Dynamic.initStr("value"), value);
    try d.dictSet(Dynamic.initStr("expression"), Dynamic.initStr(expression));
    try d.dictSet(Dynamic.initStr("conversion"), if (conversion) |c| Dynamic.initStr(c) else Dynamic.initNone());
    try d.dictSet(Dynamic.initStr("format_spec"), Dynamic.initStr(format_spec));
    try d.dictSet(Dynamic.initStr("__repr__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (a.len == 0 or a[0].value != .dict_type) return Dynamic.initStr("Interpolation()");
            const s = a[0].value.dict_type;
            const v = (s.get(Dynamic.initStr("value")) orelse Dynamic.initNone()).builtin_str(al).value.str_type;
            const e = (s.get(Dynamic.initStr("expression")) orelse Dynamic.initStr("")).builtin_str(al).value.str_type;
            return Dynamic.initStr(try std.fmt.allocPrint(al, "Interpolation({s}, '{s}')", .{ v, e }));
        }
    }.f } });
    return d;
}

pub fn makeInterpolation(value: Dynamic, expression: []const u8, conversion: ?[]const u8, format_spec: []const u8) Dynamic {
    return tryMakeInterpolation(arena.alloc, value, expression, conversion, format_spec) catch Dynamic.initNone();
}

fn tmplIter(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const strs = s.get(Dynamic.initStr("strings")) orelse try Dynamic.tryInitTuple(alloc, &.{});
    const interps = s.get(Dynamic.initStr("interpolations")) orelse try Dynamic.tryInitTuple(alloc, &.{});
    const str_slice = if (strs.value == .tuple_type) strs.value.tuple_type.items else &[_]Dynamic{};
    const int_slice = if (interps.value == .tuple_type) interps.value.tuple_type.items else &[_]Dynamic{};
    var out = std.ArrayList(Dynamic).empty;
    defer out.deinit(alloc);
    for (str_slice, 0..) |st, i| {
        if (st.value == .str_type and st.value.str_type.len > 0) try out.append(alloc, st);
        if (i < int_slice.len) try out.append(alloc, int_slice[i]);
    }
    return tryMakeIterDict(alloc, out.items, false);
}

pub fn tryMakeTemplateFromParts(alloc: std.mem.Allocator, strings: []const []const u8, interpolations: []const Dynamic) anyerror!Dynamic {
    const str_cnt = @max(strings.len, interpolations.len + 1);
    const str_dyns = try alloc.alloc(Dynamic, str_cnt);
    for (0..str_cnt) |i| str_dyns[i] = Dynamic.initStr(if (i < strings.len) strings[i] else "");
    const val_dyns = try alloc.alloc(Dynamic, interpolations.len);
    for (interpolations, 0..) |ip, i| {
        val_dyns[i] = if (ip.value == .dict_type) (ip.value.dict_type.get(Dynamic.initStr("value")) orelse Dynamic.initNone()) else Dynamic.initNone();
    }
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("__type_name__"), Dynamic.initStr("Template"));
    try d.dictSet(Dynamic.initStr("strings"), Dynamic.initTupleSlice(alloc, str_dyns));
    try d.dictSet(Dynamic.initStr("interpolations"), try Dynamic.tryInitTuple(alloc, interpolations));
    try d.dictSet(Dynamic.initStr("values"), Dynamic.initTupleSlice(alloc, val_dyns));
    try d.dictSet(Dynamic.initStr("__iter__"), Dynamic{ .value = .{ .func_type_slice = tmplIter } });
    return d;
}

pub fn makeTemplateFromParts(alloc: std.mem.Allocator, strings: []const []const u8, interpolations: []const Dynamic) Dynamic {
    return tryMakeTemplateFromParts(alloc, strings, interpolations) catch Dynamic.initNone();
}

pub fn makeTemplateVarArgs(alloc: std.mem.Allocator, args: []const Dynamic) anyerror!Dynamic {
    var strs = std.ArrayList([]const u8).empty;
    defer strs.deinit(alloc);
    var interps = std.ArrayList(Dynamic).empty;
    defer interps.deinit(alloc);
    var cur = std.ArrayList(u8).empty;
    defer cur.deinit(alloc);
    for (args) |arg| {
        if (arg.value == .str_type) {
            try cur.appendSlice(alloc, arg.value.str_type);
        } else if (arg.value == .dict_type and blk: {
            const tn = arg.value.dict_type.get(Dynamic.initStr("__type_name__")) orelse break :blk false;
            break :blk tn.value == .str_type and std.mem.eql(u8, tn.value.str_type, "Interpolation");
        }) {
            try strs.append(alloc, try cur.toOwnedSlice(alloc));
            try interps.append(alloc, arg);
        } else return error.TypeError;
    }
    try strs.append(alloc, try cur.toOwnedSlice(alloc));
    return tryMakeTemplateFromParts(alloc, strs.items, interps.items);
}

pub fn tryMakeTypeAliasType(alloc: std.mem.Allocator, name: []const u8, value: Dynamic, type_params: []const Dynamic) anyerror!Dynamic {
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("__type_name__"), Dynamic.initStr("TypeAliasType"));
    try d.dictSet(Dynamic.initStr("__name__"), Dynamic.initStr(name));
    try d.dictSet(Dynamic.initStr("__value__"), value);
    try d.dictSet(Dynamic.initStr("__type_params__"), try Dynamic.tryInitTuple(alloc, type_params));
    try d.dictSet(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (a.len == 0 or a[0].value != .dict_type) return Dynamic.initStr("TypeAliasType");
            return a[0].value.dict_type.get(Dynamic.initStr("__name__")) orelse Dynamic.initStr("TypeAliasType");
        }
    }.f } });
    return d;
}

pub fn makeTypeAliasType(alloc: std.mem.Allocator, name: []const u8, value: Dynamic, type_params: []const Dynamic) Dynamic {
    return tryMakeTypeAliasType(alloc, name, value, type_params) catch Dynamic.initNone();
}
