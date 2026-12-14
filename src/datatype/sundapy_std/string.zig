const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
pub const templatelib = @import("string_templatelib.zig");

pub const ascii_lowercase = "abcdefghijklmnopqrstuvwxyz";
pub const ascii_uppercase = "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
pub const ascii_letters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";
pub const digits = "0123456789";
pub const hexdigits = "0123456789abcdefABCDEF";
pub const octdigits = "01234567";
pub const punctuation = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~";
pub const whitespace = " \t\n\r\x0b\x0c";
pub const printable = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~ \t\n\r\x0b\x0c";

inline fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn capwords(s_arg: anytype, sep_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(s_arg));
    const sep_d = Dynamic.fromAny(sep_arg);
    const alloc = std.heap.c_allocator;
    var res = std.ArrayList(u8).empty;

    if (!sep_d.isNone() and toSlice(sep_d).len > 0) {
        const sep = toSlice(sep_d);
        var it = std.mem.splitSequence(u8, s, sep);
        var first = true;
        while (it.next()) |word| {
            if (!first) res.appendSlice(alloc, sep) catch {};
            first = false;
            for (word, 0..) |c, ci| {
                if (ci == 0) res.append(alloc, std.ascii.toUpper(c)) catch {}
                else res.append(alloc, std.ascii.toLower(c)) catch {};
            }
        }
    } else {
        var it = std.mem.tokenizeAny(u8, s, " \t\n\r\x0b\x0c");
        var first = true;
        while (it.next()) |word| {
            if (!first) res.append(alloc, ' ') catch {};
            first = false;
            for (word, 0..) |c, ci| {
                if (ci == 0) res.append(alloc, std.ascii.toUpper(c)) catch {}
                else res.append(alloc, std.ascii.toLower(c)) catch {};
            }
        }
    }
    return Dynamic.initStr(res.toOwnedSlice(alloc) catch "");
}

fn templateSubst(alloc: std.mem.Allocator, tmpl: []const u8, mapping: ?Dynamic, kw: ?Dynamic, safe: bool) !Dynamic {
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < tmpl.len) {
        if (tmpl[i] == '$') {
            i += 1;
            if (i < tmpl.len and tmpl[i] == '$') {
                try out.append(alloc, '$');
                i += 1;
                continue;
            }
            var key: []const u8 = "";
            var is_braced = false;
            if (i < tmpl.len and tmpl[i] == '{') {
                is_braced = true;
                i += 1;
                const start = i;
                while (i < tmpl.len and tmpl[i] != '}') : (i += 1) {}
                key = tmpl[start..i];
                if (i < tmpl.len and tmpl[i] == '}') i += 1;
            } else {
                const start = i;
                while (i < tmpl.len and (std.ascii.isAlphanumeric(tmpl[i]) or tmpl[i] == '_')) : (i += 1) {}
                key = tmpl[start..i];
            }
            var found: ?Dynamic = null;
            if (mapping) |m| if (m.value == .dict_type) {
                found = m.value.dict_type.get(Dynamic.initStr(key));
            };
            if (found == null and kw != null and kw.?.value == .dict_type) {
                found = kw.?.value.dict_type.get(Dynamic.initStr(key));
            }
            if (found) |v| {
                try out.appendSlice(alloc, toSlice(v.builtin_str(alloc)));
            } else if (safe) {
                if (is_braced) {
                    try out.appendSlice(alloc, "${");
                    try out.appendSlice(alloc, key);
                    try out.append(alloc, '}');
                } else {
                    try out.append(alloc, '$');
                    try out.appendSlice(alloc, key);
                }
            } else {
                return error.KeyError;
            }
        } else {
            try out.append(alloc, tmpl[i]);
            i += 1;
        }
    }
    return Dynamic.initStr(try out.toOwnedSlice(alloc));
}

fn tmpl_substitute(alloc: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    const tmpl = toSlice(a[0].value.dict_type.get(Dynamic.initStr("template")) orelse return error.KeyError);
    const map = if (a.len > 1) a[1] else null;
    return templateSubst(alloc, tmpl, map, kw, false);
}

fn tmpl_safe_substitute(alloc: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    const tmpl = toSlice(a[0].value.dict_type.get(Dynamic.initStr("template")) orelse return error.KeyError);
    const map = if (a.len > 1) a[1] else null;
    return templateSubst(alloc, tmpl, map, kw, true);
}

pub fn Template(template_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("template"), Dynamic.fromAny(template_arg));
    d.setSubscript(Dynamic.initStr("substitute"), Dynamic{ .value = .{ .func_type_slice = tmpl_substitute } });
    d.setSubscript(Dynamic.initStr("safe_substitute"), Dynamic{ .value = .{ .func_type_slice = tmpl_safe_substitute } });
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "ascii_lowercase")) return Dynamic.initStr(ascii_lowercase);
    if (std.mem.eql(u8, attr, "ascii_uppercase")) return Dynamic.initStr(ascii_uppercase);
    if (std.mem.eql(u8, attr, "ascii_letters")) return Dynamic.initStr(ascii_letters);
    if (std.mem.eql(u8, attr, "digits")) return Dynamic.initStr(digits);
    if (std.mem.eql(u8, attr, "hexdigits")) return Dynamic.initStr(hexdigits);
    if (std.mem.eql(u8, attr, "octdigits")) return Dynamic.initStr(octdigits);
    if (std.mem.eql(u8, attr, "punctuation")) return Dynamic.initStr(punctuation);
    if (std.mem.eql(u8, attr, "whitespace")) return Dynamic.initStr(whitespace);
    if (std.mem.eql(u8, attr, "printable")) return Dynamic.initStr(printable);
    if (std.mem.eql(u8, attr, "capwords")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return capwords(a[0], if (a.len > 1) a[1] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "Template")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return Template(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "templatelib")) return templatelib.get_module_dict();
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
