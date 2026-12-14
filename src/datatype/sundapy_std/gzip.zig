const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");
const buffer_mod = @import("datatype/dynamic/buffer.zig");
const codec = @import("deflate_codec.zig");

fn toSlice(d: Dynamic) []const u8 {
    return buffer_mod.extractRawBytes(d) orelse "";
}

pub fn compress(data_arg: anytype, compresslevel_arg: anytype) anyerror!Dynamic {
    _ = compresslevel_arg;
    const src = toSlice(Dynamic.fromAny(data_arg));
    const out = try codec.compressGzip(arena.alloc, src);
    return .{ .value = .{ .bytes_type = out } };
}

pub fn decompress(data_arg: anytype) anyerror!Dynamic {
    const src = toSlice(Dynamic.fromAny(data_arg));
    if (src.len == 0) return .{ .value = .{ .bytes_type = "" } };
    const out = try codec.decompressGzip(arena.alloc, src);
    return .{ .value = .{ .bytes_type = out } };
}

pub const GzipFile = struct {
    data: []const u8,
    pos: usize = 0,

    pub fn read(self: *GzipFile, size_arg: anytype) Dynamic {
        const d = Dynamic.fromAny(size_arg);
        const req_len = d.toInt();
        const alloc = arena.alloc;

        if (self.pos >= self.data.len) return .{ .value = .{ .bytes_type = "" } };
        const avail = self.data.len - self.pos;
        const take: usize = if (req_len < 0)
            avail
        else
            @min(avail, std.math.cast(usize, req_len) orelse avail);
        const end_pos = self.pos + take;
        const chunk = self.data[self.pos..end_pos];
        self.pos = end_pos;
        return .{ .value = .{ .bytes_type = alloc.dupe(u8, chunk) catch chunk } };
    }
};

pub fn open(filename_arg: anytype, mode_arg: anytype, compresslevel_arg: anytype) anyerror!Dynamic {
    _ = compresslevel_arg;
    const fn_str = toSlice(Dynamic.fromAny(filename_arg));
    const mode_str = toSlice(Dynamic.fromAny(mode_arg));
    const is_write = std.mem.indexOfScalar(u8, mode_str, 'w') != null or std.mem.indexOfScalar(u8, mode_str, 'a') != null;
    const alloc = arena.alloc;

    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("_filename"), Dynamic.initStr(try alloc.dupe(u8, fn_str)));
    try d.dictSet(Dynamic.initStr("read"), .{ .value = .{ .func_type_slice = dyn_gf_read } });
    try d.dictSet(Dynamic.initStr("write"), .{ .value = .{ .func_type_slice = dyn_gf_write } });
    try d.dictSet(Dynamic.initStr("close"), .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initNone(); } }.f } });

    if (!is_write) {
        var threaded = std.Io.Threaded.init(alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        var dir = std.Io.Dir.cwd();
        const raw = dir.readFileAlloc(io, fn_str, alloc, @enumFromInt(128 * 1024 * 1024)) catch return error.OSError;
        defer alloc.free(raw);
        const decompressed = try decompress(Dynamic{ .value = .{ .bytes_type = raw } });
        const gf = try alloc.create(GzipFile);
        gf.* = .{ .data = toSlice(decompressed) };
        try d.dictSet(Dynamic.initStr("_ptr"), Dynamic.initObject(gf));
    }
    return d;
}

fn dyn_gf_write(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .dict_type) return Dynamic.initInt(0);
    const fn_str = if (args[0].dictGet(Dynamic.initStr("_filename")) catch null) |f| toSlice(f) else return Dynamic.initInt(0);
    const comp = try compress(args[1], Dynamic.initInt(9));
    const bytes = toSlice(comp);
    defer if (comp.value == .bytes_type) alloc.free(bytes);
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var dir = std.Io.Dir.cwd();
    dir.writeFile(io, .{ .sub_path = fn_str, .data = bytes }) catch return error.OSError;
    return Dynamic.initInt(@intCast(toSlice(args[1]).len));
}

fn dyn_gf_read(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |ptr_dyn| {
            if (ptr_dyn.value == .py_obj_type and ptr_dyn.value.py_obj_type != null) {
                const gf: *GzipFile = @ptrCast(@alignCast(ptr_dyn.value.py_obj_type));
                const s = if (args.len > 1) args[1] else Dynamic.initInt(-1);
                return gf.read(s);
            }
        }
    }
    return .{ .value = .{ .bytes_type = "" } };
}

fn dyn_compress(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return compress(args[0], if (args.len > 1) args[1] else Dynamic.initInt(9));
}

fn dyn_decompress(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return decompress(args[0]);
}

fn dyn_open(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return open(args[0], if (args.len > 1) args[1] else Dynamic.initStr("rb"), if (args.len > 2) args[2] else Dynamic.initInt(9));
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "compress")) return .{ .value = .{ .func_type_slice = dyn_compress } };
    if (std.mem.eql(u8, attr, "decompress")) return .{ .value = .{ .func_type_slice = dyn_decompress } };
    if (std.mem.eql(u8, attr, "open")) return .{ .value = .{ .func_type_slice = dyn_open } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
