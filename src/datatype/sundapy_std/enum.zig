const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn createEnumMember(alloc: std.mem.Allocator, name: []const u8, value: i64) Dynamic {
    var m = Dynamic.initDict(alloc);
    m.setSubscript(Dynamic.initStr("name"), Dynamic.initStr(alloc.dupe(u8, name) catch name));
    m.setSubscript(Dynamic.initStr("value"), Dynamic.initInt(value));
    return m;
}

fn enum_call(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    const self_dict = a[0].value.dict_type;
    const target_val = a[1].toInt();
    self_dict.lock();
    defer self_dict.unlock();
    var it = self_dict.map.iterator();
    while (it.next()) |entry| {
        const val_dyn = entry.value_ptr.value;
        if (val_dyn.value == .dict_type and val_dyn.value.dict_type.lock_state != self_dict.lock_state) {
            if (val_dyn.value.dict_type.get(Dynamic.initStr("value"))) |v| {
                if (v.toInt() == target_val) {
                    return val_dyn;
                }
            }
        }
    }
    return error.ValueError;
}

fn enum_factory(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    const class_name = toSlice(a[0]);
    const members_arg = a[1];

    var cls = Dynamic.initDict(alloc);
    cls.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    cls.setSubscript(Dynamic.initStr("__call__"), Dynamic{ .value = .{ .func_type_slice = enum_call } });
    cls.setSubscript(Dynamic.initStr("__name__"), Dynamic.initStr(alloc.dupe(u8, class_name) catch class_name));

    if (members_arg.value == .list_type) {
        for (members_arg.value.list_type.items.items, 0..) |m, idx| {
            const m_name = toSlice(m);
            const member_val = @as(i64, @intCast(idx + 1));
            const member_obj = createEnumMember(alloc, m_name, member_val);
            cls.setSubscript(Dynamic.initStr(alloc.dupe(u8, m_name) catch m_name), member_obj);
        }
    } else if (members_arg.value == .tuple_type) {
        for (members_arg.value.tuple_type.items, 0..) |m, idx| {
            const m_name = toSlice(m);
            const member_val = @as(i64, @intCast(idx + 1));
            const member_obj = createEnumMember(alloc, m_name, member_val);
            cls.setSubscript(Dynamic.initStr(alloc.dupe(u8, m_name) catch m_name), member_obj);
        }
    } else if (members_arg.value == .str_type) {
        var it = std.mem.tokenizeAny(u8, members_arg.value.str_type, " ,");
        var idx: i64 = 1;
        while (it.next()) |tok| {
            const member_obj = createEnumMember(alloc, tok, idx);
            cls.setSubscript(Dynamic.initStr(alloc.dupe(u8, tok) catch tok), member_obj);
            idx += 1;
        }
    }
    return cls;
}

var auto_counter: std.atomic.Value(usize) = .init(1);
pub fn auto() Dynamic {
    return Dynamic.initInt(@intCast(auto_counter.fetchAdd(1, .acq_rel)));
}

pub fn unique(enumeration: anytype) Dynamic {
    return Dynamic.fromAny(enumeration);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Enum") or std.mem.eql(u8, attr, "IntEnum") or std.mem.eql(u8, attr, "Flag") or std.mem.eql(u8, attr, "IntFlag")) {
        return Dynamic{ .value = .{ .func_type_slice = enum_factory } };
    }
    if (std.mem.eql(u8, attr, "auto")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return auto(); } }.f } };
    if (std.mem.eql(u8, attr, "unique")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return unique(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
