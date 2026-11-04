const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

const hex_chars = "0123456789ABCDEF";

inline fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

inline fn isUnreserved(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '.' or c == '-' or c == '~';
}

fn quoteWithSafe(s: []const u8, safe: []const u8, plus_spaces: bool) Dynamic {
    var need_quote_count: usize = 0;
    var has_space = false;
    for (s) |c| {
        if (plus_spaces and c == ' ') {
            has_space = true;
        } else if (!isUnreserved(c) and std.mem.indexOfScalar(u8, safe, c) == null) {
            need_quote_count += 1;
        }
    }
    if (need_quote_count == 0 and !has_space) return Dynamic.initStr(s);

    const alloc = std.heap.c_allocator;
    const out_len = s.len + need_quote_count * 2;
    const out = alloc.alloc(u8, out_len) catch return Dynamic.initStr(s);
    var idx: usize = 0;
    for (s) |c| {
        if (plus_spaces and c == ' ') {
            out[idx] = '+';
            idx += 1;
        } else if (isUnreserved(c) or std.mem.indexOfScalar(u8, safe, c) != null) {
            out[idx] = c;
            idx += 1;
        } else {
            out[idx] = '%';
            out[idx + 1] = hex_chars[c >> 4];
            out[idx + 2] = hex_chars[c & 0x0f];
            idx += 3;
        }
    }
    return Dynamic.initStr(out);
}

pub fn quote(s_arg: anytype) Dynamic {
    return quoteWithSafe(toSlice(Dynamic.fromAny(s_arg)), "/", false);
}

pub fn quote_plus(s_arg: anytype) Dynamic {
    return quoteWithSafe(toSlice(Dynamic.fromAny(s_arg)), "", true);
}

fn unquoteInternal(s: []const u8, plus_spaces: bool) Dynamic {
    if (std.mem.indexOfScalar(u8, s, '%') == null and (!plus_spaces or std.mem.indexOfScalar(u8, s, '+') == null)) {
        return Dynamic.initStr(s);
    }
    const alloc = std.heap.c_allocator;
    const out = alloc.alloc(u8, s.len) catch return Dynamic.initStr(s);
    var i: usize = 0;
    var out_idx: usize = 0;
    while (i < s.len) {
        if (plus_spaces and s[i] == '+') {
            out[out_idx] = ' ';
            out_idx += 1;
            i += 1;
            continue;
        }
        if (s[i] == '%' and i + 2 < s.len) {
            const h1 = std.fmt.charToDigit(s[i + 1], 16) catch null;
            const h2 = std.fmt.charToDigit(s[i + 2], 16) catch null;
            if (h1 != null and h2 != null) {
                out[out_idx] = (h1.? << 4) | h2.?;
                out_idx += 1;
                i += 3;
                continue;
            }
        }
        out[out_idx] = s[i];
        out_idx += 1;
        i += 1;
    }
    return Dynamic.initStr(alloc.realloc(out, out_idx) catch out[0..out_idx]);
}

pub fn unquote(s_arg: anytype) Dynamic {
    return unquoteInternal(toSlice(Dynamic.fromAny(s_arg)), false);
}

pub fn unquote_plus(s_arg: anytype) Dynamic {
    return unquoteInternal(toSlice(Dynamic.fromAny(s_arg)), true);
}

pub fn urlparse(url_arg: anytype) Dynamic {
    const url = toSlice(Dynamic.fromAny(url_arg));
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);

    var scheme: []const u8 = "";
    var rest = url;
    if (std.mem.indexOf(u8, url, "://")) |idx| {
        scheme = url[0..idx];
        rest = url[idx + 3 ..];
    }

    var netloc: []const u8 = "";
    var path: []const u8 = "";
    var query: []const u8 = "";
    var fragment: []const u8 = "";

    if (std.mem.indexOfScalar(u8, rest, '#')) |frag_idx| {
        fragment = rest[frag_idx + 1 ..];
        rest = rest[0..frag_idx];
    }
    if (std.mem.indexOfScalar(u8, rest, '?')) |q_idx| {
        query = rest[q_idx + 1 ..];
        rest = rest[0..q_idx];
    }
    if (scheme.len > 0) {
        if (std.mem.indexOfScalar(u8, rest, '/')) |slash_idx| {
            netloc = rest[0..slash_idx];
            path = rest[slash_idx..];
        } else {
            netloc = rest;
            path = "";
        }
    } else {
        path = rest;
    }

    d.setSubscript(Dynamic.initStr("scheme"), Dynamic.initStr(scheme));
    d.setSubscript(Dynamic.initStr("netloc"), Dynamic.initStr(netloc));
    d.setSubscript(Dynamic.initStr("path"), Dynamic.initStr(path));
    d.setSubscript(Dynamic.initStr("params"), Dynamic.initStr(""));
    d.setSubscript(Dynamic.initStr("query"), Dynamic.initStr(query));
    d.setSubscript(Dynamic.initStr("fragment"), Dynamic.initStr(fragment));
    return d;
}

fn removeDotSegments(alloc: std.mem.Allocator, path: []const u8) []const u8 {
    if (std.mem.indexOf(u8, path, "/.") == null) return path;
    var segs = std.ArrayList([]const u8).empty;
    defer segs.deinit(alloc);
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) {
            if (segs.items.len > 0) _ = segs.pop();
        } else {
            segs.append(alloc, seg) catch {};
        }
    }
    var res = std.ArrayList(u8).empty;
    for (segs.items) |s| {
        res.append(alloc, '/') catch {};
        res.appendSlice(alloc, s) catch {};
    }
    if (res.items.len == 0) return "/";
    return res.toOwnedSlice(alloc) catch path;
}

pub fn urljoin(base_arg: anytype, url_arg: anytype) Dynamic {
    const base = toSlice(Dynamic.fromAny(base_arg));
    const url = toSlice(Dynamic.fromAny(url_arg));
    if (url.len == 0) return Dynamic.initStr(base);
    if (std.mem.indexOf(u8, url, "://") != null or std.mem.startsWith(u8, url, "//")) return Dynamic.initStr(url);
    if (base.len == 0) return Dynamic.initStr(url);
    const alloc = std.heap.c_allocator;
    var scheme_host: []const u8 = "";
    var path: []const u8 = "";
    if (std.mem.indexOf(u8, base, "://")) |scheme_end| {
        const host_start = scheme_end + 3;
        const host_end = if (std.mem.indexOfScalar(u8, base[host_start..], '/')) |slash| host_start + slash else base.len;
        scheme_host = base[0..host_end];
        path = base[host_end..];
    } else {
        path = base;
    }

    var full_path: []const u8 = undefined;
    if (url.len > 0 and url[0] == '/') {
        full_path = url;
    } else {
        const last_slash = std.mem.lastIndexOfScalar(u8, path, '/');
        const dir = if (last_slash) |idx| path[0 .. idx + 1] else "/";
        full_path = std.fmt.allocPrint(alloc, "{s}{s}", .{ dir, url }) catch url;
    }

    const norm_path = removeDotSegments(alloc, full_path);
    if (scheme_host.len > 0) {
        const res = std.fmt.allocPrint(alloc, "{s}{s}", .{ scheme_host, norm_path }) catch return Dynamic.initStr(url);
        return Dynamic.initStr(res);
    }
    return Dynamic.initStr(norm_path);
}

pub fn urlencode(query_arg: anytype) Dynamic {
    const q_dyn = Dynamic.fromAny(query_arg);
    const alloc = std.heap.c_allocator;
    var res = std.ArrayList(u8).empty;
    if (q_dyn.value == .dict_type) {
        var it = q_dyn.value.dict_type.map.iterator();
        var first = true;
        while (it.next()) |entry| {
            if (!first) res.append(alloc, '&') catch {};
            first = false;
            const k_str = toSlice(quote_plus(entry.value_ptr.key.builtin_str(alloc)));
            const v_str = toSlice(quote_plus(entry.value_ptr.value.builtin_str(alloc)));
            res.appendSlice(alloc, k_str) catch {};
            res.append(alloc, '=') catch {};
            res.appendSlice(alloc, v_str) catch {};
        }
    } else if (q_dyn.value == .list_type) {
        for (q_dyn.value.list_type.items.items, 0..) |item, idx| {
            if (item.len() < 2) continue;
            if (idx > 0) res.append(alloc, '&') catch {};
            const k_str = toSlice(quote_plus(item.getItem(0).builtin_str(alloc)));
            const v_str = toSlice(quote_plus(item.getItem(1).builtin_str(alloc)));
            res.appendSlice(alloc, k_str) catch {};
            res.append(alloc, '=') catch {};
            res.appendSlice(alloc, v_str) catch {};
        }
    }
    return Dynamic.initStr(res.toOwnedSlice(alloc) catch "");
}

pub fn parse_qsl(qs_arg: anytype) Dynamic {
    const qs = toSlice(Dynamic.fromAny(qs_arg));
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    var it = std.mem.tokenizeAny(u8, qs, "&;");
    while (it.next()) |pair| {
        if (pair.len == 0) continue;
        var name = pair;
        var val: []const u8 = "";
        if (std.mem.indexOfScalar(u8, pair, '=')) |eq_pos| {
            name = pair[0..eq_pos];
            val = pair[eq_pos + 1 ..];
        }
        const tuple_items = [_]Dynamic{ unquote_plus(name), unquote_plus(val) };
        list.append(alloc, Dynamic.initTuple(alloc, &tuple_items)) catch {};
    }
    return Dynamic.initList(list);
}

pub fn parse_qs(qs_arg: anytype) Dynamic {
    const qs = toSlice(Dynamic.fromAny(qs_arg));
    const alloc = std.heap.c_allocator;
    var dict = Dynamic.initDict(alloc);
    var it = std.mem.tokenizeAny(u8, qs, "&;");
    while (it.next()) |pair| {
        if (pair.len == 0) continue;
        var name = pair;
        var val: []const u8 = "";
        if (std.mem.indexOfScalar(u8, pair, '=')) |eq_pos| {
            name = pair[0..eq_pos];
            val = pair[eq_pos + 1 ..];
        }
        const key_dyn = unquote_plus(name);
        const val_dyn = unquote_plus(val);
        if (dict.value.dict_type.get(key_dyn)) |existing| {
            if (existing.value == .list_type) {
                var l = existing.value.list_type;
                l.items.append(alloc, val_dyn) catch {};
                dict.setSubscript(key_dyn, Dynamic.initList(l.items));
            }
        } else {
            var val_list = std.ArrayList(Dynamic).empty;
            val_list.append(alloc, val_dyn) catch {};
            dict.setSubscript(key_dyn, Dynamic.initList(val_list));
        }
    }
    return dict;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "quote")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; const safe = if (a.len > 1) toSlice(a[1]) else "/"; return quoteWithSafe(toSlice(a[0]), safe, false); } }.f } };
    if (std.mem.eql(u8, attr, "quote_plus")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; const safe = if (a.len > 1) toSlice(a[1]) else ""; return quoteWithSafe(toSlice(a[0]), safe, true); } }.f } };
    if (std.mem.eql(u8, attr, "unquote")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return unquote(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "unquote_plus")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return unquote_plus(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "urlparse")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return urlparse(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "urljoin")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return urljoin(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "urlencode")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return urlencode(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "parse_qs")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return parse_qs(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "parse_qsl")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return parse_qsl(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
