const std = @import("std");
const Dynamic = @import("dynamic.zig").Dynamic;
const arena = @import("arena.zig");

inline fn tryDictBinOp(lhs: Dynamic, rhs: Dynamic, dunder: []const u8) ?Dynamic {
    if (lhs.value == .dict_type) {
        if (lhs.value.dict_type.get(Dynamic.initStr(dunder))) |op_fn| {
            if (op_fn.value == .func_type_slice) {
                const args = [_]Dynamic{ lhs, rhs };
                if (op_fn.value.func_type_slice(arena.alloc, &args, null) catch null) |res| return res;
            }
        }
    }
    return null;
}

pub fn eq(a: Dynamic, b: Dynamic) Dynamic {
    if (a.value == .i64_type and b.value == .i64_type) return Dynamic.initBool(a.value.i64_type == b.value.i64_type);
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) {
        if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .eq, .eq)) |res| return Dynamic.initBool(res.toBool());
    }
    if (tryDictBinOp(a, b, "__eq__")) |res| return Dynamic.initBool(res.toBool());
    if (tryDictBinOp(b, a, "__eq__")) |res| return Dynamic.initBool(res.toBool());
    if (b.value == .py_obj_type and a.value != .py_obj_type) {
        if (b.value.py_obj_type) |p| return Dynamic.initBool(@import("python_abi.zig").sundapyBridge.compare(p, a, 2));
        return Dynamic.initBool(a.value == .none_type);
    }
    if (tryDictBinOp(b, a, "__eq__")) |res| return res;
    if (a.value == .py_obj_type) {
        if (a.value.py_obj_type) |p| return Dynamic.initBool(@import("python_abi.zig").sundapyBridge.compare(p, b, 2));
        return Dynamic.initBool(false);
    }
    if (b.value == .py_obj_type) {
        if (b.value.py_obj_type) |p| return Dynamic.initBool(@import("python_abi.zig").sundapyBridge.compare(p, a, 2));
        return Dynamic.initBool(false);
    }
    if (@import("numeric/int.zig").tryWideCmp(.eq, a, b)) |eq_r| return Dynamic.initBool(eq_r);
    switch (a.value) {
        .bool_type => |av| {
            switch (b.value) {
                .bool_type => |bv| return Dynamic.initBool(av == bv),
                .i64_type => |bv| return Dynamic.initBool((if (av) @as(i64, 1) else @as(i64, 0)) == bv),
                .float_type => |bv| return Dynamic.initBool((if (av) @as(f64, 1.0) else @as(f64, 0.0)) == bv),
                else => return Dynamic.initBool(false),
            }
        },
        .i64_type => |av| {
            switch (b.value) {
                .i64_type => |bv| return Dynamic.initBool(av == bv),
                .float_type => |bv| return Dynamic.initBool(@as(f64, @floatFromInt(av)) == bv),
                .bool_type => |bv| return Dynamic.initBool(av == (if (bv) @as(i64, 1) else @as(i64, 0))),
                else => return Dynamic.initBool(false),
            }
        },
        .float_type => |av| {
            switch (b.value) {
                .float_type => |bv| return Dynamic.initBool(av == bv),
                .i64_type => |bv| return Dynamic.initBool(av == @as(f64, @floatFromInt(bv))),
                .bool_type => |bv| return Dynamic.initBool(av == (if (bv) @as(f64, 1.0) else @as(f64, 0.0))),
                else => return Dynamic.initBool(false),
            }
        },
        .str_type => |av| {
            switch (b.value) {
                .str_type => |bv| return Dynamic.initBool(std.mem.eql(u8, av, bv)),
                .bytes_type => |bv| return Dynamic.initBool(std.mem.eql(u8, av, bv)),
                else => return Dynamic.initBool(false),
            }
        },
        .bytes_type => |av| {
            switch (b.value) {
                .bytes_type => |bv| return Dynamic.initBool(std.mem.eql(u8, av, bv)),
                .bytearray_type => |bv| return Dynamic.initBool(std.mem.eql(u8, av, bv.list.items)),
                .str_type => |bv| return Dynamic.initBool(std.mem.eql(u8, av, bv)),
                else => return Dynamic.initBool(false),
            }
        },
        .bytearray_type => |av| {
            switch (b.value) {
                .bytearray_type => |bv| return Dynamic.initBool(std.mem.eql(u8, av.list.items, bv.list.items)),
                .bytes_type => |bv| return Dynamic.initBool(std.mem.eql(u8, av.list.items, bv)),
                else => return Dynamic.initBool(false),
            }
        },
        .none_type => {
            switch (b.value) {
                .none_type => return Dynamic.initBool(true),
                else => return Dynamic.initBool(false),
            }
        },
        .ellipsis_type => {
            switch (b.value) {
                .ellipsis_type => return Dynamic.initBool(true),
                else => return Dynamic.initBool(false),
            }
        },
        .py_obj_type => |obj| {
            if (obj) |p| return Dynamic.initBool(@import("python_abi.zig").sundapyBridge.compare(p, b, 2));
            return Dynamic.initBool(false);
        },
        .zig_obj_type => {
            if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .eq, .eq)) |res| return Dynamic.initBool(res.toBool());
            if (b.value == .zig_obj_type) {
                return Dynamic.initBool(a.value.zig_obj_type.ptr == b.value.zig_obj_type.ptr);
            }
            return Dynamic.initBool(false);
        },
        .list_type => |av| {
            switch (b.value) {
                .list_type => |bv| {
                    if (av.items.items.len != bv.items.items.len) return Dynamic.initBool(false);
                    for (av.items.items, bv.items.items) |elem_a, elem_b| {
                        if (!eq(elem_a, elem_b).toBool()) return Dynamic.initBool(false);
                    }
                    return Dynamic.initBool(true);
                },
                else => return Dynamic.initBool(false),
            }
        },
        .tuple_type => |av| {
            switch (b.value) {
                .tuple_type => |bv| {
                    if (av.items.len != bv.items.len) return Dynamic.initBool(false);
                    for (av.items, bv.items) |elem_a, elem_b| {
                        if (!eq(elem_a, elem_b).toBool()) return Dynamic.initBool(false);
                    }
                    return Dynamic.initBool(true);
                },
                else => return Dynamic.initBool(false),
            }
        },
        .dict_type => |av| {
            switch (b.value) {
                .dict_type => |bv| {
                    if (av.map == bv.map) return Dynamic.initBool(true);
                    if (@intFromPtr(av.lock_state) < @intFromPtr(bv.lock_state)) {
                        av.lock();
                        bv.lock();
                    } else {
                        bv.lock();
                        av.lock();
                    }
                    defer {
                        av.unlock();
                        bv.unlock();
                    }
                    if (av.map.count() != bv.map.count()) return Dynamic.initBool(false);
                    var it = av.map.iterator();
                    while (it.next()) |entry| {
                        const val_b = bv.getNoLock(entry.value_ptr.key) orelse return Dynamic.initBool(false);
                        if (!eq(entry.value_ptr.value, val_b).toBool()) return Dynamic.initBool(false);
                    }
                    return Dynamic.initBool(true);
                },
                else => return Dynamic.initBool(false),
            }
        },
        .set_type => |av| {
            switch (b.value) {
                .set_type => |bv| {
                    if (av.items.items.len != bv.items.items.len) return Dynamic.initBool(false);
                    var lk = @import("set.zig").Set.Lookup.init(arena.alloc, bv.items.items) catch {
                        for (av.items.items) |elem_a| {
                            if (!bv.contains(elem_a)) return Dynamic.initBool(false);
                        }
                        return Dynamic.initBool(true);
                    };
                    defer lk.deinit();
                    for (av.items.items) |elem_a| {
                        if (!lk.contains(elem_a)) return Dynamic.initBool(false);
                    }
                    return Dynamic.initBool(true);
                },
                else => return Dynamic.initBool(false),
            }
        },
        else => return Dynamic.initBool(false),
    }
}

pub fn neq(a: Dynamic, b: Dynamic) Dynamic {
    if (a.value == .i64_type and b.value == .i64_type) return Dynamic.initBool(a.value.i64_type != b.value.i64_type);
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) {
        if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .ne, .ne)) |res| return Dynamic.initBool(res.toBool());
    }
    if (tryDictBinOp(a, b, "__ne__")) |res| return Dynamic.initBool(res.toBool());
    if (a.value == .py_obj_type) {
        if (a.value.py_obj_type) |p| return Dynamic.initBool(@import("python_abi.zig").sundapyBridge.compare(p, b, 3));
        return Dynamic.initBool(b.value != .none_type);
    }
    if (b.value == .py_obj_type) {
        if (b.value.py_obj_type) |p| return Dynamic.initBool(@import("python_abi.zig").sundapyBridge.compare(p, a, 3));
        return Dynamic.initBool(a.value != .none_type);
    }
    const res = eq(a, b);
    return Dynamic.initBool(!res.value.bool_type);
}

inline fn isIntOrBool(d: Dynamic) bool {
    return switch (d.value) {
        .i64_type, .i32_type, .i16_type, .i8_type,
        .u64_type, .u32_type, .u16_type, .u8_type,
        .bool_type => true,
        else => false,
    };
}

inline fn isNumOrBool(d: Dynamic) bool {
    return isIntOrBool(d) or d.value == .float_type;
}

pub inline fn lt(a: Dynamic, b: Dynamic) Dynamic {
    if (a.value == .i64_type and b.value == .i64_type) return Dynamic.initBool(a.value.i64_type < b.value.i64_type);
    if (a.value == .float_type and b.value == .float_type) return Dynamic.initBool(a.value.float_type < b.value.float_type);
    return ltSlow(a, b);
}
noinline fn ltSlow(a: Dynamic, b: Dynamic) Dynamic {
    if (@import("numeric/int.zig").tryWideCmp(.lt, a, b)) |r| return Dynamic.initBool(r);
    if (isIntOrBool(a) and isIntOrBool(b)) return Dynamic.initBool(a.toInt() < b.toInt());
    if (isNumOrBool(a) and isNumOrBool(b)) return Dynamic.initBool(a.toFloat() < b.toFloat());
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) { if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .lt, .gt)) |res| return Dynamic.initBool(res.toBool()); }
    if (tryDictBinOp(a, b, "__lt__")) |res| return res;
    if (tryDictBinOp(b, a, "__gt__")) |res| return res;
    if (a.value == .py_obj_type) { if (a.value.py_obj_type) |p| return Dynamic.initBool(@import("python_abi.zig").sundapyBridge.compare(p, b, 0)); }
    if (b.value == .py_obj_type) { if (b.value.py_obj_type) |p| return Dynamic.initBool(@import("python_abi.zig").sundapyBridge.compare(p, a, 4)); }
    if (a.value == .str_type and b.value == .str_type) return Dynamic.initBool(std.mem.lessThan(u8, a.value.str_type, b.value.str_type));
    std.debug.panic("TypeError: '<' not supported between instances\n", .{});
}

pub inline fn gt(a: Dynamic, b: Dynamic) Dynamic {
    if (a.value == .i64_type and b.value == .i64_type) return Dynamic.initBool(a.value.i64_type > b.value.i64_type);
    if (a.value == .float_type and b.value == .float_type) return Dynamic.initBool(a.value.float_type > b.value.float_type);
    return gtSlow(a, b);
}
noinline fn gtSlow(a: Dynamic, b: Dynamic) Dynamic {
    if (@import("numeric/int.zig").tryWideCmp(.gt, a, b)) |r| return Dynamic.initBool(r);
    if (isIntOrBool(a) and isIntOrBool(b)) return Dynamic.initBool(a.toInt() > b.toInt());
    if (isNumOrBool(a) and isNumOrBool(b)) return Dynamic.initBool(a.toFloat() > b.toFloat());
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) { if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .gt, .lt)) |res| return Dynamic.initBool(res.toBool()); }
    if (tryDictBinOp(a, b, "__gt__")) |res| return res;
    if (tryDictBinOp(b, a, "__lt__")) |res| return res;
    if (a.value == .py_obj_type) { if (a.value.py_obj_type) |p| return Dynamic.initBool(@import("python_abi.zig").sundapyBridge.compare(p, b, 4)); }
    if (b.value == .py_obj_type) { if (b.value.py_obj_type) |p| return Dynamic.initBool(@import("python_abi.zig").sundapyBridge.compare(p, a, 0)); }
    if (a.value == .str_type and b.value == .str_type) return Dynamic.initBool(std.mem.lessThan(u8, b.value.str_type, a.value.str_type));
    std.debug.panic("TypeError: '>' not supported between instances\n", .{});
}

pub inline fn le(a: Dynamic, b: Dynamic) Dynamic {
    if (a.value == .i64_type and b.value == .i64_type) return Dynamic.initBool(a.value.i64_type <= b.value.i64_type);
    if (a.value == .float_type and b.value == .float_type) return Dynamic.initBool(a.value.float_type <= b.value.float_type);
    return leSlow(a, b);
}
noinline fn leSlow(a: Dynamic, b: Dynamic) Dynamic {
    if (@import("numeric/int.zig").tryWideCmp(.le, a, b)) |r| return Dynamic.initBool(r);
    if (isIntOrBool(a) and isIntOrBool(b)) return Dynamic.initBool(a.toInt() <= b.toInt());
    if (isNumOrBool(a) and isNumOrBool(b)) return Dynamic.initBool(a.toFloat() <= b.toFloat());
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) { if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .le, .ge)) |res| return Dynamic.initBool(res.toBool()); }
    if (tryDictBinOp(a, b, "__le__")) |res| return res;
    if (tryDictBinOp(b, a, "__ge__")) |res| return res;
    if (tryDictBinOp(a, b, "__lt__")) |res| return if (res.toBool()) res else eq(a, b);
    if (a.value == .py_obj_type) { if (a.value.py_obj_type) |p| return Dynamic.initBool(@import("python_abi.zig").sundapyBridge.compare(p, b, 1)); }
    if (b.value == .py_obj_type) { if (b.value.py_obj_type) |p| return Dynamic.initBool(@import("python_abi.zig").sundapyBridge.compare(p, a, 5)); }
    if (a.value == .str_type and b.value == .str_type) return Dynamic.initBool(std.mem.lessThan(u8, a.value.str_type, b.value.str_type) or std.mem.eql(u8, a.value.str_type, b.value.str_type));
    std.debug.panic("TypeError: '<=' not supported between instances\n", .{});
}

pub inline fn ge(a: Dynamic, b: Dynamic) Dynamic {
    if (a.value == .i64_type and b.value == .i64_type) return Dynamic.initBool(a.value.i64_type >= b.value.i64_type);
    if (a.value == .float_type and b.value == .float_type) return Dynamic.initBool(a.value.float_type >= b.value.float_type);
    return geSlow(a, b);
}
noinline fn geSlow(a: Dynamic, b: Dynamic) Dynamic {
    if (@import("numeric/int.zig").tryWideCmp(.ge, a, b)) |r| return Dynamic.initBool(r);
    if (isIntOrBool(a) and isIntOrBool(b)) return Dynamic.initBool(a.toInt() >= b.toInt());
    if (isNumOrBool(a) and isNumOrBool(b)) return Dynamic.initBool(a.toFloat() >= b.toFloat());
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) { if (@import("dynamic/zig_obj.zig").tryBinOp(a, b, .ge, .le)) |res| return Dynamic.initBool(res.toBool()); }
    if (tryDictBinOp(a, b, "__ge__")) |res| return res;
    if (tryDictBinOp(b, a, "__le__")) |res| return res;
    if (tryDictBinOp(a, b, "__lt__")) |res| return Dynamic.initBool(!res.toBool());
    if (a.value == .py_obj_type) { if (a.value.py_obj_type) |p| return Dynamic.initBool(@import("python_abi.zig").sundapyBridge.compare(p, b, 5)); }
    if (b.value == .py_obj_type) { if (b.value.py_obj_type) |p| return Dynamic.initBool(@import("python_abi.zig").sundapyBridge.compare(p, a, 1)); }
    if (a.value == .str_type and b.value == .str_type) return Dynamic.initBool(std.mem.lessThan(u8, b.value.str_type, a.value.str_type) or std.mem.eql(u8, a.value.str_type, b.value.str_type));
    std.debug.panic("TypeError: '>=' not supported between instances of '{s}' and '{s}'\n", .{@tagName(a.value), @tagName(b.value)});
}


pub fn contains(collection: Dynamic, item: Dynamic) Dynamic {
    switch (collection.value) {
        .list_type => |lv| {
            for (lv.items.items) |elem| {
                if (eq(elem, item).toBool()) return Dynamic.initBool(true);
            }
            return Dynamic.initBool(false);
        },
        .tuple_type => |tv| {
            for (tv.items) |elem| {
                if (eq(elem, item).toBool()) return Dynamic.initBool(true);
            }
            return Dynamic.initBool(false);
        },
        .str_type => |sv| {
            const sub = switch (item.value) {
                .str_type => |s| s,
                .bytes_type => |b| b,
                else => return Dynamic.initBool(false),
            };
            return Dynamic.initBool(std.mem.indexOf(u8, sv, sub) != null);
        },
        .bytes_type => |bv| {
            const sub = switch (item.value) {
                .bytes_type => |b| b,
                .str_type => |s| s,
                else => return Dynamic.initBool(false),
            };
            return Dynamic.initBool(std.mem.indexOf(u8, bv, sub) != null);
        },
        .dict_type => |dv| {
            if (dv.get(Dynamic.initStr("__contains__"))) |c_fn| {
                if (c_fn.value == .func_type_slice) {
                    const args = [_]Dynamic{ collection, item };
                    if (c_fn.value.func_type_slice(arena.alloc, &args, null) catch null) |res| return res;
                }
            }
            return Dynamic.initBool(dv.get(item) != null);
        },
        .set_type => |sv| return Dynamic.initBool(sv.contains(item)),
        .frozenset_type => |fv| {
            for (fv.items) |elem| {
                if (eq(elem, item).toBool()) return Dynamic.initBool(true);
            }
            return Dynamic.initBool(false);
        },
        .range_type => |r| {
            if (item.value == .i64_type) {
                const val = item.value.i64_type;
                if (r.step > 0) {
                    if (val >= r.start and val < r.stop) {
                        const diff: u64 = @as(u64, @bitCast(val)) -% @as(u64, @bitCast(r.start));
                        if (diff % @as(u64, @intCast(r.step)) == 0) return Dynamic.initBool(true);
                    }
                } else if (r.step < 0) {
                    if (val <= r.start and val > r.stop) {
                        const diff: u64 = @as(u64, @bitCast(r.start)) -% @as(u64, @bitCast(val));
                        if (diff % @as(u64, @abs(r.step)) == 0) return Dynamic.initBool(true);
                    }
                }
            }
            return Dynamic.initBool(false);
        },
        .zig_obj_type => |zo| {
            if (zo.vtable.bin_op(zo.ptr, .contains, item) catch null) |res| {
                if (!(res.value == .str_type and std.mem.eql(u8, res.value.str_type, "NotImplemented"))) {
                    return Dynamic.initBool(res.toBool());
                }
            }
            if (zo.vtable.unary_op(zo.ptr, .iter) catch null) |it_obj| {
                const pep = @import("dynamic/pep_objects.zig");
                const args = [_]Dynamic{it_obj};
                while (true) {
                    const elem = pep.builtin_next_try(arena.alloc, &args) catch break;
                    if (eq(elem, item).toBool()) return Dynamic.initBool(true);
                }
            }
            return Dynamic.initBool(false);
        },
        .py_obj_type => |obj| {
            if (obj == null) return Dynamic.initBool(false);
            const dispatch = @import("dynamic_dispatch.zig");
            const alloc = arena.alloc;
            const cfn = dispatch.getAbiAttribute(collection, "__contains__");
            if (!cfn.isNone()) {
                const args = [_]Dynamic{item};
                if (dispatch.builtin_call(cfn, alloc, &args, null) catch null) |res| {
                    return Dynamic.initBool(res.toBool());
                }
            }
            const pep = @import("dynamic/pep_objects.zig");
            const it_obj = pep.builtin_iter(alloc, &[_]Dynamic{collection});
            if (!it_obj.isNone()) {
                const args = [_]Dynamic{it_obj};
                while (true) {
                    const elem = pep.builtin_next_try(alloc, &args) catch break;
                    if (eq(elem, item).toBool()) return Dynamic.initBool(true);
                }
            }
            return Dynamic.initBool(false);
        },
        else => return Dynamic.initBool(false),
    }
}

pub fn notContains(collection: Dynamic, item: Dynamic) Dynamic {
    return Dynamic.initBool(!contains(collection, item).toBool());
}
