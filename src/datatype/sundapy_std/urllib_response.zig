const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub fn addbase(fp_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("fp"), fp_arg);

    // read(amt=-1)
    const read_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) {
                const self_dict = args[0];
                const fp_obj = self_dict.getSubscript(Dynamic.initStr("fp"));
                const r_fn = fp_obj.builtin_getattr("read");
                if (!r_fn.isNone()) {
                    return r_fn.builtin_call(al, args[1..], null);
                }
            }
            return Dynamic.initStr("");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("read"), read_fn);

    // readline()
    const readline_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) {
                const self_dict = args[0];
                const fp_obj = self_dict.getSubscript(Dynamic.initStr("fp"));
                const rl_fn = fp_obj.getSubscript(Dynamic.initStr("readline"));
                if (rl_fn.value == .func_type_slice) {
                    return rl_fn.value.func_type_slice(al, &[_]Dynamic{fp_obj}, null);
                }
            }
            return Dynamic.initStr("");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("readline"), readline_fn);

    // close()
    const close_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) {
                const self_dict = args[0];
                const fp_obj = self_dict.getSubscript(Dynamic.initStr("fp"));
                const c_fn = fp_obj.getSubscript(Dynamic.initStr("close"));
                if (c_fn.value == .func_type_slice) {
                    return c_fn.value.func_type_slice(al, &[_]Dynamic{fp_obj}, null);
                }
            }
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("close"), close_fn);

    return d;
}

pub fn addclosehook(fp_arg: Dynamic, hook_arg: Dynamic) anyerror!Dynamic {
    var d = try addbase(fp_arg);
    _ = d.setSubscript(Dynamic.initStr("hook"), hook_arg);
    return d;
}

pub fn addinfo(fp_arg: Dynamic, headers_arg: Dynamic) anyerror!Dynamic {
    var d = try addbase(fp_arg);
    _ = d.setSubscript(Dynamic.initStr("headers"), headers_arg);

    const info_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) return args[0].getSubscript(Dynamic.initStr("headers"));
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("info"), info_fn);

    return d;
}

pub fn addinfourl(fp_arg: Dynamic, headers_arg: Dynamic, url_arg: Dynamic, code_arg: Dynamic) anyerror!Dynamic {
    var d = try addinfo(fp_arg, headers_arg);
    _ = d.setSubscript(Dynamic.initStr("url"), url_arg);
    _ = d.setSubscript(Dynamic.initStr("code"), code_arg);
    _ = d.setSubscript(Dynamic.initStr("status"), code_arg);

    // geturl()
    const geturl_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) return args[0].getSubscript(Dynamic.initStr("url"));
            return Dynamic.initStr("");
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("geturl"), geturl_fn);

    // getcode()
    const getcode_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) return args[0].getSubscript(Dynamic.initStr("code"));
            return Dynamic.initNone();
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("getcode"), getcode_fn);

    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "addbase")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return addbase(if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "addclosehook")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return addclosehook(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "addinfo")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return addinfo(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "addinfourl")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return addinfourl(if (a.len > 0) a[0] else Dynamic.initNone(), if (a.len > 1) a[1] else Dynamic.initNone(), if (a.len > 2) a[2] else Dynamic.initStr(""), if (a.len > 3) a[3] else Dynamic.initInt(200)); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
