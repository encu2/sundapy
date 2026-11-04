const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

var current_dict: ?Dynamic = null;
var warn_mutex: std.atomic.Mutex = .unlocked;

fn lockMutex() void {
    while (!warn_mutex.tryLock()) std.atomic.spinLoopHint();
}

fn log_len(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1) return error.TypeError;
    const s = a[0].value.dict_type;
    const items_dyn = s.get(Dynamic.initStr("_items")) orelse return Dynamic.initInt(0);
    return Dynamic.initInt(@intCast(items_dyn.value.list_type.items.items.len));
}

fn log_getitem(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    const s = a[0].value.dict_type;
    const items_dyn = s.get(Dynamic.initStr("_items")) orelse return error.IndexError;
    const list = items_dyn.value.list_type.items;
    var idx = a[1].toInt();
    const n = @as(i64, @intCast(list.items.len));
    if (idx < 0) idx += n;
    if (idx < 0 or idx >= n) return error.IndexError;
    return list.items[@intCast(idx)];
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
                var l = items_dyn.value.list_type;
                l.items.append(alloc, msg) catch {};
                s.put(Dynamic.initStr("_items"), Dynamic{ .value = .{ .list_type = l } }) catch {};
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

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "warn")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { warn(a[0], if (a.len > 1) a[1] else Dynamic.initNone()); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "simplefilter")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { simplefilter(a[0], if (a.len > 1) a[1] else Dynamic.initNone()); return Dynamic.initNone(); } }.f } };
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
