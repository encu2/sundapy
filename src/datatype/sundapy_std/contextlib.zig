const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn nc_enter(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    return a[0].value.dict_type.get(Dynamic.initStr("_enter_result")) orelse Dynamic.initNone();
}

fn nc_exit(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initBool(false);
}

fn closing_enter(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    return a[0].value.dict_type.get(Dynamic.initStr("_thing")) orelse Dynamic.initNone();
}

fn closing_exit(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return Dynamic.initBool(false);
    const s = a[0].value.dict_type;
    if (s.get(Dynamic.initStr("_do_close"))) |do_close_fn| {
        if (do_close_fn.value == .func_type_slice) {
            _ = do_close_fn.value.func_type_slice(alloc, a, null) catch {};
            return Dynamic.initBool(false);
        }
    }
    const thing = s.get(Dynamic.initStr("_thing")) orelse return Dynamic.initBool(false);
    if (thing.value == .dict_type) {
        if (thing.value.dict_type.get(Dynamic.initStr("close"))) |c_fn| {
            if (c_fn.value == .func_type_slice) {
                _ = c_fn.value.func_type_slice(alloc, &.{thing}, null) catch {};
            } else {
                _ = c_fn.builtin_call(alloc, &.{thing}, null) catch {};
            }
        }
    }
    return Dynamic.initBool(false);
}

pub fn contextmanager(func: anytype) Dynamic {
    return Dynamic.fromAny(func);
}

pub fn closing(thing: anytype) Dynamic {
    const T = @TypeOf(thing);
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("_thing"), Dynamic.fromAny(thing));

    if (comptime T != Dynamic and @typeInfo(T) == .@"struct" and @hasDecl(T, "close")) {
        if (alloc.create(T) catch null) |ptr| {
            ptr.* = thing;
            d.setSubscript(Dynamic.initStr("_ptr"), Dynamic{ .value = .{ .py_obj_type = ptr } });
            const H = struct {
                fn do_close(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
                    if (args.len < 1 or args[0].value != .dict_type) return Dynamic.initBool(false);
                    const self_dict = args[0].value.dict_type;
                    if (self_dict.get(Dynamic.initStr("_ptr"))) |p_dyn| {
                        if (p_dyn.value == .py_obj_type and p_dyn.value.py_obj_type != null) {
                            const p: *T = @ptrCast(@alignCast(p_dyn.value.py_obj_type));
                            _ = p.close() catch {};
                        }
                    }
                    return Dynamic.initBool(false);
                }
            };
            d.setSubscript(Dynamic.initStr("_do_close"), Dynamic{ .value = .{ .func_type_slice = H.do_close } });
        }
    }

    d.setSubscript(Dynamic.initStr("__enter__"), Dynamic{ .value = .{ .func_type_slice = closing_enter } });
    d.setSubscript(Dynamic.initStr("__exit__"), Dynamic{ .value = .{ .func_type_slice = closing_exit } });
    return d;
}

fn suppress_enter(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initNone();
}

fn suppress_exit(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initBool(true);
}

pub fn suppress(exceptions: anytype) Dynamic {
    _ = exceptions;
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("__enter__"), Dynamic{ .value = .{ .func_type_slice = suppress_enter } });
    d.setSubscript(Dynamic.initStr("__exit__"), Dynamic{ .value = .{ .func_type_slice = suppress_exit } });
    return d;
}

pub fn nullcontext(enter_result: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("_enter_result"), Dynamic.fromAny(enter_result));
    d.setSubscript(Dynamic.initStr("__enter__"), Dynamic{ .value = .{ .func_type_slice = nc_enter } });
    d.setSubscript(Dynamic.initStr("__exit__"), Dynamic{ .value = .{ .func_type_slice = nc_exit } });
    return d;
}

pub fn redirect_stdout(target: anytype) Dynamic {
    return Dynamic.fromAny(target);
}

pub fn redirect_stderr(target: anytype) Dynamic {
    return Dynamic.fromAny(target);
}

pub fn ExitStack() Dynamic {
    const alloc = std.heap.c_allocator;
    return Dynamic.initDict(alloc);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "contextmanager")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return contextmanager(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "closing")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return closing(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "suppress")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return suppress(if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "nullcontext")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return nullcontext(if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "ExitStack")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return ExitStack(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
