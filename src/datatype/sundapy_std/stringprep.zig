const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toCodePoint(d: Dynamic) u21 {
    switch (d.value) {
        .i64_type => |v| {
            if (v >= 0 and v <= 0x10FFFF) return @intCast(v);
            return 0;
        },
        .str_type => |s| {
            if (s.len == 0) return 0;
            const len = std.unicode.utf8ByteSequenceLength(s[0]) catch 1;
            if (len <= s.len) {
                return std.unicode.utf8Decode(s[0..len]) catch s[0];
            }
            return s[0];
        },
        .bytes_type => |b| {
            if (b.len == 0) return 0;
            return b[0];
        },
        else => return 0,
    }
}

pub fn in_table_a1(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    if (cp >= 0x0221 and cp <= 0x0233) return true;
    if (cp >= 0x0370 and cp <= 0x0373) return true;
    if (cp == 0x0378 or cp == 0x0379) return true;
    if (cp >= 0x037F and cp <= 0x0383) return true;
    if (cp == 0x038B or cp == 0x038D or cp == 0x03A2) return true;
    if (cp >= 0x0530 and cp <= 0x0560) return true;
    if (cp >= 0x0588 and cp <= 0x058E) return true;
    if (cp >= 0xE000 and cp <= 0xF8FF) return false;
    return false;
}

pub fn in_table_b1(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    return cp == 0x00AD or cp == 0x1806 or cp == 0x200B or cp == 0x2060 or
        (cp >= 0xFE00 and cp <= 0xFE0F) or cp == 0xFEFF;
}

pub fn in_table_b2(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    if (cp >= 'A' and cp <= 'Z') return true;
    if (cp >= 0x00C0 and cp <= 0x00D6) return true;
    if (cp >= 0x00D8 and cp <= 0x00DE) return true;
    if (cp >= 0x0100 and cp <= 0x012F and (cp % 2 == 0)) return true;
    if (cp == 0x00DF or cp == 0x03C2) return true;
    return false;
}

pub fn in_table_c11(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    return cp == 0x0020;
}

pub fn in_table_c12(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    return cp == 0x00A0 or cp == 0x1680 or (cp >= 0x2000 and cp <= 0x200B) or
        cp == 0x202F or cp == 0x205F or cp == 0x3000;
}

pub fn in_table_c21(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    return (cp <= 0x001F) or (cp == 0x007F);
}

pub fn in_table_c22(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    if (cp >= 0x0080 and cp <= 0x009F) return true;
    if (cp == 0x06DD or cp == 0x070F or cp == 0x180E) return true;
    if (cp == 0x200E or cp == 0x200F or (cp >= 0x202A and cp <= 0x202E)) return true;
    if (cp >= 0x2061 and cp <= 0x2063) return true;
    if (cp >= 0x206A and cp <= 0x206F) return true;
    if (cp == 0xFEFF) return true;
    if (cp >= 0xFFF9 and cp <= 0xFFFC) return true;
    if (cp >= 0x1D173 and cp <= 0x1D17A) return true;
    return false;
}

pub fn in_table_c3(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    return (cp >= 0xE000 and cp <= 0xF8FF) or
        (cp >= 0xF0000 and cp <= 0xFFFFD) or
        (cp >= 0x100000 and cp <= 0x10FFFD);
}

pub fn in_table_c4(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    if (cp >= 0xFDD0 and cp <= 0xFDEF) return true;
    if ((cp & 0xFFFE) == 0xFFFE) return true;
    return false;
}

pub fn in_table_c5(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    return cp >= 0xD800 and cp <= 0xDFFF;
}

pub fn in_table_c6(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    return cp >= 0xFFF9 and cp <= 0xFFFD;
}

pub fn in_table_c7(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    return cp >= 0x2FF0 and cp <= 0x2FFB;
}

pub fn in_table_c8(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    if (cp == 0x0340 or cp == 0x0341) return true;
    if (cp == 0x200E or cp == 0x200F) return true;
    if (cp >= 0x202A and cp <= 0x202E) return true;
    if (cp >= 0x206A and cp <= 0x206F) return true;
    return false;
}

pub fn in_table_c9(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    return cp == 0xE0001 or (cp >= 0xE0020 and cp <= 0xE007F);
}

pub fn in_table_d1(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    if (cp >= 0x05BE and cp <= 0x05EA) return true;
    if (cp >= 0x05F0 and cp <= 0x05F4) return true;
    if (cp >= 0x0600 and cp <= 0x0652) return true;
    if (cp >= 0x0660 and cp <= 0x06FF) return true;
    if (cp >= 0x0710 and cp <= 0x074A) return true;
    if (cp >= 0x0780 and cp <= 0x07B1) return true;
    if (cp >= 0xFB1D and cp <= 0xFD3D) return true;
    if (cp >= 0xFD50 and cp <= 0xFDFB) return true;
    if (cp >= 0xFE70 and cp <= 0xFEFC) return true;
    return false;
}

pub fn in_table_d2(code_arg: anytype) bool {
    const cp = toCodePoint(Dynamic.fromAny(code_arg));
    if (cp >= 0x0041 and cp <= 0x005A) return true;
    if (cp >= 0x0061 and cp <= 0x007A) return true;
    if (cp >= 0x00AA and cp <= 0x00BA) return true;
    if (cp >= 0x00C0 and cp <= 0x00D6) return true;
    if (cp >= 0x00D8 and cp <= 0x00F6) return true;
    if (cp >= 0x00F8 and cp <= 0x02B8) return true;
    return false;
}

fn wrapPred(comptime f: anytype) *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic {
    return struct {
        fn call(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (a.len == 0) return Dynamic.initBool(false);
            return Dynamic.initBool(f(a[0]));
        }
    }.call;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "in_table_a1")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_a1) } };
    if (std.mem.eql(u8, attr, "in_table_b1")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_b1) } };
    if (std.mem.eql(u8, attr, "in_table_b2")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_b2) } };
    if (std.mem.eql(u8, attr, "in_table_c11")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_c11) } };
    if (std.mem.eql(u8, attr, "in_table_c12")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_c12) } };
    if (std.mem.eql(u8, attr, "in_table_c21")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_c21) } };
    if (std.mem.eql(u8, attr, "in_table_c22")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_c22) } };
    if (std.mem.eql(u8, attr, "in_table_c3")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_c3) } };
    if (std.mem.eql(u8, attr, "in_table_c4")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_c4) } };
    if (std.mem.eql(u8, attr, "in_table_c5")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_c5) } };
    if (std.mem.eql(u8, attr, "in_table_c6")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_c6) } };
    if (std.mem.eql(u8, attr, "in_table_c7")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_c7) } };
    if (std.mem.eql(u8, attr, "in_table_c8")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_c8) } };
    if (std.mem.eql(u8, attr, "in_table_c9")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_c9) } };
    if (std.mem.eql(u8, attr, "in_table_d1")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_d1) } };
    if (std.mem.eql(u8, attr, "in_table_d2")) return Dynamic{ .value = .{ .func_type_slice = wrapPred(in_table_d2) } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
