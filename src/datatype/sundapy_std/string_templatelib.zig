const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const pep = @import("datatype/dynamic/pep_objects.zig");

pub fn Interpolation(value_arg: anytype, expr_arg: anytype, conv_arg: anytype, spec_arg: anytype) Dynamic {
    const val = Dynamic.fromAny(value_arg);
    const expr_d = Dynamic.fromAny(expr_arg);
    const conv_d = Dynamic.fromAny(conv_arg);
    const spec_d = Dynamic.fromAny(spec_arg);
    const expr = if (expr_d.value == .str_type) expr_d.value.str_type else "";
    const conv: ?[]const u8 = if (conv_d.value == .str_type) conv_d.value.str_type else null;
    const spec = if (spec_d.value == .str_type) spec_d.value.str_type else "";
    return pep.makeInterpolation(val, expr, conv, spec);
}

pub fn Template(args_val: anytype) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    const d = Dynamic.fromAny(args_val);
    if (d.value == .list_type) return pep.makeTemplateVarArgs(alloc, d.value.list_type.items.items);
    if (d.value == .tuple_type) return pep.makeTemplateVarArgs(alloc, d.value.tuple_type.items);
    return pep.makeTemplateVarArgs(alloc, &[_]Dynamic{d});
}

fn dynInterpolation(_: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    var expr: []const u8 = "";
    var conv: ?[]const u8 = null;
    var spec: []const u8 = "";
    if (args.len > 1 and args[1].value == .str_type) expr = args[1].value.str_type;
    if (args.len > 2 and args[2].value == .str_type) conv = args[2].value.str_type;
    if (args.len > 3 and args[3].value == .str_type) spec = args[3].value.str_type;
    if (kw) |k| if (k.value == .dict_type) {
        if (k.value.dict_type.get(Dynamic.initStr("expression"))) |v| if (v.value == .str_type) { expr = v.value.str_type; };
        if (k.value.dict_type.get(Dynamic.initStr("conversion"))) |v| {
            conv = if (v.value == .str_type) v.value.str_type else null;
        }
        if (k.value.dict_type.get(Dynamic.initStr("format_spec"))) |v| if (v.value == .str_type) { spec = v.value.str_type; };
    };
    return pep.makeInterpolation(args[0], expr, conv, spec);
}

fn dynTemplate(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return pep.makeTemplateVarArgs(alloc, args);
}

var cached_mod: ?Dynamic = null;

pub fn get_module_dict() Dynamic {
    if (cached_mod) |m| return m;
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("Template"), builtin_getattr("Template"));
    d.setSubscript(Dynamic.initStr("Interpolation"), builtin_getattr("Interpolation"));
    cached_mod = d;
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Template")) return Dynamic{ .value = .{ .func_type_slice = dynTemplate } };
    if (std.mem.eql(u8, attr, "Interpolation")) return Dynamic{ .value = .{ .func_type_slice = dynInterpolation } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
