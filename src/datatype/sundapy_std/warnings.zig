const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

const sync = @import("datatype/dynamic/sync.zig");
var current_dict: ?Dynamic = null;
var warn_mutex: sync.Mutex = .{};

fn lockMutex() void {
    warn_mutex.lock();
}

fn log_len(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const items_dyn = s.get(Dynamic.initStr("_items")) orelse return Dynamic.initInt(0);
    if (items_dyn.value != .list_type) return Dynamic.initInt(0);
    return Dynamic.initInt(@intCast(items_dyn.value.list_type.items.items.len));
}

fn log_getitem(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const items_dyn = s.get(Dynamic.initStr("_items")) orelse return error.IndexError;
    if (items_dyn.value != .list_type) return error.IndexError;
    const list = items_dyn.value.list_type.items;
    var idx = a[1].toInt();
    const n = @as(i64, @intCast(list.items.len));
    if (idx < 0) idx += n;
    if (idx < 0 or idx >= n) return error.IndexError;
    const uidx = std.math.cast(usize, idx) orelse return error.IndexError;
    return list.items[uidx];
}

pub fn warn(message_arg: anytype, category_arg: anytype) void {
    _ = category_arg;
    const alloc = std.heap.c_allocator;
    const msg = Dynamic.fromAny(message_arg);
    lockMutex();
    defer warn_mutex.unlock();
    if (current_dict) |d| {
        if (d.value == .dict_type) {
            const s = d.value.dict_type;
            if (s.get(Dynamic.initStr("_items"))) |items_dyn| {
                if (items_dyn.value == .list_type) {
                    var l = items_dyn.value.list_type;
                    l.items.append(alloc, msg) catch {};
                    s.put(Dynamic.initStr("_items"), Dynamic{ .value = .{ .list_type = l } }) catch {};
                }
            }
        }
    }
}

pub fn simplefilter(action: anytype, category: anytype) void {
    _ = action; _ = category;
}

pub fn filterwarnings(action: anytype) void {
    _ = action;
}

fn cw_enter(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    lockMutex();
    defer warn_mutex.unlock();

    var rec_bool = false;
    if (a.len > 0 and a[0].value == .dict_type) {
        if (a[0].value.dict_type.get(Dynamic.initStr("_record"))) |rec| {
            rec_bool = rec.toBool();
        }
        var self_dict = a[0];
        self_dict.setSubscript(Dynamic.initStr("_parent"), current_dict orelse Dynamic.initNone());
    }

    if (rec_bool) {
        var log_dict = Dynamic.initDict(alloc);
        log_dict.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
        log_dict.setSubscript(Dynamic.initStr("_items"), Dynamic.initList(.empty));
        log_dict.setSubscript(Dynamic.initStr("__len__"), Dynamic{ .value = .{ .func_type_slice = log_len } });
        log_dict.setSubscript(Dynamic.initStr("__getitem__"), Dynamic{ .value = .{ .func_type_slice = log_getitem } });
        current_dict = log_dict;
        return log_dict;
    } else {
        current_dict = null;
        return Dynamic.initNone();
    }
}

fn cw_exit(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    lockMutex();
    defer warn_mutex.unlock();
    if (a.len > 0 and a[0].value == .dict_type) {
        if (a[0].value.dict_type.get(Dynamic.initStr("_parent"))) |parent| {
            if (parent.isNone()) {
                current_dict = null;
            } else {
                current_dict = parent;
            }
        } else {
            current_dict = null;
        }
    } else {
        current_dict = null;
    }
    return Dynamic.initBool(false);
}

fn catch_warnings_impl(record_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("_record"), Dynamic.fromAny(record_arg));
    d.setSubscript(Dynamic.initStr("_parent"), Dynamic.initNone());
    d.setSubscript(Dynamic.initStr("__enter__"), Dynamic{ .value = .{ .func_type_slice = cw_enter } });
    d.setSubscript(Dynamic.initStr("__exit__"), Dynamic{ .value = .{ .func_type_slice = cw_exit } });
    return d;
}

fn deprecatedCall(alloc: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (ag.len == 0 or ag[0].value != .dict_type) return error.TypeError;
    const d = ag[0].value.dict_type;
    const msg = d.get(Dynamic.initStr("__deprecated__")) orelse Dynamic.initStr("");
    const cat = d.get(Dynamic.initStr("_category")) orelse Dynamic.initStr("DeprecationWarning");
    const target = d.get(Dynamic.initStr("__wrapped__")) orelse return error.TypeError;
    warn(msg, cat);
    return target.builtin_call(alloc, if (ag.len > 1) ag[1..] else &.{}, kw);
}

fn deprecatedApply(alloc: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (ag.len < 2 or ag[0].value != .dict_type) return error.TypeError;
    const s = ag[0].value.dict_type;
    const msg = s.get(Dynamic.initStr("__deprecated__")) orelse Dynamic.initStr("");
    const cat = s.get(Dynamic.initStr("_category")) orelse Dynamic.initStr("DeprecationWarning");
    const obj = ag[1];
    if (obj.value == .dict_type) {
        _ = obj.value.dict_type.put(Dynamic.initStr("__deprecated__"), msg) catch {};
        return obj;
    }
    var w = Dynamic.initDict(alloc);
    w.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    w.setSubscript(Dynamic.initStr("__deprecated__"), msg);
    w.setSubscript(Dynamic.initStr("_category"), cat);
    w.setSubscript(Dynamic.initStr("__wrapped__"), obj);
    w.setSubscript(Dynamic.initStr("__call__"), Dynamic{ .value = .{ .func_type_slice = deprecatedCall } });
    return w;
}

pub fn deprecated(message_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    var dec = Dynamic.initDict(alloc);
    dec.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    dec.setSubscript(Dynamic.initStr("__deprecated__"), Dynamic.fromAny(message_arg));
    dec.setSubscript(Dynamic.initStr("_category"), Dynamic.initStr("DeprecationWarning"));
    dec.setSubscript(Dynamic.initStr("__call__"), Dynamic{ .value = .{ .func_type_slice = deprecatedApply } });
    return dec;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "warn")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; warn(a[0], if (a.len > 1) a[1] else Dynamic.initNone()); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "simplefilter")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; simplefilter(a[0], if (a.len > 1) a[1] else Dynamic.initNone()); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "filterwarnings")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; filterwarnings(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "deprecated")) return Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
            if (a.len == 0) return error.TypeError;
            const dec = deprecated(a[0]);
            var cat = if (a.len > 1) a[1] else Dynamic.initStr("DeprecationWarning");
            if (kw) |k| if (k.value == .dict_type) {
                if (k.value.dict_type.get(Dynamic.initStr("category"))) |c| cat = c;
            };
            if (dec.value == .dict_type) _ = dec.value.dict_type.put(Dynamic.initStr("_category"), cat) catch {};
            return dec;
        }
    }.f } };
    if (std.mem.eql(u8, attr, "catch_warnings")) return Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
            const rec = if (a.len > 0) a[0] else if (kw) |k| (if (k.value == .dict_type) k.value.dict_type.get(Dynamic.initStr("record")) orelse Dynamic.initBool(false) else Dynamic.initBool(false)) else Dynamic.initBool(false);
            return catch_warnings_impl(rec);
        }
    }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
