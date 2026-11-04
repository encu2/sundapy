const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const parser = @import("toml_parser.zig");

fn extractSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

pub fn loads(s_arg: anytype) anyerror!Dynamic {
    const s = extractSlice(Dynamic.fromAny(s_arg));
    const alloc = std.heap.c_allocator;
    var p = parser.TomlParser.init(s, alloc);
    return p.parse();
}

pub fn load(fp: anytype) anyerror!Dynamic {
    var dyn_fp = Dynamic.fromAny(fp);
    const alloc = std.heap.c_allocator;
    const read_fn = dyn_fp.builtin_getattr("read");
    if (read_fn.value != .none_type) {
        const data = try read_fn.builtin_call(alloc, &[_]Dynamic{}, null);
        return loads(data);
    }
    if (dyn_fp.value == .str_type or dyn_fp.value == .bytes_type) {
        const path = extractSlice(dyn_fp);
        var threaded = std.Io.Threaded.init(alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        const content = try std.Io.Dir.cwd().readFileAlloc(io, path, alloc, @enumFromInt(64 * 1024 * 1024));
        defer alloc.free(content);
        return loads(content);
    }
    return error.TypeError;
}

fn dyn_loads(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    return loads(args[0]);
}

fn dyn_load(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    return load(args[0]);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "loads")) return Dynamic{ .value = .{ .func_type_slice = dyn_loads } };
    if (std.mem.eql(u8, attr, "load")) return Dynamic{ .value = .{ .func_type_slice = dyn_load } };
    if (std.mem.eql(u8, attr, "TOMLDecodeError")) return Dynamic.initStr("TOMLDecodeError");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
