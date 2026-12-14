const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;
const methods_case = @import("../sequence/string/methods_case.zig");
const methods_split = @import("../sequence/string/methods_split.zig");

pub fn str_split(self: Dynamic, allocator: std.mem.Allocator, sep: ?Dynamic) !Dynamic {
    return str_split_max(self, allocator, sep, null);
}

pub fn str_split_max(self: Dynamic, allocator: std.mem.Allocator, sep: ?Dynamic, maxsplit: ?Dynamic) !Dynamic {
    const is_bytes = self.value == .bytes_type;
    if (self.value != .str_type and !is_bytes) {
        const m = self.builtin_getattr("split");
        if (!m.isNone()) {
            if (sep != null and maxsplit != null) {
                const args = [_]Dynamic{ sep.?, maxsplit.? };
                return try m.builtin_call(allocator, &args, null);
            } else if (sep != null) {
                const args = [_]Dynamic{sep.?};
                return try m.builtin_call(allocator, &args, null);
            } else {
                return try m.builtin_call(allocator, &.{}, null);
            }
        }
        return error.TypeError;
    }

    const src = if (is_bytes) self.value.bytes_type else self.value.str_type;
    const max_s: isize = if (maxsplit) |ms| switch (ms.value) {
        .i64_type => |i| std.math.cast(isize, i) orelse (if (i < 0) -1 else std.math.maxInt(isize)),
        .i32_type => |i| std.math.cast(isize, i) orelse (if (i < 0) -1 else std.math.maxInt(isize)),
        else => -1,
    } else -1;

    if (sep) |s| {
        const sep_slice: ?[]const u8 = switch (s.value) {
            .str_type => |ss| ss,
            .bytes_type => |bs| bs,
            else => null,
        };
        if (sep_slice) |ss| {
            var slices = try methods_split.split(allocator, src, ss, max_s);
            defer slices.deinit(allocator);

            var dynamic_list: std.ArrayList(Dynamic) = .empty;
            try dynamic_list.ensureTotalCapacity(allocator, slices.items.len);
            for (slices.items) |slice| {
                dynamic_list.appendAssumeCapacity(if (is_bytes) Dynamic{ .value = .{ .bytes_type = slice } } else Dynamic.initStr(slice));
            }

            return Dynamic.initList(dynamic_list);
        }
    }

    var slices = try methods_split.splitWhitespace(allocator, src, max_s);
    defer slices.deinit(allocator);

    var dynamic_list: std.ArrayList(Dynamic) = .empty;
    try dynamic_list.ensureTotalCapacity(allocator, slices.items.len);
    for (slices.items) |slice| {
        dynamic_list.appendAssumeCapacity(if (is_bytes) Dynamic{ .value = .{ .bytes_type = slice } } else Dynamic.initStr(slice));
    }

    return Dynamic.initList(dynamic_list);
}

pub fn str_replace(self: Dynamic, allocator: std.mem.Allocator, old: Dynamic, new: Dynamic) !Dynamic {
    if (self.value != .str_type) {
        const m = self.builtin_getattr("replace");
        if (!m.isNone()) {
            const args = [_]Dynamic{ old, new };
            return try m.builtin_call(allocator, &args, null);
        }
        return error.TypeError;
    }
    if (old.value != .str_type or new.value != .str_type) return error.TypeError;
    const res = try methods_split.replace(allocator, self.value.str_type, old.value.str_type, new.value.str_type);
    return Dynamic.initStr(res);
}

pub fn str_join(self: Dynamic, allocator: std.mem.Allocator, iterable: Dynamic) !Dynamic {
    if (self.value != .str_type) {
        const m = self.builtin_getattr("join");
        if (!m.isNone()) {
            const args = [_]Dynamic{iterable};
            return try m.builtin_call(allocator, &args, null);
        }
        return error.TypeError;
    }
    var tmp_items = std.ArrayList(Dynamic).empty;
    defer tmp_items.deinit(allocator);
    const items: []const Dynamic = switch (iterable.value) {
        .list_type => |l| l.items.items,
        .tuple_type => |t| t.items,
        else => blk: {
            const pep = @import("pep_objects.zig");
            const iter_obj = pep.builtin_iter(allocator, &[_]Dynamic{iterable});
            while (true) {
                const nxt = pep.builtin_next_try(allocator, &[_]Dynamic{iter_obj}) catch |e| {
                    if (e == error.StopIteration) break;
                    return e;
                };
                try tmp_items.append(allocator, nxt);
            }
            break :blk tmp_items.items;
        },
    };

    if (items.len == 0) return Dynamic.initStr("");
    if (items.len == 1) {
        if (items[0].value != .str_type) return error.TypeError;
        return items[0];
    }

    const sep = self.value.str_type;
    var total_len = std.math.mul(usize, sep.len, items.len - 1) catch return error.OverflowError;
    for (items) |item| {
        if (item.value != .str_type) return error.TypeError;
        total_len = std.math.add(usize, total_len, item.value.str_type.len) catch return error.OverflowError;
    }

    const buf = try allocator.alloc(u8, total_len);
    var offset: usize = 0;
    for (items, 0..) |item, idx| {
        if (idx > 0 and sep.len > 0) {
            @memcpy(buf[offset .. offset + sep.len], sep);
            offset += sep.len;
        }
        const s = item.value.str_type;
        if (s.len > 0) {
            @memcpy(buf[offset .. offset + s.len], s);
            offset += s.len;
        }
    }

    return Dynamic.initStr(buf);
}

pub fn str_upper(self: Dynamic, allocator: std.mem.Allocator) !Dynamic {
    if (self.value != .str_type) {
        const m = self.builtin_getattr("upper");
        if (!m.isNone()) return try m.builtin_call(allocator, &.{}, null);
        return error.TypeError;
    }
    const res = try methods_case.upper(allocator, self.value.str_type);
    return Dynamic.initStr(res);
}

pub fn str_lower(self: Dynamic, allocator: std.mem.Allocator) !Dynamic {
    if (self.value != .str_type) {
        const m = self.builtin_getattr("lower");
        if (!m.isNone()) return try m.builtin_call(allocator, &.{}, null);
        return error.TypeError;
    }
    const res = try methods_case.lower(allocator, self.value.str_type);
    return Dynamic.initStr(res);
}

pub fn str_startswith(self: Dynamic, allocator: std.mem.Allocator, prefix: Dynamic) !Dynamic {
    if (self.value == .str_type) {
        if (prefix.value == .str_type) return Dynamic.initBool(std.mem.startsWith(u8, self.value.str_type, prefix.value.str_type));
        if (prefix.value == .bytes_type) return Dynamic.initBool(std.mem.startsWith(u8, self.value.str_type, prefix.value.bytes_type));
        return error.TypeError;
    }
    if (self.value == .bytes_type) {
        if (prefix.value == .bytes_type) return Dynamic.initBool(std.mem.startsWith(u8, self.value.bytes_type, prefix.value.bytes_type));
        if (prefix.value == .str_type) return Dynamic.initBool(std.mem.startsWith(u8, self.value.bytes_type, prefix.value.str_type));
        return error.TypeError;
    }
    const m = self.builtin_getattr("startswith");
    if (!m.isNone()) {
        const args = [_]Dynamic{prefix};
        return try m.builtin_call(allocator, &args, null);
    }
    return error.TypeError;
}

pub fn str_endswith(self: Dynamic, allocator: std.mem.Allocator, suffix: Dynamic) !Dynamic {
    if (self.value == .str_type) {
        if (suffix.value == .str_type) return Dynamic.initBool(std.mem.endsWith(u8, self.value.str_type, suffix.value.str_type));
        if (suffix.value == .bytes_type) return Dynamic.initBool(std.mem.endsWith(u8, self.value.str_type, suffix.value.bytes_type));
        return error.TypeError;
    }
    if (self.value == .bytes_type) {
        if (suffix.value == .bytes_type) return Dynamic.initBool(std.mem.endsWith(u8, self.value.bytes_type, suffix.value.bytes_type));
        if (suffix.value == .str_type) return Dynamic.initBool(std.mem.endsWith(u8, self.value.bytes_type, suffix.value.str_type));
        return error.TypeError;
    }
    const m = self.builtin_getattr("endswith");
    if (!m.isNone()) {
        const args = [_]Dynamic{suffix};
        return try m.builtin_call(allocator, &args, null);
    }
    return error.TypeError;
}

pub fn str_find(self: Dynamic, allocator: std.mem.Allocator, sub: Dynamic) !Dynamic {
    if (self.value == .str_type) {
        const sub_slice: []const u8 = switch (sub.value) {
            .str_type => |s| s,
            .bytes_type => |b| b,
            else => return error.TypeError,
        };
        if (std.mem.indexOf(u8, self.value.str_type, sub_slice)) |idx| {
            return Dynamic.initInt(@intCast(idx));
        }
        return Dynamic.initInt(-1);
    }
    if (self.value == .bytes_type) {
        const sub_slice: []const u8 = switch (sub.value) {
            .bytes_type => |b| b,
            .str_type => |s| s,
            else => return error.TypeError,
        };
        if (std.mem.indexOf(u8, self.value.bytes_type, sub_slice)) |idx| {
            return Dynamic.initInt(@intCast(idx));
        }
        return Dynamic.initInt(-1);
    }
    const m = self.builtin_getattr("find");
    if (!m.isNone()) {
        const args = [_]Dynamic{sub};
        return try m.builtin_call(allocator, &args, null);
    }
    return error.TypeError;
}

pub fn str_strip(self: Dynamic, allocator: std.mem.Allocator, chars: ?Dynamic) !Dynamic {
    if (self.value != .str_type) {
        const m = self.builtin_getattr("strip");
        if (!m.isNone()) {
            if (chars) |c| {
                const args = [_]Dynamic{c};
                return try m.builtin_call(allocator, &args, null);
            }
            return try m.builtin_call(allocator, &.{}, null);
        }
        return error.TypeError;
    }
    const trim_chars = if (chars != null and chars.?.value == .str_type) chars.?.value.str_type else " \t\r\n";
    const res = std.mem.trim(u8, self.value.str_type, trim_chars);
    return Dynamic.initStr(res);
}

pub fn str_lstrip(self: Dynamic, allocator: std.mem.Allocator, chars: ?Dynamic) !Dynamic {
    if (self.value != .str_type) {
        const m = self.builtin_getattr("lstrip");
        if (!m.isNone()) {
            if (chars) |c| {
                const args = [_]Dynamic{c};
                return try m.builtin_call(allocator, &args, null);
            }
            return try m.builtin_call(allocator, &.{}, null);
        }
        return error.TypeError;
    }
    const trim_chars = if (chars != null and chars.?.value == .str_type) chars.?.value.str_type else " \t\r\n";
    const res = std.mem.trimStart(u8, self.value.str_type, trim_chars);
    return Dynamic.initStr(res);
}

pub fn str_rstrip(self: Dynamic, allocator: std.mem.Allocator, chars: ?Dynamic) !Dynamic {
    if (self.value != .str_type) {
        const m = self.builtin_getattr("rstrip");
        if (!m.isNone()) {
            if (chars) |c| {
                const args = [_]Dynamic{c};
                return try m.builtin_call(allocator, &args, null);
            }
            return try m.builtin_call(allocator, &.{}, null);
        }
        return error.TypeError;
    }
    const trim_chars = if (chars != null and chars.?.value == .str_type) chars.?.value.str_type else " \t\r\n";
    const res = std.mem.trimEnd(u8, self.value.str_type, trim_chars);
    return Dynamic.initStr(res);
}
