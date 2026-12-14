const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn URLError(reason_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("reason"), reason_arg);
    const pair = [_]Dynamic{reason_arg};
    _ = d.setSubscript(Dynamic.initStr("args"), Dynamic.initTuple(alloc, &pair));

    const str_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) {
                const r = args[0].getSubscript(Dynamic.initStr("reason"));
                return Dynamic.initStr(std.fmt.allocPrint(al, "<urlopen error {s}>", .{toSlice(r)}) catch "<urlopen error>");
            }
            return Dynamic.initStr("<urlopen error>");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("__str__"), str_fn);

    return d;
}

pub fn createHTTPError(url_arg: Dynamic, code_arg: Dynamic, msg_arg: Dynamic, hdrs_arg: Dynamic, fp_arg: Dynamic) anyerror!Dynamic {
    var d = try URLError(msg_arg);
    _ = d.setSubscript(Dynamic.initStr("url"), url_arg);
    _ = d.setSubscript(Dynamic.initStr("code"), code_arg);
    _ = d.setSubscript(Dynamic.initStr("status"), code_arg);
    _ = d.setSubscript(Dynamic.initStr("msg"), msg_arg);
    _ = d.setSubscript(Dynamic.initStr("reason"), msg_arg);
    _ = d.setSubscript(Dynamic.initStr("hdrs"), hdrs_arg);
    _ = d.setSubscript(Dynamic.initStr("headers"), hdrs_arg);
    _ = d.setSubscript(Dynamic.initStr("fp"), fp_arg);

    // read()
    const read_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) {
                const f_obj = args[0].getSubscript(Dynamic.initStr("fp"));
                const r_fn = f_obj.getSubscript(Dynamic.initStr("read"));
                if (r_fn.value == .func_type_slice) {
                    return r_fn.value.func_type_slice(al, &[_]Dynamic{f_obj}, null);
                }
            }
            return Dynamic.initStr("");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("read"), read_fn);

    // close()
    const close_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) {
                const f_obj = args[0].getSubscript(Dynamic.initStr("fp"));
                const c_fn = f_obj.getSubscript(Dynamic.initStr("close"));
                if (c_fn.value == .func_type_slice) {
                    return c_fn.value.func_type_slice(al, &[_]Dynamic{f_obj}, null);
                }
            }
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("close"), close_fn);

    // info()
    const info_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) return args[0].getSubscript(Dynamic.initStr("headers"));
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("info"), info_fn);

    return d;
}

pub fn HTTPError(url_arg: Dynamic, code_arg: Dynamic, msg_arg: Dynamic, hdrs_arg: Dynamic) anyerror!Dynamic {
    return createHTTPError(url_arg, code_arg, msg_arg, hdrs_arg, Dynamic.initNone());
}

pub fn ContentTooShortError(message_arg: Dynamic, content_arg: Dynamic) anyerror!Dynamic {
    var d = try URLError(message_arg);
    _ = d.setSubscript(Dynamic.initStr("content"), content_arg);
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "URLError")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return URLError(if (a.len > 0) a[0] else Dynamic.initStr("URLError")); } }.f } };
    if (std.mem.eql(u8, attr, "HTTPError")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return createHTTPError(
            if (a.len > 0) a[0] else Dynamic.initStr(""),
            if (a.len > 1) a[1] else Dynamic.initInt(500),
            if (a.len > 2) a[2] else Dynamic.initStr("HTTP Error"),
            if (a.len > 3) a[3] else Dynamic.initNone(),
            if (a.len > 4) a[4] else Dynamic.initNone(),
        );
    } }.f } };
    if (std.mem.eql(u8, attr, "ContentTooShortError")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return ContentTooShortError(if (a.len > 0) a[0] else Dynamic.initStr("content too short"), if (a.len > 1) a[1] else Dynamic.initNone()); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
