const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn makeModuleSpec(name: []const u8) Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("name"), Dynamic.initStr(alloc.dupe(u8, name) catch name));
    d.setSubscript(Dynamic.initStr("origin"), Dynamic.initStr("built-in"));
    d.setSubscript(Dynamic.initStr("has_location"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("submodule_search_locations"), Dynamic.initNone());
    d.setSubscript(Dynamic.initStr("loader"), Dynamic.initNone());
    return d;
}

fn fn_find_spec(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return Dynamic.initNone();
    const name_d = a[0];
    const name: []const u8 = switch (name_d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => return Dynamic.initNone(),
    };
    if (name.len == 0) return Dynamic.initNone();
    return makeModuleSpec(name);
}

fn getUtilDict() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("find_spec"), Dynamic{ .value = .{ .func_type_slice = fn_find_spec } });
    d.setSubscript(Dynamic.initStr("spec_from_file_location"), Dynamic{ .value = .{ .func_type_slice = fn_find_spec } });
    d.setSubscript(Dynamic.initStr("module_from_spec"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (a.len == 0 or a[0].value != .dict_type) return Dynamic.initNone();
            const nm = a[0].value.dict_type.get(Dynamic.initStr("name")) orelse Dynamic.initStr("module");
            var mod = Dynamic.initDict(std.heap.c_allocator);
            mod.setSubscript(Dynamic.initStr("__name__"), nm);
            return mod;
        }
    }.f } });
    return d;
}

pub const util = struct {
    pub fn find_spec(name_arg: anytype, pkg_arg: anytype) Dynamic {
        _ = pkg_arg;
        const name_d = Dynamic.fromAny(name_arg);
        const name: []const u8 = switch (name_d.value) {
            .str_type => |s| s,
            .bytes_type => |b| b,
            else => return Dynamic.initNone(),
        };
        if (name.len == 0) return Dynamic.initNone();
        return makeModuleSpec(name);
    }

    pub fn builtin_getattr(attr: []const u8) Dynamic {
        if (std.mem.eql(u8, attr, "find_spec")) return Dynamic{ .value = .{ .func_type_slice = fn_find_spec } };
        if (std.mem.eql(u8, attr, "spec_from_file_location")) return Dynamic{ .value = .{ .func_type_slice = fn_find_spec } };
        return Dynamic.initNone();
    }
};

pub fn import_module(name_arg: anytype, package_arg: anytype) Dynamic {
    _ = package_arg;
    return Dynamic.fromAny(name_arg);
}

pub fn reload(module_arg: anytype) Dynamic {
    return Dynamic.fromAny(module_arg);
}

pub fn invalidate_caches() void {}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "import_module")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return import_module(a[0], if (a.len > 1) a[1] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "reload")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return reload(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "invalidate_caches")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { invalidate_caches(); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "util")) return getUtilDict();
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
