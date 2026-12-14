const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn matchBracket(c: u8, pat: []const u8, start: usize) ?struct { matched: bool, next_idx: usize } {
    var i = start + 1;
    if (i >= pat.len) return null;
    var negate = false;
    if (pat[i] == '!' or pat[i] == '^') {
        negate = true;
        i += 1;
    }
    var found = false;
    var first = true;
    while (i < pat.len) {
        if (pat[i] == ']' and !first) {
            return .{ .matched = if (negate) !found else found, .next_idx = i + 1 };
        }
        first = false;
        if (i + 2 < pat.len and pat[i + 1] == '-' and pat[i + 2] != ']') {
            if (c >= pat[i] and c <= pat[i + 2]) found = true;
            i += 3;
        } else {
            if (c == pat[i]) found = true;
            i += 1;
        }
    }
    return null;
}

pub fn matchPattern(name: []const u8, pat: []const u8) bool {
    var n_idx: usize = 0;
    var p_idx: usize = 0;
    var star_idx: ?usize = null;
    var match_idx: usize = 0;

    while (n_idx < name.len) {
        if (p_idx < pat.len and pat[p_idx] == '[') {
            if (matchBracket(name[n_idx], pat, p_idx)) |res| {
                if (res.matched) {
                    p_idx = res.next_idx;
                    n_idx += 1;
                    continue;
                }
            } else if (name[n_idx] == '[') {
                p_idx += 1;
                n_idx += 1;
                continue;
            }
        } else if (p_idx < pat.len and (pat[p_idx] == '?' or pat[p_idx] == name[n_idx])) {
            p_idx += 1;
            n_idx += 1;
            continue;
        } else if (p_idx < pat.len and pat[p_idx] == '*') {
            star_idx = p_idx;
            match_idx = n_idx;
            p_idx += 1;
            continue;
        }
        if (star_idx) |s| {
            p_idx = s + 1;
            match_idx += 1;
            n_idx = match_idx;
        } else {
            return false;
        }
    }
    while (p_idx < pat.len and pat[p_idx] == '*') p_idx += 1;
    return p_idx == pat.len;
}

pub fn fnmatchcase(name_arg: anytype, pat_arg: anytype) bool {
    return matchPattern(toSlice(Dynamic.fromAny(name_arg)), toSlice(Dynamic.fromAny(pat_arg)));
}

pub fn fnmatch(name_arg: anytype, pat_arg: anytype) bool {
    return fnmatchcase(name_arg, pat_arg);
}

pub fn filter(names_arg: anytype, pat_arg: anytype) anyerror!Dynamic {
    const names = Dynamic.fromAny(names_arg);
    const pat = toSlice(Dynamic.fromAny(pat_arg));
    const alloc = arena.alloc;
    var list = std.ArrayList(Dynamic).empty;
    errdefer list.deinit(alloc);

    const count = names.len();
    var i: usize = 0;
    while (i < count) : (i += 1) {
        const item = names.getItem(i);
        if (matchPattern(toSlice(item), pat)) {
            try list.append(alloc, item);
        }
    }
    return Dynamic.initListWith(alloc, list);
}

pub fn translate(pat_arg: anytype) anyerror!Dynamic {
    const pat = toSlice(Dynamic.fromAny(pat_arg));
    const alloc = arena.alloc;
    var res = std.ArrayList(u8).empty;
    errdefer res.deinit(alloc);
    try res.ensureTotalCapacity(alloc, pat.len + 12);
    try res.appendSlice(alloc, "(?s:");
    for (pat) |c| {
        if (c == '*') try res.appendSlice(alloc, ".*")
        else if (c == '?') try res.append(alloc, '.')
        else if (std.mem.indexOfScalar(u8, ".+(){}^$\\|", c) != null) {
            try res.append(alloc, '\\');
            try res.append(alloc, c);
        } else try res.append(alloc, c);
    }
    try res.appendSlice(alloc, ")\\Z");
    return Dynamic.initStr(try res.toOwnedSlice(alloc));
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "fnmatch")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return Dynamic.initBool(fnmatch(a[0], a[1])); } }.f } };
    if (std.mem.eql(u8, attr, "fnmatchcase")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return Dynamic.initBool(fnmatchcase(a[0], a[1])); } }.f } };
    if (std.mem.eql(u8, attr, "filter")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return filter(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "translate")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return translate(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
