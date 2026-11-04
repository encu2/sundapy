const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const I: i64 = 2;
pub const IGNORECASE: i64 = 2;
pub const M: i64 = 8;
pub const MULTILINE: i64 = 8;
pub const S: i64 = 16;
pub const DOTALL: i64 = 16;
pub const A: i64 = 256;
pub const ASCII: i64 = 256;
pub const U: i64 = 0;
pub const UNICODE: i64 = 0;
pub const X: i64 = 64;
pub const VERBOSE: i64 = 64;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

const Matcher = struct {
    fn matchCharClass(c: u8, class_pat: []const u8) bool {
        if (std.mem.eql(u8, class_pat, "\\d")) return std.ascii.isDigit(c);
        if (std.mem.eql(u8, class_pat, "\\D")) return !std.ascii.isDigit(c);
        if (std.mem.eql(u8, class_pat, "\\w")) return std.ascii.isAlphanumeric(c) or c == '_';
        if (std.mem.eql(u8, class_pat, "\\W")) return !(std.ascii.isAlphanumeric(c) or c == '_');
        if (std.mem.eql(u8, class_pat, "\\s")) return std.ascii.isWhitespace(c);
        if (std.mem.eql(u8, class_pat, "\\S")) return !std.ascii.isWhitespace(c);
        if (class_pat.len == 1 and class_pat[0] == '.') return c != '\n';
        if (class_pat.len == 2 and class_pat[0] == '\\') return c == class_pat[1];
        if (class_pat.len >= 2 and class_pat[0] == '[' and class_pat[class_pat.len - 1] == ']') {
            var inner = class_pat[1 .. class_pat.len - 1];
            var negate = false;
            if (inner.len > 0 and inner[0] == '^') {
                negate = true;
                inner = inner[1..];
            }
            var found = false;
            var i: usize = 0;
            while (i < inner.len) {
                if (i + 2 < inner.len and inner[i + 1] == '-') {
                    if (c >= inner[i] and c <= inner[i + 2]) found = true;
                    i += 3;
                } else {
                    if (c == inner[i]) found = true;
                    i += 1;
                }
            }
            return if (negate) !found else found;
        }
        return class_pat.len == 1 and c == class_pat[0];
    }

    fn nextAtom(pat: []const u8) struct { atom: []const u8, quant: u8, rest: []const u8 } {
        var end: usize = 1;
        if (pat[0] == '[') {
            if (std.mem.indexOfScalar(u8, pat, ']')) |close| end = close + 1;
        } else if (pat[0] == '\\' and pat.len >= 2) {
            end = 2;
        }
        var q: u8 = 0;
        var rest_start = end;
        if (end < pat.len and (pat[end] == '+' or pat[end] == '*' or pat[end] == '?')) {
            q = pat[end];
            rest_start = end + 1;
        }
        return .{ .atom = pat[0..end], .quant = q, .rest = pat[rest_start..] };
    }

    fn matchAt(pat: []const u8, str: []const u8) ?usize {
        if (pat.len == 0) return 0;
        if (pat[0] == '^') return matchHere(pat[1..], str);
        return matchHere(pat, str);
    }

    fn matchHere(pat: []const u8, str: []const u8) ?usize {
        if (pat.len == 0) return 0;
        if (pat.len == 1 and pat[0] == '$') return if (str.len == 0) @as(usize, 0) else null;

        const tok = nextAtom(pat);
        if (tok.quant == '*' or tok.quant == '+') {
            const min_rep: usize = if (tok.quant == '+') 1 else 0;
            var max_rep: usize = 0;
            while (max_rep < str.len and matchCharClass(str[max_rep], tok.atom)) : (max_rep += 1) {}
            if (max_rep < min_rep) return null;
            var k = max_rep;
            while (true) {
                if (matchHere(tok.rest, str[k..])) |rem_len| return k + rem_len;
                if (k == min_rep) break;
                k -= 1;
            }
            return null;
        } else if (tok.quant == '?') {
            if (str.len > 0 and matchCharClass(str[0], tok.atom)) {
                if (matchHere(tok.rest, str[1..])) |rem_len| return 1 + rem_len;
            }
            return matchHere(tok.rest, str);
        } else {
            if (str.len > 0 and matchCharClass(str[0], tok.atom)) {
                if (matchHere(tok.rest, str[1..])) |rem_len| return 1 + rem_len;
            }
            return null;
        }
    }
};

pub fn makeMatch(str: []const u8, start_idx: usize, end_idx: usize) Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    const matched_slice = str[start_idx..end_idx];
    d.setSubscript(Dynamic.initStr("group"), Dynamic.initStr(matched_slice));
    d.setSubscript(Dynamic.initStr("start"), Dynamic.initInt(@intCast(start_idx)));
    d.setSubscript(Dynamic.initStr("end"), Dynamic.initInt(@intCast(end_idx)));
    return d;
}

pub fn match(pattern_arg: anytype, string_arg: anytype) Dynamic {
    const pat = toSlice(Dynamic.fromAny(pattern_arg));
    const str = toSlice(Dynamic.fromAny(string_arg));
    if (Matcher.matchAt(pat, str)) |len| {
        return makeMatch(str, 0, len);
    }
    return Dynamic.initNone();
}

pub fn search(pattern_arg: anytype, string_arg: anytype) Dynamic {
    const pat = toSlice(Dynamic.fromAny(pattern_arg));
    const str = toSlice(Dynamic.fromAny(string_arg));
    if (pat.len > 0 and pat[0] == '^') {
        if (Matcher.matchHere(pat[1..], str)) |len| return makeMatch(str, 0, len);
        return Dynamic.initNone();
    }
    var idx: usize = 0;
    while (idx <= str.len) : (idx += 1) {
        if (Matcher.matchAt(pat, str[idx..])) |len| {
            return makeMatch(str, idx, idx + len);
        }
    }
    return Dynamic.initNone();
}

pub fn findall(pattern_arg: anytype, string_arg: anytype) Dynamic {
    const pat = toSlice(Dynamic.fromAny(pattern_arg));
    const str = toSlice(Dynamic.fromAny(string_arg));
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    if (pat.len == 0 or str.len == 0) return Dynamic{ .value = .{ .list_type = .{ .items = list } } };

    var idx: usize = 0;
    while (idx < str.len) {
        if (Matcher.matchAt(pat, str[idx..])) |m_len| {
            if (m_len > 0) {
                list.append(alloc, Dynamic.initStr(str[idx .. idx + m_len])) catch unreachable;
                idx += m_len;
            } else {
                idx += 1;
            }
        } else {
            idx += 1;
        }
    }
    return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
}

pub fn sub(pattern_arg: anytype, repl_arg: anytype, string_arg: anytype) Dynamic {
    const pat = toSlice(Dynamic.fromAny(pattern_arg));
    const repl = toSlice(Dynamic.fromAny(repl_arg));
    const str = toSlice(Dynamic.fromAny(string_arg));
    const alloc = std.heap.c_allocator;
    var res = std.ArrayList(u8).empty;
    res.ensureTotalCapacity(alloc, str.len) catch unreachable;
    var idx: usize = 0;
    while (idx < str.len) {
        if (Matcher.matchAt(pat, str[idx..])) |m_len| {
            if (m_len > 0) {
                res.appendSlice(alloc, repl) catch unreachable;
                idx += m_len;
            } else {
                res.append(alloc, str[idx]) catch unreachable;
                idx += 1;
            }
        } else {
            res.append(alloc, str[idx]) catch unreachable;
            idx += 1;
        }
    }
    return Dynamic.initStr(res.toOwnedSlice(alloc) catch unreachable);
}

pub fn split(pattern_arg: anytype, string_arg: anytype) Dynamic {
    const pat = toSlice(Dynamic.fromAny(pattern_arg));
    const str = toSlice(Dynamic.fromAny(string_arg));
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    var idx: usize = 0;
    var last_idx: usize = 0;
    while (idx < str.len) {
        if (Matcher.matchAt(pat, str[idx..])) |m_len| {
            if (m_len > 0) {
                list.append(alloc, Dynamic.initStr(str[last_idx..idx])) catch unreachable;
                idx += m_len;
                last_idx = idx;
                continue;
            }
        }
        idx += 1;
    }
    list.append(alloc, Dynamic.initStr(str[last_idx..])) catch unreachable;
    return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
}

pub fn escape(pattern_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(pattern_arg));
    const alloc = std.heap.c_allocator;
    var res = std.ArrayList(u8).empty;
    res.ensureTotalCapacity(alloc, s.len * 2) catch unreachable;
    for (s) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') res.append(alloc, '\\') catch unreachable;
        res.append(alloc, c) catch unreachable;
    }
    return Dynamic.initStr(res.toOwnedSlice(alloc) catch unreachable);
}

pub fn compile(pattern_arg: anytype) Dynamic {
    return Dynamic.fromAny(pattern_arg);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "I") or std.mem.eql(u8, attr, "IGNORECASE")) return Dynamic.initInt(IGNORECASE);
    if (std.mem.eql(u8, attr, "M") or std.mem.eql(u8, attr, "MULTILINE")) return Dynamic.initInt(MULTILINE);
    if (std.mem.eql(u8, attr, "S") or std.mem.eql(u8, attr, "DOTALL")) return Dynamic.initInt(DOTALL);
    if (std.mem.eql(u8, attr, "search")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return search(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "match")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return match(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "sub")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 3) return error.TypeError; return sub(a[0], a[1], a[2]); } }.f } };
    if (std.mem.eql(u8, attr, "findall")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return findall(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "split")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return split(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "escape")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return escape(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "compile")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return compile(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
