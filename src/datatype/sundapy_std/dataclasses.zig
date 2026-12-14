const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub fn dataclass(cls: anytype) Dynamic {
    var d = Dynamic.fromAny(cls);
    if (d.value == .dict_type) {
        d.setSubscript(Dynamic.initStr("__dataclass_fields__"), Dynamic.initDict(std.heap.c_allocator));
    }
    return d;
}

pub fn field(kwargs: anytype) Dynamic {
    return Dynamic.fromAny(kwargs);
}

pub fn asdict(obj: anytype) Dynamic {
    const d = Dynamic.fromAny(obj);
    if (d.value == .dict_type) return d;
    const alloc = std.heap.c_allocator;
    return Dynamic.initDict(alloc);
}

pub fn astuple(obj: anytype) Dynamic {
    const d = Dynamic.fromAny(obj);
    if (d.value == .tuple_type) return d;
    const items: []const Dynamic = &.{};
    return Dynamic{ .value = .{ .tuple_type = .{ .items = items } } };
}

fn replace_impl(alloc: std.mem.Allocator, obj: Dynamic, kw: ?Dynamic) Dynamic {
    if (obj.value != .dict_type) return obj;
    var copy_d = Dynamic.initDict(alloc);

    obj.value.dict_type.lock();
    var it = obj.value.dict_type.map.iterator();
    while (it.next()) |entry| {
        copy_d.setSubscript(entry.value_ptr.key, entry.value_ptr.value);
    }
    obj.value.dict_type.unlock();

    if (kw) |k| {
        if (k.value == .dict_type) {
            k.value.dict_type.lock();
            var kit = k.value.dict_type.map.iterator();
            while (kit.next()) |kentry| {
                copy_d.setSubscript(kentry.value_ptr.key, kentry.value_ptr.value);
            }
            k.value.dict_type.unlock();
        }
    }
    return copy_d;
}

pub fn is_dataclass(obj: anytype) bool {
    const d = Dynamic.fromAny(obj);
    if (d.value != .dict_type) return false;
    const s = d.value.dict_type;
    return s.get(Dynamic.initStr("__dataclass_fields__")) != null or s.get(Dynamic.initStr("__dataclass__")) != null;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "dataclass")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return dataclass(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "field")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return field(if (kw) |k| k else if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "asdict")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return asdict(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "astuple")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return astuple(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "is_dataclass")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return Dynamic.initBool(is_dataclass(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "replace")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(alloc: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return replace_impl(alloc, if (a.len > 0) a[0] else Dynamic.initNone(), kw); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
