const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn hasCtrlOrNul(s: []const u8) bool {
    for (s) |c| {
        if (c == '\r' or c == '\n' or c == 0) return true;
    }
    return false;
}

fn validCookiePart(s: []const u8) bool {
    for (s) |c| {
        if (c < 0x20 or c == 0x7f or c == ';') return false;
    }
    return true;
}

fn appendJsEscaped(al: std.mem.Allocator, list: *std.ArrayList(u8), s: []const u8) !void {
    for (s) |c| {
        switch (c) {
            '\\' => try list.appendSlice(al, "\\\\"),
            '"' => try list.appendSlice(al, "\\\""),
            '\'' => try list.appendSlice(al, "\\'"),
            '<' => try list.appendSlice(al, "\\u003c"),
            '>' => try list.appendSlice(al, "\\u003e"),
            '&' => try list.appendSlice(al, "\\u0026"),
            '\n' => try list.appendSlice(al, "\\n"),
            '\r' => try list.appendSlice(al, "\\r"),
            else => if (c < 0x20 or c == 0x7f) {
                var ubuf: [6]u8 = undefined;
                const esc = std.fmt.bufPrint(&ubuf, "\\u{x:0>4}", .{c}) catch "\\u0000";
                try list.appendSlice(al, esc);
            } else {
                try list.append(al, c);
            },
        }
    }
}

pub fn Morsel() anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("key"), Dynamic.initStr(""));
    _ = d.setSubscript(Dynamic.initStr("value"), Dynamic.initStr(""));
    _ = d.setSubscript(Dynamic.initStr("coded_value"), Dynamic.initStr(""));
    _ = d.setSubscript(Dynamic.initStr("path"), Dynamic.initStr(""));
    _ = d.setSubscript(Dynamic.initStr("domain"), Dynamic.initStr(""));
    _ = d.setSubscript(Dynamic.initStr("max-age"), Dynamic.initStr(""));
    _ = d.setSubscript(Dynamic.initStr("expires"), Dynamic.initStr(""));
    _ = d.setSubscript(Dynamic.initStr("secure"), Dynamic.initBool(false));
    _ = d.setSubscript(Dynamic.initStr("httponly"), Dynamic.initBool(false));
    _ = d.setSubscript(Dynamic.initStr("samesite"), Dynamic.initStr(""));

    _ = d.setSubscript(Dynamic.initStr("set"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 4) return error.TypeError;
            var self_dict = args[0];
            _ = self_dict.setSubscript(Dynamic.initStr("key"), args[1]);
            _ = self_dict.setSubscript(Dynamic.initStr("value"), args[2]);
            _ = self_dict.setSubscript(Dynamic.initStr("coded_value"), args[3]);
            return Dynamic.initNone();
        }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("output"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) return Dynamic.initStr("");
            const self_dict = args[0];
            const header = if (args.len > 2 and args[2].value != .none_type) toSlice(args[2]) else "Set-Cookie: ";
            const k = toSlice(self_dict.getSubscript(Dynamic.initStr("key")));
            const v = toSlice(self_dict.getSubscript(Dynamic.initStr("coded_value")));
            const val = if (v.len > 0) v else toSlice(self_dict.getSubscript(Dynamic.initStr("value")));
            const path = toSlice(self_dict.getSubscript(Dynamic.initStr("path")));
            const domain = toSlice(self_dict.getSubscript(Dynamic.initStr("domain")));
            if (hasCtrlOrNul(header) or !validCookiePart(k) or !validCookiePart(val) or !validCookiePart(path) or !validCookiePart(domain)) {
                return error.ValueError;
            }

            var res = std.ArrayList(u8).empty;
            errdefer res.deinit(al);
            try res.appendSlice(al, header);
            try res.appendSlice(al, k);
            try res.append(al, '=');
            try res.appendSlice(al, val);
            if (path.len > 0) {
                try res.appendSlice(al, "; Path=");
                try res.appendSlice(al, path);
            }
            if (domain.len > 0) {
                try res.appendSlice(al, "; Domain=");
                try res.appendSlice(al, domain);
            }
            if (self_dict.getSubscript(Dynamic.initStr("httponly")).toBool()) try res.appendSlice(al, "; HttpOnly");
            if (self_dict.getSubscript(Dynamic.initStr("secure")).toBool()) try res.appendSlice(al, "; Secure");
            return Dynamic.initStr(try res.toOwnedSlice(al));
        }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("js_output"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) return Dynamic.initStr("");
            const self_dict = args[0];
            const k = toSlice(self_dict.getSubscript(Dynamic.initStr("key")));
            const v = toSlice(self_dict.getSubscript(Dynamic.initStr("coded_value")));
            const val = if (v.len > 0) v else toSlice(self_dict.getSubscript(Dynamic.initStr("value")));
            var res = std.ArrayList(u8).empty;
            errdefer res.deinit(al);
            try res.appendSlice(al, "<script>\ndocument.cookie = \"");
            try appendJsEscaped(al, &res, k);
            try res.append(al, '=');
            try appendJsEscaped(al, &res, val);
            try res.appendSlice(al, "\";\n</script>");
            return Dynamic.initStr(try res.toOwnedSlice(al));
        }
    }.f } });

    return d;
}

pub fn SimpleCookie(rawdata_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));

    const load_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2 or args[0].value != .dict_type) return Dynamic.initNone();
            var self_dict = args[0];
            const raw = toSlice(args[1]);
            var it = std.mem.splitAny(u8, raw, ";,");
            while (it.next()) |chunk| {
                const trimmed = std.mem.trim(u8, chunk, " \t\r\n");
                if (trimmed.len == 0) continue;
                if (std.mem.indexOfScalar(u8, trimmed, '=')) |eq| {
                    const k = std.mem.trim(u8, trimmed[0..eq], " \t");
                    const v = std.mem.trim(u8, trimmed[eq + 1 ..], " \t");
                    if (k.len > 0 and validCookiePart(k) and validCookiePart(v)) {
                        var m = try Morsel();
                        const kd = try al.dupe(u8, k);
                        const vd = try al.dupe(u8, v);
                        _ = m.setSubscript(Dynamic.initStr("key"), Dynamic.initStr(kd));
                        _ = m.setSubscript(Dynamic.initStr("value"), Dynamic.initStr(vd));
                        _ = m.setSubscript(Dynamic.initStr("coded_value"), Dynamic.initStr(vd));
                        _ = self_dict.setSubscript(Dynamic.initStr(kd), m);
                    }
                }
            }
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("load"), load_fn);

    _ = d.setSubscript(Dynamic.initStr("output"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0 or args[0].value != .dict_type) return Dynamic.initStr("");
            const self_dict = args[0];
            const header = if (args.len > 2 and args[2].value != .none_type) toSlice(args[2]) else "Set-Cookie: ";
            const sep = if (args.len > 3 and args[3].value != .none_type) toSlice(args[3]) else "\r\n";
            if (hasCtrlOrNul(header)) return error.ValueError;
            if (!std.mem.eql(u8, sep, "\r\n") and !std.mem.eql(u8, sep, "\n") and hasCtrlOrNul(sep)) return error.ValueError;

            var res = std.ArrayList(u8).empty;
            errdefer res.deinit(al);
            self_dict.value.dict_type.lock();
            defer self_dict.value.dict_type.unlock();
            var it = self_dict.value.dict_type.map.iterator();
            var first = true;
            while (it.next()) |entry| {
                const k_str = toSlice(entry.value_ptr.key);
                if (std.mem.startsWith(u8, k_str, "_") or std.mem.eql(u8, k_str, "load") or std.mem.eql(u8, k_str, "output") or std.mem.eql(u8, k_str, "js_output")) continue;
                if (!first) try res.appendSlice(al, sep);
                first = false;
                const m = entry.value_ptr.value;
                if (m.value == .dict_type) {
                    const out_fn = m.getSubscript(Dynamic.initStr("output"));
                    if (out_fn.value == .func_type_slice) {
                        const out_str = try out_fn.value.func_type_slice(al, &[_]Dynamic{ m, Dynamic.initNone(), Dynamic.initStr(header) }, null);
                        try res.appendSlice(al, toSlice(out_str));
                        continue;
                    }
                }
                const mval = if (m.value == .dict_type) toSlice(m.getSubscript(Dynamic.initStr("value"))) else toSlice(m);
                if (!validCookiePart(k_str) or !validCookiePart(mval)) return error.ValueError;
                try res.appendSlice(al, header);
                try res.appendSlice(al, k_str);
                try res.append(al, '=');
                try res.appendSlice(al, mval);
            }
            return Dynamic.initStr(try res.toOwnedSlice(al));
        }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("js_output"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0 or args[0].value != .dict_type) return Dynamic.initStr("");
            const self_dict = args[0];
            var res = std.ArrayList(u8).empty;
            errdefer res.deinit(al);
            self_dict.value.dict_type.lock();
            defer self_dict.value.dict_type.unlock();
            var it = self_dict.value.dict_type.map.iterator();
            while (it.next()) |entry| {
                const k_str = toSlice(entry.value_ptr.key);
                if (std.mem.startsWith(u8, k_str, "_") or std.mem.eql(u8, k_str, "load") or std.mem.eql(u8, k_str, "output") or std.mem.eql(u8, k_str, "js_output")) continue;
                const m = entry.value_ptr.value;
                if (m.value == .dict_type) {
                    const js_fn = m.getSubscript(Dynamic.initStr("js_output"));
                    if (js_fn.value == .func_type_slice) {
                        const out_str = try js_fn.value.func_type_slice(al, &[_]Dynamic{m}, null);
                        try res.appendSlice(al, toSlice(out_str));
                    }
                }
            }
            return Dynamic.initStr(try res.toOwnedSlice(al));
        }
    }.f } });

    if (rawdata_arg.value == .str_type and rawdata_arg.value.str_type.len > 0) {
        _ = try load_fn.value.func_type_slice(alloc, &[_]Dynamic{ d, rawdata_arg }, null);
    }
    return d;
}

pub fn BaseCookie(rawdata_arg: Dynamic) anyerror!Dynamic {
    return SimpleCookie(rawdata_arg);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "SimpleCookie")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try SimpleCookie(if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "BaseCookie")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try BaseCookie(if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "Morsel")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return try Morsel(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
