const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const Callback = struct {
    func: Dynamic,
    args: []Dynamic,
    kwargs: ?Dynamic,
};

var mutex: std.atomic.Mutex = .unlocked;
var callbacks = std.ArrayList(Callback).empty;
var alloc_storage: ?std.mem.Allocator = null;

fn getAlloc() std.mem.Allocator {
    if (alloc_storage == null) {
        alloc_storage = std.heap.c_allocator;
    }
    return alloc_storage.?;
}

fn dynFuncEql(a: Dynamic, b: Dynamic) bool {
    if (a.value == .func_type_0 and b.value == .func_type_0) return a.value.func_type_0 == b.value.func_type_0;
    if (a.value == .func_type_1 and b.value == .func_type_1) return a.value.func_type_1 == b.value.func_type_1;
    if (a.value == .func_type_2 and b.value == .func_type_2) return a.value.func_type_2 == b.value.func_type_2;
    if (a.value == .func_type_3 and b.value == .func_type_3) return a.value.func_type_3 == b.value.func_type_3;
    if (a.value == .func_type_4 and b.value == .func_type_4) return a.value.func_type_4 == b.value.func_type_4;
    if (a.value == .func_type_slice and b.value == .func_type_slice) return a.value.func_type_slice == b.value.func_type_slice;
    if (a.value == .py_obj_type and b.value == .py_obj_type) return a.value.py_obj_type == b.value.py_obj_type;
    return false;
}

pub fn register(func_arg: anytype, args_arg: anytype, kwargs_arg: anytype) Dynamic {
    const fn_d = Dynamic.fromAny(func_arg);
    _ = kwargs_arg;
    const alloc = getAlloc();
    var arg_items = std.ArrayList(Dynamic).empty;
    const args_d = Dynamic.fromAny(args_arg);
    if (args_d.value == .list_type) {
        for (args_d.value.list_type.items.items) |it| {
            arg_items.append(alloc, it) catch {};
        }
    }

    while (!mutex.tryLock()) {}
    defer mutex.unlock();

    callbacks.append(alloc, Callback{
        .func = fn_d,
        .args = arg_items.toOwnedSlice(alloc) catch &.{},
        .kwargs = null,
    }) catch {};
    return fn_d;
}

pub fn unregister(func_arg: anytype) void {
    const fn_d = Dynamic.fromAny(func_arg);
    while (!mutex.tryLock()) {}
    defer mutex.unlock();

    var i: usize = callbacks.items.len;
    while (i > 0) {
        i -= 1;
        if (dynFuncEql(callbacks.items[i].func, fn_d)) {
            _ = callbacks.orderedRemove(i);
        }
    }
}

pub fn _ncallbacks() i64 {
    while (!mutex.tryLock()) {}
    defer mutex.unlock();
    return @intCast(callbacks.items.len);
}

pub fn _clear() void {
    while (!mutex.tryLock()) {}
    defer mutex.unlock();
    callbacks.clearRetainingCapacity();
}

pub fn _run_exitfuncs() void {
    const alloc = getAlloc();
    while (true) {
        while (!mutex.tryLock()) {}
        const maybe_cb = callbacks.pop();
        mutex.unlock();
        if (maybe_cb) |cb| {
            _ = cb.func.builtin_call(alloc, cb.args, cb.kwargs) catch {};
        } else {
            break;
        }
    }
}


fn dyn_register(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const fn_d = args[0];
    const rest = args[1..];
    while (!mutex.tryLock()) {}
    defer mutex.unlock();

    const args_copy = alloc.alloc(Dynamic, rest.len) catch return fn_d;
    @memcpy(args_copy, rest);

    try callbacks.append(alloc, Callback{
        .func = fn_d,
        .args = args_copy,
        .kwargs = kwargs,
    });
    return fn_d;
}

fn dyn_unregister(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0) unregister(args[0]);
    return Dynamic.initNone();
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "register")) return Dynamic{ .value = .{ .func_type_slice = dyn_register } };
    if (std.mem.eql(u8, attr, "unregister")) return Dynamic{ .value = .{ .func_type_slice = dyn_unregister } };
    if (std.mem.eql(u8, attr, "_ncallbacks")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(_ncallbacks()); } }.f } };
    if (std.mem.eql(u8, attr, "_clear")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { _clear(); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "_run_exitfuncs")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { _run_exitfuncs(); return Dynamic.initNone(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
