const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn split(s_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(s_arg));
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    var tok = std.ArrayList(u8).empty;
    var i: usize = 0;
    var in_token = false;

    while (i < s.len) {
        const c = s[i];
        if (c == ' ' or c == '\t' or c == '\r' or c == '\n') {
            if (in_token) {
                list.append(alloc, Dynamic.initStr(tok.toOwnedSlice(alloc) catch unreachable)) catch unreachable;
                tok = std.ArrayList(u8).empty;
                in_token = false;
            }
            i += 1;
        } else if (c == '\'' or c == '"') {
            in_token = true;
            const quote_char = c;
            i += 1;
            while (i < s.len) {
                const qc = s[i];
                if (qc == '\\' and i + 1 < s.len and (quote_char == '"' or s[i + 1] == quote_char or s[i + 1] == '\\')) {
                    i += 1;
                    tok.append(alloc, s[i]) catch unreachable;
                    i += 1;
                } else if (qc == quote_char) {
                    i += 1;
                    break;
                } else {
                    tok.append(alloc, qc) catch unreachable;
                    i += 1;
                }
            }
        } else if (c == '\\' and i + 1 < s.len) {
            in_token = true;
            i += 1;
            tok.append(alloc, s[i]) catch unreachable;
            i += 1;
        } else {
            in_token = true;
            tok.append(alloc, c) catch unreachable;
            i += 1;
        }
    }
    if (in_token) {
        list.append(alloc, Dynamic.initStr(tok.toOwnedSlice(alloc) catch unreachable)) catch unreachable;
    }
    return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
}

pub fn quote(s_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(s_arg));
    if (s.len == 0) return Dynamic.initStr("''");
    var safe = true;
    for (s) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-' and c != '.' and c != '/' and c != '@' and c != '+' and c != ':') {
            safe = false;
            break;
        }
    }
    if (safe) return Dynamic.initStr(s);
    const alloc = std.heap.c_allocator;
    var res = std.ArrayList(u8).empty;
    res.append(alloc, '\'') catch unreachable;
    for (s) |c| {
        if (c == '\'') {
            res.appendSlice(alloc, "'\"'\"'") catch unreachable;
        } else {
            res.append(alloc, c) catch unreachable;
        }
    }
    res.append(alloc, '\'') catch unreachable;
    return Dynamic.initStr(res.toOwnedSlice(alloc) catch unreachable);
}

pub fn join(split_command: anytype) Dynamic {
    const sc = Dynamic.fromAny(split_command);
    const alloc = std.heap.c_allocator;
    var res = std.ArrayList(u8).empty;
    const n = sc.len();
    var i: usize = 0;
    while (i < n) : (i += 1) {
        if (i > 0) res.append(alloc, ' ') catch unreachable;
        const q = quote(sc.getItem(i));
        res.appendSlice(alloc, toSlice(q)) catch unreachable;
    }
    return Dynamic.initStr(res.toOwnedSlice(alloc) catch unreachable);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "split")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return split(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "quote")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return quote(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "join")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return join(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
