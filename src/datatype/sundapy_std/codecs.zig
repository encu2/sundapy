const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const BOM_UTF8 = "\xef\xbb\xbf";
pub const BOM_UTF16 = "\xff\xfe";
pub const BOM_UTF32 = "\xff\xfe\x00\x00";

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn rot13(s: []const u8, alloc: std.mem.Allocator) []const u8 {
    var out = alloc.alloc(u8, s.len) catch return s;
    for (s, 0..) |c, i| {
        out[i] = if (c >= 'a' and c <= 'z')
            'a' + (c - 'a' + 13) % 26
        else if (c >= 'A' and c <= 'Z')
            'A' + (c - 'A' + 13) % 26
        else
            c;
    }
    return out;
}

pub fn encode(obj: anytype, encoding: anytype, errors: anytype) Dynamic {
    _ = errors;
    const d = Dynamic.fromAny(obj);
    const s = toSlice(d);
    const enc = toSlice(Dynamic.fromAny(encoding));
    const alloc = std.heap.c_allocator;
    if (std.ascii.eqlIgnoreCase(enc, "rot_13") or std.ascii.eqlIgnoreCase(enc, "rot13") or std.ascii.eqlIgnoreCase(enc, "rot-13")) {
        return Dynamic.initStr(rot13(s, alloc));
    }
    if (std.ascii.eqlIgnoreCase(enc, "hex") or std.ascii.eqlIgnoreCase(enc, "hex_codec")) {
        return (@import("binascii.zig").hexlify(d) catch Dynamic{ .value = .{ .bytes_type = "" } });
    }
    if (std.ascii.eqlIgnoreCase(enc, "base64") or std.ascii.eqlIgnoreCase(enc, "base64_codec")) {
        return (@import("binascii.zig").b2a_base64(d) catch Dynamic{ .value = .{ .bytes_type = "" } });
    }
    return Dynamic{ .value = .{ .bytes_type = s } };
}

pub fn decode(obj: anytype, encoding: anytype, errors: anytype) Dynamic {
    _ = errors;
    const d = Dynamic.fromAny(obj);
    const s = toSlice(d);
    const enc = toSlice(Dynamic.fromAny(encoding));
    const alloc = std.heap.c_allocator;
    if (std.ascii.eqlIgnoreCase(enc, "rot_13") or std.ascii.eqlIgnoreCase(enc, "rot13") or std.ascii.eqlIgnoreCase(enc, "rot-13")) {
        return Dynamic.initStr(rot13(s, alloc));
    }
    if (std.ascii.eqlIgnoreCase(enc, "hex") or std.ascii.eqlIgnoreCase(enc, "hex_codec")) {
        return (@import("binascii.zig").unhexlify(d) catch Dynamic{ .value = .{ .bytes_type = "" } });
    }
    if (std.ascii.eqlIgnoreCase(enc, "base64") or std.ascii.eqlIgnoreCase(enc, "base64_codec")) {
        return (@import("binascii.zig").a2b_base64(d) catch Dynamic{ .value = .{ .bytes_type = "" } });
    }
    return Dynamic.initStr(s);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "BOM_UTF8")) return Dynamic{ .value = .{ .bytes_type = BOM_UTF8 } };
    if (std.mem.eql(u8, attr, "BOM_UTF16")) return Dynamic{ .value = .{ .bytes_type = BOM_UTF16 } };
    if (std.mem.eql(u8, attr, "BOM_UTF32")) return Dynamic{ .value = .{ .bytes_type = BOM_UTF32 } };
    if (std.mem.eql(u8, attr, "encode")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (a.len < 1) return error.TypeError;
        return encode(a[0], if (a.len > 1) a[1] else Dynamic.initStr("utf-8"), if (a.len > 2) a[2] else Dynamic.initStr("strict"));
    } }.f } };
    if (std.mem.eql(u8, attr, "decode")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (a.len < 1) return error.TypeError;
        return decode(a[0], if (a.len > 1) a[1] else Dynamic.initStr("utf-8"), if (a.len > 2) a[2] else Dynamic.initStr("strict"));
    } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
