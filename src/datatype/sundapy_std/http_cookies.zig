const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn Morsel() anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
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

    // set(key, val, coded_val)
    const set_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 4) return Dynamic.initNone();
            var self_dict = args[0];
            _ = self_dict.setSubscript(Dynamic.initStr("key"), args[1]);
            _ = self_dict.setSubscript(Dynamic.initStr("value"), args[2]);
            _ = self_dict.setSubscript(Dynamic.initStr("coded_value"), args[3]);
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("set"), set_fn);

    // output(attrs=None, header="Set-Cookie: ")
    const output_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) return Dynamic.initStr("");
            const self_dict = args[0];
            const header = if (args.len > 2) toSlice(args[2]) else "Set-Cookie: ";
            const k = toSlice(self_dict.getSubscript(Dynamic.initStr("key")));
            const v = toSlice(self_dict.getSubscript(Dynamic.initStr("coded_value")));
            const val = if (v.len > 0) v else toSlice(self_dict.getSubscript(Dynamic.initStr("value")));

            var res = std.ArrayList(u8).empty;
            try res.appendSlice(al, header);
            try res.appendSlice(al, k);
            try res.append(al, '=');
            try res.appendSlice(al, val);

            const path = toSlice(self_dict.getSubscript(Dynamic.initStr("path")));
            if (path.len > 0) {
                try res.appendSlice(al, "; Path=");
                try res.appendSlice(al, path);
            }
            const domain = toSlice(self_dict.getSubscript(Dynamic.initStr("domain")));
            if (domain.len > 0) {
                try res.appendSlice(al, "; Domain=");
                try res.appendSlice(al, domain);
            }
            if (self_dict.getSubscript(Dynamic.initStr("httponly")).toBool()) {
                try res.appendSlice(al, "; HttpOnly");
            }
            if (self_dict.getSubscript(Dynamic.initStr("secure")).toBool()) {
                try res.appendSlice(al, "; Secure");
            }
            return Dynamic.initStr(res.toOwnedSlice(al) catch "");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("output"), output_fn);

    // js_output()
    const js_output_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len == 0) return Dynamic.initStr("");
            const self_dict = args[0];
            const k = toSlice(self_dict.getSubscript(Dynamic.initStr("key")));
            const v = toSlice(self_dict.getSubscript(Dynamic.initStr("coded_value")));
            const val = if (v.len > 0) v else toSlice(self_dict.getSubscript(Dynamic.initStr("value")));
            var buf: [512]u8 = undefined;
            const s = std.fmt.bufPrint(&buf, "<script>\ndocument.cookie = \"{s}={s}\";\n</script>", .{ k, val }) catch "";
            return Dynamic.initStr(al.dupe(u8, s) catch "");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("js_output"), js_output_fn);

    return d;
}

var last_cookie: ?Dynamic = null;

pub fn SimpleCookie(rawdata_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    last_cookie = d;

    // load(rawdata)
    const load_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            var self_dict = if (args.len > 1 and args[0].value == .dict_type) args[0] else (last_cookie orelse return Dynamic.initNone());
            const raw = if (args.len > 1 and args[0].value == .dict_type) toSlice(args[1]) else (if (args.len > 0) toSlice(args[0]) else "");

            var it = std.mem.splitAny(u8, raw, ";,");
            while (it.next()) |chunk| {
                const trimmed = std.mem.trim(u8, chunk, " \t\r\n");
                if (trimmed.len == 0) continue;
                if (std.mem.indexOfScalar(u8, trimmed, '=')) |eq| {
                    const k = std.mem.trim(u8, trimmed[0..eq], " \t");
                    const v = std.mem.trim(u8, trimmed[eq + 1 ..], " \t");
                    if (k.len > 0) {
                        var m = try Morsel();
                        _ = m.setSubscript(Dynamic.initStr("key"), Dynamic.initStr(al.dupe(u8, k) catch k));
                        _ = m.setSubscript(Dynamic.initStr("value"), Dynamic.initStr(al.dupe(u8, v) catch v));
                        _ = m.setSubscript(Dynamic.initStr("coded_value"), Dynamic.initStr(al.dupe(u8, v) catch v));
                        _ = self_dict.setSubscript(Dynamic.initStr(al.dupe(u8, k) catch k), m);
                    }
                }
            }
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("load"), load_fn);

    // output(attrs=None, header="Set-Cookie: ", sep="\r\n")
    const output_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            const has_self = (args.len > 0 and args[0].value == .dict_type);
            const self_dict = if (has_self) args[0] else (last_cookie orelse return Dynamic.initStr(""));
            const offset: usize = if (has_self) 1 else 0;
            const header = if (args.len > offset + 1) toSlice(args[offset + 1]) else "Set-Cookie: ";
            const sep = if (args.len > offset + 2) toSlice(args[offset + 2]) else "\r\n";

            var res = std.ArrayList(u8).empty;
            self_dict.value.dict_type.lock();
            defer self_dict.value.dict_type.unlock();
            var it = self_dict.value.dict_type.map.iterator();
            var first = true;
            while (it.next()) |entry| {
                const k_str = toSlice(entry.value_ptr.key);
                if (std.mem.startsWith(u8, k_str, "_") or std.mem.eql(u8, k_str, "load") or std.mem.eql(u8, k_str, "output") or std.mem.eql(u8, k_str, "js_output")) continue;
                const m = entry.value_ptr.value;
                if (!first) try res.appendSlice(al, sep);
                first = false;

                if (m.value == .dict_type) {
                    const out_fn = m.getSubscript(Dynamic.initStr("output"));
                    if (out_fn.value == .func_type_slice) {
                        const out_str = try out_fn.value.func_type_slice(al, &[_]Dynamic{ m, Dynamic.initNone(), Dynamic.initStr(header) }, null);
                        try res.appendSlice(al, toSlice(out_str));
                    } else {
                        try res.appendSlice(al, header);
                        try res.appendSlice(al, k_str);
                        try res.append(al, '=');
                        try res.appendSlice(al, toSlice(m.getSubscript(Dynamic.initStr("value"))));
                    }
                } else {
                    try res.appendSlice(al, header);
                    try res.appendSlice(al, k_str);
                    try res.append(al, '=');
                    try res.appendSlice(al, toSlice(m));
                }
            }
            return Dynamic.initStr(res.toOwnedSlice(al) catch "");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("output"), output_fn);

    // js_output()
    const js_output_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            const has_self = (args.len > 0 and args[0].value == .dict_type);
            const self_dict = if (has_self) args[0] else (last_cookie orelse return Dynamic.initStr(""));
            var res = std.ArrayList(u8).empty;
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
            return Dynamic.initStr(res.toOwnedSlice(al) catch "");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("js_output"), js_output_fn);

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
