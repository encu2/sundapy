const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const encoder = @import("json_encoder.zig");
const decoder = @import("json_decoder.zig");

fn extractSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

pub const BufferWriter = struct {
    list: *std.ArrayList(u8),
    alloc: std.mem.Allocator,

    pub fn writeByte(self: *BufferWriter, b: u8) !void {
        try self.list.append(self.alloc, b);
    }
    pub fn writeAll(self: *BufferWriter, s: []const u8) !void {
        try self.list.appendSlice(self.alloc, s);
    }
    pub fn print(self: *BufferWriter, comptime fmt: []const u8, args: anytype) !void {
        var buf: [128]u8 = undefined;
        if (std.fmt.bufPrint(&buf, fmt, args)) |s| {
            try self.list.appendSlice(self.alloc, s);
        } else |_| {
            const s = try std.fmt.allocPrint(self.alloc, fmt, args);
            defer self.alloc.free(s);
            try self.list.appendSlice(self.alloc, s);
        }
    }
};

pub fn dumps(obj: anytype) anyerror!Dynamic {
    return dumps_indent(obj, Dynamic.initNone());
}

pub fn dumps_indent(obj: anytype, indent_arg: anytype) anyerror!Dynamic {
    const dyn_obj = Dynamic.fromAny(obj);
    const ind_dyn = Dynamic.fromAny(indent_arg);
    const indent_spaces: usize = if (ind_dyn.value == .i64_type) @intCast(@min(@max(0, ind_dyn.value.i64_type), 64)) else 0;

    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(u8).empty;
    defer list.deinit(alloc);

    var writer = BufferWriter{ .list = &list, .alloc = alloc };
    try encoder.encodeValue(dyn_obj, &writer, alloc, 0, indent_spaces);

    const out_slice = try list.toOwnedSlice(alloc);
    return Dynamic.initStr(out_slice);
}

pub fn loads(s_arg: anytype) anyerror!Dynamic {
    const s = extractSlice(Dynamic.fromAny(s_arg));
    const alloc = std.heap.c_allocator;
    return decoder.decode(s, alloc);
}

pub fn dump(obj: anytype, fp_arg: anytype) anyerror!void {
    const s_dyn = try dumps(obj);
    const alloc = std.heap.c_allocator;
    defer if (s_dyn.value == .str_type) alloc.free(s_dyn.value.str_type);
    const fp = Dynamic.fromAny(fp_arg);
    const w = fp.builtin_getattr("write");
    if (!w.isNone()) _ = try w.builtin_call(alloc, &[_]Dynamic{s_dyn}, null);
}

pub fn load(fp_arg: anytype) anyerror!Dynamic {
    const fp = Dynamic.fromAny(fp_arg);
    const alloc = std.heap.c_allocator;
    const r = fp.builtin_getattr("read");
    if (!r.isNone()) {
        const data = try r.builtin_call(alloc, &[_]Dynamic{}, null);
        return loads(data);
    }
    return loads(fp);
}

fn dyn_dumps(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    if (args.len == 0) return error.TypeError;
    var indent: Dynamic = Dynamic.initNone();
    if (args.len > 1) {
        indent = args[1];
    } else if (kwargs != null and kwargs.?.value == .dict_type) {
        if (kwargs.?.value.dict_type.get(Dynamic.initStr("indent"))) |v| {
            indent = v;
        }
    }
    return dumps_indent(args[0], indent);
}

fn dyn_loads(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    return loads(args[0]);
}

fn dyn_dump(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    try dump(args[0], args[1]);
    return Dynamic.initNone();
}

fn dyn_load(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return load(args[0]);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "dumps")) return Dynamic{ .value = .{ .func_type_slice = dyn_dumps } };
    if (std.mem.eql(u8, attr, "loads")) return Dynamic{ .value = .{ .func_type_slice = dyn_loads } };
    if (std.mem.eql(u8, attr, "dump")) return Dynamic{ .value = .{ .func_type_slice = dyn_dump } };
    if (std.mem.eql(u8, attr, "load")) return Dynamic{ .value = .{ .func_type_slice = dyn_load } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
