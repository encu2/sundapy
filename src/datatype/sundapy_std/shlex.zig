const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn splitChecked(s_arg: anytype) anyerror!Dynamic {
    const s = toSlice(Dynamic.fromAny(s_arg));
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    errdefer {
        for (list.items) |item| {
            if (item.value == .str_type) alloc.free(item.value.str_type);
        }
        list.deinit(alloc);
    }
    var tok = std.ArrayList(u8).empty;
    defer tok.deinit(alloc);
    var i: usize = 0;
    var in_token = false;

    while (i < s.len) {
        const c = s[i];
        if (c == ' ' or c == '\t' or c == '\r' or c == '\n') {
            if (in_token) {
                const owned = try tok.toOwnedSlice(alloc);
                errdefer alloc.free(owned);
                try list.append(alloc, Dynamic.initStr(owned));
                in_token = false;
            }
            i += 1;
        } else if (c == '\'' or c == '"') {
            in_token = true;
            const quote_char = c;
            i += 1;
            var closed = false;
            while (i < s.len) {
                const qc = s[i];
                if (qc == '\\' and i + 1 < s.len and quote_char == '"' and (s[i + 1] == quote_char or s[i + 1] == '\\')) {
                    i += 1;
                    try tok.append(alloc, s[i]);
                    i += 1;
                } else if (qc == quote_char) {
                    i += 1;
                    closed = true;
                    break;
                } else {
                    try tok.append(alloc, qc);
                    i += 1;
                }
            }
            if (!closed) return error.ValueError;
        } else if (c == '\\' and i + 1 < s.len) {
            in_token = true;
            i += 1;
            try tok.append(alloc, s[i]);
            i += 1;
        } else {
            in_token = true;
            try tok.append(alloc, c);
            i += 1;
        }
    }
    if (in_token) {
        const owned = try tok.toOwnedSlice(alloc);
        errdefer alloc.free(owned);
        try list.append(alloc, Dynamic.initStr(owned));
    }
    return Dynamic.initList(list);
}

pub fn split(s_arg: anytype) Dynamic {
    return splitChecked(s_arg) catch Dynamic.initList(std.heap.c_allocator);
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
    errdefer res.deinit(alloc);
    res.append(alloc, '\'') catch return Dynamic.initStr("''");
    for (s) |c| {
        if (c == '\'') {
            res.appendSlice(alloc, "'\"'\"'") catch { res.deinit(alloc); return Dynamic.initStr("''"); };
        } else {
            res.append(alloc, c) catch { res.deinit(alloc); return Dynamic.initStr("''"); };
        }
    }
    res.append(alloc, '\'') catch { res.deinit(alloc); return Dynamic.initStr("''"); };
    return Dynamic.initStr(res.toOwnedSlice(alloc) catch { res.deinit(alloc); return Dynamic.initStr("''"); });
}

pub fn join(split_command: anytype) Dynamic {
    const sc = Dynamic.fromAny(split_command);
    const alloc = std.heap.c_allocator;
    var res = std.ArrayList(u8).empty;
    const n = sc.len();
    var i: usize = 0;
    while (i < n) : (i += 1) {
        if (i > 0) res.append(alloc, ' ') catch { res.deinit(alloc); return Dynamic.initStr(""); };
        const q = quote(sc.getItem(i));
        res.appendSlice(alloc, toSlice(q)) catch { res.deinit(alloc); return Dynamic.initStr(""); };
    }
    return Dynamic.initStr(res.toOwnedSlice(alloc) catch { res.deinit(alloc); return Dynamic.initStr(""); });
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "split")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return splitChecked(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "quote")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return quote(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "join")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return join(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
