const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn launchBrowser(url: []const u8) bool {
    var url_buf: [2048]u8 = undefined;
    if (url.len >= url_buf.len - 1) return false;
    @memcpy(url_buf[0..url.len], url);
    url_buf[url.len] = 0;

    const pid = std.os.linux.fork();
    if (pid == 0) {
        const argv = [_:null]?[*:0]const u8{ "/usr/bin/xdg-open", @ptrCast(&url_buf), null };
        const envp = [_:null]?[*:0]const u8{ null };
        _ = std.os.linux.execve("/usr/bin/xdg-open", &argv, &envp);
        _ = std.os.linux.exit(1);
    }
    return pid > 0;
}

pub fn open(url_arg: Dynamic, new_arg: Dynamic, autoraise_arg: Dynamic) anyerror!Dynamic {
    _ = new_arg;
    _ = autoraise_arg;
    const url = toSlice(url_arg);
    if (url.len == 0) return Dynamic.initBool(false);
    return Dynamic.initBool(launchBrowser(url));
}

pub fn open_new(url_arg: Dynamic) anyerror!Dynamic {
    return open(url_arg, Dynamic.initInt(1), Dynamic.initBool(true));
}

pub fn open_new_tab(url_arg: Dynamic) anyerror!Dynamic {
    return open(url_arg, Dynamic.initInt(2), Dynamic.initBool(true));
}

pub fn get(using_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("name"), using_arg);

    const open_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 1) {
                return open(args[1], Dynamic.initInt(0), Dynamic.initBool(true));
            }
            return Dynamic.initBool(false);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("open"), open_fn);

    const open_new_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 1) {
                return open_new(args[1]);
            }
            return Dynamic.initBool(false);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("open_new"), open_new_fn);

    const open_new_tab_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 1) {
                return open_new_tab(args[1]);
            }
            return Dynamic.initBool(false);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("open_new_tab"), open_new_tab_fn);

    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "open")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return open(if (a.len > 0) a[0] else Dynamic.initStr(""), if (a.len > 1) a[1] else Dynamic.initInt(0), if (a.len > 2) a[2] else Dynamic.initBool(true));
    } }.f } };
    if (std.mem.eql(u8, attr, "open_new")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return open_new(if (a.len > 0) a[0] else Dynamic.initStr(""));
    } }.f } };
    if (std.mem.eql(u8, attr, "open_new_tab")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return open_new_tab(if (a.len > 0) a[0] else Dynamic.initStr(""));
    } }.f } };
    if (std.mem.eql(u8, attr, "get")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return get(if (a.len > 0) a[0] else Dynamic.initNone());
    } }.f } };
    if (std.mem.eql(u8, attr, "Error")) return Dynamic.initStr("Error");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
