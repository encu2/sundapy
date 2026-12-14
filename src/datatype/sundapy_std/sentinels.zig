const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const pep = @import("datatype/dynamic/pep_objects.zig");
const arena = @import("datatype/arena.zig");

pub fn sentinel(name_arg: anytype, repr_arg: anytype) anyerror!Dynamic {
    const nm_d = Dynamic.fromAny(name_arg);
    const name = if (nm_d.value == .str_type) nm_d.value.str_type else return error.TypeError;
    const rp_d = Dynamic.fromAny(repr_arg);
    const repr_opt: ?[]const u8 = if (rp_d.value == .str_type) rp_d.value.str_type else null;
    return pep.tryMakeSentinel(arena.alloc, name, repr_opt);
}

fn fn_sentinel(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0 or args[0].value != .str_type) return error.TypeError;
    var repr_opt: ?[]const u8 = null;
    if (args.len > 1 and args[1].value == .str_type) {
        repr_opt = args[1].value.str_type;
    } else if (kwargs) |kw| {
        if (kw.value == .dict_type) {
            if (kw.value.dict_type.get(Dynamic.initStr("repr"))) |r| {
                if (r.value == .str_type) repr_opt = r.value.str_type;
            }
        }
    }
    return pep.tryMakeSentinel(alloc, args[0].value.str_type, repr_opt);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "sentinel") or std.mem.eql(u8, attr, "Sentinel")) {
        return .{ .value = .{ .func_type_slice = fn_sentinel } };
    }
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
