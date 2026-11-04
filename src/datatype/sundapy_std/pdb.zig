const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const bdb = @import("bdb.zig");

pub fn set_trace() void {}

pub fn post_mortem(t_arg: anytype) void {
    _ = t_arg;
}

pub fn pm() void {}

pub fn run(statement: anytype, globals: anytype, locals: anytype) void {
    _ = statement; _ = globals; _ = locals;
}

pub fn runeval(expression: anytype, globals: anytype, locals: anytype) Dynamic {
    _ = expression; _ = globals; _ = locals;
    return Dynamic.initNone();
}

pub fn runcall(func: anytype, args: anytype) Dynamic {
    _ = func; _ = args;
    return Dynamic.initNone();
}

fn dyn_set_trace(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    set_trace();
    return Dynamic.initNone();
}

fn dyn_post_mortem(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0) post_mortem(args[0]) else post_mortem(Dynamic.initNone());
    return Dynamic.initNone();
}

fn dyn_pm(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    pm();
    return Dynamic.initNone();
}

fn dyn_run(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const stmt = if (args.len > 0) args[0] else Dynamic.initStr("");
    const gl = if (args.len > 1) args[1] else Dynamic.initNone();
    const lc = if (args.len > 2) args[2] else Dynamic.initNone();
    run(stmt, gl, lc);
    return Dynamic.initNone();
}

fn dyn_runeval(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const expr = if (args.len > 0) args[0] else Dynamic.initStr("");
    const gl = if (args.len > 1) args[1] else Dynamic.initNone();
    const lc = if (args.len > 2) args[2] else Dynamic.initNone();
    return runeval(expr, gl, lc);
}

pub fn Pdb() Dynamic {
    var d = bdb.Bdb();
    _ = d.setDynamicItem(Dynamic.initStr("run"), Dynamic{ .value = .{ .func_type_slice = dyn_run } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("runeval"), Dynamic{ .value = .{ .func_type_slice = dyn_runeval } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("set_trace"), Dynamic{ .value = .{ .func_type_slice = dyn_set_trace } }) catch {};
    return d;
}

fn dyn_Pdb_ctor(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Pdb();
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "set_trace")) return Dynamic{ .value = .{ .func_type_slice = dyn_set_trace } };
    if (std.mem.eql(u8, attr, "post_mortem")) return Dynamic{ .value = .{ .func_type_slice = dyn_post_mortem } };
    if (std.mem.eql(u8, attr, "pm")) return Dynamic{ .value = .{ .func_type_slice = dyn_pm } };
    if (std.mem.eql(u8, attr, "run")) return Dynamic{ .value = .{ .func_type_slice = dyn_run } };
    if (std.mem.eql(u8, attr, "runeval")) return Dynamic{ .value = .{ .func_type_slice = dyn_runeval } };
    if (std.mem.eql(u8, attr, "Pdb")) return Dynamic{ .value = .{ .func_type_slice = dyn_Pdb_ctor } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
