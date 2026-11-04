const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn reprDepth(d: Dynamic, alloc: std.mem.Allocator, level: usize) Dynamic {
    return switch (d.value) {
        .str_type => |s| {
            if (s.len > 30) {
                const head = s[0..13];
                const tail = s[s.len - 14 ..];
                const res = std.fmt.allocPrint(alloc, "'{s}...{s}'", .{ head, tail }) catch return Dynamic.initStr("''");
                return Dynamic.initStr(res);
            }
            return d.builtin_repr(alloc);
        },
        .list_type => |l| {
            if (level == 0 and l.items.items.len > 0) return Dynamic.initStr("[...]");
            var buf = std.ArrayList(u8).empty;
            buf.append(alloc, '[') catch unreachable;
            const max_n: usize = 6;
            const count = @min(l.items.items.len, max_n);
            for (l.items.items[0..count], 0..) |it, idx| {
                if (idx > 0) buf.appendSlice(alloc, ", ") catch unreachable;
                buf.appendSlice(alloc, reprDepth(it, alloc, level - 1).value.str_type) catch unreachable;
            }
            if (l.items.items.len > max_n) buf.appendSlice(alloc, ", ...") catch unreachable;
            buf.append(alloc, ']') catch unreachable;
            return Dynamic.initStr(buf.toOwnedSlice(alloc) catch "[]");
        },
        .tuple_type => |t| {
            if (level == 0 and t.items.len > 0) return Dynamic.initStr("(...)");
            var buf = std.ArrayList(u8).empty;
            buf.append(alloc, '(') catch unreachable;
            const max_n: usize = 6;
            const count = @min(t.items.len, max_n);
            for (t.items[0..count], 0..) |it, idx| {
                if (idx > 0) buf.appendSlice(alloc, ", ") catch unreachable;
                buf.appendSlice(alloc, reprDepth(it, alloc, level - 1).value.str_type) catch unreachable;
            }
            if (t.items.len > max_n) {
                buf.appendSlice(alloc, ", ...") catch unreachable;
            } else if (t.items.len == 1) {
                buf.append(alloc, ',') catch unreachable;
            }
            buf.append(alloc, ')') catch unreachable;
            return Dynamic.initStr(buf.toOwnedSlice(alloc) catch "()");
        },
        .dict_type => |dt| {
            if (level == 0 and dt.count() > 0) return Dynamic.initStr("{...}");
            var buf = std.ArrayList(u8).empty;
            buf.append(alloc, '{') catch unreachable;
            const max_n: usize = 4;
            var it = dt.map.iterator();
            var idx: usize = 0;
            while (it.next()) |entry| {
                if (idx >= max_n) {
                    buf.appendSlice(alloc, ", ...") catch unreachable;
                    break;
                }
                if (idx > 0) buf.appendSlice(alloc, ", ") catch unreachable;
                buf.appendSlice(alloc, reprDepth(entry.value_ptr.key, alloc, level - 1).value.str_type) catch unreachable;
                buf.appendSlice(alloc, ": ") catch unreachable;
                buf.appendSlice(alloc, reprDepth(entry.value_ptr.value, alloc, level - 1).value.str_type) catch unreachable;
                idx += 1;
            }
            buf.append(alloc, '}') catch unreachable;
            return Dynamic.initStr(buf.toOwnedSlice(alloc) catch "{}");
        },
        else => d.builtin_repr(alloc),
    };
}

pub fn repr(obj: anytype) Dynamic {
    const d = Dynamic.fromAny(obj);
    const alloc = std.heap.c_allocator;
    return reprDepth(d, alloc, 6);
}

fn rl_repr(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return Dynamic.initStr("");
    return repr(a[1]);
}

pub fn Repr() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("repr"), Dynamic{ .value = .{ .func_type_slice = rl_repr } });
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "repr")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return repr(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "Repr")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Repr(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
