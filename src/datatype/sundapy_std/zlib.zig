const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");
const zig_obj = @import("datatype/dynamic/zig_obj.zig");
const buffer_mod = @import("datatype/dynamic/buffer.zig");
const codec = @import("deflate_codec.zig");

pub const Z_NO_COMPRESSION: i64 = 0;
pub const Z_BEST_SPEED: i64 = 1;
pub const Z_BEST_COMPRESSION: i64 = 9;
pub const Z_DEFAULT_COMPRESSION: i64 = -1;
pub const DEFLATED: i64 = 8;
pub const MAX_WBITS: i64 = 15;

fn toSlice(d: Dynamic) []const u8 {
    return buffer_mod.extractRawBytes(d) orelse "";
}

pub fn crc32(data_arg: anytype, val_arg: anytype) Dynamic {
    const data = toSlice(Dynamic.fromAny(data_arg));
    const v_dyn = Dynamic.fromAny(val_arg);
    const init_crc: u32 = if (v_dyn.value == .none_type) 0 else @truncate(@as(u64, @bitCast(v_dyn.toInt())));
    var h = std.hash.Crc32.init();
    h.crc = ~init_crc;
    h.update(data);
    return Dynamic.initInt(@intCast(h.final()));
}

pub fn adler32(data_arg: anytype, val_arg: anytype) Dynamic {
    const data = toSlice(Dynamic.fromAny(data_arg));
    const v_dyn = Dynamic.fromAny(val_arg);
    const init_adler: u32 = if (v_dyn.value == .none_type) 1 else @truncate(@as(u64, @bitCast(v_dyn.toInt())));
    var h = std.hash.Adler32{ .adler = init_adler };
    h.update(data);
    return Dynamic.initInt(@intCast(h.adler));
}

pub fn compress(data_arg: anytype, level_arg: anytype) anyerror!Dynamic {
    _ = level_arg;
    const src = toSlice(Dynamic.fromAny(data_arg));
    const out = try codec.compressZlib(arena.alloc, src);
    return .{ .value = .{ .bytes_type = out } };
}

pub fn decompress(data_arg: anytype, wbits_arg: anytype) anyerror!Dynamic {
    _ = wbits_arg;
    const src = toSlice(Dynamic.fromAny(data_arg));
    if (src.len == 0) return .{ .value = .{ .bytes_type = "" } };
    const out = try codec.decompressZlib(arena.alloc, src);
    return .{ .value = .{ .bytes_type = out } };
}

pub const CompressObj = struct {
    pub const __sundapy_class_name__: []const u8 = "Compress";
    buf: std.ArrayList(u8) = .empty,
    alloc: std.mem.Allocator,

    pub fn deinit(self: *CompressObj) void { self.buf.deinit(self.alloc); }

    pub fn compress(self: *CompressObj, data: Dynamic) anyerror!Dynamic {
        try self.buf.appendSlice(self.alloc, toSlice(data));
        return .{ .value = .{ .bytes_type = "" } };
    }

    pub fn flush(self: *CompressObj) anyerror!Dynamic {
        const out = try codec.compressZlib(arena.alloc, self.buf.items);
        self.buf.clearRetainingCapacity();
        return .{ .value = .{ .bytes_type = out } };
    }
};

pub const DecompressObj = struct {
    pub const __sundapy_class_name__: []const u8 = "Decompress";
    buf: std.ArrayList(u8) = .empty,
    alloc: std.mem.Allocator,

    pub fn deinit(self: *DecompressObj) void { self.buf.deinit(self.alloc); }

    pub fn decompress(self: *DecompressObj, data: Dynamic) anyerror!Dynamic {
        try self.buf.appendSlice(self.alloc, toSlice(data));
        return .{ .value = .{ .bytes_type = "" } };
    }

    pub fn flush(self: *DecompressObj) anyerror!Dynamic {
        if (self.buf.items.len == 0) return .{ .value = .{ .bytes_type = "" } };
        const out = try codec.decompressZlib(arena.alloc, self.buf.items);
        self.buf.clearRetainingCapacity();
        return .{ .value = .{ .bytes_type = out } };
    }
};

pub fn compressobj() anyerror!Dynamic {
    const alloc = arena.alloc;
    const obj = try alloc.create(CompressObj);
    obj.* = .{ .alloc = alloc };
    return zig_obj.initZigObjPtr(CompressObj, obj);
}

pub fn decompressobj() anyerror!Dynamic {
    const alloc = arena.alloc;
    const obj = try alloc.create(DecompressObj);
    obj.* = .{ .alloc = alloc };
    return zig_obj.initZigObjPtr(DecompressObj, obj);
}

fn dyn_compress(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const lvl = if (args.len > 1) args[1] else Dynamic.initInt(Z_DEFAULT_COMPRESSION);
    return compress(args[0], lvl);
}

fn dyn_decompress(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const wb = if (args.len > 1) args[1] else Dynamic.initInt(MAX_WBITS);
    return decompress(args[0], wb);
}

fn dyn_crc32(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return crc32(args[0], if (args.len > 1) args[1] else Dynamic.initInt(0));
}

fn dyn_adler32(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return adler32(args[0], if (args.len > 1) args[1] else Dynamic.initInt(1));
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "compress")) return .{ .value = .{ .func_type_slice = dyn_compress } };
    if (std.mem.eql(u8, attr, "decompress")) return .{ .value = .{ .func_type_slice = dyn_decompress } };
    if (std.mem.eql(u8, attr, "compressobj")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return compressobj(); } }.f } };
    if (std.mem.eql(u8, attr, "decompressobj")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return decompressobj(); } }.f } };
    if (std.mem.eql(u8, attr, "crc32")) return .{ .value = .{ .func_type_slice = dyn_crc32 } };
    if (std.mem.eql(u8, attr, "adler32")) return .{ .value = .{ .func_type_slice = dyn_adler32 } };
    if (std.mem.eql(u8, attr, "Z_NO_COMPRESSION")) return Dynamic.initInt(Z_NO_COMPRESSION);
    if (std.mem.eql(u8, attr, "Z_BEST_SPEED")) return Dynamic.initInt(Z_BEST_SPEED);
    if (std.mem.eql(u8, attr, "Z_BEST_COMPRESSION")) return Dynamic.initInt(Z_BEST_COMPRESSION);
    if (std.mem.eql(u8, attr, "Z_DEFAULT_COMPRESSION")) return Dynamic.initInt(Z_DEFAULT_COMPRESSION);
    if (std.mem.eql(u8, attr, "DEFLATED")) return Dynamic.initInt(DEFLATED);
    if (std.mem.eql(u8, attr, "MAX_WBITS")) return Dynamic.initInt(MAX_WBITS);
    if (std.mem.eql(u8, attr, "error")) return Dynamic.initStr("ZlibError");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
