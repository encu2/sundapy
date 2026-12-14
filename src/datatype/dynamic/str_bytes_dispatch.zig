const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;
const arena = @import("../arena.zig");
const zig_obj = @import("zig_obj.zig");
const str_methods = @import("str_methods.zig");
const methods_case = @import("../sequence/string/methods_case.zig");
const methods_split = @import("../sequence/string/methods_split.zig");

const MethodTag = enum {
    encode, decode, partition, rpartition, splitlines, count, index, rfind, rindex,
    rsplit, split, replace, join, upper, lower, startswith, endswith, find,
    strip, lstrip, rstrip, hex, removeprefix, removesuffix, zfill,
    isdigit, isalpha, isalnum, isspace, isupper, islower, isascii,
};

const BoundSlice = struct {
    data: []const u8,
    is_bytes: bool,
    method: MethodTag,
};

fn kwStr(kwargs: ?Dynamic, key: []const u8) ?[]const u8 {
    if (kwargs) |kw| if (kw.value == .dict_type) {
        if (kw.value.dict_type.get(Dynamic.initStr(key))) |v| {
            if (v.value == .str_type) return v.value.str_type;
        }
    };
    return null;
}

fn sliceOf(d: Dynamic) ?[]const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        .bytearray_type => |ba| ba.list.items,
        else => null,
    };
}

fn wrapSlice(s: []const u8, is_bytes: bool) Dynamic {
    return if (is_bytes) Dynamic{ .value = .{ .bytes_type = s } } else Dynamic.initStr(s);
}

fn decodeUtf8(alloc: std.mem.Allocator, data: []const u8, errors: []const u8) !Dynamic {
    if (std.unicode.utf8ValidateSlice(data)) return Dynamic.initStr(data);
    if (std.mem.eql(u8, errors, "strict")) return error.UnicodeDecodeError;
    const is_replace = std.mem.eql(u8, errors, "replace");
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(alloc);
    var i: usize = 0;
    while (i < data.len) {
        const seq_len = std.unicode.utf8ByteSequenceLength(data[i]) catch 0;
        if (seq_len > 0 and i + seq_len <= data.len) {
            if (std.unicode.utf8Decode(data[i .. i + seq_len])) |_| {
                try out.appendSlice(alloc, data[i .. i + seq_len]);
                i += seq_len;
                continue;
            } else |_| {}
        }
        if (is_replace) try out.appendSlice(alloc, "\xef\xbf\xbd");
        i += 1;
    }
    return Dynamic.initStr(try out.toOwnedSlice(alloc));
}

fn encodeStr(alloc: std.mem.Allocator, data: []const u8, enc: []const u8, errors: []const u8) !Dynamic {
    if (std.ascii.eqlIgnoreCase(enc, "ascii")) {
        var all_ascii = true;
        for (data) |c| if (c >= 0x80) { all_ascii = false; break; };
        if (all_ascii) return Dynamic{ .value = .{ .bytes_type = data } };
        if (std.mem.eql(u8, errors, "strict")) return error.UnicodeEncodeError;
        var out = std.ArrayList(u8).empty;
        errdefer out.deinit(alloc);
        const rep = std.mem.eql(u8, errors, "replace");
        for (data) |c| {
            if (c < 0x80) try out.append(alloc, c) else if (rep) try out.append(alloc, '?');
        }
        return Dynamic{ .value = .{ .bytes_type = try out.toOwnedSlice(alloc) } };
    }
    return Dynamic{ .value = .{ .bytes_type = data } };
}

fn doPartition(alloc: std.mem.Allocator, data: []const u8, is_bytes: bool, sep: []const u8, rev: bool) !Dynamic {
    if (sep.len == 0) return error.ValueError;
    const idx_opt = if (rev) std.mem.lastIndexOf(u8, data, sep) else std.mem.indexOf(u8, data, sep);
    if (idx_opt) |idx| {
        const items = [_]Dynamic{
            wrapSlice(data[0..idx], is_bytes),
            wrapSlice(data[idx .. idx + sep.len], is_bytes),
            wrapSlice(data[idx + sep.len ..], is_bytes),
        };
        return Dynamic.tryInitTuple(alloc, &items);
    }
    const items = if (rev)
        [_]Dynamic{ wrapSlice("", is_bytes), wrapSlice("", is_bytes), wrapSlice(data, is_bytes) }
    else
        [_]Dynamic{ wrapSlice(data, is_bytes), wrapSlice("", is_bytes), wrapSlice("", is_bytes) };
    return Dynamic.tryInitTuple(alloc, &items);
}

fn bsCall(ptr: *anyopaque, alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const bs: *const BoundSlice = @ptrCast(@alignCast(ptr));
    const data = bs.data;
    const is_b = bs.is_bytes;
    switch (bs.method) {
        .encode => {
            const enc = if (args.len > 0 and args[0].value == .str_type) args[0].value.str_type else (kwStr(kwargs, "encoding") orelse "utf-8");
            const errs = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else (kwStr(kwargs, "errors") orelse "strict");
            return encodeStr(alloc, data, enc, errs);
        },
        .decode => {
            const enc = if (args.len > 0 and args[0].value == .str_type) args[0].value.str_type else (kwStr(kwargs, "encoding") orelse "utf-8");
            const errs = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else (kwStr(kwargs, "errors") orelse "strict");
            if (std.ascii.eqlIgnoreCase(enc, "latin-1") or std.ascii.eqlIgnoreCase(enc, "latin1") or std.ascii.eqlIgnoreCase(enc, "iso-8859-1")) {
                var out = std.ArrayList(u8).empty;
                errdefer out.deinit(alloc);
                for (data) |b| {
                    var ubuf: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(b, &ubuf) catch 1;
                    try out.appendSlice(alloc, ubuf[0..n]);
                }
                return Dynamic.initStr(try out.toOwnedSlice(alloc));
            }
            return decodeUtf8(alloc, data, errs);
        },
        .partition, .rpartition => {
            if (args.len == 0) return error.TypeError;
            const sep = sliceOf(args[0]) orelse return error.TypeError;
            return doPartition(alloc, data, is_b, sep, bs.method == .rpartition);
        },
        .split => return str_methods.str_split_max(wrapSlice(data, is_b), alloc, if (args.len > 0) args[0] else null, if (args.len > 1) args[1] else null),
        .rsplit => {
            if (args.len == 0 or args[0].isNone()) return str_methods.str_split_max(wrapSlice(data, is_b), alloc, null, if (args.len > 1) args[1] else null);
            const sep = sliceOf(args[0]) orelse return error.TypeError;
            const max_s: usize = if (args.len > 1 and !args[1].isNone() and args[1].toInt() >= 0) @intCast(args[1].toInt()) else std.math.maxInt(usize);
            var rev = std.ArrayList(Dynamic).empty;
            errdefer rev.deinit(alloc);
            var end: usize = data.len;
            var splits: usize = 0;
            while (splits < max_s) : (splits += 1) {
                const pos = std.mem.lastIndexOf(u8, data[0..end], sep) orelse break;
                try rev.append(alloc, wrapSlice(data[pos + sep.len .. end], is_b));
                end = pos;
            }
            try rev.append(alloc, wrapSlice(data[0..end], is_b));
            std.mem.reverse(Dynamic, rev.items);
            return Dynamic.initList(rev);
        },
        .splitlines => {
            const keep = if (args.len > 0) args[0].toBool() else false;
            var out = std.ArrayList(Dynamic).empty;
            errdefer out.deinit(alloc);
            var i: usize = 0;
            while (i < data.len) {
                const start = i;
                while (i < data.len and data[i] != '\n' and data[i] != '\r') : (i += 1) {}
                var end = i;
                if (i < data.len) {
                    if (data[i] == '\r' and i + 1 < data.len and data[i + 1] == '\n') i += 2 else i += 1;
                    if (keep) end = i;
                }
                try out.append(alloc, wrapSlice(data[start..end], is_b));
            }
            return Dynamic.initList(out);
        },
        .replace => {
            if (args.len < 2) return error.TypeError;
            const old = sliceOf(args[0]) orelse return error.TypeError;
            const new = sliceOf(args[1]) orelse return error.TypeError;
            return wrapSlice(try methods_split.replace(alloc, data, old, new), is_b);
        },
        .join => {
            if (args.len < 1) return error.TypeError;
            const it = args[0];
            var tmp_items = std.ArrayList(Dynamic).empty;
            defer tmp_items.deinit(alloc);
            const items: []const Dynamic = switch (it.value) {
                .list_type => |l| l.items.items,
                .tuple_type => |t| t.items,
                else => blk: {
                    const pep = @import("pep_objects.zig");
                    const iter_obj = pep.builtin_iter(alloc, &[_]Dynamic{it});
                    while (true) {
                        const nxt = pep.builtin_next_try(alloc, &[_]Dynamic{iter_obj}) catch |e| {
                            if (e == error.StopIteration) break;
                            return e;
                        };
                        try tmp_items.append(alloc, nxt);
                    }
                    break :blk tmp_items.items;
                },
            };
            var out = std.ArrayList(u8).empty;
            errdefer out.deinit(alloc);
            for (items, 0..) |elem, idx| {
                if (idx > 0 and data.len > 0) try out.appendSlice(alloc, data);
                const es = sliceOf(elem) orelse return error.TypeError;
                try out.appendSlice(alloc, es);
            }
            return wrapSlice(try out.toOwnedSlice(alloc), is_b);
        },
        .upper => return wrapSlice(try methods_case.upper(alloc, data), is_b),
        .lower => return wrapSlice(try methods_case.lower(alloc, data), is_b),
        .strip, .lstrip, .rstrip => {
            const chars = if (args.len > 0 and !args[0].isNone()) (sliceOf(args[0]) orelse return error.TypeError) else " \t\r\n";
            const res = switch (bs.method) {
                .strip => std.mem.trim(u8, data, chars),
                .lstrip => std.mem.trimStart(u8, data, chars),
                else => std.mem.trimEnd(u8, data, chars),
            };
            return wrapSlice(res, is_b);
        },
        .startswith => {
            if (args.len == 0) return error.TypeError;
            const p = sliceOf(args[0]) orelse return error.TypeError;
            return Dynamic.initBool(std.mem.startsWith(u8, data, p));
        },
        .endswith => {
            if (args.len == 0) return error.TypeError;
            const s = sliceOf(args[0]) orelse return error.TypeError;
            return Dynamic.initBool(std.mem.endsWith(u8, data, s));
        },
        .find, .index => {
            if (args.len == 0) return error.TypeError;
            const sub = sliceOf(args[0]) orelse return error.TypeError;
            const st: usize = if (args.len > 1 and !args[1].isNone()) @intCast(@max(0, args[1].toInt())) else 0;
            const pos = if (st <= data.len) std.mem.indexOfPos(u8, data, st, sub) else null;
            if (pos) |p| return Dynamic.initInt(@intCast(p));
            return if (bs.method == .index) error.ValueError else Dynamic.initInt(-1);
        },
        .rfind, .rindex => {
            if (args.len == 0) return error.TypeError;
            const sub = sliceOf(args[0]) orelse return error.TypeError;
            if (std.mem.lastIndexOf(u8, data, sub)) |p| return Dynamic.initInt(@intCast(p));
            return if (bs.method == .rindex) error.ValueError else Dynamic.initInt(-1);
        },
        .count => {
            if (args.len == 0) return error.TypeError;
            const sub = sliceOf(args[0]) orelse return error.TypeError;
            if (sub.len == 0) return Dynamic.initInt(@intCast(data.len + 1));
            var c: i64 = 0;
            var pos: usize = 0;
            while (std.mem.indexOfPos(u8, data, pos, sub)) |idx| {
                c += 1;
                pos = idx + sub.len;
            }
            return Dynamic.initInt(c);
        },
        .hex => {
            const hex_chars = "0123456789abcdef";
            const out = try alloc.alloc(u8, data.len * 2);
            for (data, 0..) |b, i| {
                out[i * 2] = hex_chars[b >> 4];
                out[i * 2 + 1] = hex_chars[b & 0x0f];
            }
            return Dynamic.initStr(out);
        },
        .removeprefix => {
            if (args.len == 0) return error.TypeError;
            const p = sliceOf(args[0]) orelse return error.TypeError;
            return wrapSlice(if (std.mem.startsWith(u8, data, p)) data[p.len..] else data, is_b);
        },
        .removesuffix => {
            if (args.len == 0) return error.TypeError;
            const s = sliceOf(args[0]) orelse return error.TypeError;
            return wrapSlice(if (s.len > 0 and std.mem.endsWith(u8, data, s)) data[0 .. data.len - s.len] else data, is_b);
        },
        .zfill => {
            if (args.len == 0) return error.TypeError;
            const w: usize = @intCast(@max(0, args[0].toInt()));
            if (data.len >= w) return wrapSlice(data, is_b);
            const pad = w - data.len;
            const out = try alloc.alloc(u8, w);
            if (data.len > 0 and (data[0] == '+' or data[0] == '-')) {
                out[0] = data[0];
                @memset(out[1 .. 1 + pad], '0');
                @memcpy(out[1 + pad ..], data[1..]);
            } else {
                @memset(out[0..pad], '0');
                @memcpy(out[pad..], data);
            }
            return wrapSlice(out, is_b);
        },
        .isdigit => {
            if (data.len == 0) return Dynamic.initBool(false);
            for (data) |c| if (c < '0' or c > '9') return Dynamic.initBool(false);
            return Dynamic.initBool(true);
        },
        .isalpha => {
            if (data.len == 0) return Dynamic.initBool(false);
            for (data) |c| if (!std.ascii.isAlphabetic(c)) return Dynamic.initBool(false);
            return Dynamic.initBool(true);
        },
        .isalnum => {
            if (data.len == 0) return Dynamic.initBool(false);
            for (data) |c| if (!std.ascii.isAlphanumeric(c)) return Dynamic.initBool(false);
            return Dynamic.initBool(true);
        },
        .isspace => {
            if (data.len == 0) return Dynamic.initBool(false);
            for (data) |c| if (!std.ascii.isWhitespace(c)) return Dynamic.initBool(false);
            return Dynamic.initBool(true);
        },
        .isupper => {
            var has_cased = false;
            for (data) |c| {
                if (std.ascii.isLower(c)) return Dynamic.initBool(false);
                if (std.ascii.isUpper(c)) has_cased = true;
            }
            return Dynamic.initBool(has_cased);
        },
        .islower => {
            var has_cased = false;
            for (data) |c| {
                if (std.ascii.isUpper(c)) return Dynamic.initBool(false);
                if (std.ascii.isLower(c)) has_cased = true;
            }
            return Dynamic.initBool(has_cased);
        },
        .isascii => {
            for (data) |c| if (c >= 0x80) return Dynamic.initBool(false);
            return Dynamic.initBool(true);
        },
    }
}

fn noBin(_: *anyopaque, _: zig_obj.BinOp, _: Dynamic) anyerror!?Dynamic { return null; }
fn noUn(_: *anyopaque, _: zig_obj.UnaryOp) anyerror!?Dynamic { return null; }
fn noGet(_: *anyopaque, _: Dynamic, _: []const u8) ?Dynamic { return null; }
fn noSet(_: *anyopaque, _: []const u8, _: Dynamic) anyerror!bool { return false; }
var bs_id_marker: u8 = 0;
const bs_vtable = zig_obj.ZigObjVTable{
    .type_id = &bs_id_marker, .class_name = "builtin_function_or_method", .bases = &.{}, .match_args = &.{},
    .annotations_fn = null, .bin_op = noBin, .unary_op = noUn, .call_fn = bsCall,
    .get_item = null, .set_item = null, .del_item = null, .exit_fn = null, .get_attr = noGet, .set_attr = noSet,
};
threadlocal var bs_ring: [256]BoundSlice = undefined;
threadlocal var bs_idx: usize = 0;

pub fn getAttr(data: []const u8, is_bytes: bool, attr: []const u8) ?Dynamic {
    const tag: MethodTag = inline for (@typeInfo(MethodTag).@"enum".field_names) |fname| {
        if (std.mem.eql(u8, attr, fname)) break @field(MethodTag, fname);
    } else return null;
    if (tag == .encode and is_bytes) return null;
    if (tag == .decode and !is_bytes) return null;
    if (tag == .hex and !is_bytes) return null;
    const slot = &bs_ring[bs_idx & 255];
    bs_idx +%= 1;
    slot.* = .{ .data = data, .is_bytes = is_bytes, .method = tag };
    return .{ .value = .{ .zig_obj_type = .{ .ptr = @ptrCast(slot), .vtable = &bs_vtable } } };
}
