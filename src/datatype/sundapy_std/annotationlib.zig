const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const FormatValue: i64 = 1;
pub const FormatForwardRef: i64 = 2;
pub const FormatSource: i64 = 3;

pub fn createFormatClass() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("VALUE"), Dynamic.initInt(FormatValue)) catch {};
    _ = d.dictSet(Dynamic.initStr("FORWARDREF"), Dynamic.initInt(FormatForwardRef)) catch {};
    _ = d.dictSet(Dynamic.initStr("SOURCE"), Dynamic.initInt(FormatSource)) catch {};
    return d;
}

pub fn get_annotations(obj: anytype, globals_arg: anytype, locals_arg: anytype, eval_str_arg: anytype) Dynamic {
    _ = globals_arg; _ = locals_arg; _ = eval_str_arg;
    const d = Dynamic.fromAny(obj);
    const alloc = std.heap.c_allocator;

    if (d.value == .dict_type) {
        if (d.dictGet(Dynamic.initStr("__annotations__")) catch null) |ann| {
            if (ann.value == .dict_type) {
                // Return shallow copy
                var res = Dynamic.initDict(alloc);
                var it = ann.value.dict_type.map.iterator();
                while (it.next()) |entry| {
                    _ = res.dictSet(entry.value_ptr.key, entry.value_ptr.value) catch {};
                }
                return res;
            }
        }
    }
    return Dynamic.initDict(alloc);
}

fn dyn_get_annotations(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return Dynamic.initDict(std.heap.c_allocator);
    const obj = args[0];
    const globals_arg = if (args.len > 1) args[1] else Dynamic.initNone();
    const locals_arg = if (args.len > 2) args[2] else Dynamic.initNone();
    const eval_str_arg = if (args.len > 3) args[3] else Dynamic.initBool(false);
    return get_annotations(obj, globals_arg, locals_arg, eval_str_arg);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Format")) return createFormatClass();
    if (std.mem.eql(u8, attr, "get_annotations")) return Dynamic{ .value = .{ .func_type_slice = dyn_get_annotations } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
