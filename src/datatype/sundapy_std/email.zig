const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn isReservedAttr(k: []const u8) bool {
    return std.mem.eql(u8, k, "__bind_methods__") or
        std.mem.eql(u8, k, "_payload") or
        std.mem.eql(u8, k, "get_payload") or
        std.mem.eql(u8, k, "set_payload") or
        std.mem.eql(u8, k, "__getitem__") or
        std.mem.eql(u8, k, "__setitem__");
}

fn msg_get_payload(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    return s.get(Dynamic.initStr("_payload")) orelse Dynamic.initStr("");
}

fn msg_set_payload(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    try s.put(Dynamic.initStr("_payload"), a[1]);
    return Dynamic.initNone();
}

fn msg_getitem(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const k_slice = toSlice(a[1]);
    var lower_buf: [256]u8 = undefined;
    if (k_slice.len <= lower_buf.len) {
        const lower = std.ascii.lowerString(lower_buf[0..k_slice.len], k_slice);
        if (s.get(Dynamic.initStr(lower))) |v| return v;
    } else if (alloc.alloc(u8, k_slice.len)) |dyn_buf| {
        defer alloc.free(dyn_buf);
        const lower = std.ascii.lowerString(dyn_buf, k_slice);
        if (s.get(Dynamic.initStr(lower))) |v| return v;
    } else |_| {}
    return s.get(a[1]) orelse Dynamic.initNone();
}

fn msg_setitem(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 3 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    if (isReservedAttr(toSlice(a[1]))) return error.ValueError;
    try s.put(a[1], a[2]);
    return Dynamic.initNone();
}

pub fn message_from_string(s_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const raw = toSlice(Dynamic.fromAny(s_arg));
    const d = Dynamic.initDict(alloc);
    const dt = d.value.dict_type;
    dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    dt.put(Dynamic.initStr("get_payload"), Dynamic{ .value = .{ .func_type_slice = msg_get_payload } }) catch {};
    dt.put(Dynamic.initStr("set_payload"), Dynamic{ .value = .{ .func_type_slice = msg_set_payload } }) catch {};
    dt.put(Dynamic.initStr("__getitem__"), Dynamic{ .value = .{ .func_type_slice = msg_getitem } }) catch {};

    var body: []const u8 = "";
    var headers_part = raw;
    if (std.mem.indexOf(u8, raw, "\r\n\r\n")) |idx| {
        headers_part = raw[0..idx];
        body = raw[idx + 4 ..];
    } else if (std.mem.indexOf(u8, raw, "\n\n")) |idx| {
        headers_part = raw[0..idx];
        body = raw[idx + 2 ..];
    }

    dt.put(Dynamic.initStr("_payload"), Dynamic.initStr(alloc.dupe(u8, body) catch body)) catch {};

    var line_it = std.mem.tokenizeAny(u8, headers_part, "\r\n");
    while (line_it.next()) |line| {
        if (std.mem.indexOfScalar(u8, line, ':')) |colon_idx| {
            const h_key = std.mem.trim(u8, line[0..colon_idx], " \t");
            if (h_key.len == 0 or isReservedAttr(h_key)) continue;
            const h_val = std.mem.trim(u8, line[colon_idx + 1 ..], " \t");
            const val_duped = alloc.dupe(u8, h_val) catch h_val;
            var lk_buf: [256]u8 = undefined;
            var is_reserved = false;
            if (h_key.len <= lk_buf.len) {
                const lower = std.ascii.lowerString(lk_buf[0..h_key.len], h_key);
                if (isReservedAttr(lower)) {
                    is_reserved = true;
                } else {
                    dt.put(Dynamic.initStr(alloc.dupe(u8, lower) catch lower), Dynamic.initStr(val_duped)) catch {};
                }
            } else if (alloc.alloc(u8, h_key.len)) |dyn_lower| {
                const lower = std.ascii.lowerString(dyn_lower, h_key);
                if (isReservedAttr(lower)) {
                    is_reserved = true;
                    alloc.free(dyn_lower);
                } else {
                    dt.put(Dynamic.initStr(lower), Dynamic.initStr(val_duped)) catch {};
                }
            } else |_| {}
            if (!is_reserved) {
                dt.put(Dynamic.initStr(alloc.dupe(u8, h_key) catch h_key), Dynamic.initStr(val_duped)) catch {};
            }
        }
    }
    dt.put(Dynamic.initStr("__setitem__"), Dynamic{ .value = .{ .func_type_slice = msg_setitem } }) catch {};
    return d;
}

pub fn message_from_bytes(b_arg: anytype) Dynamic {
    return message_from_string(b_arg);
}

pub fn EmailMessage() Dynamic {
    const alloc = std.heap.c_allocator;
    const d = Dynamic.initDict(alloc);
    const dt = d.value.dict_type;
    dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    dt.put(Dynamic.initStr("get_payload"), Dynamic{ .value = .{ .func_type_slice = msg_get_payload } }) catch {};
    dt.put(Dynamic.initStr("set_payload"), Dynamic{ .value = .{ .func_type_slice = msg_set_payload } }) catch {};
    dt.put(Dynamic.initStr("__getitem__"), Dynamic{ .value = .{ .func_type_slice = msg_getitem } }) catch {};
    dt.put(Dynamic.initStr("_payload"), Dynamic.initStr("")) catch {};
    dt.put(Dynamic.initStr("__setitem__"), Dynamic{ .value = .{ .func_type_slice = msg_setitem } }) catch {};
    return d;
}

pub const Message = EmailMessage;

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "message_from_string")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return message_from_string(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "message_from_bytes")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return message_from_bytes(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "EmailMessage")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return EmailMessage(); } }.f } };
    if (std.mem.eql(u8, attr, "Message")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Message(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
