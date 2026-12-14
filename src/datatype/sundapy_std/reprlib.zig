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
            if (level == 0) return Dynamic.initStr(if (l.items.items.len > 0) "[...]" else "[]");
            var buf = std.ArrayList(u8).empty;
            errdefer buf.deinit(alloc);
            buf.append(alloc, '[') catch return Dynamic.initStr("[]");
            const max_n: usize = 6;
            const count = @min(l.items.items.len, max_n);
            for (l.items.items[0..count], 0..) |it, idx| {
                if (idx > 0) buf.appendSlice(alloc, ", ") catch break;
                const sub = reprDepth(it, alloc, level - 1);
                if (sub.value == .str_type) buf.appendSlice(alloc, sub.value.str_type) catch break;
            }
            if (l.items.items.len > max_n) buf.appendSlice(alloc, ", ...") catch {};
            buf.append(alloc, ']') catch {};
            return Dynamic.initStr(buf.toOwnedSlice(alloc) catch "[]");
        },
        .tuple_type => |t| {
            if (level == 0) return Dynamic.initStr(if (t.items.len > 0) "(...)" else "()");
            var buf = std.ArrayList(u8).empty;
            buf.append(alloc, '(') catch return Dynamic.initStr("()");
            const max_n: usize = 6;
            const count = @min(t.items.len, max_n);
            for (t.items[0..count], 0..) |it, idx| {
                if (idx > 0) buf.appendSlice(alloc, ", ") catch break;
                const sub = reprDepth(it, alloc, level - 1);
                if (sub.value == .str_type) buf.appendSlice(alloc, sub.value.str_type) catch break;
            }
            if (t.items.len > max_n) {
                buf.appendSlice(alloc, ", ...") catch {};
            } else if (t.items.len == 1) {
                buf.append(alloc, ',') catch {};
            }
            buf.append(alloc, ')') catch {};
            return Dynamic.initStr(buf.toOwnedSlice(alloc) catch "()");
        },
        .dict_type => |dt| {
            const max_n: usize = 4;
            const Snap = struct { key: Dynamic, value: Dynamic };
            var snap: [max_n]Snap = undefined;
            var snap_len: usize = 0;
            var has_more = false;
            dt.lock();
            const dlen = dt.map.count();
            if (level == 0) {
                dt.unlock();
                return Dynamic.initStr(if (dlen > 0) "{...}" else "{}");
            }
            var it = dt.map.iterator();
            while (it.next()) |entry| {
                if (snap_len >= max_n) {
                    has_more = true;
                    break;
                }
                snap[snap_len] = .{ .key = entry.value_ptr.key, .value = entry.value_ptr.value };
                snap_len += 1;
            }
            dt.unlock();

            var buf = std.ArrayList(u8).empty;
            buf.append(alloc, '{') catch return Dynamic.initStr("{}");
            for (snap[0..snap_len], 0..) |entry, idx| {
                if (idx > 0) buf.appendSlice(alloc, ", ") catch break;
                const rk = reprDepth(entry.key, alloc, level - 1);
                const rv = reprDepth(entry.value, alloc, level - 1);
                if (rk.value == .str_type) buf.appendSlice(alloc, rk.value.str_type) catch break;
                buf.appendSlice(alloc, ": ") catch break;
                if (rv.value == .str_type) buf.appendSlice(alloc, rv.value.str_type) catch break;
            }
            if (has_more) buf.appendSlice(alloc, ", ...") catch {};
            buf.append(alloc, '}') catch {};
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
    if (std.mem.eql(u8, attr, "repr")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return repr(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "Repr")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Repr(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
